#import "BrowserDiagnosticsLog.h"
#import "BrowserWebView.h"
#import "BrowserContentBlockerController.h"
#import "BrowserImageFallback.h"
#import "BrowserMediaGate.h"
#import "BrowserPagePopups.h"
#import "BrowserLog.h"

#import <dlfcn.h>
#import <objc/message.h>
#import "BrowserLocalization.h"
#import <objc/runtime.h>

static NSString * const kBrowserWebViewClassName = @"WKWebView";
static NSString * const kBrowserWebViewConfigurationClassName = @"WKWebViewConfiguration";
static NSString * const kBrowserWebsiteDataStoreClassName = @"WKWebsiteDataStore";
static NSString * const kBrowserUserContentControllerClassName = @"WKUserContentController";
static NSString * const kBrowserUserScriptClassName = @"WKUserScript";

extern void BrowserInstallPrivacyStanceShim(void);

static void BrowserEnsureWebKitRuntimeLoaded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (NSClassFromString(kBrowserWebViewClassName) != Nil) {
            BrowserInstallPrivacyStanceShim();
            return;
        }

        NSArray<NSString *> *candidatePaths = @[
            @"/System/Library/Frameworks/WebKit.framework/WebKit",
            @"/System/Library/PrivateFrameworks/WebKit.framework/WebKit",
            @"/System/Library/StagedFrameworks/Safari/WebKit.framework/WebKit",
        ];

        for (NSString *candidatePath in candidatePaths) {
            if (dlopen(candidatePath.UTF8String, RTLD_NOW | RTLD_GLOBAL) != NULL && NSClassFromString(kBrowserWebViewClassName) != Nil) {
                break;
            }
        }
        // tvOS 16's AVFoundation asks WebCore's metrics object for
        // _privacyStance, which that WebCore does not have; without this the
        // web content process dies as soon as a page plays media.
        BrowserInstallPrivacyStanceShim();
    });
}

// Synchronous script calls spin the run loop until WebKit answers. While it spins, UIKit can deliver the
// next remote touch, whose handler starts another script call, and so on. Newer tvOS versions stop the app
// once events nest more than four levels deep, so a script call made while another one is waiting is skipped.
static NSInteger sBrowserJavaScriptEvaluationDepth = 0;

// A synchronous answer is squeezed out of WebKit's asynchronous API by running
// the run loop until it arrives. If the page process is busy, stuck or gone,
// it never arrives, and waiting without a limit freezes the whole app: the
// remote stops working, scrolling stops, and only a force quit gets out. The
// wait is bounded, as it was in TV-safari (2 s for scripts, 5 s for cookies);
// an answer that arrives later is simply dropped.
static NSTimeInterval const kBrowserScriptPumpTimeout = 2.0;
static NSTimeInterval const kBrowserCookiePumpTimeout = 5.0;

static BOOL BrowserPumpRunLoopUntilWithTimeout(BOOL *done, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!*done && [deadline timeIntervalSinceNow] > 0.0) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
    return *done;
}

NSString * const BrowserMediaPlaybackEnabledDefaultsKey = @"MediaPlaybackEnabled";
NSString * const BrowserContentBlockingEnabledDefaultsKey = @"ContentBlockingEnabled";

// On unless the user switched it off (Settings > Video Playback). It was off by
// default in 1.2.x/1.3.0, which is why YouTube and Naver videos never appeared.
BOOL BrowserMediaPlaybackWanted(void) {
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:BrowserMediaPlaybackEnabledDefaultsKey];
    return value == nil ? YES : value.boolValue;
}

static BOOL BrowserContentBlockingWanted(void) {
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:BrowserContentBlockingEnabledDefaultsKey];
    return value == nil ? YES : value.boolValue;
}

static NSString *BrowserStringFromJavaScriptResult(id result) {
    if (result == nil || result == [NSNull null]) {
        return nil;
    }
    if ([result isKindOfClass:[NSString class]]) {
        return result;
    }
    if ([result respondsToSelector:@selector(stringValue)]) {
        return [result stringValue];
    }
    return [result description];
}

static BOOL BrowserSelectorNameMatchesMediaFilter(NSString *selectorName) {
    static NSArray<NSString *> *keywords = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keywords = @[
            @"mediasource",
            @"managedmediasource",
            @"sourcebuffer",
            @"media",
            @"video",
            @"inline",
            @"autoplay",
            @"fullscreen",
            @"pictureinpicture",
            @"airplay",
            @"webm",
            @"vp9",
            @"av1",
            @"hls",
            @"mse",
            @"codec",
        ];
    });

    NSString *lowercaseSelectorName = selectorName.lowercaseString;
    for (NSString *keyword in keywords) {
        if ([lowercaseSelectorName containsString:keyword]) {
            return YES;
        }
    }
    return NO;
}

static NSArray<NSString *> *BrowserFilteredSelectorNamesForClass(Class klass) {
    if (klass == Nil) {
        return @[];
    }

    NSMutableOrderedSet<NSString *> *selectorNames = [NSMutableOrderedSet orderedSet];
    for (Class currentClass = klass; currentClass != Nil && currentClass != [NSObject class]; currentClass = class_getSuperclass(currentClass)) {
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(currentClass, &methodCount);
        for (unsigned int methodIndex = 0; methodIndex < methodCount; methodIndex += 1) {
            SEL selector = method_getName(methods[methodIndex]);
            NSString *selectorName = NSStringFromSelector(selector);
            if (selectorName.length > 0 && BrowserSelectorNameMatchesMediaFilter(selectorName)) {
                [selectorNames addObject:selectorName];
            }
        }
        free(methods);
    }

    return [selectorNames.array sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

static NSString *BrowserGetterNameFromSetterName(NSString *setterName) {
    if (![setterName hasPrefix:@"set"] || ![setterName hasSuffix:@":"] || setterName.length <= 4) {
        return nil;
    }

    NSString *propertyStem = [setterName substringWithRange:NSMakeRange(3, setterName.length - 4)];
    if (propertyStem.length == 0) {
        return nil;
    }

    NSString *firstCharacter = [[propertyStem substringToIndex:1] lowercaseString];
    if (propertyStem.length == 1) {
        return firstCharacter;
    }

    return [firstCharacter stringByAppendingString:[propertyStem substringFromIndex:1]];
}

static NSString *BrowserBooleanValueDescriptionForObjectAndSelector(id object, NSString *selectorName) {
    if (object == nil || selectorName.length == 0) {
        return nil;
    }

    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) {
        return nil;
    }

    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (signature == nil || signature.numberOfArguments != 2) {
        return nil;
    }

    const char *returnType = signature.methodReturnType;
    if (returnType == NULL) {
        return nil;
    }

    if (returnType[0] != 'B' && returnType[0] != 'c') {
        return nil;
    }

    BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
    return value ? @"YES" : @"NO";
}

static id BrowserObjectResultForGetter(id object, NSString *selectorName) {
    if (object == nil || selectorName.length == 0) {
        return nil;
    }

    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) {
        return nil;
    }

    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (signature == nil || signature.numberOfArguments != 2) {
        return nil;
    }

    const char *returnType = signature.methodReturnType;
    if (returnType == NULL || returnType[0] != '@') {
        return nil;
    }

    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSString *BrowserPreviewString(NSString *string, NSUInteger maxLength) {
    if (string.length <= maxLength) {
        return string;
    }
    return [[string substringToIndex:maxLength] stringByAppendingString:@"\n…"];
}

static NSString *BrowserStringValueForKnownSelectors(id object, NSArray<NSString *> *selectorNames) {
    for (NSString *selectorName in selectorNames) {
        id result = BrowserObjectResultForGetter(object, selectorName);
        if (result == nil || result == [NSNull null]) {
            continue;
        }
        NSString *stringResult = nil;
        if ([result isKindOfClass:[NSString class]]) {
            stringResult = result;
        } else if ([result respondsToSelector:@selector(stringValue)]) {
            stringResult = [result stringValue];
        } else {
            stringResult = [result description];
        }

        if (stringResult.length > 0) {
            return stringResult;
        }
    }
    return nil;
}

static NSArray<NSDictionary<NSString *, NSString *> *> *BrowserFeatureEntriesForPreferences(id preferences) {
    if (preferences == nil) {
        return @[];
    }

    NSArray<NSString *> *collectionSelectors = @[
        @"_experimentalFeatures",
        @"_internalDebugFeatures",
        @"_features",
    ];

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *entries = [NSMutableArray array];
    for (NSString *collectionSelectorName in collectionSelectors) {
        id collection = BrowserObjectResultForGetter(preferences, collectionSelectorName);
        if (![collection conformsToProtocol:@protocol(NSFastEnumeration)]) {
            continue;
        }

        for (id feature in collection) {
            NSString *name = BrowserStringValueForKnownSelectors(feature, @[@"name", @"key", @"identifier", @"title", @"details"]);
            if (name.length == 0) {
                continue;
            }

            NSString *lowercaseName = name.lowercaseString;
            if (![lowercaseName containsString:@"media"] &&
                ![lowercaseName containsString:@"source"] &&
                ![lowercaseName containsString:@"vp9"] &&
                ![lowercaseName containsString:@"av1"] &&
                ![lowercaseName containsString:@"webm"] &&
                ![lowercaseName containsString:@"video"] &&
                ![lowercaseName containsString:@"mse"] &&
                ![lowercaseName containsString:@"managed"]) {
                continue;
            }

            NSString *enabledValue = BrowserBooleanValueDescriptionForObjectAndSelector(feature, @"enabled");
            if (enabledValue == nil) {
                enabledValue = BrowserBooleanValueDescriptionForObjectAndSelector(feature, @"isEnabled");
            }
            if (enabledValue == nil) {
                enabledValue = @"unknown";
            }

            NSString *key = BrowserStringValueForKnownSelectors(feature, @[@"key", @"identifier"]);
            NSString *source = [collectionSelectorName stringByReplacingOccurrencesOfString:@"_" withString:@""];
            [entries addObject:@{
                @"source": source ?: @"features",
                @"name": name,
                @"enabled": enabledValue,
                @"key": key ?: @"",
            }];
        }
    }

    return entries;
}

static void BrowserSetBooleanSelectorIfAvailable(id object, NSString *selectorName, BOOL value) {
    if (object == nil || selectorName.length == 0) {
        return;
    }

    SEL selector = NSSelectorFromString(selectorName);
    if ([object respondsToSelector:selector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(object, selector, value);
    }
}

static void BrowserConfigurePrivateMediaPreferencesWanted(id configuration, BOOL mediaWanted) {
    if (configuration == nil) {
        return;
    }

    SEL preferencesSelector = NSSelectorFromString(@"preferences");
    if (![configuration respondsToSelector:preferencesSelector]) {
        return;
    }

    id preferences = ((id (*)(id, SEL))objc_msgSend)(configuration, preferencesSelector);
    if (preferences == nil) {
        return;
    }

    // Media switch on: Orbrisa's original setup, unchanged.
    if (mediaWanted) {
        BrowserSetBooleanSelectorIfAvailable(preferences, @"_setAVFoundationEnabled:", YES);
        BrowserSetBooleanSelectorIfAvailable(preferences, @"_setMediaSourceEnabled:", YES);
        BrowserSetBooleanSelectorIfAvailable(preferences, @"_setManagedMediaSourceEnabled:", YES);
        BrowserSetBooleanSelectorIfAvailable(preferences, @"_setMediaCapabilityGrantsEnabled:", YES);
        BrowserSetBooleanSelectorIfAvailable(preferences, @"_setVideoQualityIncludesDisplayCompositingEnabled:", YES);
        return;
    }

    // Media switch off (default), as TV-safari ended up on tvOS 16.6. The
    // engine there exposes no MediaSource at all, so forcing it on changed
    // nothing a page could use. The sites that took the web content process
    // down every time were the ones with video on the front page, and the
    // crash is inside AVFoundation (_privacyStance, upstream issue #54), so
    // pages are not handed to AVFoundation: <video> stays on the page for its
    // scripts, it just has nothing to play with. Orbrisa's own player plays
    // video in the app, outside the page.
    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setMediaSourceEnabled:", NO);
    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setManagedMediaSourceEnabled:", NO);
    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setMediaCapabilityGrantsEnabled:", NO);
    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setVideoQualityIncludesDisplayCompositingEnabled:", NO);
    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setAVFoundationEnabled:", NO);
}

static void BrowserConfigurePrivateMediaPreferences(id configuration) {
    BrowserConfigurePrivateMediaPreferencesWanted(configuration, BrowserMediaPlaybackWanted());
}

// With the media switch off nothing loads or plays media on its own.
static void BrowserConfigureMediaLoading(id configuration) {
    if (configuration == nil || BrowserMediaPlaybackWanted()) {
        return;
    }
    BrowserSetBooleanSelectorIfAvailable(configuration, @"_setMediaDataLoadsAutomatically:", NO);
    SEL userActionSelector = NSSelectorFromString(@"setMediaTypesRequiringUserActionForPlayback:");
    if ([configuration respondsToSelector:userActionSelector]) {
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(configuration, userActionSelector, NSUIntegerMax);
    }
}

// B3: the ad and tracker blocker, compiled once in the background. A web view
// made before it is ready goes without; the next one has it.
static NSString *BrowserThickerTextScript(void);

static BOOL BrowserInstallContentRuleList(id configuration) {
    if (configuration == nil || !BrowserContentBlockingWanted()) {
        return NO;
    }
    id ruleList = [[BrowserContentBlockerController sharedController] compiledRuleList];
    if (ruleList == nil) {
        return NO;
    }
    SEL userContentControllerGetter = NSSelectorFromString(@"userContentController");
    if (![configuration respondsToSelector:userContentControllerGetter]) {
        return NO;
    }
    id userContentController = ((id (*)(id, SEL))objc_msgSend)(configuration, userContentControllerGetter);
    SEL addContentRuleListSelector = NSSelectorFromString(@"addContentRuleList:");
    if (userContentController != nil && [userContentController respondsToSelector:addContentRuleListSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addContentRuleListSelector, ruleList);
        return YES;
    }
    return NO;
}

// Site storage (LocalStorage, IndexedDB, MediaKeys …) normally goes to Library/WebKit/WebsiteData, which this
// app may not write to (log: "could not create directory … Code=513"). One store with folders inside the app's
// own Application Support is used by every tab instead. Cookies stay where they are, so sign-ins are kept.
static NSString *gBrowserWebsiteDataStoreKind = @"default";

static id BrowserOwnWebsiteDataStore(void) {
    static id store = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        BrowserEnsureWebKitRuntimeLoaded();
        Class configurationClass = NSClassFromString(@"_WKWebsiteDataStoreConfiguration");
        Class storeClass = NSClassFromString(kBrowserWebsiteDataStoreClassName);
        SEL initWithConfiguration = NSSelectorFromString(@"_initWithConfiguration:");
        if (configurationClass == Nil || storeClass == Nil || ![storeClass instancesRespondToSelector:initWithConfiguration]) {
            gBrowserWebsiteDataStoreKind = @"default (no private configuration)";
            return;
        }
        // tvOS lets an app write only to Caches and tmp.
        NSURL *base = [[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject
                       URLByAppendingPathComponent:@"BrowserWebsiteData" isDirectory:YES];
        if (base == nil) {
            return;
        }
        id configuration = [[configurationClass alloc] init];
        NSDictionary<NSString *, NSString *> *folders = @{
            @"_setWebStorageDirectory:": @"LocalStorage",
            @"_setIndexedDBDatabaseDirectory:": @"IndexedDB",
            @"_setWebSQLDatabaseDirectory:": @"WebSQL",
            @"_setResourceLoadStatisticsDirectory:": @"ResourceLoadStatistics",
            @"_setServiceWorkerRegistrationDirectory:": @"ServiceWorkers",
            @"setDeviceIdHashSaltsStorageDirectory:": @"DeviceIdHashSalts",
            @"setMediaKeysStorageDirectory:": @"MediaKeys",
            @"setGeneralStorageDirectory:": @"Default",
            @"setAlternativeServicesStorageDirectory:": @"AlternativeServices",
        };
        __block NSUInteger set = 0;
        __block NSUInteger supported = 0;
        __block NSString *folderFailure = nil;
        [folders enumerateKeysAndObjectsUsingBlock:^(NSString *selectorName, NSString *folder, __unused BOOL *stop) {
            SEL selector = NSSelectorFromString(selectorName);
            if (![configuration respondsToSelector:selector]) {
                return;
            }
            supported++;
            NSURL *URL = [base URLByAppendingPathComponent:folder isDirectory:YES];
            NSError *folderError = nil;
            if (![NSFileManager.defaultManager createDirectoryAtURL:URL withIntermediateDirectories:YES attributes:nil error:&folderError]) {
                folderFailure = folderError.localizedDescription ?: @"?";
                return;
            }
            ((void (*)(id, SEL, id))objc_msgSend)(configuration, selector, URL);
            set++;
        }];
        if (set == 0) {
            gBrowserWebsiteDataStoreKind = [NSString stringWithFormat:@"default (setters=%lu folder=%@)", (unsigned long)supported, folderFailure ?: @"ok"];
            return;
        }
        store = ((id (*)(id, SEL, id))objc_msgSend)([storeClass alloc], initWithConfiguration, configuration);
        gBrowserWebsiteDataStoreKind = store != nil ? [NSString stringWithFormat:@"own(%lu)", (unsigned long)set] : @"default (store refused)";
    });
    return store;
}

static void BrowserInstallOwnWebsiteDataStore(id configuration) {
    id store = BrowserOwnWebsiteDataStore();
    SEL setter = NSSelectorFromString(@"setWebsiteDataStore:");
    if (store != nil && configuration != nil && [configuration respondsToSelector:setter]) {
        ((void (*)(id, SEL, id))objc_msgSend)(configuration, setter, store);
    }
}

NSString *BrowserMediaSafetySummary(void) {
    BrowserEnsureWebKitRuntimeLoaded();
    Class metricsClass = objc_getClass("WebCoreNSURLSessionTaskTransactionMetrics");
    BOOL stubbed = metricsClass != Nil &&
        class_getInstanceMethod(metricsClass, NSSelectorFromString(@"_privacyStance")) != NULL;
    Class preferencesClass = NSClassFromString(@"WKPreferences");
    BOOL avSwitch = preferencesClass != Nil &&
        [preferencesClass instancesRespondToSelector:NSSelectorFromString(@"_setAVFoundationEnabled:")];
    return [NSString stringWithFormat:@"privacyStance=%@ avfSwitch=%@ media=%@ adblock=%@",
            stubbed ? @"stubbed" : (metricsClass == Nil ? @"class-absent" : @"MISSING"),
            avSwitch ? @"yes" : @"NO",
            BrowserMediaPlaybackWanted() ? @"on" : @"off",
            BrowserContentBlockingWanted() ? @"on" : @"off"];
}

NSString *BrowserStorageSummary(void) {
    BrowserOwnWebsiteDataStore();
    return [NSString stringWithFormat:@"siteData=%@", gBrowserWebsiteDataStoreKind];
}

static NSString *BrowserYouTubeRequestCaptureScript(void) {
    return
    @"(function(){"
        "if (window.__browserYouTubeHookInstalled) { return; }"
        "window.__browserYouTubeHookInstalled = true;"
        "window.__browserYouTubeIntegrity = window.__browserYouTubeIntegrity || {};"
        "function assignIfPresent(key, value) {"
            "if (value === undefined || value === null) { return; }"
            "var stringValue = String(value || '');"
            "if (!stringValue) { return; }"
            "window.__browserYouTubeIntegrity[key] = stringValue;"
        "}"
        "function capturePayload(payload) {"
            "try {"
                "if (!payload || typeof payload !== 'object') { return; }"
                "if (payload.serviceIntegrityDimensions) {"
                    "assignIfPresent('poToken', payload.serviceIntegrityDimensions.poToken || payload.serviceIntegrityDimensions.po_token);"
                "}"
                "if (payload.context && payload.context.serviceIntegrityDimensions) {"
                    "assignIfPresent('poToken', payload.context.serviceIntegrityDimensions.poToken || payload.context.serviceIntegrityDimensions.po_token);"
                "}"
                "if (payload.context && payload.context.client) {"
                    "assignIfPresent('requestClientName', payload.context.client.clientName);"
                    "assignIfPresent('requestClientVersion', payload.context.client.clientVersion);"
                "}"
            "} catch (error) {}"
        "}"
        "function toHeaderObject(headers) {"
            "var result = {};"
            "try {"
                "if (!headers) { return result; }"
                "if (typeof Headers !== 'undefined' && headers instanceof Headers) {"
                    "headers.forEach(function(value, key) { result[String(key)] = String(value); });"
                    "return result;"
                "}"
                "if (Array.isArray(headers)) {"
                    "headers.forEach(function(entry) {"
                        "if (Array.isArray(entry) && entry.length >= 2) { result[String(entry[0])] = String(entry[1]); }"
                    "});"
                    "return result;"
                "}"
                "if (typeof headers === 'object') {"
                    "Object.keys(headers).forEach(function(key) { result[String(key)] = String(headers[key]); });"
                "}"
            "} catch (error) {}"
            "return result;"
        "}"
        "function rememberRequest(url, body, headers, transport) {"
            "try {"
                "var integrity = window.__browserYouTubeIntegrity;"
                "integrity.lastPlayerRequestURL = String(url || '');"
                "integrity.lastPlayerRequestBody = String(body || '');"
                "integrity.lastPlayerRequestHeaders = JSON.stringify(headers || {});"
                "integrity.lastPlayerRequestTransport = String(transport || '');"
                "if (!integrity.firstPlayerRequestURL) {"
                    "integrity.firstPlayerRequestURL = integrity.lastPlayerRequestURL;"
                    "integrity.firstPlayerRequestBody = integrity.lastPlayerRequestBody;"
                    "integrity.firstPlayerRequestHeaders = integrity.lastPlayerRequestHeaders;"
                    "integrity.firstPlayerRequestTransport = integrity.lastPlayerRequestTransport;"
                "}"
            "} catch (error) {}"
        "}"
        "function captureBodyStringAsync(source, bodyString, headers, transport) {"
            "try {"
                "if (bodyString && bodyString !== '[object ReadableStream]') {"
                    "rememberRequest(source.url || '', bodyString, headers || {}, transport || '');"
                    "try { capturePayload(JSON.parse(bodyString)); } catch (error) {}"
                    "return;"
                "}"
                "if (source && typeof source.clone === 'function' && typeof source.text === 'function') {"
                    "source.clone().text().then(function(text) {"
                        "rememberRequest(source.url || '', text || '', headers || {}, transport || '');"
                        "try { capturePayload(JSON.parse(text || '')); } catch (error) {}"
                    "}).catch(function(){});"
                "}"
            "} catch (error) {}"
        "}"
        "function captureRequest(input, init) {"
            "try {"
                "var url = '';"
                "if (typeof input === 'string') { url = input; }"
                "else if (input && typeof input.url === 'string') { url = input.url; }"
                "if (url.indexOf('/youtubei/v1/player') === -1) { return; }"
                "var body = (init && init.body) || (input && input.body) || null;"
                "var bodyString = '';"
                "if (typeof body === 'string') { bodyString = body; }"
                "else if (body && typeof body === 'object' && typeof body.toString === 'function') { bodyString = String(body); }"
                "var headers = toHeaderObject((init && init.headers) || (input && input.headers) || null);"
                "rememberRequest(url, bodyString, headers, 'fetch');"
                "captureBodyStringAsync((input && typeof input.clone === 'function') ? input : null, bodyString, headers, 'fetch');"
                "if (typeof bodyString !== 'string' || !bodyString || bodyString === '[object ReadableStream]') { return; }"
                "try { capturePayload(JSON.parse(bodyString)); } catch (error) {}"
            "} catch (error) {}"
        "}"
        "function captureXHRRequest(xhr, body) {"
            "try {"
                "var url = String((xhr && xhr.__browserYouTubeURL) || '');"
                "if (url.indexOf('/youtubei/v1/player') === -1) { return; }"
                "var bodyString = '';"
                "if (typeof body === 'string') { bodyString = body; }"
                "else if (body && typeof body === 'object' && typeof body.toString === 'function') { bodyString = String(body); }"
                "var headers = xhr && xhr.__browserYouTubeHeaders ? xhr.__browserYouTubeHeaders : {};"
                "rememberRequest(url, bodyString, headers, 'xhr');"
                "if (typeof bodyString !== 'string' || !bodyString) { return; }"
                "try { capturePayload(JSON.parse(bodyString)); } catch (error) {}"
            "try { capturePayload(JSON.parse(body)); } catch (error) {}"
            "} catch (error) {}"
        "}"
        "var cfg = (window.ytcfg && window.ytcfg.data_) || {};"
        "assignIfPresent('poToken', cfg.PO_TOKEN || cfg.po_token || cfg.POTOKEN);"
        "if (cfg.SERVICE_INTEGRITY_DIMENSIONS) {"
            "assignIfPresent('poToken', cfg.SERVICE_INTEGRITY_DIMENSIONS.poToken || cfg.SERVICE_INTEGRITY_DIMENSIONS.po_token);"
        "}"
        "if (cfg.WEB_PLAYER_CONTEXT_CONFIGS) {"
            "var watchConfig = cfg.WEB_PLAYER_CONTEXT_CONFIGS.WEB_PLAYER_CONTEXT_CONFIG_ID_KEVLAR_WATCH || {};"
            "if (watchConfig.serviceIntegrityDimensions) {"
                "assignIfPresent('poToken', watchConfig.serviceIntegrityDimensions.poToken || watchConfig.serviceIntegrityDimensions.po_token);"
            "}"
        "}"
        "if (window.fetch) {"
            "var originalFetch = window.fetch;"
            "window.fetch = function(input, init) {"
                "captureRequest(input, init);"
                "return originalFetch.apply(this, arguments);"
            "};"
        "}"
        "if (window.XMLHttpRequest && window.XMLHttpRequest.prototype) {"
            "var originalOpen = window.XMLHttpRequest.prototype.open;"
            "var originalSend = window.XMLHttpRequest.prototype.send;"
            "var originalSetRequestHeader = window.XMLHttpRequest.prototype.setRequestHeader;"
            "window.XMLHttpRequest.prototype.open = function(method, url) {"
                "this.__browserYouTubeURL = String(url || '');"
                "this.__browserYouTubeHeaders = {};"
                "return originalOpen.apply(this, arguments);"
            "};"
            "window.XMLHttpRequest.prototype.setRequestHeader = function(key, value) {"
                "try {"
                    "if (!this.__browserYouTubeHeaders) { this.__browserYouTubeHeaders = {}; }"
                    "this.__browserYouTubeHeaders[String(key)] = String(value);"
                "} catch (error) {}"
                "return originalSetRequestHeader.apply(this, arguments);"
            "};"
            "window.XMLHttpRequest.prototype.send = function(body) {"
                "captureXHRRequest(this, body);"
                "return originalSend.apply(this, arguments);"
            "};"
        "}"
    "})();";
}

#pragma mark - Dark mode for websites

NSString * const BrowserForceDarkPagesDidChangeNotification = @"BrowserForceDarkPagesDidChangeNotification";
static NSString * const kBrowserForceDarkPagesDefaultsKey = @"BrowserForceDarkPages";

// Turns light pages dark by inverting them (pictures and videos are inverted back).
// Frames are inverted back only when they hold a video player: a document frame (the Naver blog post lives in
// one) is part of the page and must stay inverted with it, or it is the one glaring white box on a dark page.
// Pages that are already dark are left alone.
static NSString *BrowserForceDarkScriptFunction(void) {
    static NSString *script = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        script =
        @"(function(on){\n"
        @"var ID = '__tvForceDarkStyle', BG = '__tvForceDarkBg';\n"
        @"function style(id, css){ var st = document.getElementById(id); if (st) { return st; } st = document.createElement('style'); st.id = id; st.textContent = css; (document.head || document.documentElement).appendChild(st); return st; }\n"
        @"function drop(id){ var st = document.getElementById(id); if (st) { st.remove(); } }\n"
        @"function lum(e){ if (!e) { return null; } var c = getComputedStyle(e).backgroundColor; var m = c && c.match(/[\\d.]+/g); if (!m || m.length < 3) { return null; } if (m.length > 3 && parseFloat(m[3]) < 0.05) { return null; } return (0.2126 * m[0] + 0.7152 * m[1] + 0.0722 * m[2]) / 255; }\n"
        @"if (!on) { drop(ID); drop(BG); return; }\n"
        @"style(ID, 'html{filter:invert(0.9) hue-rotate(180deg) !important;}img,video,picture,canvas,embed,object,svg image,[style*=\"background-image\"],iframe[src*=\"youtube\"],iframe[src*=\"player\"],iframe[src*=\"video\"],iframe[src*=\"vod\"]{filter:invert(1) hue-rotate(180deg) !important;}');\n"
        @"style(BG, 'html{background-color:#fff !important;}');\n"
        @"function check(){\n"
        @"  drop(BG);\n"
        @"  var l = lum(document.body);\n"
        @"  if (l === null) { l = lum(document.documentElement); }\n"
        @"  if (l === null) { style(BG, 'html{background-color:#fff !important;}'); return; }\n"
        @"  if (l < 0.4) { drop(ID); }\n"
        @"}\n"
        @"if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', check); } else { check(); }\n"
        @"})\n";
    });
    return script;
}

#pragma mark - Cookie banners

// Opt-in since 1.3.0: accepting tracking cookies on the user's behalf is off by default.
static NSString * const kBrowserAutoAcceptCookiesEnabledKey = @"BrowserAutoAcceptCookiesEnabled";
static NSString * const kBrowserRefuseCookiesKey = @"RefuseOptionalCookies";

// Looks for a cookie/consent banner for a few seconds and presses its "accept all" button.
// Known consent tools first (Google, OneTrust, Didomi, Cookiebot, Usercentrics, ...), then buttons
// whose whole label is a typical "accept" wording in German, English, French or Italian.
static NSString *BrowserMediaCaptureScript(void) {
    // Reports every video stream address the page (or any of its frames) loads, so the Apple TV
    // player can play it even when the page itself only shows a "blob:" video.
    return
        @"(function(){\n"
        @"if (window.__browserMediaCapture) { return; } window.__browserMediaCapture = true;\n"
        @"var seen = {};\n"
        @"function kindOf(l){\n"
        @"  if (/\\.m3u8(\\?|#|$)/.test(l) || /[?&](format|type)=m3u8/.test(l) || /\\/hls\\/.*playlist/.test(l)) { return 'hls'; }\n"
        @"  if (/\\.mpd(\\?|#|$)/.test(l)) { return 'dash'; }\n"
        @"  if (/\\.(mp4|m4v|mov|webm|mkv|flv|ogv|avi)(\\?|#|$)/.test(l)) { return 'file'; }\n"
        @"  return '';\n"
        @"}\n"
        @"function report(u, source){\n"
        @"  try {\n"
        @"    if (!u) { return; } u = String(u);\n"
        @"    if (u.indexOf('blob:') === 0 || u.indexOf('data:') === 0) { return; }\n"
        @"    var abs = new URL(u, location.href).href;\n"
        @"    var type = kindOf(abs.toLowerCase());\n"
        @"    if (!type && source === 'media') { type = 'file'; }\n"
        @"    if (!type || seen[abs]) { return; } seen[abs] = 1;\n"
        @"    var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.browserMedia;\n"
        @"    if (h) { h.postMessage({url: abs, type: type, source: source || 'network', page: location.href}); }\n"
        @"  } catch (e) {}\n"
        @"}\n"
        @"try { var xo = XMLHttpRequest.prototype.open; XMLHttpRequest.prototype.open = function(m, u){ report(u, 'network'); noteRequest(u); return xo.apply(this, arguments); }; } catch (e) {}\n"
        @"function noteRequest(u){ try { u = String(u || ''); if (/get_media|m3u8|master|\\/hls\\/|mediaDefinition/i.test(u) && !AD_SRC.test(u)) { dlog('Anfrage: ' + u.replace(/^https?:\\/\\//, '').slice(0, 70)); } } catch (e) {} }\n"
        @"// Players such as Naver's (JTBC and other news VOD) get their stream list as JSON once the player starts; the addresses sit in that JSON, never in a <video>. Scan such answers for .m3u8 / .mp4.\n"
        @"var JSON_URL = /rmcnmv|\\/vod\\/|playinfo|play\\/v\\d|\\/video\\/|videoinfo|media\\/play|manifest|playback/i;\n"
        @"function scanJSONText(t, u){ try { if (!t || t.length > 3000000) { return; } var re = /https?:(?:\\\\?\\/){2}[^\"'\\s<>]+?\\.(?:m3u8|mp4)(?:\\?[^\"'\\s<>]*)?/g; var m, n = 0, found = 0; while ((m = re.exec(t)) && n++ < 60) { addPageStream(m[0], true); found++; } dlog('JSON ' + String(u || '').replace(/^https?:\\/\\//, '').slice(0, 70) + ' -> ' + found + ' stream(s)'); } catch (e) {} }\n"
        @"// One fetch wrapper (it used to be two stacked): note the address, then scan player JSON answers.\n"
        @"try { var of = window.fetch; if (of) { window.__browserOrigFetch = of; window.fetch = function(i){ var u; try { u = typeof i === 'string' ? i : (i && i.url); report(u, 'network'); noteRequest(u); } catch (e) {} var p = of.apply(this, arguments); try { if (JSON_URL.test(String(u || '')) && p && p.then) { p.then(function(r){ try { r.clone().text().then(function(t){ scanJSONText(t, u); }); } catch (e) {} }); } } catch (e) {} return p; }; } } catch (e) {}\n"
        @"try { var xs = XMLHttpRequest.prototype.send; XMLHttpRequest.prototype.send = function(){ var x = this; try { x.addEventListener('load', function(){ try { var u = x.responseURL || ''; if (JSON_URL.test(u) && (x.responseType === '' || x.responseType === 'text')) { scanJSONText(x.responseText, u); } } catch (e) {} }); } catch (e) {} return xs.apply(this, arguments); }; } catch (e) {}\n"
        @"try { var d = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src'); if (d && d.set) { Object.defineProperty(HTMLMediaElement.prototype, 'src', {get: d.get, set: function(v){ report(v, 'media'); return d.set.call(this, v); }, configurable: true}); } } catch (e) {}\n"
        @"try { var sa = Element.prototype.setAttribute; Element.prototype.setAttribute = function(n, v){ try { var t = (this.tagName || '').toLowerCase(); if ((t === 'video' || t === 'source' || t === 'audio') && String(n).toLowerCase() === 'src') { report(v, t === 'audio' ? 'network' : 'media'); } } catch (e) {} return sa.apply(this, arguments); }; } catch (e) {}\n"
        @"function scan(){\n"
        @"  try { document.querySelectorAll('video, video source').forEach(function(e){ report(e.currentSrc || e.src || e.getAttribute('src'), 'media'); }); } catch (e) {}\n"
        @"  try { performance.getEntriesByType('resource').forEach(function(r){ report(r.name, 'network'); }); } catch (e) {}\n"
        @"}\n"
        @"// The player's configuration in the page often lists the real stream addresses (before any advert has played).\n"
        @"var pageStreams = [], pageScans = 0;\n"
        @"function addPageStream(u, fromConfig){ try { u = String(u).replace(/\\\\\\//g, '/').replace(/\\\\u0026/g, '&').replace(/&amp;/g, '&'); if (!/^https?:\\/\\//.test(u) || AD_SRC.test(u)) { return; } var hls = /\\.m3u8(\\?|$)/i.test(u); var mp4 = /\\.mp4(\\?|$)/i.test(u); if (!hls && !(fromConfig && mp4)) { return; } if (pageStreams.indexOf(u) < 0) { pageStreams.push(u); dlog('Stream in Seite gefunden: ' + u.replace(/^https?:\\/\\//, '').slice(0, 70)); } report(u, 'page'); } catch (e) {} }\n"
        @"var fetchedMedia = {}, configLogged = {};\n"
        @"function takeDefinitions(defs, where){\n"
        @"  if (!defs || !defs.forEach) { return; }\n"
        @"  if (!configLogged[where]) { configLogged[where] = 1; var f = []; defs.forEach(function(d){ if (d) { f.push((d.format || '?') + ':' + (d.quality || '?') + ':' + String(d.videoUrl || '').replace(/^https?:\\/\\//, '').slice(0, 28)); } }); dlog('Player-Config ' + where + ' (' + defs.length + '): ' + f.join(' ; ')); }\n"
        @"  defs.forEach(function(d){\n"
        @"    if (!d || !d.videoUrl) { return; }\n"
        @"    var u = String(d.videoUrl);\n"
        @"    if (/get_media|\\/media\\//i.test(u) || d.remote) {\n"
        @"      if (fetchedMedia[u]) { return; } fetchedMedia[u] = 1;\n"
        @"      dlog('lade Video-Liste: ' + u.replace(/^https?:\\/\\//, '').slice(0, 50));\n"
        @"      try { (window.__browserOrigFetch || fetch)(u, {credentials: 'include'}).then(function(r){ return r.json(); }).then(function(list){ if (list && !list.forEach && list.mediaDefinitions) { list = list.mediaDefinitions; } if (list && list.forEach) { dlog('Video-Liste: ' + list.length + ' Eintraege'); list.forEach(function(x){ if (x && x.videoUrl) { addPageStream(x.videoUrl, true); } }); } }).catch(function(er){ dlog('Video-Liste Fehler: ' + (er && er.message)); }); } catch (e) {}\n"
        @"      return;\n"
        @"    }\n"
        @"    addPageStream(u, true);\n"
        @"  });\n"
        @"}\n"
        @"function scanPageConfig(){\n"
        @"  if (pageScans++ > 12) { return; }\n"
        @"  try { Object.keys(window).forEach(function(k){ if (!/flash|player|video|media|config/i.test(k)) { return; } var o; try { o = window[k]; } catch (x) { return; } if (!o || typeof o !== 'object') { return; } var defs = o.mediaDefinitions || o.mediaDefinition || (o.video && o.video.mediaDefinitions); if (!defs && Array.isArray(o) && o.length && o[0] && o[0].videoUrl) { defs = o; } if (defs) { takeDefinitions(defs, k); } }); } catch (e) {}\n"
        @"  try { var html = document.documentElement.innerHTML; var re = /https?:(?:\\\\?\\/){2}[^\"'\\s<>]+?\\.m3u8[^\"'\\s<>]*/g; var mm; var n = 0; while ((mm = re.exec(html)) && n++ < 40) { addPageStream(mm[0]); } } catch (e) {}\n"
        @"  pageStreams.sort(function(a, b){ function q(u){ var m = /(2160|1440|1080|720|480|360|240)[pP]/.exec(u); var v = m ? +m[1] : 500; return v > 1080 ? 1080 - v / 10 : v; } return q(b) - q(a); });\n"
        @"  window.__browserPageStreams = pageStreams;\n"
        @"}\n"
        @"document.addEventListener('DOMContentLoaded', function(){ scan(); scanPageConfig(); }); setInterval(function(){ if (document.hidden) { return; } scan(); scanPageConfig(); }, 2500);\n"
        @"// Pre-roll adverts: skip or fast-forward them, then make sure the real video starts (and goes full screen again if wanted).\n"
        @"var AD_SRC = /adtng|trafficjunky|doubleclick|googlesyndication|imasdk|exoclick|exosrv|juicyads|adnxs|adsystem|adserver|magsrv|tsyndicate|realsrv|trafficstars|vast|preroll|pre-roll|pre_videos|evtubescms|\\/ads?\\//i;\n"
        @"var AD_BOX = '[class*=\"adroll\" i],[class*=\"preroll\" i],[class*=\"pre-roll\" i],[class*=\"vast\" i],[class*=\"ima-ad\" i],[id*=\"adroll\" i],[id*=\"preroll\" i],.vjs-ad-playing,.jw-flag-ads,.fp-ad,.ad-container,.ad-playing,.ad-showing';\n"
        @"var SKIP_SEL = '[class*=\"skip\" i],[id*=\"skip\" i],[aria-label*=\"skip\" i],[aria-label*=\"überspringen\" i],[title*=\"skip\" i]';\n"
        @"var SKIP_TEXT = /skip|überspringen|ueberspringen|passer|salta|saltar|weiter zum video|close ad|werbung schlie/i;\n"
        @"var PLAY_SEL = '.mgp_playIcon,.mgp_bigPlay,.vjs-big-play-button,.jw-icon-display,.fp-play,.plyr__control--overlaid,.play-button,.big-play-button,[class*=\"bigPlay\" i],[aria-label=\"Play\"],[aria-label=\"Abspielen\"]';\n"
        @"function isAdVideo(v){\n"
        @"  try {\n"
        @"    var s = v.currentSrc || v.src || '';\n"
        @"    if (s && AD_SRC.test(s)) { return true; }\n"
        @"    var d = v.duration;\n"
        @"    if (isFinite(d) && d > 0 && d <= 65 && v.closest && v.closest(AD_BOX)) { return true; }\n"
        @"  } catch (e) {}\n"
        @"  return false;\n"
        @"}\n"
        @"window.__browserIsAdVideo = isAdVideo;\n"
        @"var FR = (window === window.top) ? 'top' : ('frm:' + location.hostname);\n"
        @"function dlog(m){ try { var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.browserMedia; if (h) { h.postMessage({type: 'adlog', msg: FR + ' ' + m}); } } catch (e) {} }\n"
        @"function vdesc(v, i){ var s = v.currentSrc || v.src || ''; s = s.indexOf('blob:') === 0 ? 'blob' : s.replace(/^https?:\\/\\//, '').slice(0, 38); var r = v.getBoundingClientRect(); return '#' + i + ' ' + s + ' d=' + (isFinite(v.duration) ? Math.round(v.duration) : '-') + ' t=' + Math.round(v.currentTime) + (v.paused ? ' P' : ' >') + (v.ended ? 'E' : '') + ' w=' + Math.round(r.width) + (isAdVideo(v) ? ' AD' : '') + (v.muted ? ' m' : '') + ' rs=' + v.readyState; }\n"
        @"var lastSig = '';\n"
        @"function logState(){ try { var parts = []; var vs = document.querySelectorAll('video'); for (var i = 0; i < vs.length; i++) { parts.push(vdesc(vs[i], i).replace(/ t=\\d+/, '')); } var sig = parts.join(' | '); if (sig !== lastSig) { lastSig = sig; var full = []; for (var j = 0; j < vs.length; j++) { full.push(vdesc(vs[j], j)); } dlog('VIDEOS ' + (full.join(' | ') || 'keine')); } } catch (e) {} }\n"
        @"['ended', 'pause', 'error', 'emptied', 'stalled', 'abort'].forEach(function(n){ document.addEventListener(n, function(ev){ try { var vs = Array.prototype.indexOf.call(document.querySelectorAll('video'), ev.target); dlog('EVENT ' + n + ' #' + vs + (ev.target && ev.target.error ? ' err=' + ev.target.error.code : '')); } catch (e) {} }, true); });\n"
        @"function shown(el){ try { var r = el.getBoundingClientRect(); var st = getComputedStyle(el); return r.width > 4 && r.height > 4 && st.visibility !== 'hidden' && st.display !== 'none' && st.opacity !== '0'; } catch (e) { return false; } }\n"
        @"function clickSkip(){\n"
        @"  try {\n"
        @"    var list = document.querySelectorAll(SKIP_SEL + ',button,[role=\"button\"]');\n"
        @"    for (var i = 0; i < list.length; i++) {\n"
        @"      var b = list[i]; var t = (b.innerText || b.getAttribute('aria-label') || b.title || '').trim();\n"
        @"      if (t.length > 40 || !shown(b) || b.disabled) { continue; }\n"
        @"      if (/\\d/.test(t) && /in|sek|sec|s$/i.test(t) && !/^skip/i.test(t)) { continue; }\n"
        @"      if (SKIP_TEXT.test(t) || (b.matches && b.matches(SKIP_SEL) && t.length > 0)) { b.click(); dlog('Skip geklickt: ' + t); return true; }\n"
        @"    }\n"
        @"  } catch (e) {}\n"
        @"  return false;\n"
        @"}\n"
        @"function mainVideo(){\n"
        @"  var best = null, area = 0;\n"
        @"  document.querySelectorAll('video').forEach(function(v){ if (isAdVideo(v)) { return; } var r = v.getBoundingClientRect(); var a = r.width * r.height; if (v.webkitDisplayingFullscreen) { a += 1e9; } if (a > area) { area = a; best = v; } });\n"
        @"  return (best && (best.webkitDisplayingFullscreen || best.getBoundingClientRect().width >= window.innerWidth * 0.2)) ? best : null;\n"
        @"}\n"
        @"var adActive = false, resumeUntil = 0, playClicked = false;\n"
        @"function adTick(){\n"
        @"  if (document.hidden) { return; }\n"
        @"  var now = Date.now(), adNow = false;\n"
        @"  document.querySelectorAll('video').forEach(function(v){\n"
        @"    if (v.paused || v.ended || !isAdVideo(v)) { return; }\n"
        @"    adNow = true;\n"
        @"    try { v.muted = true; } catch (e) {}\n"
        @"    try { var d = v.duration; if (isFinite(d) && d > 0.5 && v.currentTime < d - 0.6) { v.currentTime = d - 0.25; } } catch (e) {}\n"
        @"    try { if (v.playbackRate < 8) { v.playbackRate = 16; } } catch (e) {}\n"
        @"  });\n"
        @"  // A pre-roll that sits paused at the start blocks the player (it waits for the advert to finish): finish it.\n"
        @"  var stuckMain = false;\n"
        @"  document.querySelectorAll('video').forEach(function(v){ if (!isAdVideo(v) && v.currentTime < 1 && !v.ended && (v.readyState < 2 || v.paused)) { stuckMain = true; } });\n"
        @"  if (stuckMain) {\n"
        @"    document.querySelectorAll('video').forEach(function(v){\n"
        @"      if (!v.paused || v.ended || !isAdVideo(v)) { return; }\n"
        @"      if (v.__browserKickAt && now - v.__browserKickAt < 1500) { return; }\n"
        @"      v.__browserKickAt = now; v.__browserKicks = (v.__browserKicks || 0) + 1;\n"
        @"      adNow = true;\n"
        @"      try { v.muted = true; var d = v.duration; if (isFinite(d) && d > 0.5) { v.currentTime = d - 0.25; } } catch (e) {}\n"
        @"      dlog('pausierte Werbung #' + Array.prototype.indexOf.call(document.querySelectorAll('video'), v) + ' wird beendet (Versuch ' + v.__browserKicks + ')');\n"
        @"      var fire = function(){ try { v.dispatchEvent(new Event('ended')); dlog('ended-Signal an Player gesendet'); } catch (x) {} };\n"
        @"      try { var p = v.play(); if (p && p.catch) { p.catch(function(er){ dlog('Werbung play() abgelehnt: ' + (er && er.name)); fire(); }); } } catch (e) { fire(); }\n"
        @"      if (v.__browserKicks >= 3) { fire(); }\n"
        @"    });\n"
        @"  }\n"
        @"  if (adNow) { clickSkip(); }\n"
        @"  logState();\n"
        @"  if (adNow) { if (!adActive) { dlog('WERBUNG erkannt'); } adActive = true; window.__browserAdSeenAt = now; return; }\n"
        @"  if (adActive) { adActive = false; resumeUntil = now + 15000; playClicked = false; dlog('WERBUNG vorbei, starte Hauptvideo'); }\n"
        @"  if (now > resumeUntil) { return; }\n"
        @"  var m = mainVideo();\n"
        @"  if (!m) {\n"
        @"    if (!playClicked) { try { var pb = document.querySelector(PLAY_SEL); if (pb && shown(pb)) { pb.click(); playClicked = true; dlog('kein Hauptvideo, Play-Knopf geklickt: ' + (pb.className || pb.tagName)); } else if (!pb) { dlog('kein Hauptvideo und kein Play-Knopf'); playClicked = true; } } catch (e) {} }\n"
        @"    return;\n"
        @"  }\n"
        @"  try { m.muted = false; if (m.playbackRate > 2) { m.playbackRate = 1; } } catch (e) {}\n"
        @"  // The player never gave its video a source after the advert: give it the stream from the page (WebKit plays HLS itself).\n"
        @"  if (!(m.currentSrc || m.src) && m.readyState === 0 && pageStreams.length > 0 && now > resumeUntil - 11000 && !m.__browserFedSrc) {\n"
        @"    m.__browserFedSrc = true; dlog('Hauptvideo ohne Quelle, setze Stream aus der Seite');\n"
        @"    try { m.src = pageStreams[0]; m.load(); var pp = m.play(); if (pp && pp.catch) { pp.catch(function(er){ dlog('play() abgelehnt: ' + (er && er.name)); }); } } catch (e) { dlog('Quelle setzen fehlgeschlagen'); }\n"
        @"    return;\n"
        @"  }\n"
        @"  if (m.paused && !m.ended) {\n"
        @"    dlog('Hauptvideo pausiert, play()');\n"
        @"    try { var p = m.play(); if (p && p.catch) { p.catch(function(er){ dlog('play() abgelehnt: ' + (er && er.name)); if (!playClicked) { try { var pb2 = document.querySelector(PLAY_SEL); if (pb2) { pb2.click(); playClicked = true; } } catch (x) {} } }); } } catch (e) {}\n"
        @"    return;\n"
        @"  }\n"
        @"  var want = window.__browserWantFullscreen || 0;\n"
        @"  if (want && now - want < 120000 && !m.webkitDisplayingFullscreen && m.readyState >= 1) {\n"
        @"    window.__browserWantFullscreen = 0;\n"
        @"    dlog('Hauptvideo wieder Vollbild');\n"
        @"    try { if (m.webkitEnterFullscreen) { m.webkitEnterFullscreen(); } else if (m.requestFullscreen) { m.requestFullscreen(); } } catch (e) {}\n"
        @"  }\n"
        @"  if (!m.paused && (!want || m.webkitDisplayingFullscreen)) { resumeUntil = 0; }\n"
        @"}\n"
        @"setInterval(adTick, 400);\n"
        @"window.addEventListener('message', function(e){\n"
        @"  if (e.data === '__browserSkipAdverts') { document.querySelectorAll('video').forEach(function(v){ var d = v.duration; if (isAdVideo(v) || (isFinite(d) && d > 0 && d <= 120)) { try { v.muted = true; v.currentTime = Math.max(0, d - 0.2); v.play(); } catch (x) {} } }); adActive = true; return; }\n"
        @"  if (e.data === '__browserWantFullscreen') { window.__browserWantFullscreen = Date.now(); for (var k = 0; k < window.frames.length; k++) { try { window.frames[k].postMessage('__browserWantFullscreen', '*'); } catch (x) {} } return; }\n"
        @"  if (e.data !== '__browserEnterFullscreen') { return; }\n"
        @"  var best = null, area = 0;\n"
        @"  window.__browserWantFullscreen = Date.now();\n"
        @"  document.querySelectorAll('video').forEach(function(v){ var r = v.getBoundingClientRect(); var a = r.width * r.height; if (!v.paused) { a += 1e9; } if (a > area) { area = a; best = v; } });\n"
        @"  if (best && isAdVideo(best)) { return; }\n"
        @"  if (best && best.getBoundingClientRect().width >= 50) {\n"
        @"    if (best.webkitDisplayingFullscreen) { return; }\n"
        @"    if (best.paused) { try { var p = best.play(); if (p && p.catch) { p.catch(function(){}); } } catch (x) {} }\n"
        @"    try { if (best.webkitEnterFullscreen) { best.webkitEnterFullscreen(); } else if (best.requestFullscreen) { best.requestFullscreen(); } } catch (x) {}\n"
        @"    return;\n"
        @"  }\n"
        @"  for (var i = 0; i < window.frames.length; i++) { try { window.frames[i].postMessage('__browserEnterFullscreen', '*'); } catch (x) {} }\n"
        @"});\n"
        @"})();\n";
}

/// Receives the stream addresses from the page script (WebKit is loaded at runtime, so the protocol is added at runtime too).
@interface BrowserMediaMessageHandler : NSObject
@property (nonatomic, weak) id owner;
@end

@implementation BrowserMediaMessageHandler
- (void)userContentController:(id)userContentController didReceiveScriptMessage:(id)message {
    (void)userContentController;
    id body = [message respondsToSelector:NSSelectorFromString(@"body")] ? ((id (*)(id, SEL))objc_msgSend)(message, NSSelectorFromString(@"body")) : nil;
    if (![body isKindOfClass:[NSDictionary class]]) {
        return;
    }
    id owner = self.owner;
    if ([body[@"type"] isEqual:@"adlog"]) {
        NSString *line = [body[@"msg"] isKindOfClass:[NSString class]] ? body[@"msg"] : @"";
        dispatch_async(dispatch_get_main_queue(), ^{
            SEL logSelector = NSSelectorFromString(@"appendAdDebugLine:");
            if ([owner respondsToSelector:logSelector]) {
                ((void (*)(id, SEL, id))objc_msgSend)(owner, logSelector, line);
            }
        });
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        SEL addSelector = NSSelectorFromString(@"addCapturedMediaStream:");
        if ([owner respondsToSelector:addSelector]) {
            ((void (*)(id, SEL, id))objc_msgSend)(owner, addSelector, body);
        }
    });
}
@end

static NSString *BrowserCookieAutoAcceptScript(void) {
    static NSString *script = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        script =
        @"(function(){\n"
        @"if (window.__tvCookieAutoAccept) { return; }\n"
        @"window.__tvCookieAutoAccept = true;\n"
        @"var SELECTORS = ['#L2AGLb', '#onetrust-accept-btn-handler', '#didomi-notice-agree-button', '.fc-cta-consent', '#CybotCookiebotDialogBodyLevelButtonLevelOptinAllowAll', '#CybotCookiebotDialogBodyButtonAccept', '.cky-btn-accept', '#cookiescript_accept', '[data-testid=\"uc-accept-all-button\"]', 'button[data-cookiefirst-action=\"accept\"]', '.qc-cmp2-summary-buttons button[mode=\"primary\"]', '#truste-consent-button', '.cmpboxbtnyes', '.sp_choice_type_11', 'button[aria-label=\"Accept all\"]', 'button[aria-label=\"Alle akzeptieren\"]'];\n"
        @"var WORDS = ['alle akzeptieren', 'alles akzeptieren', 'alle annehmen', 'alle cookies akzeptieren', 'alle zulassen', 'alle cookies zulassen', 'akzeptieren und schliessen', 'akzeptieren und schließen', 'zustimmen und weiter', 'einverstanden', 'akzeptieren', 'zustimmen', 'accept all', 'accept all cookies', 'allow all', 'allow all cookies', 'i agree', 'agree', 'accept', 'accept cookies', 'got it', 'tout accepter', 'accepter', \"j'accepte\", 'accetta tutto', 'accetta', 'accetto'];\n"
        @"function visible(el){ var r = el.getBoundingClientRect(); var s = getComputedStyle(el); return r.width > 2 && r.height > 2 && s.visibility !== 'hidden' && s.display !== 'none'; }\n"
        @"function roots(){ var list = [document]; var uc = document.querySelector('#usercentrics-root, #usercentrics-cmp-ui'); if (uc && uc.shadowRoot) { list.push(uc.shadowRoot); } return list; }\n"
        // A word match alone also hit "OK"/"Accept" on shop and sign-in forms: the button must sit inside a
        // cookie / consent / gdpr / privacy box.
        @"function consentContext(b){ var n = b; for (var d = 0; n && d < 8; d++, n = n.parentElement) { var k = ((n.id || '') + ' ' + (typeof n.className === 'string' ? n.className : '') + ' ' + (n.getAttribute && n.getAttribute('aria-label') || '')).toLowerCase(); if (/cookie|consent|gdpr|privacy/.test(k)) { return true; } } return b.getRootNode && b.getRootNode() !== document; }\n"
        @"function tryClick(){\n"
        @"  var all = roots();\n"
        @"  for (var r = 0; r < all.length; r++) {\n"
        @"    for (var i = 0; i < SELECTORS.length; i++) {\n"
        @"      var el = all[r].querySelector(SELECTORS[i]);\n"
        @"      if (el && visible(el)) { el.click(); return true; }\n"
        @"    }\n"
        @"  }\n"
        @"  for (var r2 = 0; r2 < all.length; r2++) {\n"
        @"    var buttons = all[r2].querySelectorAll('button, [role=\"button\"], a.button, input[type=\"button\"], input[type=\"submit\"]');\n"
        @"    for (var j = 0; j < buttons.length; j++) {\n"
        @"      var b = buttons[j];\n"
        @"      var t = (b.innerText || b.value || b.getAttribute('aria-label') || '').trim().toLowerCase().replace(/\\s+/g, ' ');\n"
        @"      if (t.length > 0 && t.length < 40 && WORDS.indexOf(t) >= 0 && visible(b) && consentContext(b)) { b.click(); return true; }\n"
        @"    }\n"
        @"  }\n"
        @"  return false;\n"
        @"}\n"
        @"var tries = 0;\n"
        @"var timer = setInterval(function(){ tries += 1; if (tryClick() || tries > 30) { clearInterval(timer); } }, 500);\n"
        @"tryClick();\n"
        @"})();\n";
    });
    return script;
}

// The opposite choice: only what the site needs. Where a banner offers no refusal it is left for the viewer.
static NSString *BrowserCookieRefuseScript(void) {
    return
        @"(function(){\n"
        @"if(window.__tvCookieRefuse){return;}window.__tvCookieRefuse=true;\n"
        @"var SELECTORS=['#onetrust-reject-all-handler','.ot-pc-refuse-all-handler','#CybotCookiebotDialogBodyButtonDecline','#CybotCookiebotDialogBodyLevelButtonLevelOptinDeclineAll','#didomi-notice-disagree-button','.didomi-continue-without-agreeing','.cky-btn-reject','#cookiescript_reject','[data-testid=\"uc-deny-all-button\"]','.fc-cta-do-not-consent','.cmpboxbtnno','.sp_choice_type_13','#truste-consent-required','.iubenda-cs-reject-btn'];\n"
        @"var WORDS=/^(reject( all)?( cookies)?|decline( all)?|refuse( all)?|deny( all)?|(accept )?only (necessary|essential|required)( cookies)?|(necessary|essential|required) (cookies )?only|continue without (accepting|agreeing)|alle ablehnen|ablehnen|nur notwendige.*|tout refuser|refuser|continuer sans accepter|rechazar( todo)?|rifiuta( tutto)?|필수.{0,8}(만|허용)|(모두|전체) ?거부|거부|동의하지 않음)$/i;\n"
        @"function shown(e){var r=e.getBoundingClientRect();return r.width>2&&r.height>2&&getComputedStyle(e).visibility!=='hidden';}\n"
        @"function inBanner(e){for(var d=0;e&&d<8;d++,e=e.parentElement){if(/cookie|consent|gdpr|privacy|쿠키/i.test((e.id||'')+' '+(typeof e.className==='string'?e.className:'')+' '+(e.getAttribute('aria-label')||''))){return true;}}return false;}\n"
        @"function press(){var i,e;for(i=0;i<SELECTORS.length;i++){e=document.querySelector(SELECTORS[i]);if(e&&shown(e)){e.click();return true;}}\n"
        @" var all=document.querySelectorAll('button,[role=\"button\"],a.button,input[type=\"button\"]');\n"
        @" for(i=0;i<all.length;i++){e=all[i];if(WORDS.test((e.innerText||e.value||'').trim().replace(/\\s+/g,' '))&&shown(e)&&inBanner(e)){e.click();return true;}}return false;}\n"
        @"var n=0,timer=setInterval(function(){try{if(press()||++n>30){clearInterval(timer);}}catch(x){clearInterval(timer);}},500);\n"
        @"})();";
}

static NSString *BrowserForceDarkScript(BOOL enabled) {
    return [NSString stringWithFormat:@"%@(%@);", BrowserForceDarkScriptFunction(), enabled ? @"true" : @"false"];
}

// Browser features many sites read without asking first. Missing, the read itself throws and takes the rest of
// the site's script with it (site survey: Notification, requestIdleCallback, checkVisibility).
// Each answers "not allowed" or "nothing there", which sites handle; what the engine already has is left alone.
// No stand-in for navigator.serviceWorker: sites that test for it then register one and wait, and koreanair.com and
// zigzag.kr stayed empty.
static NSString *BrowserMissingFeaturesScript(void) {
    return
        @"(function(){\n"
        @"var w=window;\n"
        @"function put(o,k,v){try{if(!(k in o)){Object.defineProperty(o,k,{value:v,writable:true,configurable:true});}}catch(e){}}\n"
        @"var N=function Notification(){};N.permission='denied';N.maxActions=0;\n"
        @"N.requestPermission=function(f){if(typeof f==='function'){setTimeout(function(){f('denied');},0);}return Promise.resolve('denied');};\n"
        @"N.prototype.close=function(){};N.prototype.addEventListener=function(){};N.prototype.removeEventListener=function(){};\n"
        @"put(w,'Notification',N);\n"
        @"put(w,'requestIdleCallback',function(f,o){var s=Date.now();return setTimeout(function(){f({didTimeout:false,timeRemaining:function(){return Math.max(0,50-(Date.now()-s));}});},1);});\n"
        @"put(w,'cancelIdleCallback',function(i){clearTimeout(i);});\n"
        @"put(Element.prototype,'checkVisibility',function(o){o=o||{};if(!this.isConnected||!this.getClientRects().length){return false;}\n"
        @" var s=getComputedStyle(this);if((o.checkVisibilityCSS||o.visibilityProperty)&&s.visibility!=='visible'){return false;}\n"
        @" if((o.checkOpacity||o.opacityProperty)){for(var e=this;e&&e.nodeType===1;e=e.parentElement){if(getComputedStyle(e).opacity==='0'){return false;}}}\n"
        @" return true;});\n"
        @"})();";
}

static void BrowserInstallYouTubeCaptureUserScript(id configuration) {
    if (configuration == nil) {
        return;
    }

    Class userContentControllerClass = NSClassFromString(kBrowserUserContentControllerClassName);
    Class userScriptClass = NSClassFromString(kBrowserUserScriptClassName);
    if (userContentControllerClass == Nil || userScriptClass == Nil) {
        return;
    }

    SEL userContentControllerGetter = NSSelectorFromString(@"userContentController");
    SEL setUserContentControllerSelector = NSSelectorFromString(@"setUserContentController:");
    id userContentController = nil;
    if ([configuration respondsToSelector:userContentControllerGetter]) {
        userContentController = ((id (*)(id, SEL))objc_msgSend)(configuration, userContentControllerGetter);
    }

    if (userContentController == nil && [configuration respondsToSelector:setUserContentControllerSelector]) {
        userContentController = ((id (*)(id, SEL))objc_msgSend)((id)userContentControllerClass, @selector(new));
        ((void (*)(id, SEL, id))objc_msgSend)(configuration, setUserContentControllerSelector, userContentController);
    }

    SEL addUserScriptSelector = NSSelectorFromString(@"addUserScript:");
    SEL userScriptInitializer = NSSelectorFromString(@"initWithSource:injectionTime:forMainFrameOnly:");
    if (userContentController == nil ||
        ![userContentController respondsToSelector:addUserScriptSelector] ||
        ![userScriptClass instancesRespondToSelector:userScriptInitializer]) {
        return;
    }

    id userScript = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
    userScript = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(userScript, userScriptInitializer, BrowserYouTubeRequestCaptureScript(), 0, NO);
    if (userScript != nil) {
        ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, userScript);
    }

    if (BrowserHidePromptsWanted()) {
        id promptScript = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
        promptScript = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(promptScript, userScriptInitializer, BrowserHidePromptsScript(), 0, YES);
        if (promptScript != nil) {
            ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, promptScript);
        }
    }

    // Before the site's own scripts, in every frame.
    id featuresScript = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
    featuresScript = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(featuresScript, userScriptInitializer, BrowserMissingFeaturesScript(), 0, NO);
    if (featuresScript != nil) {
        ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, featuresScript);
    }

    // Video stream capture: at document start (0), in every frame, so players in iframes are seen too.
    if (BrowserMediaGateWanted()) {
        id gateScript = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
        gateScript = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(gateScript, userScriptInitializer, BrowserMediaGateScript(), 0, NO);
        if (gateScript != nil) {
            ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, gateScript);
        }
    }

    id mediaScript = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
    mediaScript = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(mediaScript, userScriptInitializer, BrowserMediaCaptureScript(), 0, NO);
    if (mediaScript != nil) {
        ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, mediaScript);
    }

    // Cookie banners: at document end (1), in every frame, because many banners live in an iframe.
    BOOL refusesCookies = [BrowserWebView refusesOptionalCookies];
    if (refusesCookies || [[NSUserDefaults standardUserDefaults] boolForKey:kBrowserAutoAcceptCookiesEnabledKey]) {
        id cookieScript = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
        cookieScript = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(cookieScript, userScriptInitializer, refusesCookies ? BrowserCookieRefuseScript() : BrowserCookieAutoAcceptScript(), 1, NO);
        if (cookieScript != nil) {
            ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, cookieScript);
        }
    }

    // Thicker text: at document start (0), in every frame (the Naver blog and cafe posts sit in frames).
    if ([BrowserWebView thickerText]) {
        id thickScript = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
        thickScript = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(thickScript, userScriptInitializer, BrowserThickerTextScript(), 0, NO);
        if (thickScript != nil) {
            ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, thickScript);
        }
    }

    // Dark mode for websites, injected at document start (0) into the main frame only.
    if ([BrowserWebView websitesShouldBeDark]) {
        id darkScript = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
        darkScript = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(darkScript, userScriptInitializer, BrowserForceDarkScript(YES), 0, YES);
        if (darkScript != nil) {
            ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, darkScript);
        }
    }
}

@interface BrowserWebView ()

@property (nullable, nonatomic, strong) id runtimeWebView;
@property (nullable, nonatomic, strong) NSURLRequest *lastRequest;
@property (nullable, nonatomic, copy) NSString *lastTitle;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic) BOOL loading;
@property (nonatomic, readwrite) NSUInteger webContentTerminationCount;
@property (nonatomic, strong) NSMutableArray<NSDictionary<NSString *, NSString *> *> *mediaStreams;
@property (nonatomic, strong) BrowserMediaMessageHandler *mediaMessageHandler;
@property (nonatomic, weak) id mediaUserContentController;
@property (nonatomic, strong) NSMutableSet<NSString *> *advertStreamURLs;
/// Zoom that "Fit Page Width" worked out for the page on show (0 = none, the Page Zoom setting applies).
@property (nonatomic) CGFloat fitZoom;
/// Zoom currently applied to the page, and how.
@property (nonatomic) CGFloat appliedZoom;
@property (nonatomic, copy) NSString *appliedZoomMethod;
/// Counts navigations so that a late measurement of an older page is dropped.
@property (nonatomic) NSUInteger zoomGeneration;
@property (nonatomic) BOOL contentRuleListInstalled;
@property (nonatomic) NSUInteger fitGeneration;
/// Largest zoom at which the pages of `zoomLimitHost` still fit the screen (0 = no limit found).
@property (nonatomic) CGFloat zoomLimit;
@property (nonatomic, copy) NSString *zoomLimitHost;
/// The process WebKit draws and plays media in, watched for a while after each page load.
@property (nonatomic) pid_t mediaProcessIdentifier;
/// Boxes this page has shown, and whether the viewer has had enough of them.
@property (nonatomic) NSUInteger pageAlertCount;
@property (nonatomic) BOOL pageAlertsSilenced;
@property (nonatomic) NSUInteger mediaProcessChanges;
/// The newest load until it is shown, and the load of the page on show. WebKit names each load with an object, so
/// the cancelled end of an older one can be told from the failure of the newest.
@property (nullable, nonatomic, strong) id pendingNavigation;
@property (nullable, nonatomic, strong) id committedNavigation;
/// The newest load the app itself asked for, and when.
@property (nullable, nonatomic, strong) id askedNavigation;
@property (nonatomic) CFTimeInterval askedTime;
/// Its request, until the app itself stops it, and when something else cancelled it before it was shown.
@property (nullable, nonatomic, strong) NSURLRequest *askedRequest;
@property (nonatomic) CFTimeInterval askedCancelledTime;
@property (nonatomic) NSUInteger askedAgainCount;
@property (nonatomic) BOOL askedStarted;
@property (nonatomic, readwrite) NSUInteger navigationNumber;
@property (nonatomic) NSUInteger failureCount;
@property (nonatomic) CFTimeInterval lastUserClickTime;
@property (nonatomic) CFTimeInterval lastCommitTime;
/// Goes up with every way of leaving a page, so that a watch on an older Back stops.
@property (nonatomic) NSUInteger leaveCount;
@property (nonatomic) NSInteger loggedWebProcessIdentifier;

@end

@implementation BrowserWebView

static NSString * const kBrowserPageZoomPercentKey = @"PageZoomPercent";
static NSString * const kBrowserPageZoomDidChangeNotification = @"BrowserPageZoomDidChange";
static const NSUInteger kBrowserPageZoomDefault = 150;

+ (NSUInteger)pageZoomPercent {
    NSNumber *value = [NSUserDefaults.standardUserDefaults objectForKey:kBrowserPageZoomPercentKey];
    NSUInteger percent = value != nil ? value.unsignedIntegerValue : kBrowserPageZoomDefault;
    return MIN(MAX(percent, (NSUInteger)100), (NSUInteger)200);
}

+ (void)setPageZoomPercent:(NSUInteger)percent {
    percent = MIN(MAX(percent, (NSUInteger)100), (NSUInteger)200);
    [NSUserDefaults.standardUserDefaults setObject:@(percent) forKey:kBrowserPageZoomPercentKey];
    BrowserDiagInfo(BrowserDiagCategoryUI, @"page zoom", nil, [NSString stringWithFormat:@"%lu%%", (unsigned long)percent]);
    [NSNotificationCenter.defaultCenter postNotificationName:kBrowserPageZoomDidChangeNotification object:nil];
}

static NSString * const kBrowserFitPageWidthKey = @"FitPageWidth";
static NSString * const kBrowserThickerTextKey = @"ThickerText";

/// "Thicker Text": a hair-thin outline on every glyph (-webkit-text-stroke), the same colour as the text.
/// PC sites use 13-16 px regular Korean fonts drawn for 50 cm; from 3 m their strokes fade into the
/// background. Works on every site and every frame, no per-site rules; pictures are not touched.
static NSString *BrowserThickerTextScript(void) {
    return @"(function(){try{if(document.getElementById('__browser_thicker_text')){return;}"
            "var s=document.createElement('style');s.id='__browser_thicker_text';"
            "s.textContent='html{-webkit-text-stroke-width:0.35px !important;} .fa,.fas,.far,.fab,.material-icons,.material-symbols-outlined,[class*=\"icon\" i],[style*=\"text-fill-color\"]{-webkit-text-stroke-width:0 !important;}';"
            "(document.head||document.documentElement).appendChild(s);}catch(e){}})();";
}

+ (BOOL)thickerText {
    NSNumber *value = [NSUserDefaults.standardUserDefaults objectForKey:kBrowserThickerTextKey];
    return value == nil ? YES : value.boolValue;  // on unless turned off: thin text was the complaint
}

+ (void)setThickerText:(BOOL)thicker {
    [NSUserDefaults.standardUserDefaults setBool:thicker forKey:kBrowserThickerTextKey];
    BrowserDiagInfo(BrowserDiagCategoryUI, @"thicker text", nil, thicker ? @"on" : @"off");
    // Re-installs the start-of-page scripts (same path as dark mode) for the next pages ...
    [NSNotificationCenter.defaultCenter postNotificationName:BrowserForceDarkPagesDidChangeNotification object:nil];
}

+ (BOOL)fitsPageWidth {
    NSNumber *value = [NSUserDefaults.standardUserDefaults objectForKey:kBrowserFitPageWidthKey];
    return value == nil ? YES : value.boolValue;
}

+ (void)setFitsPageWidth:(BOOL)fits {
    [NSUserDefaults.standardUserDefaults setBool:fits forKey:kBrowserFitPageWidthKey];
    BrowserDiagInfo(BrowserDiagCategoryUI, @"fit page width", nil, fits ? @"on" : @"off");
    [NSNotificationCenter.defaultCenter postNotificationName:kBrowserPageZoomDidChangeNotification object:nil];
}

/// The rule list was not ready when this web view was made: it is added to the live configuration now
/// and blocks from the next page load on.
- (void)handleContentRuleListAvailable:(NSNotification *)notification {
    (void)notification;
    if (self.contentRuleListInstalled || self.runtimeWebView == nil) {
        return;
    }
    SEL configurationSelector = NSSelectorFromString(@"configuration");
    if (![self.runtimeWebView respondsToSelector:configurationSelector]) {
        return;
    }
    id configuration = ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, configurationSelector);
    self.contentRuleListInstalled = BrowserInstallContentRuleList(configuration);
    BrowserDiagInfo(BrowserDiagCategoryStorage, @"adblock", nil,
                    self.contentRuleListInstalled ? @"rule list added to an open page" : @"rule list could not be added to an open page");
}

- (void)handlePageZoomDidChange:(NSNotification *)notification {
    (void)notification;
    if (![BrowserWebView fitsPageWidth]) {
        self.fitZoom = 0.0;
    }
    self.zoomLimit = 0.0;
    [self applyPageScalingIfNeeded];
    [self measurePageForFitAfterDelay:0.6];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [self initWithUserAgent:nil allowsInlineMediaPlayback:YES];
    if (self) {
        self.frame = frame;
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self commonInitWithUserAgent:nil allowsInlineMediaPlayback:YES];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handlePageZoomDidChange:) name:kBrowserPageZoomDidChangeNotification object:nil];
    }
    return self;
}

- (instancetype)initWithUserAgent:(NSString *)userAgent allowsInlineMediaPlayback:(BOOL)allowsInlineMediaPlayback {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        [self commonInitWithUserAgent:userAgent allowsInlineMediaPlayback:allowsInlineMediaPlayback];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handlePageZoomDidChange:) name:kBrowserPageZoomDidChangeNotification object:nil];
    }
    return self;
}

- (void)commonInitWithUserAgent:(NSString *)userAgent allowsInlineMediaPlayback:(BOOL)allowsInlineMediaPlayback {
    BrowserEnsureWebKitRuntimeLoaded();

    self.backgroundColor = UIColor.clearColor; // the container behind shows the remembered page colour
    self.userAgent = userAgent;
    self.scalesPageToFit = NO;

    Class configurationClass = NSClassFromString(kBrowserWebViewConfigurationClassName);
    Class webViewClass = NSClassFromString(kBrowserWebViewClassName);
    if (configurationClass == Nil || webViewClass == Nil) {
        return;
    }

    id configuration = ((id (*)(id, SEL))objc_msgSend)((id)configurationClass, @selector(new));
    SEL allowsInlineMediaPlaybackSelector = NSSelectorFromString(@"setAllowsInlineMediaPlayback:");
    if (configuration != nil && [configuration respondsToSelector:allowsInlineMediaPlaybackSelector]) {
        // Inline video is tvOS's own default off; with the media switch off it
        // stays that way.
        BOOL inline_ = allowsInlineMediaPlayback && BrowserMediaPlaybackWanted();
        ((void (*)(id, SEL, BOOL))objc_msgSend)(configuration, allowsInlineMediaPlaybackSelector, inline_);
    }
    BrowserConfigurePrivateMediaPreferences(configuration);
    BrowserConfigureMediaLoading(configuration);
    BrowserInstallOwnWebsiteDataStore(configuration);
    self.contentRuleListInstalled = BrowserInstallContentRuleList(configuration);
    if (!self.contentRuleListInstalled) {
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(handleContentRuleListAvailable:)
                                                   name:BrowserContentRuleListDidBecomeAvailableNotification
                                                 object:nil];
    }
    BrowserInstallYouTubeCaptureUserScript(configuration);
    [BrowserImageFallback installInConfiguration:configuration];
    [self installMediaMessageHandlerInConfiguration:configuration];
    [self attachRuntimeWebViewWithConfiguration:configuration userAgent:userAgent];
}

- (instancetype)initWithPopupConfiguration:(id)configuration userAgent:(NSString *)userAgent {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        BrowserEnsureWebKitRuntimeLoaded();
        self.backgroundColor = UIColor.clearColor;
        self.userAgent = userAgent;
        self.scalesPageToFit = NO;
        self.mediaStreams = [NSMutableArray array];
        self.contentRuleListInstalled = YES;  // the shared user content controller already has it
        [self attachRuntimeWebViewWithConfiguration:configuration userAgent:userAgent];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handlePageZoomDidChange:) name:kBrowserPageZoomDidChangeNotification object:nil];
        BrowserDiagInfo(BrowserDiagCategoryLifecycle, @"popup", nil,
                        [NSString stringWithFormat:@"web view made from the opener's configuration ok=%d", self.runtimeWebView != nil]);
    }
    return self;
}

/// Makes the WKWebView with exactly `configuration` (WebKit refuses a pop-up made with any other) and wires it.
- (void)attachRuntimeWebViewWithConfiguration:(id)configuration userAgent:(NSString *)userAgent {
    Class webViewClass = NSClassFromString(kBrowserWebViewClassName);
    if (webViewClass == Nil || configuration == nil) {
        return;
    }
    id webViewObject = ((id (*)(id, SEL))objc_msgSend)((id)webViewClass, @selector(alloc));
    SEL initializer = NSSelectorFromString(@"initWithFrame:configuration:");
    webViewObject = ((id (*)(id, SEL, CGRect, id))objc_msgSend)(webViewObject, initializer, self.bounds, configuration);
    if (webViewObject == nil) {
        return;
    }

    self.runtimeWebView = webViewObject;
    UIView *runtimeView = (UIView *)webViewObject;
    runtimeView.frame = self.bounds;
    runtimeView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    runtimeView.backgroundColor = UIColor.clearColor;

    SEL navigationDelegateSelector = NSSelectorFromString(@"setNavigationDelegate:");
    if ([webViewObject respondsToSelector:navigationDelegateSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(webViewObject, navigationDelegateSelector, self);
    }

    SEL UIDelegateSelector = NSSelectorFromString(@"setUIDelegate:");
    if ([webViewObject respondsToSelector:UIDelegateSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(webViewObject, UIDelegateSelector, self);
    }

    [self addSubview:runtimeView];
    [self setUserAgent:userAgent];
    [self applyPreferredInterfaceStyle];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleForceDarkPagesDidChange:)
                                                 name:BrowserForceDarkPagesDidChangeNotification
                                               object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self name:kBrowserPageZoomDidChangeNotification object:nil];
    SEL removeSelector = NSSelectorFromString(@"removeScriptMessageHandlerForName:");
    id controller = self.mediaUserContentController;
    if ([controller respondsToSelector:removeSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(controller, removeSelector, @"browserMedia");
    }
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Video stream capture

- (void)installMediaMessageHandlerInConfiguration:(id)configuration {
    self.mediaStreams = [NSMutableArray array];
    SEL getter = NSSelectorFromString(@"userContentController");
    id controller = [configuration respondsToSelector:getter] ? ((id (*)(id, SEL))objc_msgSend)(configuration, getter) : nil;
    SEL addSelector = NSSelectorFromString(@"addScriptMessageHandler:name:");
    if (![controller respondsToSelector:addSelector]) {
        BrowserDiagWarn(BrowserDiagCategoryMedia, @"capture handler", nil, @"no addScriptMessageHandler: - stream capture off for this page");
        return;
    }
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // Run-time binding: logged once, so a WebKit change that breaks stream capture shows up in the log.
        Protocol *handlerProtocol = objc_getProtocol("WKScriptMessageHandler");
        BOOL added = handlerProtocol != NULL && class_addProtocol([BrowserMediaMessageHandler class], handlerProtocol);
        BOOL responds = [BrowserMediaMessageHandler instancesRespondToSelector:NSSelectorFromString(@"userContentController:didReceiveScriptMessage:")];
        BrowserDiagInfo(BrowserDiagCategoryMedia, @"capture handler", nil,
                        [NSString stringWithFormat:@"protocol=%@ conforms=%@ receives=%@", handlerProtocol != NULL ? @"found" : @"MISSING",
                         (added || class_conformsToProtocol([BrowserMediaMessageHandler class], handlerProtocol)) ? @"yes" : @"no", responds ? @"yes" : @"NO"]);
    });
    self.mediaMessageHandler = [BrowserMediaMessageHandler new];
    self.mediaMessageHandler.owner = self;
    @try {
        ((void (*)(id, SEL, id, id))objc_msgSend)(controller, addSelector, self.mediaMessageHandler, @"browserMedia");
        self.mediaUserContentController = controller;
    } @catch (NSException *exception) {
        BrowserDiagWarn(BrowserDiagCategoryMedia, @"capture handler", nil,
                        [NSString stringWithFormat:@"addScriptMessageHandler threw %@: %@", exception.name, exception.reason ?: @""]);
    }
}

- (void)addCapturedMediaStream:(NSDictionary *)body {
    NSString *url = [body[@"url"] isKindOfClass:[NSString class]] ? body[@"url"] : nil;
    NSString *type = [body[@"type"] isKindOfClass:[NSString class]] ? body[@"type"] : @"";
    if (url.length == 0 || type.length == 0) {
        return;
    }
    for (NSDictionary *existing in self.mediaStreams) {
        if ([existing[@"url"] isEqualToString:url]) {
            return;
        }
    }
    if (self.mediaStreams.count > 200) {
        [self.mediaStreams removeObjectAtIndex:0];
    }
    [self.mediaStreams addObject:@{
        @"url": url,
        @"type": type,
        @"source": [body[@"source"] isKindOfClass:[NSString class]] ? body[@"source"] : @"network",
        @"page": [body[@"page"] isKindOfClass:[NSString class]] ? body[@"page"] : @"",
    }];
    BrowserLog(@"[MediaCapture] %@ (%@) %@", type, body[@"source"] ?: @"", url);
}

#pragma mark - Advert diagnostics

/// Lines from the page script about adverts and video elements; only in debug builds, in the Xcode console.
- (void)appendAdDebugLine:(NSString *)line {
    // What the page's video elements and requests did (VIDEOS, EVENT, requests, streams found), in every build.
    // Repeats are dropped and a session keeps at most 400, so a looping page cannot flood the file.
    static NSString *lastLine = nil;
    static NSUInteger written = 0;
    if (line.length == 0 || [line isEqualToString:lastLine]) {
        return;
    }
    lastLine = [line copy];
    if (written < 400) {
        written += 1;
        BrowserDiagInfo(BrowserDiagCategoryMedia, @"page", nil, line.length > 400 ? [line substringToIndex:400] : line);
    } else if (written == 400) {
        written += 1;
        BrowserDiagWarn(BrowserDiagCategoryMedia, @"page", nil, @"400 page lines this session; further ones are not written");
    }
#if DEBUG
    BrowserLog(@"[AdDbg] %@", line);
#endif
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)capturedMediaStreams {
    return [self.mediaStreams copy] ?: @[];
}

- (NSString *)browserUserAgent {
    return self.userAgent ?: @"";
}

static BOOL BrowserMediaURLIsAdvert(NSString *URLString) {
    NSString *lower = URLString.lowercaseString;
    NSArray<NSString *> *advertHints = @[
        @"adtng.com", @"trafficjunky", @"doubleclick.net", @"googlesyndication", @"googleads", @"imasdk",
        @"exoclick", @"exosrv", @"juicyads", @"adnxs", @"adsystem", @"adserver", @"magsrv", @"tsyndicate",
        @"realsrv", @"trafficstars", @"pre_videos", @"evtubescms", @"/vast", @"vast.xml", @"preroll", @"pre-roll", @"/ads/", @"/ad/", @"advert",
    ];
    for (NSString *hint in advertHints) {
        if ([lower containsString:hint]) {
            return YES;
        }
    }
    return NO;
}

static NSInteger BrowserMediaQualityInURL(NSString *URLString) {
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:@"(?:^|[^0-9])(2160|1440|1080|720|480|360|240)[pP]?(?:[^0-9]|$)" options:0 error:nil];
    NSInteger best = 0;
    for (NSTextCheckingResult *match in [expression matchesInString:URLString options:0 range:NSMakeRange(0, URLString.length)]) {
        best = MAX(best, [[URLString substringWithRange:[match rangeAtIndex:1]] integerValue]);
    }
    return best;
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)playableCapturedMediaStreams {
    NSArray<NSString *> *pieceHints = @[@"seg-", @"seg_", @"/seg", @"frag", @"chunk", @"init.", @"/range/", @".m4s"];
    NSArray<NSString *> *previewHints = @[@"preview", @"thumb", @"teaser", @"trailer", @"sprite", @"hover"];
    NSMutableArray<NSDictionary *> *scored = [NSMutableArray array];
    NSUInteger order = 0;
    for (NSDictionary<NSString *, NSString *> *stream in self.mediaStreams) {
        order += 1;
        NSString *url = stream[@"url"] ?: @"";
        NSString *type = stream[@"type"] ?: @"";
        NSString *lower = url.lowercaseString;
        if ([self.advertStreamURLs containsObject:url]) {
            continue;
        }
        if (BrowserMediaURLIsAdvert(url) || !([type isEqualToString:@"hls"] || [type isEqualToString:@"file"] || [type isEqualToString:@"dash"])) {
            continue;
        }
        if ([type isEqualToString:@"file"] && ![stream[@"source"] isEqualToString:@"media"]) {
            BOOL piece = NO;
            for (NSString *hint in pieceHints) {
                if ([lower containsString:hint]) { piece = YES; break; }
            }
            if (piece) {
                continue;
            }
        }
        // HLS first, then plain files; DASH only the VLC player can play, so it comes after them.
        NSInteger score = [type isEqualToString:@"hls"] ? 1000 : ([type isEqualToString:@"dash"] ? -200 : 0);
        if ([type isEqualToString:@"hls"] && [lower containsString:@"master"]) {
            score += 100;
        }
        if ([stream[@"source"] isEqualToString:@"media"]) {
            score += 50;
        }
        if ([stream[@"source"] isEqualToString:@"page"]) {
            score += 200; // from the player's own configuration: the real video, not an advert
        }
        score += BrowserMediaQualityInURL(url) / 10;
        for (NSString *hint in previewHints) {
            if ([lower containsString:hint]) { score -= 600; break; }
        }
        [scored addObject:@{@"stream": stream, @"score": @(score), @"order": @(order)}];
    }
    [scored sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
        NSComparisonResult byScore = [y[@"score"] compare:x[@"score"]];
        return byScore != NSOrderedSame ? byScore : [x[@"order"] compare:y[@"order"]];
    }];
    return [scored valueForKey:@"stream"];
}

- (NSDictionary<NSString *, NSString *> *)pageConfigMediaStream {
    for (NSDictionary<NSString *, NSString *> *stream in [self playableCapturedMediaStreams]) {
        if ([stream[@"source"] isEqualToString:@"page"]) {
            return stream;
        }
    }
    return nil;
}

- (void)markCapturedStreamAsAdvert:(NSString *)URLString {
    if (URLString.length == 0) {
        return;
    }
    if (self.advertStreamURLs == nil) {
        self.advertStreamURLs = [NSMutableSet set];
    }
    [self.advertStreamURLs addObject:URLString];
    BrowserLog(@"[MediaCapture] marked as advert: %@", URLString);
}

- (void)skipPageAdvertsAndPlayMainVideo {
    // Short clips (adverts) jump to their end; the longest real video gets started.
    [self stringByEvaluatingJavaScriptFromString:
     @"(function(){"
      "var isAd = window.__browserIsAdVideo || function(){ return false; };"
      "var main = null, area = 0;"
      "document.querySelectorAll('video').forEach(function(v){"
      "  var d = v.duration;"
      "  if (isAd(v) || (isFinite(d) && d > 0 && d <= 120)) { try { v.muted = true; v.currentTime = Math.max(0, d - 0.2); v.play(); } catch (e) {} return; }"
      "  var r = v.getBoundingClientRect(); var a = r.width * r.height; if (a > area) { area = a; main = v; }"
      "});"
      "if (main && main.paused) { try { var p = main.play(); if (p && p.catch) { p.catch(function(){}); } } catch (e) {} }"
      "if (!main) { try { var b = document.querySelector('.mgp_playIcon,.mgp_bigPlay,.vjs-big-play-button,.jw-icon-display,.fp-play,.play-button,.big-play-button'); if (b) { b.click(); } } catch (e) {} }"
      "try { for (var i = 0; i < window.frames.length; i++) { window.frames[i].postMessage('__browserSkipAdverts', '*'); } } catch (e) {}"
      "return main ? 'main' : 'none'; })()"];
}

- (NSDictionary<NSString *, NSString *> *)bestCapturedMediaStream {
    return [self playableCapturedMediaStreams].firstObject;
}


+ (BOOL)forceDarkPages {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kBrowserForceDarkPagesDefaultsKey];
}

+ (void)setForceDarkPages:(BOOL)forceDarkPages {
    [[NSUserDefaults standardUserDefaults] setBool:forceDarkPages forKey:kBrowserForceDarkPagesDefaultsKey];
    [self applyAppearanceToWindows];
    [[NSNotificationCenter defaultCenter] postNotificationName:BrowserForceDarkPagesDidChangeNotification object:nil];
}

+ (NSInteger)appearanceMode {
    return MIN(MAX([[NSUserDefaults standardUserDefaults] integerForKey:@"BrowserAppearanceMode"], 0), 2);
}

+ (void)setAppearanceMode:(NSInteger)appearanceMode {
    [[NSUserDefaults standardUserDefaults] setInteger:MIN(MAX(appearanceMode, 0), 2) forKey:@"BrowserAppearanceMode"];
    [self applyAppearanceToWindows];
    [[NSNotificationCenter defaultCenter] postNotificationName:BrowserForceDarkPagesDidChangeNotification object:nil];
}

/// The Apple TV's own light/dark setting (read from the scene, which our window override doesn't change).
+ (BOOL)systemIsDark {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            UIUserInterfaceStyle style = ((UIWindowScene *)scene).traitCollection.userInterfaceStyle;
            if (style != UIUserInterfaceStyleUnspecified) {
                return style == UIUserInterfaceStyleDark;
            }
        }
    }
    return UITraitCollection.currentTraitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
}

+ (BOOL)websitesShouldBeDark {
    if (!self.forceDarkPages) {
        return NO;
    }
    switch (self.appearanceMode) {
        case 1:
            return NO;
        case 2:
            return YES;
        default:
            return [self systemIsDark];
    }
}

+ (void)applyAppearanceToWindows {
    UIUserInterfaceStyle style = UIUserInterfaceStyleUnspecified;
    if (self.forceDarkPages) {
        NSInteger mode = self.appearanceMode;
        style = mode == 1 ? UIUserInterfaceStyleLight : (mode == 2 ? UIUserInterfaceStyleDark : UIUserInterfaceStyleUnspecified);
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            window.overrideUserInterfaceStyle = style;
        }
    }
}

+ (BOOL)refusesOptionalCookies {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kBrowserRefuseCookiesKey];
}

+ (void)setRefusesOptionalCookies:(BOOL)refuses {
    [[NSUserDefaults standardUserDefaults] setBool:refuses forKey:kBrowserRefuseCookiesKey];
}

+ (BOOL)autoAcceptCookies {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kBrowserAutoAcceptCookiesEnabledKey];
}

+ (void)setAutoAcceptCookies:(BOOL)autoAcceptCookies {
    [[NSUserDefaults standardUserDefaults] setBool:autoAcceptCookies forKey:kBrowserAutoAcceptCookiesEnabledKey];
    // Same path as the dark-mode switch: re-installs the start-of-page scripts in every web view.
    [[NSNotificationCenter defaultCenter] postNotificationName:BrowserForceDarkPagesDidChangeNotification object:nil];
}

- (void)applyPreferredInterfaceStyle {
    // Sites that have their own dark design pick it up through prefers-color-scheme.
    UIView *runtimeView = (UIView *)self.runtimeWebView;
    // Dark mode off: pages follow the Apple TV as before. On: the chosen look (automatic / light / dark).
    if (!BrowserWebView.forceDarkPages) {
        runtimeView.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
    } else {
        runtimeView.overrideUserInterfaceStyle = [BrowserWebView websitesShouldBeDark] ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight;
    }
}

- (void)handleForceDarkPagesDidChange:(NSNotification *)notification {
    (void)notification;
    [self applyPreferredInterfaceStyle];
    // ... and the open page follows at once (main frame and same-origin frames).
    NSString *thicker = [BrowserWebView thickerText]
        ? [NSString stringWithFormat:@"(function(){var f=function(d){try{var w=d.defaultView;w.eval(%@[0]);}catch(e){}};"
           "f(document);[].forEach.call(document.querySelectorAll('iframe'),function(i){try{f(i.contentDocument);}catch(e){}});})();",
           [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@[BrowserThickerTextScript()] options:0 error:NULL] encoding:NSUTF8StringEncoding]]
        : @"(function(){var f=function(d){try{var s=d.getElementById('__browser_thicker_text');if(s){s.remove();}}catch(e){}};"
           "f(document);[].forEach.call(document.querySelectorAll('iframe'),function(i){try{f(i.contentDocument);}catch(e){}});})();";
    [self evaluateJavaScript:thicker completion:nil];

    // Re-install the start-of-page scripts so the next pages follow the new setting.
    SEL configurationSelector = NSSelectorFromString(@"configuration");
    SEL userContentControllerSelector = NSSelectorFromString(@"userContentController");
    SEL removeAllSelector = NSSelectorFromString(@"removeAllUserScripts");
    if ([self.runtimeWebView respondsToSelector:configurationSelector]) {
        id configuration = ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, configurationSelector);
        id userContentController = [configuration respondsToSelector:userContentControllerSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(configuration, userContentControllerSelector)
            : nil;
        if ([userContentController respondsToSelector:removeAllSelector]) {
            ((void (*)(id, SEL))objc_msgSend)(userContentController, removeAllSelector);
            BrowserInstallYouTubeCaptureUserScript(configuration);
        }
    }

    // And switch the page that is open right now.
    [self stringByEvaluatingJavaScriptFromString:BrowserForceDarkScript([BrowserWebView websitesShouldBeDark])];
    if ([BrowserWebView autoAcceptCookies]) {
        [self stringByEvaluatingJavaScriptFromString:BrowserCookieAutoAcceptScript()];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    ((UIView *)self.runtimeWebView).frame = self.bounds;
    [self applyPageScalingIfNeeded];
}

- (void)setUserInteractionEnabled:(BOOL)userInteractionEnabled {
    [super setUserInteractionEnabled:userInteractionEnabled];

    UIView *runtimeView = (UIView *)self.runtimeWebView;
    runtimeView.userInteractionEnabled = userInteractionEnabled;

    UIScrollView *scrollView = [self scrollView];
    scrollView.userInteractionEnabled = userInteractionEnabled;
}

+ (BOOL)isWaitingForPage {
    return sBrowserJavaScriptEvaluationDepth > 0;
}

+ (void)waitBrieflyForPage:(NSTimeInterval)interval {
    sBrowserJavaScriptEvaluationDepth += 1;
    @autoreleasepool {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:interval]];
    }
    sBrowserJavaScriptEvaluationDepth -= 1;
}

- (void)setPageEdgeColor:(UIColor *)color {
    if (color == nil) {
        return;
    }
    self.backgroundColor = color;
    UIView *runtimeView = (UIView *)self.runtimeWebView;
    runtimeView.backgroundColor = color;
    [self scrollView].backgroundColor = color;

    SEL underPageSelector = NSSelectorFromString(@"setUnderPageBackgroundColor:");
    if ([self.runtimeWebView respondsToSelector:underPageSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, underPageSelector, color);
    }
}

- (UIScrollView *)scrollView {
    SEL selector = NSSelectorFromString(@"scrollView");
    if (self.runtimeWebView == nil || ![self.runtimeWebView respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
}

- (NSURL *)currentURL {
    SEL selector = NSSelectorFromString(@"URL");
    if (self.runtimeWebView == nil || ![self.runtimeWebView respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
}

- (NSURLRequest *)request {
    NSURL *currentURL = [self currentURL];
    if (currentURL != nil) {
        return [NSURLRequest requestWithURL:currentURL];
    }
    return self.lastRequest;
}

- (NSString *)title {
    SEL selector = NSSelectorFromString(@"title");
    if (self.runtimeWebView == nil || ![self.runtimeWebView respondsToSelector:selector]) {
        return self.lastTitle;
    }
    NSString *title = ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
    return title ?: self.lastTitle;
}

- (BOOL)canGoBack {
    SEL selector = NSSelectorFromString(@"canGoBack");
    return self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector] ? ((BOOL (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector) : NO;
}

- (BOOL)canGoForward {
    SEL selector = NSSelectorFromString(@"canGoForward");
    return self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector] ? ((BOOL (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector) : NO;
}

- (NSString *)currentHistoryURLString {
    id list = [self.runtimeWebView respondsToSelector:NSSelectorFromString(@"backForwardList")] ? [self.runtimeWebView valueForKey:@"backForwardList"] : nil;
    id item = [list respondsToSelector:NSSelectorFromString(@"currentItem")] ? [list valueForKey:@"currentItem"] : nil;
    NSURL *URL = [item respondsToSelector:NSSelectorFromString(@"URL")] ? [item valueForKey:@"URL"] : nil;
    return [URL isKindOfClass:[NSURL class]] ? URL.absoluteString : nil;
}

- (id)pageHistory {
    SEL selector = NSSelectorFromString(@"_sessionState");
    if ([self currentHistoryURLString].length == 0 || ![self.runtimeWebView respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
}

- (void)loadRequest:(NSURLRequest *)request afterPageHistory:(id)history {
    SEL selector = NSSelectorFromString(@"_restoreSessionState:andNavigate:");
    if (history == nil || request == nil || ![self.runtimeWebView respondsToSelector:selector]) {
        [self loadRequest:request];
        return;
    }
    ((id (*)(id, SEL, id, BOOL))objc_msgSend)(self.runtimeWebView, selector, history, NO);
    // Already the last entry: go to it, since loading it again would put it in the list twice and Back would seem to do nothing.
    if ([[self currentHistoryURLString] isEqualToString:request.URL.absoluteString]) {
        self.lastRequest = request;
        if ([self.delegate respondsToSelector:@selector(webView:didRequestLoadOfURL:)]) {
            [self.delegate webView:self didRequestLoadOfURL:request.URL];
        }
        [self beginNavigation:((id (*)(id, SEL, id, BOOL))objc_msgSend)(self.runtimeWebView, selector, history, YES)];
        return;
    }
    [self loadRequest:request];
}

- (void)loadRequest:(NSURLRequest *)request {
    self.askedAgainCount = 0;
    [self startLoadOfRequest:request];
}

- (void)startLoadOfRequest:(NSURLRequest *)request {
    if (request == nil || self.runtimeWebView == nil) {
        return;
    }
    // A new address always wins. Asked for one while another is still in
    // flight, WebKit finishes the first in its own time, and until it does the
    // browser looks dead.
    [self stopLoading];
    self.lastRequest = request;
    self.askedRequest = request;
    if ([self.delegate respondsToSelector:@selector(webView:didRequestLoadOfURL:)]) {
        [self.delegate webView:self didRequestLoadOfURL:request.URL];
    }
    SEL selector = NSSelectorFromString(@"loadRequest:");
    if ([self.runtimeWebView respondsToSelector:selector]) {
        [self beginNavigation:((id (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, selector, request)];
    }
}

- (void)beginNavigation:(id)navigation {
    self.leaveCount += 1;
    if (navigation == nil || navigation == self.pendingNavigation) {
        return;
    }
    self.pendingNavigation = navigation;
    self.askedNavigation = navigation;
    self.askedStarted = NO;
    self.askedTime = CACurrentMediaTime();
    self.navigationNumber += 1;
}

// A page being left can still send itself somewhere by script, and WebKit then drops the address the viewer asked
// for (survey: x.com reloading itself kept github.com and foxnews.com from opening). Other browsers ignore such a
// page until the asked address has answered; a click made since then counts as the newer wish.
- (BOOL)isLeftPageOverridingAskedLoad:(id)navigation {
    return navigation != nil && self.askedNavigation != nil && self.pendingNavigation == self.askedNavigation &&
        navigation != self.askedNavigation && self.lastUserClickTime < self.askedTime &&
        CACurrentMediaTime() - self.askedTime < 30.0;
}

// The page's own load can push out an asked one that has not begun yet, and WebKit reports nothing for that
// (survey: tradingview.com after news1.kr). Looked at a moment after the page's load was refused.
- (void)askAgainIfAskedLoadWasLost {
    NSURLRequest *asked = self.askedRequest;
    id navigation = self.askedNavigation;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        BOOL cancelled = self.askedCancelledTime >= self.askedTime;
        if (self == nil || asked == nil || self.askedRequest != asked || self.askedNavigation != navigation || (self.askedStarted && !cancelled) ||
            self.lastCommitTime > self.askedTime || self.askedAgainCount >= 3) {
            return;
        }
        self.askedAgainCount += 1;
        BrowserDiagInfo(BrowserDiagCategoryNetwork, @"left-page-load", nil,
                        [NSString stringWithFormat:@"asked load lost, asked again=%lu host=%@", (unsigned long)self.askedAgainCount, asked.URL.host ?: @"-"]);
        [self startLoadOfRequest:asked];
    });
}

// The same page can also have stopped the asked load first, when both run in one process: WebKit drops a load that is
// under way as soon as the page schedules one of its own. By the time that one asks, the asked load has ended.
- (BOOL)isLeftPageFollowingCancelledAsk:(id)navigation {
    return navigation != nil && navigation != self.askedNavigation && self.askedRequest != nil && self.pendingNavigation == nil &&
        self.askedCancelledTime >= self.askedTime && CACurrentMediaTime() - self.askedCancelledTime < 1.5 &&
        self.lastUserClickTime < self.askedTime && self.askedAgainCount < 3;
}

- (BOOL)hasPendingNavigation {
    return self.pendingNavigation != nil;
}

- (NSInteger)webProcessIdentifier {
    SEL selector = NSSelectorFromString(@"_webProcessIdentifier");
    return [self.runtimeWebView respondsToSelector:selector] ? ((pid_t (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector) : -1;
}

- (void)stopLoading {
    self.askedRequest = nil;
    SEL selector = NSSelectorFromString(@"stopLoading");
    if (self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector]) {
        ((void (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
    }
    self.loading = NO;
}

- (void)loadHTMLString:(NSString *)html {
    if (html.length == 0 || self.runtimeWebView == nil) {
        return;
    }
    SEL selector = NSSelectorFromString(@"loadHTMLString:baseURL:");
    if ([self.runtimeWebView respondsToSelector:selector]) {
        ((id (*)(id, SEL, id, id))objc_msgSend)(self.runtimeWebView, selector, html, nil);
    }
}

- (void)reload {
    self.leaveCount += 1;
    SEL selector = NSSelectorFromString(@"reload");
    if (self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector]) {
        ((void (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
    }
}

- (void)goBack {
    SEL selector = NSSelectorFromString(@"goBack");
    if (self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector]) {
        ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
    }
}

#pragma mark Back

- (NSArray *)earlierPages {
    id list = BrowserObjectResultForGetter(self.runtimeWebView, @"backForwardList");
    id items = BrowserObjectResultForGetter(list, @"backList");
    return [items isKindOfClass:[NSArray class]] ? items : @[];
}

static NSURL *BrowserHistoryItemURL(id item) {
    id URL = BrowserObjectResultForGetter(item, @"URL");
    return [URL isKindOfClass:[NSURL class]] ? URL : nil;
}

static NSString *BrowserPagePlace(NSURL *URL) {
    return [NSString stringWithFormat:@"%@%@", URL.host.lowercaseString ?: @"", URL.path.length > 1 ? URL.path : @""];
}

- (void)goToHistoryItem:(id)item {
    SEL selector = NSSelectorFromString(@"goToBackForwardListItem:");
    if (item != nil && [self.runtimeWebView respondsToSelector:selector]) {
        [self beginNavigation:((id (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, selector, item)];
    }
}

- (void)goBackPastBounces:(void (^)(void))noEarlierPage {
    id previous = [self earlierPages].lastObject;
    if (previous == nil) {
        noEarlierPage();
        return;
    }
    NSURL *left = [self currentURL];
    // WebKit's own Back passes over entries a script made without the viewer's doing, together with the page that
    // made them. A click of the remote reaches the page as a script too, and Back then left the site altogether
    // (survey: peacocktv.com). After a click the entry right before is the right one.
    if (self.lastUserClickTime > self.lastCommitTime) {
        [self goToHistoryItem:previous];
    } else {
        [self goBack];
        self.leaveCount += 1;
    }
    NSURL *target = BrowserHistoryItemURL(previous);
    if (![BrowserPagePlace(target) isEqualToString:BrowserPagePlace(left)]) {
        [self watchBounceTo:left from:target arrivedAt:0.0 startedAt:CACurrentMediaTime() failures:self.failureCount leave:self.leaveCount noEarlierPage:noEarlierPage];
    }
}

// Some pages send the viewer on by themselves the moment they are shown, back to the page just left.
- (void)watchBounceTo:(NSURL *)left
                 from:(NSURL *)target
            arrivedAt:(CFTimeInterval)arrivedAt
            startedAt:(CFTimeInterval)startedAt
             failures:(NSUInteger)failures
                leave:(NSUInteger)leave
        noEarlierPage:(void (^)(void))noEarlierPage {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        CFTimeInterval now = CACurrentMediaTime();
        if (self == nil || self.leaveCount != leave || self.lastUserClickTime > startedAt || self.failureCount != failures || now - startedAt > 12.0) {
            return;
        }
        CFTimeInterval arrived = arrivedAt;
        if (self.pendingNavigation == nil) {
            BOOL atLeftPage = [BrowserPagePlace([self currentURL]) isEqualToString:BrowserPagePlace(left)];
            if (!atLeftPage) {
                arrived = arrived > 0.0 ? arrived : now;
                if (now - arrived > 1.5) {
                    return;  // it stays
                }
            } else if (arrived > 0.0 || now - startedAt > 0.8) {
                [self passBounceTo:left from:target noEarlierPage:noEarlierPage];
                return;
            }
        }
        [self watchBounceTo:left from:target arrivedAt:arrived startedAt:startedAt failures:failures leave:leave noEarlierPage:noEarlierPage];
    });
}

- (void)passBounceTo:(NSURL *)left from:(NSURL *)target noEarlierPage:(void (^)(void))noEarlierPage {
    NSArray *pages = [self earlierPages];
    NSUInteger steps = 0;
    for (id item in pages.reverseObjectEnumerator) {
        steps += 1;
        NSString *place = BrowserPagePlace(BrowserHistoryItemURL(item));
        if ([place isEqualToString:BrowserPagePlace(left)] || [place isEqualToString:BrowserPagePlace(target)]) {
            continue;
        }
        BrowserDiagInfo(BrowserDiagCategoryUI, @"back", nil, [NSString stringWithFormat:@"bounced=1 steps=%lu host=%@", (unsigned long)steps, target.host ?: @"-"]);
        [self goToHistoryItem:item];
        return;
    }
    BrowserDiagInfo(BrowserDiagCategoryUI, @"back", nil, [NSString stringWithFormat:@"bounced=1 steps=0 host=%@", target.host ?: @"-"]);
    noEarlierPage();
}

- (void)noteUserClick {
    self.lastUserClickTime = CACurrentMediaTime();
    [self evaluateJavaScript:@"window.__tvClick&&window.__tvClick();1" completion:nil];
}

- (void)goForward {
    self.leaveCount += 1;
    SEL selector = NSSelectorFromString(@"goForward");
    if (self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector]) {
        ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
    }
}

- (NSString *)stringByEvaluatingJavaScriptFromString:(NSString *)script {
    if (script.length == 0 || self.runtimeWebView == nil) {
        return nil;
    }

    SEL selector = NSSelectorFromString(@"evaluateJavaScript:completionHandler:");
    if (![self.runtimeWebView respondsToSelector:selector]) {
        return nil;
    }

    if (sBrowserJavaScriptEvaluationDepth > 0) {
        return nil;
    }

    __block id evaluationResult = nil;
    __block NSError *evaluationError = nil;
    __block BOOL finished = NO;
    sBrowserJavaScriptEvaluationDepth += 1;
    ((void (*)(id, SEL, id, id))objc_msgSend)(self.runtimeWebView, selector, script, ^(id result, NSError *error) {
        evaluationResult = result;
        evaluationError = error;
        finished = YES;
    });
    BrowserPumpRunLoopUntilWithTimeout(&finished, kBrowserScriptPumpTimeout);
    sBrowserJavaScriptEvaluationDepth -= 1;

    if (evaluationError != nil) {
        return nil;
    }
    return BrowserStringFromJavaScriptResult(evaluationResult);
}

- (void)evaluateJavaScript:(NSString *)script completion:(void (^)(NSString *result, NSError *error))completion {
    SEL selector = NSSelectorFromString(@"evaluateJavaScript:completionHandler:");
    if (script.length == 0 || self.runtimeWebView == nil || ![self.runtimeWebView respondsToSelector:selector]) {
        if (completion != nil) {
            completion(nil, [NSError errorWithDomain:@"BrowserWebView" code:1 userInfo:@{NSLocalizedDescriptionKey: @"no web view"}]);
        }
        return;
    }
    // No run loop pumping: the answer comes back on the main queue whenever the page gives it.
    ((void (*)(id, SEL, id, id))objc_msgSend)(self.runtimeWebView, selector, script, ^(id result, NSError *error) {
        if (completion != nil) {
            completion(BrowserStringFromJavaScriptResult(result), error);
        }
    });
}

// YouTube's front page takes the web content process down within seconds when
// the page may use AVFoundation (diag log 1.3.4: deaths=1..12 on youtube.com
// and m.youtube.com, none with media off). Its videos play through the native
// extractor anyway, so for those hosts the page itself gets the media-off setup.
- (void)setPageMediaAllowed:(BOOL)allowed {
    id webViewObject = self.runtimeWebView;
    SEL configurationSelector = NSSelectorFromString(@"configuration");
    if (webViewObject == nil || ![webViewObject respondsToSelector:configurationSelector]) {
        return;
    }
    id configuration = ((id (*)(id, SEL))objc_msgSend)(webViewObject, configurationSelector);
    BrowserConfigurePrivateMediaPreferencesWanted(configuration, allowed && BrowserMediaPlaybackWanted());
}

- (void)setContentBlockingAllowed:(BOOL)allowed {
    if (allowed == self.contentRuleListInstalled) {
        return;
    }
    id configuration = BrowserObjectResultForGetter(self.runtimeWebView, @"configuration");
    if (allowed) {
        self.contentRuleListInstalled = BrowserInstallContentRuleList(configuration);
        return;
    }
    id controller = BrowserObjectResultForGetter(configuration, @"userContentController");
    SEL removeSelector = NSSelectorFromString(@"removeAllContentRuleLists");
    if ([controller respondsToSelector:removeSelector]) {
        ((void (*)(id, SEL))objc_msgSend)(controller, removeSelector);
        self.contentRuleListInstalled = NO;
    }
}

// The engine of tvOS 16.4 to 16.6 aborts on color-mix() with currentcolor in ::placeholder and in gradients
// (applyValueColor, computeStops: bad variant access). Without the feature the page takes its older colours.
- (void)setColorMixAllowed:(BOOL)allowed {
    id configuration = BrowserObjectResultForGetter(self.runtimeWebView, @"configuration");
    id preferences = BrowserObjectResultForGetter(configuration, @"preferences");
    for (NSArray<NSString *> *names in @[@[@"_features", @"_setEnabled:forFeature:"],
                                         @[@"_experimentalFeatures", @"_setEnabled:forExperimentalFeature:"]]) {
        SEL list = NSSelectorFromString(names[0]);
        SEL setter = NSSelectorFromString(names[1]);
        if (![[preferences class] respondsToSelector:list] || ![preferences respondsToSelector:setter]) {
            continue;
        }
        for (id feature in ((NSArray *(*)(id, SEL))objc_msgSend)([preferences class], list)) {
            if ([[feature valueForKey:@"key"] isEqual:@"CSSColorMixEnabled"]) {
                ((void (*)(id, SEL, BOOL, id))objc_msgSend)(preferences, setter, allowed, feature);
                return;
            }
        }
    }
}

- (void)pauseAllMediaPlayback {
    if (self.runtimeWebView == nil) {
        return;
    }

    // Prefer WebKit's internal media pause APIs when available.
    SEL pauseWithCompletionHandlerSelector = NSSelectorFromString(@"pauseAllMediaPlaybackWithCompletionHandler:");
    if ([self.runtimeWebView respondsToSelector:pauseWithCompletionHandlerSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, pauseWithCompletionHandlerSelector, nil);
    } else {
        SEL pauseSelector = NSSelectorFromString(@"pauseAllMediaPlayback:");
        if ([self.runtimeWebView respondsToSelector:pauseSelector]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, pauseSelector, nil);
        } else {
            SEL privatePauseSelector = NSSelectorFromString(@"_pauseAllMediaPlayback");
            if ([self.runtimeWebView respondsToSelector:privatePauseSelector]) {
                ((void (*)(id, SEL))objc_msgSend)(self.runtimeWebView, privatePauseSelector);
            }
        }
    }

    // JS fallback for page media elements and common iframe-based players.
    NSString *pauseScript =
        @"(function(){"
            "function safe(fn){ try { fn(); } catch (error) {} }"
            "var media = document.querySelectorAll('video,audio');"
            "for (var i = 0; i < media.length; i++) {"
                "var element = media[i];"
                "safe(function(){ element.pause(); });"
                "safe(function(){ element.autoplay = false; });"
                "safe(function(){ element.removeAttribute('autoplay'); });"
            "}"
            "var iframePlayers = document.querySelectorAll('iframe');"
            "for (var j = 0; j < iframePlayers.length; j++) {"
                "var frame = iframePlayers[j];"
                "var src = String(frame.src || '').toLowerCase();"
                "if (!src) { continue; }"
                "safe(function(){"
                    "if (src.indexOf('youtube.com') !== -1 || src.indexOf('youtube-nocookie.com') !== -1) {"
                        "frame.contentWindow.postMessage(JSON.stringify({event:'command',func:'pauseVideo',args:''}), '*');"
                    "}"
                "});"
                "safe(function(){"
                    "if (src.indexOf('vimeo.com') !== -1) {"
                        "frame.contentWindow.postMessage(JSON.stringify({method:'pause'}), '*');"
                    "}"
                "});"
            "}"
        "})();";
    [self stringByEvaluatingJavaScriptFromString:pauseScript];
}

- (NSString *)runtimeMediaPreferenceReport {
    if (self.runtimeWebView == nil) {
        return @"Runtime web view unavailable.";
    }

    NSArray<NSDictionary<NSString *, NSString *> *> *objectSelectors = @[
        @{@"label": @"WKWebView", @"selector": @""},
        @{@"label": @"Configuration", @"selector": @"configuration"},
        @{@"label": @"Configuration._preferences", @"selector": @"configuration._preferences"},
        @{@"label": @"Configuration.preferences", @"selector": @"configuration.preferences"},
        @{@"label": @"Configuration.defaultWebpagePreferences", @"selector": @"configuration.defaultWebpagePreferences"},
        @{@"label": @"Configuration.websiteDataStore", @"selector": @"configuration.websiteDataStore"},
        @{@"label": @"WKWebView._configuration", @"selector": @"_configuration"},
        @{@"label": @"WKWebView._page", @"selector": @"_page"},
    ];

    NSMutableDictionary<NSValue *, NSString *> *seenObjects = [NSMutableDictionary dictionary];
    NSMutableString *report = [NSMutableString string];

    for (NSDictionary<NSString *, NSString *> *entry in objectSelectors) {
        NSString *label = entry[@"label"] ?: @"Object";
        NSString *selectorPath = entry[@"selector"] ?: @"";
        id currentObject = self.runtimeWebView;

        if (selectorPath.length > 0) {
            NSArray<NSString *> *components = [selectorPath componentsSeparatedByString:@"."];
            for (NSString *component in components) {
                currentObject = BrowserObjectResultForGetter(currentObject, component);
                if (currentObject == nil) {
                    break;
                }
            }
        }

        if (currentObject == nil) {
            [report appendFormat:@"[%@] unavailable\n\n", label];
            continue;
        }

        NSValue *objectKey = [NSValue valueWithNonretainedObject:currentObject];
        NSString *previousLabel = seenObjects[objectKey];
        if (previousLabel != nil) {
            [report appendFormat:@"[%@] same object as %@ (%@)\n\n", label, previousLabel, NSStringFromClass([currentObject class])];
            continue;
        }
        seenObjects[objectKey] = label;

        NSArray<NSString *> *selectorNames = BrowserFilteredSelectorNamesForClass([currentObject class]);
        NSMutableArray<NSString *> *booleanLines = [NSMutableArray array];
        for (NSString *selectorName in selectorNames) {
            NSString *getterName = nil;
            if ([selectorName hasPrefix:@"set"] && [selectorName hasSuffix:@":"]) {
                getterName = BrowserGetterNameFromSetterName(selectorName);
            } else {
                getterName = selectorName;
            }

            NSString *valueDescription = BrowserBooleanValueDescriptionForObjectAndSelector(currentObject, getterName);
            if (valueDescription != nil) {
                [booleanLines addObject:[NSString stringWithFormat:@"%@ = %@", getterName, valueDescription]];
            }
        }

        [report appendFormat:@"[%@] %@\n", label, NSStringFromClass([currentObject class])];
        if (booleanLines.count > 0) {
            [report appendString:@"Boolean getters:\n"];
            for (NSString *line in booleanLines) {
                [report appendFormat:@"- %@\n", line];
            }
        } else {
            [report appendString:@"Boolean getters:\n- none resolved\n"];
        }

        [report appendString:@"Matching selectors:\n"];
        if (selectorNames.count == 0) {
            [report appendString:@"- none\n\n"];
            continue;
        }

        for (NSString *selectorName in selectorNames) {
            [report appendFormat:@"- %@\n", selectorName];
        }

        if ([label isEqualToString:@"Configuration.preferences"]) {
            NSArray<NSDictionary<NSString *, NSString *> *> *featureEntries = BrowserFeatureEntriesForPreferences(currentObject);
            [report appendString:@"Feature entries:\n"];
            if (featureEntries.count == 0) {
                [report appendString:@"- none\n"];
            } else {
                for (NSDictionary<NSString *, NSString *> *featureEntry in featureEntries) {
                    NSString *featureSource = featureEntry[@"source"] ?: @"features";
                    NSString *featureName = featureEntry[@"name"] ?: @"Unknown";
                    NSString *featureEnabled = featureEntry[@"enabled"] ?: @"unknown";
                    NSString *featureKey = featureEntry[@"key"];
                    if (featureKey.length > 0) {
                        [report appendFormat:@"- [%@] %@ (%@) = %@\n", featureSource, featureName, featureKey, featureEnabled];
                    } else {
                        [report appendFormat:@"- [%@] %@ = %@\n", featureSource, featureName, featureEnabled];
                    }
                }
            }
        }
        [report appendString:@"\n"];
    }

    return BrowserPreviewString(report, 24000);
}

- (void)installYouTubeRequestCaptureHook {
    [self stringByEvaluatingJavaScriptFromString:BrowserYouTubeRequestCaptureScript()];
}

- (void)setUserAgent:(NSString *)userAgent {
    _userAgent = [userAgent copy];
    SEL selector = NSSelectorFromString(@"setCustomUserAgent:");
    if (self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, selector, _userAgent);
    }
}

- (void)setScalesPageToFit:(BOOL)scalesPageToFit {
    _scalesPageToFit = scalesPageToFit;
    [self applyPageScalingIfNeeded];
}

// How a page is made bigger on tvOS (diag 1.4.1: Page Zoom 150 % had no visible effect).
//   1. _setViewScale: - what Safari on iPhone/iPad uses for its page zoom: the page lays out for a narrower
//      window (1920 / scale) and is then drawn at full width, so text, pictures and layout all grow.
//   2. setPageZoom:   - public API, works like CSS zoom on the Mac; on iOS-family WebKit it may do nothing.
//   3. CSS zoom on <html> as the last resort.
// After applying, window.innerWidth is read back; if it did not change as expected the method is marked as
// not working for this run and the next one is used. Every result is one line in the log (category UI).
typedef NS_ENUM(NSInteger, BrowserZoomMethod) {
    BrowserZoomMethodViewScale = 0,
    BrowserZoomMethodPageZoom = 1,
    BrowserZoomMethodCSS = 2,
};
static BrowserZoomMethod sBrowserZoomMethod = BrowserZoomMethodViewScale;
/// A method that has worked once is kept; one that fails is dropped only after it failed on two different
/// pages without a fixed viewport (a <meta name=viewport content="width=1190"> page keeps its width at any
/// zoom and would otherwise look like a failure).
static BOOL sBrowserZoomMethodConfirmed = NO;
static NSInteger sBrowserZoomMethodFailures = 0;
static NSString *sBrowserZoomLastFailedHost = nil;

static NSString *BrowserZoomMethodName(BrowserZoomMethod method) {
    switch (method) {
        case BrowserZoomMethodViewScale: return @"viewScale";
        case BrowserZoomMethodPageZoom: return @"pageZoom";
        case BrowserZoomMethodCSS: return @"css";
    }
    return @"?";
}

- (CGFloat)targetZoom {
    CGFloat base = [BrowserWebView pageZoomPercent] / 100.0;
    if (self.fitZoom > 0.0 && [BrowserWebView fitsPageWidth]) {
        CGFloat zoom = MIN(2.0, MAX(base, self.fitZoom));
        return self.zoomLimit > 0.0 ? MIN(zoom, self.zoomLimit) : zoom;
    }
    return base;
}

- (void)setZoom:(CGFloat)zoom method:(BrowserZoomMethod)method {
    id webView = self.runtimeWebView;
    SEL viewScaleSelector = NSSelectorFromString(@"_setViewScale:");
    SEL pageZoomSelector = NSSelectorFromString(@"setPageZoom:");
    BOOL hasViewScale = [webView respondsToSelector:viewScaleSelector];
    BOOL hasPageZoom = [webView respondsToSelector:pageZoomSelector];
    // Only one method at a time, the others back at 1, so they never multiply.
    if (hasViewScale) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(webView, viewScaleSelector, method == BrowserZoomMethodViewScale ? zoom : 1.0);
    }
    if (hasPageZoom) {
        ((void (*)(id, SEL, double))objc_msgSend)(webView, pageZoomSelector, method == BrowserZoomMethodPageZoom ? zoom : 1.0);
    }
    if (method == BrowserZoomMethodCSS || [self.appliedZoomMethod isEqualToString:BrowserZoomMethodName(BrowserZoomMethodCSS)]) {
        NSString *value = (method == BrowserZoomMethodCSS && zoom != 1.0) ? [NSString stringWithFormat:@"%0.4f", zoom] : @"";
        [self evaluateJavaScript:[NSString stringWithFormat:@"document.documentElement.style.zoom='%@';", value] completion:nil];
    }
    if ((method == BrowserZoomMethodViewScale && !hasViewScale) || (method == BrowserZoomMethodPageZoom && !hasPageZoom)) {
        BrowserDiagWarn(BrowserDiagCategoryUI, @"page zoom", nil,
                        [NSString stringWithFormat:@"%@ not available on this WebKit", BrowserZoomMethodName(method)]);
    }
    self.appliedZoom = zoom;
    self.appliedZoomMethod = BrowserZoomMethodName(method);
    if (method == BrowserZoomMethodViewScale && hasViewScale && zoom > 0.0) {
        // Expected width right away, so the pointer maps correctly before the check below answers.
        self.cachedLayoutWidth = CGRectGetWidth(self.scrollView.bounds) / zoom;
    }
}

- (void)refreshCachedLayoutWidth {
    [self evaluateJavaScript:@"String(window.innerWidth)" completion:^(NSString *result, NSError *error) {
        if (error == nil && result.doubleValue > 0.0) {
            self.cachedLayoutWidth = result.doubleValue;
        }
    }];
}

- (void)applyPageScalingIfNeeded {
    if (self.runtimeWebView == nil) {
        return;
    }

    UIScrollView *scrollView = [self scrollView];
    if (scrollView == nil || CGRectIsEmpty(scrollView.bounds)) {
        return;
    }

    if (self.scalesPageToFit) {
        // "Scale Pages to Fit" shrinks pages wider than the screen (CSS-zoom style, never above 100 %).
        CGFloat zoomValue = 1.0;
        CGFloat contentWidth = scrollView.contentSize.width;
        CGFloat boundsWidth = CGRectGetWidth(scrollView.bounds);
        if (contentWidth > 1.0 && boundsWidth > 1.0) {
            zoomValue = MIN(1.0, MAX(0.25, boundsWidth / contentWidth));
        }
        [self setZoom:zoomValue method:BrowserZoomMethodPageZoom];
        return;
    }

    CGFloat target = [self targetZoom];
    if (fabs(target - self.appliedZoom) < 0.005 && [self.appliedZoomMethod isEqualToString:BrowserZoomMethodName(sBrowserZoomMethod)]) {
        return;
    }
    [self setZoom:target method:sBrowserZoomMethod];
    [self verifyZoom:target method:sBrowserZoomMethod generation:self.zoomGeneration attempt:1];
}

/// Reads window.innerWidth back; a method that does not change it is dropped for the rest of the run.
- (void)verifyZoom:(CGFloat)zoom method:(BrowserZoomMethod)method generation:(NSUInteger)generation attempt:(NSInteger)attempt {
    __weak typeof(self) weakSelf = self;
    NSTimeInterval delay = attempt == 1 ? 0.5 : 1.5;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil || self.runtimeWebView == nil) {
            return;
        }
        CGFloat boundsWidth = CGRectGetWidth(self.scrollView.bounds);
        NSString *script = @"JSON.stringify({w:window.innerWidth,"
                            "vp:((document.querySelector('meta[name=viewport]')||{}).content||'')})";
        [self evaluateJavaScript:script completion:^(NSString *result, NSError *error) {
            if (error != nil || result.length == 0 || generation != self.zoomGeneration || fabs(self.appliedZoom - zoom) > 0.005) {
                return;
            }
            id parsed = [NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            NSDictionary *answer = [parsed isKindOfClass:[NSDictionary class]] ? parsed : @{};
            CGFloat layoutWidth = [answer[@"w"] doubleValue];
            if (layoutWidth <= 0.0) {
                return;
            }
            self.cachedLayoutWidth = layoutWidth;
            NSString *viewport = [answer[@"vp"] isKindOfClass:[NSString class]] ? [answer[@"vp"] lowercaseString] : @"";
            NSRange widthRange = [viewport rangeOfString:@"width="];
            BOOL fixedViewport = widthRange.location != NSNotFound &&
                ![[viewport substringFromIndex:widthRange.location] hasPrefix:@"width=device-width"];
            CGFloat expected = boundsWidth / zoom;
            BOOL worked = zoom == 1.0 || fabs(layoutWidth - expected) <= expected * 0.08;
            NSString *detail = [NSString stringWithFormat:@"applied=%.0f%% via=%@ layoutWidth=%.0f expected=%.0f screen=%.0f %@",
                                zoom * 100.0, BrowserZoomMethodName(method), layoutWidth, expected, boundsWidth, worked ? @"ok" : @"NO EFFECT"];
            if (worked) {
                if (method == sBrowserZoomMethod) {
                    sBrowserZoomMethodConfirmed = YES;
                }
                BrowserDiagInfo(BrowserDiagCategoryUI, @"page zoom", nil, detail);
                return;
            }
            if (fixedViewport) {
                BrowserDiagInfo(BrowserDiagCategoryUI, @"page zoom", nil,
                                [detail stringByAppendingFormat:@" (page fixes its width: viewport \"%@\"; not counted)", viewport]);
                return;
            }
            if (attempt == 1) {
                // The relayout may simply not be done yet; look once more before giving the method up.
                [self verifyZoom:zoom method:method generation:generation attempt:2];
                return;
            }
            BrowserDiagWarn(BrowserDiagCategoryUI, @"page zoom", nil, detail);
            NSString *host = self.request.URL.host ?: @"?";
            if (method != sBrowserZoomMethod || sBrowserZoomMethodConfirmed || [host isEqualToString:sBrowserZoomLastFailedHost]) {
                return;
            }
            sBrowserZoomLastFailedHost = host;
            sBrowserZoomMethodFailures += 1;
            if (sBrowserZoomMethodFailures < 2) {
                BrowserDiagInfo(BrowserDiagCategoryUI, @"page zoom", nil, @"first miss for this method; changing only after a second page also misses");
                return;
            }
            sBrowserZoomMethodFailures = 0;
            sBrowserZoomLastFailedHost = nil;
            if (method < BrowserZoomMethodCSS) {
                sBrowserZoomMethod = (BrowserZoomMethod)(method + 1);
                self.appliedZoom = 0.0;
                [self applyPageScalingIfNeeded];
            }
        }];
    });
}

// "Fit Page Width": many sites lay their text out in a fixed column (Naver news ~1300 px, Naver blog ~700 px).
// On a 1920-wide layout that column fills a third to two thirds of the TV. The column is measured from the
// text blocks on the first screens (same-origin frames included, so the blog's inner frame counts) and the page
// is zoomed so the column takes ~88 % of the width. Pages that already fill the width get the Page Zoom setting.
static NSString * const kBrowserMeasureContentScript =
    @"(function(){"
    "var W=window.innerWidth,H=window.innerHeight,ls=[],rs=[],n=0;"
    "function scan(doc,ox,oy,depth){"
      "if(!doc||depth>2){return;}"
      "var els=doc.querySelectorAll('p,h1,h2,h3,h4,li,img,video,article,table,figure,pre,blockquote,td');"
      "for(var i=0;i<els.length&&i<800;i++){"
        "var r=els[i].getBoundingClientRect();"
        "var x=r.left+ox,y=r.top+oy;"
        "if(r.width<60||r.height<8||y>H*3||y+r.height<0||r.width>W*0.98){continue;}"
        "ls.push(x);rs.push(x+r.width);n++;"
      "}"
      "var frames=doc.querySelectorAll('iframe');"
      "for(var j=0;j<frames.length;j++){"
        "var fr=frames[j].getBoundingClientRect();"
        "if(fr.width<W*0.3||fr.height<H*0.3){continue;}"
        "try{scan(frames[j].contentDocument,ox+fr.left,oy+fr.top,depth+1);}catch(e){}"
      "}"
    "}"
    "scan(document,0,0,0);"
    "if(n<5){return JSON.stringify({W:W,n:n});}"
    "ls.sort(function(a,b){return a-b;});rs.sort(function(a,b){return a-b;});"
    "var l=ls[Math.floor(n*0.1)],r=rs[Math.min(n-1,Math.floor(n*0.9))];"
    "return JSON.stringify({W:W,n:n,l:Math.round(l),r:Math.round(r)});"
    "})()";

- (void)measurePageForFitAfterDelay:(NSTimeInterval)delay {
    [self measurePageForFitAfterDelay:delay retriesLeft:2];
}

- (void)measurePageForFitAfterDelay:(NSTimeInterval)delay retriesLeft:(NSInteger)retriesLeft {
    if (![BrowserWebView fitsPageWidth] || self.scalesPageToFit || self.runtimeWebView == nil) {
        return;
    }
    NSUInteger generation = self.zoomGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil || generation != self.zoomGeneration) {
            return;
        }
        [self evaluateJavaScript:kBrowserMeasureContentScript completion:^(NSString *result, NSError *error) {
            if (generation != self.zoomGeneration) {
                return;
            }
            NSString *host = self.request.URL.host ?: @"?";
            if (error != nil || result.length == 0) {
                BrowserDiagWarn(BrowserDiagCategoryUI, @"fit page width", nil,
                                [NSString stringWithFormat:@"%@ measure failed %@", host, error.localizedDescription ?: @"empty"]);
                return;
            }
            id parsed = [NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            NSDictionary *m = [parsed isKindOfClass:[NSDictionary class]] ? parsed : @{};
            CGFloat layoutWidth = [m[@"W"] doubleValue];
            NSInteger count = [m[@"n"] integerValue];
            if (layoutWidth > 0.0) {
                self.cachedLayoutWidth = layoutWidth;
            }
            if (layoutWidth < 100.0 || count < 5 || m[@"l"] == nil || m[@"r"] == nil) {
                // Pages that fill in after load (the Naver blog post sits in a frame that loads late) get
                // two more looks, 1.5 s apart.
                BrowserDiagInfo(BrowserDiagCategoryUI, @"fit page width", nil,
                                [NSString stringWithFormat:@"%@ too few blocks (n=%ld); %@", host, (long)count,
                                 retriesLeft > 0 ? @"measuring again in 1.5 s" : [NSString stringWithFormat:@"zoom stays %.0f%%", self.appliedZoom * 100.0]]);
                if (retriesLeft > 0) {
                    [self measurePageForFitAfterDelay:1.5 retriesLeft:retriesLeft - 1];
                }
                return;
            }
            CGFloat columnWidth = MAX(1.0, [m[@"r"] doubleValue] - [m[@"l"] doubleValue]);
            CGFloat screenWidth = CGRectGetWidth(self.scrollView.bounds);
            CGFloat ratio = columnWidth / layoutWidth;
            CGFloat current = self.appliedZoom > 0.0 ? self.appliedZoom : 1.0;
            CGFloat newFit;
            NSString *decision;
            if (ratio >= 0.95) {
                // Fills the width at any size, so any zoom fits it. Dropping back to the Page Zoom setting
                // (diag 1.4.2: "at 140% -> 100% (page fills the width)" on Naver cafe and news lists) left
                // exactly those pages small. The zoom in use is kept, up to 140 %, never below the setting.
                CGFloat base = [BrowserWebView pageZoomPercent] / 100.0;
                newFit = MAX(base, MIN(current, 1.4));
                decision = @"page fills the width: zoom kept";
            } else {
                // A narrow column (sign-in form, search results) zoomed to 200 % drops the layout to 960 px and
                // the site switches to its tablet layout: those stop at 160 %.
                CGFloat maxFit = columnWidth < 800.0 ? 1.6 : 2.0;
                newFit = MIN(maxFit, 0.88 * screenWidth / columnWidth);
                if (self.fitZoom > 0.0 && fabs(newFit - self.fitZoom) / self.fitZoom < 0.12) {
                    newFit = self.fitZoom;  // close enough: no relayout
                    decision = @"keep";
                } else {
                    decision = @"fit";
                }
            }
            // Within one page the zoom only grows: a page that reflows after being zoomed (and then measures
            // as filling the width) must not shrink back while it is being read.
            if (self.fitGeneration == generation && self.fitZoom > 0.0 && newFit < self.fitZoom) {
                newFit = self.fitZoom;
                decision = [decision stringByAppendingString:@"; no shrink on the same page"];
            }
            self.fitGeneration = generation;
            self.fitZoom = newFit;
            CGFloat target = [self targetZoom];
            BrowserDiagInfo(BrowserDiagCategoryUI, @"fit page width", nil,
                            [NSString stringWithFormat:@"%@ column=%.0f of %.0f (%.0f%%, n=%ld) at %.0f%% -> %.0f%% (%@)",
                             host, columnWidth, layoutWidth, ratio * 100.0, (long)count, current * 100.0, target * 100.0, decision]);
            [self applyPageScalingIfNeeded];
            [self limitZoomToPageWidthForGeneration:generation];
        }];
    });
}

// Zoomed, some desktop pages get a window narrower than their fixed minimum width, and their right edge ends up
// off the screen (19 of 250 sites in the survey). A small overflow is taken back from the zoom. A large one is
// left: such pages are wider than the screen by design, and fitting them would make the text tiny.
- (void)limitZoomToPageWidthForGeneration:(NSUInteger)generation {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil || generation != self.zoomGeneration || ![BrowserWebView fitsPageWidth]) {
            return;
        }
        NSString *script = @"(function(){var d=document.documentElement;return d?window.innerWidth+' '+d.scrollWidth:'';})()";
        [self evaluateJavaScript:script completion:^(NSString *result, NSError *error) {
            NSArray<NSString *> *parts = [result componentsSeparatedByString:@" "];
            if (error != nil || parts.count != 2 || generation != self.zoomGeneration || parts[0].doubleValue < 100.0) {
                return;
            }
            CGFloat overflow = parts[1].doubleValue / parts[0].doubleValue;
            CGFloat current = self.appliedZoom > 0.0 ? self.appliedZoom : 1.0;
            if (overflow < 1.01 || overflow > 1.15 || current <= 1.0) {
                return;
            }
            self.zoomLimit = MAX(1.0, floor(current / overflow * 100.0) / 100.0);
            self.zoomLimitHost = self.request.URL.host;
            BrowserDiagInfo(BrowserDiagCategoryUI, @"fit page width", nil,
                            [NSString stringWithFormat:@"%@ page=%.0f window=%.0f at %.0f%% -> at most %.0f%% (right edge was cut off)",
                             self.zoomLimitHost ?: @"?", parts[1].doubleValue, parts[0].doubleValue, current * 100.0, self.zoomLimit * 100.0]);
            [self applyPageScalingIfNeeded];
        }];
    });
}

#pragma mark - Media process

// Drawing and media run in a process of their own. When it dies the page may stay alive but blank, and WebKit
// tells nobody. Its number changing twice within a minute of a page load is that case.
- (void)watchMediaProcessForGeneration:(NSUInteger)generation secondsLeft:(NSInteger)secondsLeft {
    SEL selector = NSSelectorFromString(@"_gpuProcessIdentifier");
    if (generation != self.zoomGeneration || secondsLeft <= 0 || ![self.runtimeWebView respondsToSelector:selector]) {
        return;
    }
    pid_t identifier = ((pid_t (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
    if (identifier > 0) {
        if (self.mediaProcessIdentifier > 0 && identifier != self.mediaProcessIdentifier) {
            self.mediaProcessChanges += 1;
            [[BrowserDiagnosticsLog sharedLog] noteKeyEvent:@"media-pid" detail:[NSString stringWithFormat:@"nav=%lu %d -> %d", (unsigned long)self.navigationNumber, self.mediaProcessIdentifier, identifier]];
        }
        self.mediaProcessIdentifier = identifier;
    }
    if (self.mediaProcessChanges >= 2) {
        self.mediaProcessChanges = 0;
        if ([self.delegate respondsToSelector:@selector(browserWebViewMediaProcessKeepsDying:)]) {
            [self.delegate browserWebViewMediaProcessKeepsDying:self];
        }
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf watchMediaProcessForGeneration:generation secondsLeft:secondsLeft - 1];
    });
}

- (void)webView:(id)webView didStartProvisionalNavigation:(id)navigation {
    if (navigation != nil && navigation == self.askedNavigation) {
        self.askedStarted = YES;
    }
    if (navigation != nil && navigation != self.pendingNavigation) {
        self.pendingNavigation = navigation;  // the page's own doing: a link, a form, a script
        self.navigationNumber += 1;
    }
    self.loading = YES;
    if ([self.delegate respondsToSelector:@selector(webViewDidStartLoad:)]) {
        [self.delegate webViewDidStartLoad:self];
    }
}

- (void)webView:(id)webView didCommitNavigation:(id)navigation {
    (void)webView;
    if (navigation == self.pendingNavigation) {
        self.pendingNavigation = nil;
    }
    self.committedNavigation = navigation;
    self.lastCommitTime = CACurrentMediaTime();
    NSInteger process = self.webProcessIdentifier;
    [[BrowserDiagnosticsLog sharedLog] noteKeyEvent:@"commit" detail:[NSString stringWithFormat:@"nav=%lu web=%ld%@", (unsigned long)self.navigationNumber, (long)process,
        self.loggedWebProcessIdentifier > 0 && process != self.loggedWebProcessIdentifier ? @" (new process)" : @""]];
    self.loggedWebProcessIdentifier = process;
    self.zoomGeneration += 1;
    NSString *host = [self currentURL].host;
    if (self.zoomLimit > 0.0 && ![host isEqualToString:self.zoomLimitHost]) {
        self.zoomLimit = 0.0;
        self.zoomLimitHost = nil;
    }
    self.pageAlertCount = 0;
    self.pageAlertsSilenced = NO;
    self.mediaProcessChanges = 0;
    [self watchMediaProcessForGeneration:self.zoomGeneration secondsLeft:60];
    [self refreshCachedLayoutWidth];
    // A new page: forget the streams of the previous one.
    [self.mediaStreams removeAllObjects];
    if ([self.delegate respondsToSelector:@selector(webViewDidCommitNavigation:)]) {
        [self.delegate webViewDidCommitNavigation:self];
    }
}

- (void)webView:(id)webView didFinishNavigation:(id)navigation {
    self.loading = NO;
    self.lastTitle = [self title];
    self.lastRequest = [self request];
    [self installYouTubeRequestCaptureHook];
    [self applyPageScalingIfNeeded];
    [self refreshCachedLayoutWidth];
    [self measurePageForFitAfterDelay:0.8];
    if ([self.delegate respondsToSelector:@selector(webViewDidFinishLoad:)]) {
        [self.delegate webViewDidFinishLoad:self];
    }
}

- (void)reportFailure:(NSError *)error isCurrent:(BOOL)isCurrent {
    if (isCurrent) {
        self.loading = NO;
        self.failureCount += 1;
    }
    if ([self.delegate respondsToSelector:@selector(webView:didFailLoadWithError:isCurrent:)]) {
        [self.delegate webView:self didFailLoadWithError:error isCurrent:isCurrent];
    }
}

- (void)webView:(id)webView didFailNavigation:(id)navigation withError:(NSError *)error {
    [self reportFailure:error isCurrent:self.pendingNavigation == nil && (navigation == nil || navigation == self.committedNavigation)];
}

- (void)webView:(id)webView didFailProvisionalNavigation:(id)navigation withError:(NSError *)error {
    BOOL isCurrent = navigation == nil || self.pendingNavigation == nil || navigation == self.pendingNavigation;
    if (isCurrent) {
        self.pendingNavigation = nil;
    }
    if (navigation != nil && navigation == self.askedNavigation && error.code == NSURLErrorCancelled) {
        self.askedCancelledTime = CACurrentMediaTime();
    }
    [self reportFailure:error isCurrent:isCurrent];
}

- (void)webViewWebContentProcessDidTerminate:(id)webView {
    (void)webView;
    self.loading = NO;
    self.webContentTerminationCount += 1;
    if ([self.delegate respondsToSelector:@selector(browserWebViewWebContentProcessDidTerminate:)]) {
        [self.delegate browserWebViewWebContentProcessDidTerminate:self];
    }
}

- (NSURLRequest *)requestFromNavigationAction:(id)navigationAction {
    if (navigationAction == nil) {
        return nil;
    }
    SEL requestSelector = NSSelectorFromString(@"request");
    if (![navigationAction respondsToSelector:requestSelector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(navigationAction, requestSelector);
}

- (NSInteger)navigationTypeFromNavigationAction:(id)navigationAction {
    if (navigationAction == nil) {
        return 0;
    }
    SEL navigationTypeSelector = NSSelectorFromString(@"navigationType");
    if (![navigationAction respondsToSelector:navigationTypeSelector]) {
        return 0;
    }
    return ((NSInteger (*)(id, SEL))objc_msgSend)(navigationAction, navigationTypeSelector);
}

- (void)webView:(id)webView decidePolicyForNavigationAction:(id)navigationAction decisionHandler:(void (^)(NSInteger policy))decisionHandler {
    NSURLRequest *request = [self requestFromNavigationAction:navigationAction];
    NSInteger navigationType = [self navigationTypeFromNavigationAction:navigationAction];
    BOOL isMainFrameRequest = YES;

    // Links to apps (intent://, kakaotalk://, tel:, itms-apps: …) cannot open on the TV; letting them through
    // only produced a "Could Not Load Webpage" box. Cancelled quietly and logged.
    NSString *scheme = request.URL.scheme.lowercaseString;
    if (scheme.length > 0 && ![@[@"http", @"https", @"about", @"blob", @"data", @"javascript"] containsObject:scheme]) {
        BrowserDiagWarn(BrowserDiagCategoryNetwork, @"scheme-block", nil,
                        [NSString stringWithFormat:@"blocked scheme=%@ len=%lu", scheme, (unsigned long)request.URL.absoluteString.length]);
        if (decisionHandler != nil) {
            decisionHandler(0);
        }
        return;
    }

    SEL targetFrameSelector = NSSelectorFromString(@"targetFrame");
    if ([navigationAction respondsToSelector:targetFrameSelector]) {
        id targetFrame = ((id (*)(id, SEL))objc_msgSend)(navigationAction, targetFrameSelector);
        if (targetFrame == nil) {
            isMainFrameRequest = NO;  // a new window: not this tab's page
        }
        SEL mainFrameSelector = NSSelectorFromString(@"isMainFrame");
        if (targetFrame != nil && [targetFrame respondsToSelector:mainFrameSelector]) {
            isMainFrameRequest = ((BOOL (*)(id, SEL))objc_msgSend)(targetFrame, mainFrameSelector);
        }
    }

    id navigation = isMainFrameRequest ? BrowserObjectResultForGetter(navigationAction, @"_mainFrameNavigation") : nil;
    if ([self isLeftPageOverridingAskedLoad:navigation]) {
        BrowserDiagInfo(BrowserDiagCategoryNetwork, @"left-page-load", nil,
                        [NSString stringWithFormat:@"ignored nav=%lu type=%ld host=%@", (unsigned long)self.navigationNumber, (long)navigationType, request.URL.host ?: @"-"]);
        if (decisionHandler != nil) {
            decisionHandler(0);
        }
        [self askAgainIfAskedLoadWasLost];
        return;
    }

    if ([self isLeftPageFollowingCancelledAsk:navigation]) {
        NSURLRequest *asked = self.askedRequest;
        self.askedAgainCount += 1;
        BrowserDiagInfo(BrowserDiagCategoryNetwork, @"left-page-load", nil,
                        [NSString stringWithFormat:@"ignored, asked again=%lu type=%ld host=%@", (unsigned long)self.askedAgainCount, (long)navigationType, request.URL.host ?: @"-"]);
        if (decisionHandler != nil) {
            decisionHandler(0);
        }
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf.askedRequest == asked) {
                [weakSelf startLoadOfRequest:asked];
            }
        });
        return;
    }

    BOOL shouldAllow = YES;
    if ([self.delegate respondsToSelector:@selector(webView:shouldStartLoadWithRequest:navigationType:)]) {
        shouldAllow = [self.delegate webView:self shouldStartLoadWithRequest:request navigationType:navigationType];
    }
    if (!shouldAllow && navigation != nil && navigation == self.askedNavigation) {
        self.askedNavigation = nil;  // refused before it began: WebKit reports no failure for it
    }

    if (shouldAllow && isMainFrameRequest && request != nil) {
        self.lastRequest = request;
    }

    if (decisionHandler != nil) {
        decisionHandler(shouldAllow ? 1 : 0);
    }
}

- (id)webView:(id)webView
createWebViewWithConfiguration:(id)configuration
forNavigationAction:(id)navigationAction
windowFeatures:(id)windowFeatures {
    (void)webView;
    (void)windowFeatures;

    NSURLRequest *request = [self requestFromNavigationAction:navigationAction];
    NSInteger navigationType = [self navigationTypeFromNavigationAction:navigationAction];

    if ([[BrowserContentBlockerController sharedController] blocksHost:request.URL.host]) {
        BrowserDiagInfo(BrowserDiagCategoryLifecycle, @"popup-open", nil, [NSString stringWithFormat:@"made=0 advert host=%@", request.URL.host]);
        return nil;
    }

    // A real pop-up keeps window.opener: sign-in (Google, Kakao, Apple) and payment windows send their result
    // back to the page that opened them. Before, the address went to an unrelated new tab and the link was lost.
    if (configuration != nil && [self.delegate respondsToSelector:@selector(webView:createPopupWebViewWithConfiguration:request:)]) {
        id popup = [self.delegate webView:self createPopupWebViewWithConfiguration:configuration request:request];
        id popupRuntime = [popup isKindOfClass:[BrowserWebView class]] ? ((BrowserWebView *)popup).runtimeWebView : nil;
        BrowserDiagInfo(BrowserDiagCategoryLifecycle, @"popup-open", nil,
                        [NSString stringWithFormat:@"navType=%ld made=%d host=%@", (long)navigationType, popupRuntime != nil, request.URL.host ?: @"-"]);
        if (popupRuntime != nil) {
            return popupRuntime;
        }
    }

    BOOL delegateHandlesNewTabRequests = [self.delegate respondsToSelector:@selector(webView:shouldCreateNewTabWithRequest:navigationType:)];
    BOOL handledInTab = NO;
    if (delegateHandlesNewTabRequests) {
        handledInTab = [self.delegate webView:self shouldCreateNewTabWithRequest:request navigationType:navigationType];
    }

    if (!delegateHandlesNewTabRequests && !handledInTab && request != nil) {
        BOOL shouldAllow = YES;
        if ([self.delegate respondsToSelector:@selector(webView:shouldStartLoadWithRequest:navigationType:)]) {
            shouldAllow = [self.delegate webView:self shouldStartLoadWithRequest:request navigationType:navigationType];
        }
        if (shouldAllow) {
            [self loadRequest:request];
        }
    }

    return nil;
}

- (void)webViewDidClose:(id)webView {
    (void)webView;
    BrowserDiagInfo(BrowserDiagCategoryLifecycle, @"popup-close", nil, @"window.close closed=1");
    if ([self.delegate respondsToSelector:@selector(browserWebViewDidRequestClose:)]) {
        [self.delegate browserWebViewDidRequestClose:self];
    }
}

#pragma mark - Page dialogs, sign-in, responses

- (UIViewController *)browserPresentingViewController {
    UIViewController *vc = self.window.rootViewController;
    while (vc.presentedViewController != nil && !vc.presentedViewController.isBeingDismissed) {
        vc = vc.presentedViewController;
    }
    return (vc.view.window != nil && !vc.isBeingDismissed) ? vc : nil;
}

// alert / confirm / prompt. Before none existed: alert() never showed and confirm() was always "cancel", so
// delete / send / pay confirmations did nothing. The handler is called exactly once on every path.
- (void)webView:(id)webView runJavaScriptAlertPanelWithMessage:(NSString *)message initiatedByFrame:(id)frame completionHandler:(void (^)(void))completionHandler {
    (void)webView; (void)frame;
    __block BOOL done = NO;
    void (^finish)(void) = ^{
        if (done) { return; }
        done = YES;
        if (completionHandler) { completionHandler(); }
    };
    BrowserDiagInfo(BrowserDiagCategoryUI, @"js-alert", nil, [NSString stringWithFormat:@"len=%lu silenced=%d", (unsigned long)message.length, self.pageAlertsSilenced]);
    if (self.pageAlertsSilenced) {
        finish();
        return;
    }
    self.pageAlertCount += 1;
    UIViewController *presenter = [self browserPresentingViewController];
    if (presenter == nil) {
        finish();
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:message ?: @"" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"OK") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) { finish(); }]];
    if (self.pageAlertCount > 3) {
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"No More Messages From This Page") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
            weakSelf.pageAlertsSilenced = YES;
            finish();
        }]];
    }
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)webView:(id)webView runJavaScriptConfirmPanelWithMessage:(NSString *)message initiatedByFrame:(id)frame completionHandler:(void (^)(BOOL))completionHandler {
    (void)webView; (void)frame;
    __block BOOL done = NO;
    void (^finish)(BOOL) = ^(BOOL ok) {
        if (done) { return; }
        done = YES;
        BrowserDiagInfo(BrowserDiagCategoryUI, @"js-confirm", nil, [NSString stringWithFormat:@"answer=%d", ok]);
        if (completionHandler) { completionHandler(ok); }
    };
    UIViewController *presenter = [self browserPresentingViewController];
    if (presenter == nil) {
        finish(NO);
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:message ?: @"" preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *a) { finish(NO); }]];
    [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"OK") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) { finish(YES); }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

- (void)webView:(id)webView runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt defaultText:(NSString *)defaultText initiatedByFrame:(id)frame completionHandler:(void (^)(NSString *))completionHandler {
    (void)webView; (void)frame;
    __block BOOL done = NO;
    void (^finish)(NSString *) = ^(NSString *value) {
        if (done) { return; }
        done = YES;
        BrowserDiagInfo(BrowserDiagCategoryUI, @"js-prompt", nil, [NSString stringWithFormat:@"answered=%d len=%lu", value != nil, (unsigned long)value.length]);
        if (completionHandler) { completionHandler(value); }
    };
    UIViewController *presenter = [self browserPresentingViewController];
    if (presenter == nil) {
        finish(nil);
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:prompt ?: @"" preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) { field.text = defaultText ?: @""; }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *a) { finish(nil); }]];
    [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"OK") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        finish(weakAlert.textFields.firstObject.text ?: @"");
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

// Server sign-in (HTTP Basic/Digest: routers, NAS, printers). Before, these pages stopped at 401.
// Dispositions: 0 use credential, 1 default handling, 2 cancel.
- (void)webView:(id)webView didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge completionHandler:(void (^)(NSInteger, NSURLCredential *))completionHandler {
    (void)webView;
    NSString *method = challenge.protectionSpace.authenticationMethod;
    BOOL isPasswordAuth = [method isEqualToString:NSURLAuthenticationMethodHTTPBasic] || [method isEqualToString:NSURLAuthenticationMethodHTTPDigest];
    // Every secure connection asks here once for its certificate; those lines were 65 % of the log.
    if (isPasswordAuth || challenge.previousFailureCount > 0) {
        BrowserDiagInfo(BrowserDiagCategoryNetwork, @"auth-challenge", nil,
                        [NSString stringWithFormat:@"method=%@ host=%@ prevFail=%ld", method ?: @"-", challenge.protectionSpace.host ?: @"-", (long)challenge.previousFailureCount]);
    }
    if (!isPasswordAuth || challenge.previousFailureCount >= 3) {
        if (completionHandler) { completionHandler(isPasswordAuth ? 2 : 1, nil); }
        return;
    }
    UIViewController *presenter = [self browserPresentingViewController];
    if (presenter == nil) {
        if (completionHandler) { completionHandler(2, nil); }
        return;
    }
    __block BOOL done = NO;
    void (^finish)(NSInteger, NSURLCredential *) = ^(NSInteger disposition, NSURLCredential *credential) {
        if (done) { return; }
        done = YES;
        if (completionHandler) { completionHandler(disposition, credential); }
    };
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:challenge.protectionSpace.host ?: BrowserLocalized(@"Sign In")
                                                                   message:challenge.protectionSpace.realm ?: @""
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) { field.placeholder = BrowserLocalized(@"Username"); }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) { field.placeholder = BrowserLocalized(@"Password"); field.secureTextEntry = YES; }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *a) { finish(2, nil); }]];
    [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Sign In") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *a) {
        NSString *user = weakAlert.textFields.count > 0 ? weakAlert.textFields[0].text : @"";
        NSString *pass = weakAlert.textFields.count > 1 ? weakAlert.textFields[1].text : @"";
        finish(0, [NSURLCredential credentialWithUser:user ?: @"" password:pass ?: @"" persistence:NSURLCredentialPersistenceForSession]);
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

// Files the TV cannot show (attachments, zip, apk …) on the main page. Before they ended in a cryptic error 102.
// Frames are left alone: hidden download frames and adverts must not raise a box.
- (void)webView:(id)webView decidePolicyForNavigationResponse:(id)navigationResponse decisionHandler:(void (^)(NSInteger policy))decisionHandler {
    (void)webView;
    BOOL forMainFrame = YES;
    SEL mainSel = NSSelectorFromString(@"isForMainFrame");
    if ([navigationResponse respondsToSelector:mainSel]) {
        forMainFrame = ((BOOL (*)(id, SEL))objc_msgSend)(navigationResponse, mainSel);
    }
    BOOL canShow = YES;
    SEL canShowSel = NSSelectorFromString(@"canShowMIMEType");
    if ([navigationResponse respondsToSelector:canShowSel]) {
        canShow = ((BOOL (*)(id, SEL))objc_msgSend)(navigationResponse, canShowSel);
    }
    NSURLResponse *response = nil;
    SEL responseSel = NSSelectorFromString(@"response");
    if ([navigationResponse respondsToSelector:responseSel]) {
        response = ((id (*)(id, SEL))objc_msgSend)(navigationResponse, responseSel);
    }
    BOOL isAttachment = NO;
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSString *disposition = [[(NSHTTPURLResponse *)response valueForHTTPHeaderField:@"Content-Disposition"] lowercaseString];
        isAttachment = [disposition hasPrefix:@"attachment"];
    }
    NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
    if (forMainFrame && status > 0 && [self.delegate respondsToSelector:@selector(webView:shouldReplaceAnswerWithStatus:forURL:)] &&
        [self.delegate webView:self shouldReplaceAnswerWithStatus:status forURL:response.URL]) {
        if (decisionHandler) { decisionHandler(0); }
        return;
    }
    if (forMainFrame && (!canShow || isAttachment)) {
        BrowserDiagWarn(BrowserDiagCategoryNetwork, @"response-cancel", nil,
                        [NSString stringWithFormat:@"canShow=%d attach=%d mime=%@ bytes=%lld", canShow, isAttachment, response.MIMEType ?: @"-", response.expectedContentLength]);
        if (decisionHandler) { decisionHandler(0); }
        UIViewController *presenter = [self browserPresentingViewController];
        if (presenter != nil) {
            NSString *message = [NSString stringWithFormat:@"%@\n(%@)", response.suggestedFilename ?: @"-", response.MIMEType ?: @"-"];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"This file cannot be opened on Apple TV")
                                                                           message:message preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
            [presenter presentViewController:alert animated:YES completion:nil];
        }
        return;
    }
    if (decisionHandler) { decisionHandler(1); }
}

+ (id)defaultWebsiteDataStore {
    BrowserEnsureWebKitRuntimeLoaded();
    id ownStore = BrowserOwnWebsiteDataStore();
    if (ownStore != nil) {
        return ownStore;
    }
    Class dataStoreClass = NSClassFromString(kBrowserWebsiteDataStoreClassName);
    SEL selector = NSSelectorFromString(@"defaultDataStore");
    if (dataStoreClass == Nil || ![dataStoreClass respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)((id)dataStoreClass, selector);
}

+ (id)defaultCookieStore {
    id dataStore = [self defaultWebsiteDataStore];
    SEL selector = NSSelectorFromString(@"httpCookieStore");
    if (dataStore == nil || ![dataStore respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(dataStore, selector);
}

// The cookie store answers asynchronously and this waits for it (up to kBrowserCookiePumpTimeout) on the main
// thread. Playback asks for all cookies more than once per click, so an answer is reused for 3 s.
static NSArray<NSHTTPCookie *> *sBrowserCookieCache = nil;
static CFTimeInterval sBrowserCookieCacheTime = 0.0;

+ (NSArray<NSHTTPCookie *> *)allCookies {
    if (sBrowserCookieCache != nil && CACurrentMediaTime() - sBrowserCookieCacheTime < 3.0) {
        return sBrowserCookieCache;
    }
    id cookieStore = [self defaultCookieStore];
    SEL selector = NSSelectorFromString(@"getAllCookies:");
    if (cookieStore == nil || ![cookieStore respondsToSelector:selector]) {
        return NSHTTPCookieStorage.sharedHTTPCookieStorage.cookies ?: @[];
    }

    __block NSArray<NSHTTPCookie *> *cookies = nil;
    __block BOOL finished = NO;
    CFTimeInterval started = CACurrentMediaTime();
    ((void (*)(id, SEL, id))objc_msgSend)(cookieStore, selector, ^(NSArray<NSHTTPCookie *> *fetchedCookies) {
        cookies = fetchedCookies;
        finished = YES;
    });
    BrowserPumpRunLoopUntilWithTimeout(&finished, kBrowserCookiePumpTimeout);
    CFTimeInterval waited = CACurrentMediaTime() - started;
    if (!finished || waited > 0.5) {
        BrowserDiagWarn(BrowserDiagCategoryStorage, @"cookies", nil,
                        [NSString stringWithFormat:@"getAllCookies %@ after %.2f s", finished ? @"answered" : @"TIMED OUT", waited]);
    }
    if (finished) {
        sBrowserCookieCache = cookies ?: @[];
        sBrowserCookieCacheTime = CACurrentMediaTime();
    }
    return cookies ?: @[];
}

+ (NSData *)cookieDataRepresentation {
    NSArray<NSHTTPCookie *> *cookies = [self allCookies];
    NSError *error = nil;
    NSData *cookieData = [NSKeyedArchiver archivedDataWithRootObject:cookies requiringSecureCoding:NO error:&error];
    return error == nil ? cookieData : nil;
}

+ (void)restoreCookiesFromData:(NSData *)cookieData {
    if (cookieData.length == 0) {
        return;
    }

    NSError *error = nil;
    NSSet *allowedClasses = [NSSet setWithObjects:[NSArray class], [NSHTTPCookie class], nil];
    NSArray<NSHTTPCookie *> *cookies = [NSKeyedUnarchiver unarchivedObjectOfClasses:allowedClasses fromData:cookieData error:&error];
    if (![cookies isKindOfClass:[NSArray class]]) {
        return;
    }

    id cookieStore = [self defaultCookieStore];
    SEL selector = NSSelectorFromString(@"setCookie:completionHandler:");
    if (cookieStore == nil || ![cookieStore respondsToSelector:selector]) {
        for (NSHTTPCookie *cookie in cookies) {
            [NSHTTPCookieStorage.sharedHTTPCookieStorage setCookie:cookie];
        }
        return;
    }

    // Hand the cookies to WebKit without waiting for each one to be confirmed: waiting here held up
    // every app launch. WebKit applies them in order, ahead of the first page request.
    for (NSHTTPCookie *cookie in cookies) {
        ((void (*)(id, SEL, id, id))objc_msgSend)(cookieStore, selector, cookie, ^{});
    }
}

+ (NSSet<NSString *> *)allWebsiteDataTypes {
    Class dataStoreClass = NSClassFromString(kBrowserWebsiteDataStoreClassName);
    SEL selector = NSSelectorFromString(@"allWebsiteDataTypes");
    if (dataStoreClass == Nil || ![dataStoreClass respondsToSelector:selector]) {
        return [NSSet set];
    }
    return ((id (*)(id, SEL))objc_msgSend)((id)dataStoreClass, selector);
}

+ (void)removeWebsiteDataTypes:(NSSet<NSString *> *)websiteDataTypes completion:(void (^)(void))completion {
    id dataStore = [self defaultWebsiteDataStore];
    SEL selector = NSSelectorFromString(@"removeDataOfTypes:modifiedSince:completionHandler:");
    if (dataStore == nil || ![dataStore respondsToSelector:selector]) {
        if (completion != nil) {
            completion();
        }
        return;
    }

    NSDate *beginningOfTime = [NSDate dateWithTimeIntervalSince1970:0];
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(dataStore, selector, websiteDataTypes, beginningOfTime, ^{
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion();
            });
        }
    });
}

+ (void)clearCachedDataWithCompletion:(void (^)(void))completion {
    [[NSURLCache sharedURLCache] removeAllCachedResponses];

    NSMutableSet<NSString *> *websiteDataTypes = [[self allWebsiteDataTypes] mutableCopy];
    for (NSString *dataType in websiteDataTypes.allObjects) {
        if ([dataType.lowercaseString containsString:@"cookie"]) {
            [websiteDataTypes removeObject:dataType];
        }
    }

    [self removeWebsiteDataTypes:websiteDataTypes completion:completion];
}

+ (void)trimCachesWithCompletion:(void (^)(void))completion {
    NSArray<NSString *> *cacheMarkers = @[@"DiskCache", @"MemoryCache",
                                          @"OfflineWebApplicationCache",
                                          @"FetchCache", @"ServiceWorkerRegistrations"];
    NSMutableSet<NSString *> *types = [NSMutableSet set];
    for (NSString *dataType in [self allWebsiteDataTypes]) {
        for (NSString *marker in cacheMarkers) {
            if ([dataType containsString:marker]) {
                [types addObject:dataType];
                break;
            }
        }
    }
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    if (types.count == 0) {
        if (completion != nil) {
            completion();
        }
        return;
    }
    [self removeWebsiteDataTypes:types completion:completion];
}

+ (void)clearCookiesWithCompletion:(void (^)(void))completion {
    id cookieStore = [self defaultCookieStore];
    SEL getAllCookiesSelector = NSSelectorFromString(@"getAllCookies:");
    SEL deleteCookieSelector = NSSelectorFromString(@"deleteCookie:completionHandler:");
    if (cookieStore == nil || ![cookieStore respondsToSelector:getAllCookiesSelector] || ![cookieStore respondsToSelector:deleteCookieSelector]) {
        NSHTTPCookieStorage *storage = NSHTTPCookieStorage.sharedHTTPCookieStorage;
        for (NSHTTPCookie *cookie in storage.cookies) {
            [storage deleteCookie:cookie];
        }
        if (completion != nil) {
            completion();
        }
        return;
    }

    ((void (*)(id, SEL, id))objc_msgSend)(cookieStore, getAllCookiesSelector, ^(NSArray<NSHTTPCookie *> *cookies) {
        if (cookies.count == 0) {
            if (completion != nil) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion();
                });
            }
            return;
        }

        __block NSInteger remainingCount = cookies.count;
        for (NSHTTPCookie *cookie in cookies) {
            ((void (*)(id, SEL, id, id))objc_msgSend)(cookieStore, deleteCookieSelector, cookie, ^{
                remainingCount -= 1;
                if (remainingCount == 0 && completion != nil) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        completion();
                    });
                }
            });
        }
    });
}

+ (void)resetWebsiteDataWithCompletion:(void (^)(void))completion {
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    [self removeWebsiteDataTypes:[self allWebsiteDataTypes] completion:completion];
}

@end

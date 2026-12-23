#import "BrowserContentBlockerController.h"

#import "BrowserWebView.h"
#import "BrowserDiagnosticsLog.h"
#import <objc/message.h>
#import <objc/runtime.h>

static NSString * const kBrowserContentRuleListStoreClassName = @"WKContentRuleListStore";
// Only the cache lookup is waited on, and barely: a hit is a disk read. The
// compile itself is never waited on, because it is seconds of work on this
// device and the app has a web view to put on screen.
/// Elements hidden as adverts: used by the compiled rule list (css-display-none) and by the JavaScript fallback.
/// No single quotes in it: the fallback puts it inside a '...' string.
static NSString * const kBrowserCosmeticSelector = @".ads, .ad, .advert, .advertisement, .ad-banner, .ad-container, .adsbygoogle, #ads, #ad, #advert, #advertisement, [class~=\"ad\"], [class~=\"ads\"], [class~=\"advert\"], [class~=\"advertisement\"], [class~=\"sponsored\"], [id~=\"sponsored\"], [class*=\"banner-ad\"]";
NSString * const BrowserContentRuleListDidBecomeAvailableNotification = @"BrowserContentRuleListDidBecomeAvailable";
// Changing the rules means changing this, or the store hands back the list
// compiled from the old ones.
static NSString * const kBrowserRuleListIdentifier = @"BrowserAdBlockRules-v2";

@interface BrowserContentBlockerController ()

@property (nonatomic, readwrite) BOOL ruleListSupported;
@property (nonatomic, copy) NSString *compilationStatusString;
@property (nonatomic, strong, nullable) id compiledRuleListObject;
@property (nonatomic, assign) BOOL compilationAttempted;
@property (nonatomic, assign, readwrite) NSUInteger ruleCount;

@end

@implementation BrowserContentBlockerController

+ (instancetype)sharedController {
    static BrowserContentBlockerController *sharedInstance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedInstance = [BrowserContentBlockerController new];
    });
    return sharedInstance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _compilationStatusString = @"Not Attempted";
        _ruleListSupported = NO;
        _compiledRuleListObject = nil;
        _compilationAttempted = false;
        _ruleCount = [self contentBlockingRulesJSON].count;
    }
    return self;
}

- (NSArray<NSDictionary *> *)contentBlockingRulesJSON {
    return @[
        @{@"trigger": @{@"url-filter": @".*googlesyndication\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*google-analytics\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*googletagmanager\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*doubleclick\\.net.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*adservice\\.google\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*pagead2\\.googlesyndication\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*connect\\.facebook\\.net.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*analytics\\.twitter\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*scorecardresearch\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*criteo\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*outbrain\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*taboola\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*amazon-adsystem\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*adnxs\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*quantserve\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*krxd\\.net.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*rubiconproject\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*pubmatic\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*moatads\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*quantcount\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*adroll\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*casalemedia\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*openx\\.net.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*bluekai\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*exoclick\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*popads\\.net.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*adserver\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*histats\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*addthis\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*sharethis\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*hotjar\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*luckyorange\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*segment\\.io.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*amplitude\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*mixpanel\\.com.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*clarity\\.ms.*"}, @"action": @{@"type": @"block"}},
        @{@"trigger": @{@"url-filter": @".*adsbygoogle.*"}, @"action": @{@"type": @"block"}},

        // Cosmetic rule. The keys here must be NSString literals: a bare C
        // string is not an object and will not compile as a dictionary key.
        //
        // The class matches use ~=, which matches one whole space-separated
        // token. *= matched substrings, so "ad-" also hit load-more,
        // read-more, upload-date, thread-list and page-head-wrapper, and
        // hiding those takes real content with it. iframe[src*="ads"] went
        // for the same reason: it matched any src with "ads" anywhere,
        // including /uploads/ and /downloads/.
        @{@"trigger": @{@"url-filter": @".*"},
          @"action": @{@"type": @"css-display-none",
                       @"selector": [kBrowserCosmeticSelector stringByAppendingString:@", iframe[src*=\"doubleclick\"]"]}}
    ];
}

// The bundled list is the ad and tracker hosts from EasyPrivacy and EasyList,
// narrowed to the one shape that converts without a filter engine behind it
// — a bare host, blocked only when it is third-party — so a rule can never
// take out the page it was meant to clean up. The hand-written rules stay in
// front of them: they cover the few large networks whose EasyList entries
// carry options this conversion deliberately leaves out.
- (NSString *)encodedRuleListJSON {
    NSArray<NSDictionary *> *handWritten = [self contentBlockingRulesJSON];

    NSMutableArray<NSDictionary *> *combined = [handWritten mutableCopy];
    NSString *bundledPath = [[NSBundle mainBundle] pathForResource:@"adblock-rules" ofType:@"json"];
    if (bundledPath.length > 0) {
        NSData *bundled = [NSData dataWithContentsOfFile:bundledPath];
        id parsed = (bundled.length > 0)
            ? [NSJSONSerialization JSONObjectWithData:bundled options:0 error:NULL]
            : nil;
        if ([parsed isKindOfClass:[NSArray class]]) {
            [combined addObjectsFromArray:(NSArray *)parsed];
        }
    }

    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:combined options:0 error:NULL];
    if (jsonData.length == 0) {
        return nil;
    }
    self.ruleCount = combined.count;
    return [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
}

// Every rule but the cosmetic one names a single host, so a set of hosts answers for the whole list.
- (NSSet<NSString *> *)blockedHosts {
    static NSSet<NSString *> *hosts = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSDictionary *> *rules = [[self contentBlockingRulesJSON] mutableCopy];
        NSString *path = [[NSBundle mainBundle] pathForResource:@"adblock-rules" ofType:@"json"];
        NSData *data = path.length > 0 ? [NSData dataWithContentsOfFile:path] : nil;
        id parsed = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if ([parsed isKindOfClass:[NSArray class]]) {
            [rules addObjectsFromArray:parsed];
        }
        NSMutableSet<NSString *> *found = [NSMutableSet set];
        for (NSDictionary *rule in rules) {
            NSString *host = rule[@"trigger"][@"url-filter"];
            for (NSString *part in @[@"^https?://([^/]+\\.)?", @"[:/]", @".*", @"\\"]) {
                host = [host stringByReplacingOccurrencesOfString:part withString:@""];
            }
            if ([host containsString:@"."]) {
                [found addObject:host.lowercaseString];
            }
        }
        hosts = [found copy];
    });
    return hosts;
}

- (BOOL)blocksHost:(NSString *)host {
    NSNumber *wanted = [[NSUserDefaults standardUserDefaults] objectForKey:BrowserContentBlockingEnabledDefaultsKey];
    if (host.length == 0 || (wanted != nil && !wanted.boolValue)) {
        return NO;
    }
    NSSet<NSString *> *hosts = [self blockedHosts];
    NSString *rest = host.lowercaseString;
    while (rest.length > 0) {
        if ([hosts containsObject:rest]) {
            return YES;
        }
        NSRange dot = [rest rangeOfString:@"."];
        rest = dot.location == NSNotFound ? @"" : [rest substringFromIndex:NSMaxRange(dot)];
    }
    return NO;
}

- (void)prepareRuleListIfNeeded {
    if (self.compilationAttempted) {
        return;
    }
    self.compilationAttempted = YES;
    // Read now, in the background, so that a window opened by a page does not wait for it.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [self blockedHosts];
    });

    Class storeClass = NSClassFromString(kBrowserContentRuleListStoreClassName);
    SEL defaultStoreSelector = NSSelectorFromString(@"defaultStore");
    if (storeClass == Nil || ![storeClass respondsToSelector:defaultStoreSelector]) {
        self.ruleListSupported = NO;
        self.compilationStatusString = @"Failed: WKContentRuleListStore unavailable";
        return;
    }

    // The default store lives in Library/WebKit/ContentRuleLists, which this app cannot write to
    // (log: "Moving file failed" on every launch, so blocking never ran). Its own folder it can.
    id store = nil;
    SEL storeWithURLSelector = NSSelectorFromString(@"storeWithURL:");
    // tvOS lets an app write only to Caches and tmp (log 1.3.8: Application Support could not be created either).
    NSURL *storeURL = [[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject
                       URLByAppendingPathComponent:@"BrowserContentRules" isDirectory:YES];
    NSError *folderError = nil;
    BOOL folderReady = storeURL != nil && [NSFileManager.defaultManager createDirectoryAtURL:storeURL withIntermediateDirectories:YES attributes:nil error:&folderError];
    if (folderReady && [storeClass respondsToSelector:storeWithURLSelector]) {
        store = ((id (*)(id, SEL, id))objc_msgSend)((id)storeClass, storeWithURLSelector, storeURL);
    }
    if (store == nil) {
        store = ((id (*)(id, SEL))objc_msgSend)((id)storeClass, defaultStoreSelector);
        BrowserDiagInfo(BrowserDiagCategoryStorage, @"adblock", nil, [NSString stringWithFormat:@"own store unavailable (folder=%@ %@), using WebKit default",
                                                                        folderReady ? @"ok" : @"failed", folderError.localizedDescription ?: @""]);
    } else {
        BrowserDiagInfo(BrowserDiagCategoryStorage, @"adblock", nil, @"store in Caches/BrowserContentRules");
    }
    SEL compileSelector = NSSelectorFromString(@"compileContentRuleListForIdentifier:encodedContentRuleList:completionHandler:");
    if (store == nil || ![store respondsToSelector:compileSelector]) {
        self.ruleListSupported = NO;
        self.compilationStatusString = @"Failed: compile selector unavailable";
        return;
    }

    self.ruleListSupported = YES;

    // The store keeps what it compiled last time. Asking for it first is the
    // whole difference between a list of this size being practical and the
    // app spending every launch rebuilding it.
    SEL lookUpSelector = NSSelectorFromString(@"lookUpContentRuleListForIdentifier:completionHandler:");
    if ([store respondsToSelector:lookUpSelector]) {
        // Asked without waiting (before: the main thread ran its run loop for up to 1 s at launch, which lets
        // timers and events run in the middle of setting up the first web view). When the stored list comes
        // back, open web views add it; nothing cached means it is compiled now.
        self.compilationStatusString = @"Looking up stored list";
        __weak typeof(self) weakSelf = self;
        void (^lookupHandler)(id, NSError *) = ^(id ruleList, __unused NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (strongSelf == nil) {
                    return;
                }
                if (ruleList != nil) {
                    [strongSelf ruleListBecameAvailable:ruleList status:@"Success (cached)" detail:@"rule list loaded from store"];
                } else {
                    [strongSelf compileRuleListInStore:store selector:compileSelector];
                }
            });
        };
        ((void (*)(id, SEL, id, id))objc_msgSend)(store, lookUpSelector,
                                                  kBrowserRuleListIdentifier, lookupHandler);
        return;
    }
    [self compileRuleListInStore:store selector:compileSelector];
}

/// Main queue only: every state property of this controller is written on the main queue.
- (void)ruleListBecameAvailable:(id)ruleList status:(NSString *)status detail:(NSString *)detail {
    self.compiledRuleListObject = ruleList;
    self.compilationStatusString = status;
    BrowserDiagInfo(BrowserDiagCategoryStorage, @"adblock", nil, detail);
    [NSNotificationCenter.defaultCenter postNotificationName:BrowserContentRuleListDidBecomeAvailableNotification object:self];
}

- (void)compileRuleListInStore:(id)store selector:(SEL)compileSelector {
    // Nothing cached, so it has to be built: seconds of work on this device, none of it waited on.
    self.compilationStatusString = @"Compiling in background";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *jsonString = [self encodedRuleListJSON];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (jsonString.length == 0) {
                self.compilationStatusString = @"Failed: JSON empty";
                BrowserDiagWarn(BrowserDiagCategoryStorage, @"adblock", nil, @"rule JSON empty; nothing to compile");
                return;
            }
            __weak typeof(self) weakSelf = self;
            void (^completionHandler)(id, NSError *) = ^(id ruleList, NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) strongSelf = weakSelf;
                    if (strongSelf == nil) {
                        return;
                    }
                    if (error != nil) {
                        strongSelf.compilationStatusString = [NSString stringWithFormat:@"Failed Error: %@", error.localizedDescription];
                        BrowserDiagError(BrowserDiagCategoryStorage, @"adblock", nil, error, @"compile failed");
                    } else if (ruleList != nil) {
                        [strongSelf ruleListBecameAvailable:ruleList
                                                     status:[NSString stringWithFormat:@"Success (%lu rules)", (unsigned long)strongSelf.ruleCount]
                                                     detail:@"compiled; added to open pages, active from their next load"];
                    } else {
                        strongSelf.compilationStatusString = @"Failed: Rule list nil";
                        BrowserDiagWarn(BrowserDiagCategoryStorage, @"adblock", nil, @"compile returned nothing");
                    }
                });
            };
            ((void (*)(id, SEL, id, id, id))objc_msgSend)(store, compileSelector,
                                                          kBrowserRuleListIdentifier,
                                                          jsonString, completionHandler);
        });
    });
}

- (id)compiledRuleList {
    [self prepareRuleListIfNeeded];
    return self.compiledRuleListObject;
}

- (NSString *)applyContentBlockingToWebView:(BrowserWebView *)webView enabled:(BOOL)enabled {
    if (webView == nil) {
        return @"0";
    }

    if (!enabled) {
        return @"0";
    }

    // Second priority only. When the rule list compiled, WebKit is already
    // applying the same cosmetic selectors natively, so running this as well
    // would spend a synchronous JavaScript evaluation on every page load to
    // hide what is hidden already.
    if (self.compiledRuleListObject != nil) {
        return @"0";
    }
    // The same element list as the compiled rule (one constant), so the two ways never drift apart.
    NSString *jsScript = [NSString stringWithFormat:
        @"(function(){"
            "var count = 0;"
            "function hideElements(selector) {"
                "try {"
                    "var els = document.querySelectorAll(selector);"
                    "for (var i = 0; i < els.length; i++) {"
                        "var el = els[i];"
                        "if (el && el.style && el.style.display !== 'none') {"
                            "el.style.setProperty('display', 'none', 'important');"
                            "count++;"
                        "}"
                    "}"
                "} catch (e) {}"
            "}"
            "hideElements('%@');"
            "try {"
                "var frames = document.querySelectorAll('iframe');"
                "for (var j = 0; j < frames.length; j++) {"
                    "var frame = frames[j];"
                    "var src = String(frame.src || '').toLowerCase();"
                    "if (src.indexOf('doubleclick') !== -1 || src.indexOf('googlesyndication') !== -1 || src.indexOf('/ads/') !== -1 || src.indexOf('adserver') !== -1) {"
                        "frame.style.setProperty('display', 'none', 'important');"
                        "count++;"
                    "}"
                "}"
            "} catch (e) {}"
            "return String(count);"
        "})();", kBrowserCosmeticSelector];

    NSString *result = [webView stringByEvaluatingJavaScriptFromString:jsScript] ?: @"0";
    return result;
}

- (NSString *)diagnosticsReport {
    [self prepareRuleListIfNeeded];
    NSString *storeFound = self.ruleListSupported ? @"YES" : @"NO";
    NSString *activePath = (self.compiledRuleListObject != nil) ? @"Rule List (1st Priority)" : @"JS Visual Blocking (2nd Priority Fallback)";
    return [NSString stringWithFormat:
            @"WKContentRuleListStore Class Found: %@\n"
             "Compilation Status: %@\n"
             "Active Blocking Path: %@\n"
             "Rule Count: %lu",
            storeFound,
            self.compilationStatusString,
            activePath,
            (unsigned long)[self ruleCount]];
}

@end
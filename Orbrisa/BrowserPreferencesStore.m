#import "BrowserPreferencesStore.h"

static NSString * const kUserAgentDefaultsKey = @"UserAgent";
static NSString * const kMobileModeDefaultsKey = @"MobileMode";
static NSString * const kShowTopNavigationBarDefaultsKey = @"ShowTopNavigationBar";
static NSString * const kTextFontSizeDefaultsKey = @"TextFontSize";
static NSString * const kEnableFullscreenVideoPlaybackDefaultsKey = @"EnableFullscreenVideoPlayback";
static NSString * const kScalePagesToFitDefaultsKey = @"ScalePagesToFit";
static NSString * const kDontShowHintsOnLaunchDefaultsKey = @"DontShowHintsOnLaunch";
static NSString * const kHomepageDefaultsKey = @"homepage";
static NSString * const kJSScrollFallbackEnabledDefaultsKey = @"JSScrollFallbackEnabled";
static NSString * const kDpadScrollEnabledDefaultsKey = @"DpadScrollEnabled";
static NSString * const kEdgeAutoScrollEnabledDefaultsKey = @"EdgeAutoScrollEnabled";
static NSString * const kTapToClickEnabledDefaultsKey = @"TapToClickEnabled";
static NSString * const kMobileFallbackHostsDefaultsKey = @"MobileFallbackHosts";
static NSString * const kSiteExceptionsDefaultsKey = @"SiteExceptions";
static NSString * const kLightenHeavySitesEnabledDefaultsKey = @"LightenHeavySitesEnabled";

static NSUInteger const kDefaultTextFontSize = 100;
static NSUInteger const kMinimumTextFontSize = 50;
static NSUInteger const kMaximumTextFontSize = 200;

NSString * const BrowserSiteExceptionMediaOff = @"media";
NSString * const BrowserSiteExceptionColorMixOff = @"color-mix";
NSString * const BrowserSiteExceptionAdsAllowed = @"ads";

@implementation BrowserPreferencesStore

+ (NSString *)desktopUserAgent {
    // tvOS 16.6 carries the engine that shipped with Safari 16.6. Claiming 17
    // got pages served code paths this engine does not have, and scripts that
    // fail half way leave a page with nothing below its first screen.
    return @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Safari/605.1.15";
}

+ (NSString *)mobileUserAgent {
    return @"Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1";
}

- (NSUserDefaults *)defaults {
    return [NSUserDefaults standardUserDefaults];
}

- (void)ensureUserAgentConsistency {
    if (self.userAgent.length > 0) {
        return;
    }
    self.userAgent = self.mobileModeEnabled ? BrowserPreferencesStore.mobileUserAgent : BrowserPreferencesStore.desktopUserAgent;
}

- (NSString *)userAgent {
    NSString *userAgent = [[self defaults] stringForKey:kUserAgentDefaultsKey];
    if (userAgent.length > 0) {
        return userAgent;
    }
    return self.mobileModeEnabled ? BrowserPreferencesStore.mobileUserAgent : BrowserPreferencesStore.desktopUserAgent;
}

- (void)setUserAgent:(NSString *)userAgent {
    [[self defaults] setObject:userAgent ?: @"" forKey:kUserAgentDefaultsKey];
    [[self defaults] synchronize];
}

- (BOOL)mobileModeEnabled {
    return [[self defaults] boolForKey:kMobileModeDefaultsKey];
}

- (void)setMobileModeEnabled:(BOOL)mobileModeEnabled {
    [[self defaults] setBool:mobileModeEnabled forKey:kMobileModeDefaultsKey];
    [[self defaults] synchronize];
}

- (BOOL)topNavigationBarVisible {
    NSNumber *showTopNavBar = [[self defaults] objectForKey:kShowTopNavigationBarDefaultsKey];
    return showTopNavBar ? showTopNavBar.boolValue : YES;
}

- (void)setTopNavigationBarVisible:(BOOL)topNavigationBarVisible {
    [[self defaults] setObject:@(topNavigationBarVisible) forKey:kShowTopNavigationBarDefaultsKey];
    [[self defaults] synchronize];
}

- (NSUInteger)textFontSize {
    NSNumber *textFontSizeValue = [[self defaults] objectForKey:kTextFontSizeDefaultsKey];
    if (textFontSizeValue == nil) {
        return kDefaultTextFontSize;
    }
    NSUInteger textFontSize = textFontSizeValue.unsignedIntegerValue;
    return MIN(kMaximumTextFontSize, MAX(kMinimumTextFontSize, textFontSize));
}

- (void)setTextFontSize:(NSUInteger)textFontSize {
    textFontSize = MIN(kMaximumTextFontSize, MAX(kMinimumTextFontSize, textFontSize));
    [[self defaults] setObject:@(textFontSize) forKey:kTextFontSizeDefaultsKey];
    [[self defaults] synchronize];
}

- (BOOL)fullscreenVideoPlaybackEnabled {
    // On unless switched off: tvOS 16 WebKit cannot play page videos itself, so
    // selecting a video hands it to the native player.
    NSNumber *value = [[self defaults] objectForKey:kEnableFullscreenVideoPlaybackDefaultsKey];
    return value ? value.boolValue : YES;
}

- (void)setFullscreenVideoPlaybackEnabled:(BOOL)fullscreenVideoPlaybackEnabled {
    [[self defaults] setBool:fullscreenVideoPlaybackEnabled forKey:kEnableFullscreenVideoPlaybackDefaultsKey];
    [[self defaults] synchronize];
}

- (BOOL)scalePagesToFit {
    return [[self defaults] boolForKey:kScalePagesToFitDefaultsKey];
}

- (void)setScalePagesToFit:(BOOL)scalePagesToFit {
    [[self defaults] setBool:scalePagesToFit forKey:kScalePagesToFitDefaultsKey];
    [[self defaults] synchronize];
}

- (BOOL)dontShowHintsOnLaunch {
    return [[self defaults] boolForKey:kDontShowHintsOnLaunchDefaultsKey];
}

- (void)setDontShowHintsOnLaunch:(BOOL)dontShowHintsOnLaunch {
    [[self defaults] setBool:dontShowHintsOnLaunch forKey:kDontShowHintsOnLaunchDefaultsKey];
    [[self defaults] synchronize];
}

- (NSString *)homePageURLString {
    NSString *value = [[self defaults] stringForKey:kHomepageDefaultsKey];
    return value ?: @"";
}

- (void)setHomePageURLString:(NSString *)homePageURLString {
    [[self defaults] setObject:homePageURLString ?: @"" forKey:kHomepageDefaultsKey];
    [[self defaults] synchronize];
}

- (BOOL)jsScrollFallbackEnabled {
    NSNumber *value = [[self defaults] objectForKey:kJSScrollFallbackEnabledDefaultsKey];
    return value ? value.boolValue : YES;
}

- (void)setJsScrollFallbackEnabled:(BOOL)jsScrollFallbackEnabled {
    [[self defaults] setBool:jsScrollFallbackEnabled forKey:kJSScrollFallbackEnabledDefaultsKey];
}

- (BOOL)dpadScrollEnabled {
    NSNumber *value = [[self defaults] objectForKey:kDpadScrollEnabledDefaultsKey];
    return value ? value.boolValue : YES;
}

- (void)setDpadScrollEnabled:(BOOL)dpadScrollEnabled {
    [[self defaults] setBool:dpadScrollEnabled forKey:kDpadScrollEnabledDefaultsKey];
}

- (BOOL)edgeAutoScrollEnabled {
    NSNumber *value = [[self defaults] objectForKey:kEdgeAutoScrollEnabledDefaultsKey];
    return value ? value.boolValue : YES;
}

- (void)setEdgeAutoScrollEnabled:(BOOL)edgeAutoScrollEnabled {
    [[self defaults] setBool:edgeAutoScrollEnabled forKey:kEdgeAutoScrollEnabledDefaultsKey];
}

- (BOOL)tapToClickEnabled {
    NSNumber *value = [[self defaults] objectForKey:kTapToClickEnabledDefaultsKey];
    return value ? value.boolValue : YES;
}

- (void)setTapToClickEnabled:(BOOL)tapToClickEnabled {
    [[self defaults] setBool:tapToClickEnabled forKey:kTapToClickEnabledDefaultsKey];
}

- (NSArray<NSString *> *)mobileFallbackHosts {
    return [[self defaults] arrayForKey:kMobileFallbackHostsDefaultsKey] ?: @[];
}

- (NSArray<NSString *> *)builtInPhonePageHosts {
    return @[@"youtube.com"];
}

- (BOOL)isBuiltInPhonePageHost:(NSString *)host {
    NSString *lowercase = host.lowercaseString;
    for (NSString *stored in [self builtInPhonePageHosts]) {
        if ([lowercase isEqualToString:stored] || [lowercase hasSuffix:[@"." stringByAppendingString:stored]]) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)isMobileFallbackHost:(NSString *)host {
    if (host.length == 0) {
        return NO;
    }
    NSString *lowercase = host.lowercaseString;
    // YouTube's desktop page renders without thumbnails or layout in tvOS 16 WebKit
    // (seen on device), so it always gets the phone page, which Safari 16 handles.
    for (NSString *stored in [[self builtInPhonePageHosts] arrayByAddingObjectsFromArray:[self mobileFallbackHosts]]) {
        if ([lowercase isEqualToString:stored] ||
            [lowercase hasSuffix:[@"." stringByAppendingString:stored]]) {
            return YES;
        }
    }
    return NO;
}

- (void)addMobileFallbackHost:(NSString *)host {
    if (host.length == 0 || [self isMobileFallbackHost:host]) {
        return;
    }
    NSMutableArray<NSString *> *hosts = [[self mobileFallbackHosts] mutableCopy];
    [hosts addObject:host.lowercaseString];
    // Bounded, so a long run of unlucky pages cannot grow it without end.
    while (hosts.count > 200) {
        [hosts removeObjectAtIndex:0];
    }
    [[self defaults] setObject:hosts forKey:kMobileFallbackHostsDefaultsKey];
}

- (void)removeMobileFallbackHost:(NSString *)host {
    NSMutableArray<NSString *> *hosts = [[self mobileFallbackHosts] mutableCopy];
    [hosts removeObject:host.lowercaseString ?: @""];
    [[self defaults] setObject:hosts forKey:kMobileFallbackHostsDefaultsKey];
}

- (void)clearMobileFallbackHosts {
    [[self defaults] removeObjectForKey:kMobileFallbackHostsDefaultsKey];
}

#pragma mark Site exceptions

- (NSString *)siteKeyForHost:(NSString *)host {
    NSString *lowercase = host.lowercaseString;
    return [lowercase hasPrefix:@"www."] ? [lowercase substringFromIndex:4] : lowercase;
}

- (NSString *)appVersion {
    return NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"0";
}

// host -> kind -> the version that noted it.
- (NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *)storedSiteExceptions {
    return [[self defaults] dictionaryForKey:kSiteExceptionsDefaultsKey] ?: @{};
}

- (BOOL)hasSiteException:(NSString *)kind forHost:(NSString *)host {
    NSString *version = host.length > 0 ? [self storedSiteExceptions][[self siteKeyForHost:host]][kind] : nil;
    return version != nil && ([kind isEqualToString:BrowserSiteExceptionAdsAllowed] || [version isEqualToString:[self appVersion]]);
}

- (void)setSiteException:(NSString *)kind forHost:(NSString *)host version:(NSString *)version {
    NSString *key = [self siteKeyForHost:host];
    if (key.length == 0) {
        return;
    }
    NSMutableDictionary *sites = [[self storedSiteExceptions] mutableCopy];
    NSMutableDictionary *site = [(sites[key] ?: @{}) mutableCopy];
    if (version != nil) {
        site[kind] = version;
    } else {
        [site removeObjectForKey:kind];
    }
    if (site.count > 0 && sites[key] == nil && sites.count >= 300) {
        [sites removeObjectForKey:sites.allKeys.firstObject];  // bounded; one that is still needed is learned again
    }
    if (site.count > 0) {
        sites[key] = site;
    } else {
        [sites removeObjectForKey:key];
    }
    [[self defaults] setObject:sites forKey:kSiteExceptionsDefaultsKey];
}

- (void)addSiteException:(NSString *)kind forHost:(NSString *)host {
    [self setSiteException:kind forHost:host version:[self appVersion]];
}

- (void)removeSiteException:(NSString *)kind forHost:(NSString *)host {
    [self setSiteException:kind forHost:host version:nil];
}

- (void)resetSite:(NSString *)host {
    if (host.length == 0) {
        return;
    }
    NSMutableDictionary *sites = [[self storedSiteExceptions] mutableCopy];
    [sites removeObjectForKey:[self siteKeyForHost:host]];
    [[self defaults] setObject:sites forKey:kSiteExceptionsDefaultsKey];
    NSString *lowercase = host.lowercaseString;
    NSMutableArray<NSString *> *phoneHosts = [NSMutableArray array];
    for (NSString *stored in [self mobileFallbackHosts]) {
        if (![lowercase isEqualToString:stored] && ![lowercase hasSuffix:[@"." stringByAppendingString:stored]]) {
            [phoneHosts addObject:stored];
        }
    }
    [[self defaults] setObject:phoneHosts forKey:kMobileFallbackHostsDefaultsKey];
}

- (void)clearSiteExceptions {
    [[self defaults] removeObjectForKey:kSiteExceptionsDefaultsKey];
}

- (NSDictionary<NSString *, NSArray<NSString *> *> *)siteExceptions {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    [[self storedSiteExceptions] enumerateKeysAndObjectsUsingBlock:^(NSString *host, NSDictionary *site, __unused BOOL *stop) {
        NSMutableArray *kinds = [NSMutableArray array];
        for (NSString *kind in @[BrowserSiteExceptionMediaOff, BrowserSiteExceptionColorMixOff, BrowserSiteExceptionAdsAllowed]) {
            if ([self hasSiteException:kind forHost:host]) {
                [kinds addObject:kind];
            }
        }
        if (kinds.count > 0) {
            result[host] = kinds;
        }
    }];
    return result;
}

- (BOOL)isMediaOffHost:(NSString *)host {
    return [self hasSiteException:BrowserSiteExceptionMediaOff forHost:host];
}

- (BOOL)isColorMixOffHost:(NSString *)host {
    return [self hasSiteException:BrowserSiteExceptionColorMixOff forHost:host];
}

- (BOOL)lightenHeavySitesEnabled {
    NSNumber *value = [[self defaults] objectForKey:kLightenHeavySitesEnabledDefaultsKey];
    return value ? value.boolValue : YES;
}

- (void)setLightenHeavySitesEnabled:(BOOL)lightenHeavySitesEnabled {
    [[self defaults] setBool:lightenHeavySitesEnabled forKey:kLightenHeavySitesEnabledDefaultsKey];
}

@end

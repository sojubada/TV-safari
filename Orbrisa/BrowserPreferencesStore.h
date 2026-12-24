#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Kinds of site exceptions.
FOUNDATION_EXPORT NSString * const BrowserSiteExceptionMediaOff;     // pages without in-page video
FOUNDATION_EXPORT NSString * const BrowserSiteExceptionColorMixOff;  // without color-mix(), which aborts this engine
FOUNDATION_EXPORT NSString * const BrowserSiteExceptionAdsAllowed;   // without the ad blocker

@interface BrowserPreferencesStore : NSObject

+ (NSString *)desktopUserAgent;
+ (NSString *)mobileUserAgent;

@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic) BOOL mobileModeEnabled;
@property (nonatomic) BOOL topNavigationBarVisible;
@property (nonatomic) NSUInteger textFontSize;
@property (nonatomic) BOOL fullscreenVideoPlaybackEnabled;
@property (nonatomic) BOOL scalePagesToFit;
@property (nonatomic) BOOL dontShowHintsOnLaunch;
@property (nonatomic, copy) NSString *homePageURLString;
// Remote control behaviour carried over from TV-safari. All on by default.
/// Ring up/down scrolls a page; holding it scrolls continuously.
@property (nonatomic) BOOL dpadScrollEnabled;
/// The page scrolls by itself while the cursor rests at the top or bottom edge.
@property (nonatomic) BOOL edgeAutoScrollEnabled;
/// A light tap on the touch surface clicks, like a laptop trackpad.
@property (nonatomic) BOOL tapToClickEnabled;
/// When the page itself doesn't move, scroll the box under the cursor
/// (sites that scroll inside a container rather than the page).
@property (nonatomic) BOOL jsScrollFallbackEnabled;

/// A site whose page process died twice in a row is asked for its phone page
/// from then on, which is usually far lighter. On by default.
@property (nonatomic) BOOL lightenHeavySitesEnabled;
@property (nonatomic, readonly) NSArray<NSString *> *mobileFallbackHosts;
- (BOOL)isMobileFallbackHost:(nullable NSString *)host;
- (void)addMobileFallbackHost:(nullable NSString *)host;
- (void)removeMobileFallbackHost:(nullable NSString *)host;
- (void)clearMobileFallbackHosts;
- (BOOL)isBuiltInPhonePageHost:(NSString *)host;

/// What single sites are opened without, kept in one list. Matched by exact host, "www." aside, so one part of a
/// portal does not change the rest. What the app has learned by itself (video, color-mix) holds for the version
/// that learned it: a new version tries again. What the viewer chose stays.
- (BOOL)hasSiteException:(NSString *)kind forHost:(nullable NSString *)host;
- (void)addSiteException:(NSString *)kind forHost:(nullable NSString *)host;
- (void)removeSiteException:(NSString *)kind forHost:(nullable NSString *)host;
/// Everything remembered about one site, its phone page included.
- (void)resetSite:(nullable NSString *)host;
- (void)clearSiteExceptions;
/// Host and kinds of every exception in force, sorted by host.
- (NSDictionary<NSString *, NSArray<NSString *> *> *)siteExceptions;
- (BOOL)isMediaOffHost:(nullable NSString *)host;
- (BOOL)isColorMixOffHost:(nullable NSString *)host;

- (void)ensureUserAgentConsistency;

@end

NS_ASSUME_NONNULL_END

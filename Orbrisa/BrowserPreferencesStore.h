#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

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
- (void)clearMobileFallbackHosts;
- (BOOL)isBuiltInPhonePageHost:(NSString *)host;

/// Sites whose media took the page down: their pages are made without in-page video from then on. The app's own
/// player still plays what it finds there. Matched by exact host, "www." aside, so one part of a portal does
/// not switch off the rest.
@property (nonatomic, readonly) NSArray<NSString *> *mediaOffHosts;
- (BOOL)isMediaOffHost:(nullable NSString *)host;
- (void)addMediaOffHost:(nullable NSString *)host;
- (void)removeMediaOffHost:(nullable NSString *)host;
- (void)clearMediaOffHosts;
// Hosts whose pages died with their media already off: opened without color-mix(), which aborts this engine.
- (BOOL)isColorMixOffHost:(nullable NSString *)host;
- (void)addColorMixOffHost:(nullable NSString *)host;

- (void)ensureUserAgentConsistency;

@end

NS_ASSUME_NONNULL_END

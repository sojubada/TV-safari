#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@protocol BrowserWebViewDelegate <NSObject>

@optional
- (BOOL)webView:(id _Nonnull)webView shouldStartLoadWithRequest:(NSURLRequest * _Nullable)request navigationType:(NSInteger)navigationType;
- (BOOL)webView:(id _Nonnull)webView shouldCreateNewTabWithRequest:(NSURLRequest * _Nullable)request navigationType:(NSInteger)navigationType;
- (void)webViewDidStartLoad:(id _Nonnull)webView;
- (void)webViewDidCommitNavigation:(id _Nonnull)webView;
- (void)webViewDidFinishLoad:(id _Nonnull)webView;
/// `isCurrent` is NO when the load that failed is not the newest one: a later address has already been asked for.
- (void)webView:(id _Nonnull)webView didFailLoadWithError:(NSError * _Nonnull)error isCurrent:(BOOL)isCurrent;
/// The page's server has answered with this status. YES drops the answer: the delegate loads something else.
- (BOOL)webView:(id _Nonnull)webView shouldReplaceAnswerWithStatus:(NSInteger)status forURL:(NSURL * _Nullable)URL;
/// A load was asked for. Sent before WebKit is, so a watchdog can start even
/// when the page process never answers (it then never sends DidStartLoad).
- (void)webView:(id _Nonnull)webView didRequestLoadOfURL:(NSURL * _Nullable)URL;
/// The web content process ended. Without a reload the page keeps showing
/// what it had drawn and nothing below it ever appears.
- (void)browserWebViewWebContentProcessDidTerminate:(id _Nonnull)webView;
/// The process that draws the page and plays its media died twice within a minute of the load. The page is
/// still there but stays blank.
- (void)browserWebViewMediaProcessKeepsDying:(id _Nonnull)webView;
/// window.open from the page: return a web view made with WebKit's `configuration` (initWithPopupConfiguration:)
/// shown as a tab, without loading anything — WebKit loads it and keeps window.opener linked (sign-in and
/// payment windows report back through it). nil = open the address in a plain new tab instead.
- (nullable id)webView:(id _Nonnull)webView createPopupWebViewWithConfiguration:(id _Nonnull)configuration request:(NSURLRequest * _Nullable)request;
/// The page called window.close() on a window it opened.
- (void)browserWebViewDidRequestClose:(id _Nonnull)webView;

@end

/// One line for the log: whether the tvOS 16 media fix is in and how media is set up.
FOUNDATION_EXPORT NSString *BrowserMediaSafetySummary(void);
FOUNDATION_EXPORT NSString *BrowserStorageSummary(void);
/// NSUserDefaults key. NO (default): pages are kept off AVFoundation, the
/// tvOS 16 crash path. YES: Orbrisa's original media setup.
FOUNDATION_EXPORT NSString * const BrowserMediaPlaybackEnabledDefaultsKey;
/// The same switch as a value (on unless set to NO).
FOUNDATION_EXPORT BOOL BrowserMediaPlaybackWanted(void);
/// NSUserDefaults key for the ad and tracker blocker (on unless set to NO).
FOUNDATION_EXPORT NSString * const BrowserContentBlockingEnabledDefaultsKey;

FOUNDATION_EXPORT NSString * const BrowserForceDarkPagesDidChangeNotification;

@interface BrowserWebView : UIView

@property (nullable, nonatomic, weak) id<BrowserWebViewDelegate> delegate;
@property (nullable, nonatomic, readonly, strong) NSURLRequest *request;
@property (nullable, nonatomic, readonly, strong) UIScrollView *scrollView;
@property (nullable, nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, getter=canGoBack) BOOL canGoBack;
@property (nonatomic, readonly, getter=canGoForward) BOOL canGoForward;
@property (nonatomic, readonly, getter=isLoading) BOOL loading;
/// The WKWebView inside (nil if WebKit could not make one). Handed back to WebKit for pop-up windows.
@property (nonatomic, readonly, nullable, strong) id runtimeWebView;
@property (nonatomic) BOOL scalesPageToFit;

/// Whole-page magnification for every tab, like Ctrl + on a PC: text, images and layout grow together and the
/// page lays out for a narrower window (150 % = 1280 wide, 200 % = 960). From 3 m on a 55-inch set, a 1920-wide
/// desktop page reads at about half the size it has on a PC monitor. NSUserDefaults "PageZoomPercent", 100-200, default 150.
+ (NSUInteger)pageZoomPercent;
+ (void)setPageZoomPercent:(NSUInteger)percent;
/// "Fit Page Width" (default on): a page whose text sits in a narrow fixed column is zoomed further, up to
/// 200 %, so the column fills ~88 % of the screen. The Page Zoom setting is the minimum. NSUserDefaults "FitPageWidth".
@property (class, nonatomic) BOOL fitsPageWidth;
/// "Thicker Text" (default on): a thin outline on every glyph so thin PC fonts read from 3 m.
/// NSUserDefaults "ThickerText".
@property (class, nonatomic) BOOL thickerText;
/// The page's layout width in CSS pixels (window.innerWidth), kept up to date without asking the page
/// synchronously: set when a zoom is applied, corrected by every check and measurement, refreshed after each
/// page load. 0 = not known yet. Mouse paths map pointer -> page coordinates with it and never wait.
@property (nonatomic) CGFloat cachedLayoutWidth;
/// Runs a script without waiting; the answer arrives on the main queue (string or nil, error).
- (void)evaluateJavaScript:(NSString *)script completion:(nullable void (^)(NSString * _Nullable result, NSError * _Nullable error))completion;

- (instancetype)initWithCoder:(NSCoder *)coder NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithUserAgent:(NSString * _Nullable)userAgent
      allowsInlineMediaPlayback:(BOOL)allowsInlineMediaPlayback NS_DESIGNATED_INITIALIZER;
/// A pop-up window (window.open). `configuration` is the one WebKit hands to createWebView…; it shares the
/// opener's page scripts, rule list and message handler, so nothing is installed again.
- (instancetype)initWithPopupConfiguration:(id _Nonnull)configuration userAgent:(NSString * _Nullable)userAgent NS_DESIGNATED_INITIALIZER;

- (void)loadRequest:(NSURLRequest * _Nullable)request;
// The pages behind and ahead of the shown one, to hand to the web view that takes this one's place. nil when there are none.
- (id _Nullable)pageHistory;
- (void)loadRequest:(NSURLRequest * _Nullable)request afterPageHistory:(id _Nullable)history;
/// Cancels whatever is loading.
- (void)stopLoading;
/// Shows a page made in the app (the diagnostic log).
- (void)loadHTMLString:(NSString *)html;
/// How many times this web view's page process has ended.
@property (nonatomic, readonly) NSUInteger webContentTerminationCount;
- (void)reload;
- (void)goBack;
/// Back for the viewer. A page that sends the viewer straight back to where they came from is passed over;
/// `noEarlierPage` runs when nothing lies before it.
- (void)goBackPastBounces:(void (^)(void))noEarlierPage;
/// Call for every click of the viewer: videos may start, and Back knows the page was used.
- (void)noteUserClick;
/// A load has been asked for or has begun, and nothing of it is shown yet.
@property (nonatomic, readonly) BOOL hasPendingNavigation;
/// Counts the loads of this web view; in the log it ties the start, the end and the failure of one load together.
@property (nonatomic, readonly) NSUInteger navigationNumber;
/// 0 when there is no page process (or WebKit does not say: then -1).
@property (nonatomic, readonly) NSInteger webProcessIdentifier;
- (void)goForward;
- (nullable NSString *)stringByEvaluatingJavaScriptFromString:(NSString * _Nonnull)script;
- (NSString * _Nonnull)runtimeMediaPreferenceReport;
- (void)setUserAgent:(NSString * _Nullable)userAgent;
- (void)pauseAllMediaPlayback;
- (void)setPageMediaAllowed:(BOOL)allowed;
- (void)setColorMixAllowed:(BOOL)allowed;
/// Takes the ad blocker out of this web view, or puts it back, from the next load on.
- (void)setContentBlockingAllowed:(BOOL)allowed;
/// Dark mode for websites: light pages are shown dark. Saved across launches.
@property (class, nonatomic) BOOL forceDarkPages;
/// With dark mode on: 0 = automatic (follows the Apple TV), 1 = light, 2 = dark – for the pages and the app.
@property (class, nonatomic) NSInteger appearanceMode;
/// YES when pages should be shown dark right now (dark mode on, and the mode says dark).
+ (BOOL)websitesShouldBeDark;
/// Applies the light/dark choice to the app's windows (automatic when dark mode is off).
+ (void)applyAppearanceToWindows;
/// Presses "accept all" on cookie banners automatically. On by default.
@property (class, nonatomic) BOOL autoAcceptCookies;
/// Presses "necessary only" / "reject all" on cookie banners instead; wins over autoAcceptCookies. Off by default.
@property (class, nonatomic) BOOL refusesOptionalCookies;
/// YES while the app is already waiting for an answer from a page (nested waits are skipped).
+ (BOOL)isWaitingForPage;
/// Lets the run loop run for a moment while waiting for the page, without stacking up further waits.
+ (void)waitBrieflyForPage:(NSTimeInterval)interval;
/// Video streams the page loaded in the background (HLS .m3u8 or video files), newest page only.
/// Each entry: @"url", @"type" (hls / file / dash), @"source" (media / network), @"page".
@property (nonatomic, readonly, copy) NSArray<NSDictionary<NSString *, NSString *> *> *capturedMediaStreams;
/// The stream the Apple TV player can most likely play (HLS first, then a plain video file), or nil.
- (nullable NSDictionary<NSString *, NSString *> *)bestCapturedMediaStream;
/// All streams the Apple TV player could play, best first (adverts, previews and stream pieces left out or last).
- (NSArray<NSDictionary<NSString *, NSString *> *> *)playableCapturedMediaStreams;
/// A stream that turned out to be an advert (short clip that ended): never offered again on this page.
- (void)markCapturedStreamAsAdvert:(NSString *)URLString;
/// The best stream taken from the player's own configuration on the page (the real video, no advert), if any.
- (nullable NSDictionary<NSString *, NSString *> *)pageConfigMediaStream;
/// Skips adverts on the page (to their end) and starts the real video, so the page loads its real stream.
- (void)skipPageAdvertsAndPlayMainVideo;
/// The user agent the page is loaded with.
@property (nonatomic, readonly, copy) NSString *browserUserAgent;
/// Colours everything around the page itself (the space above it under the top bar and any overscroll area).
- (void)setPageEdgeColor:(UIColor *)color;

+ (nullable NSData *)cookieDataRepresentation;
+ (NSArray<NSHTTPCookie *> * _Nonnull)allCookies;
+ (void)restoreCookiesFromData:(NSData * _Nullable)cookieData;
+ (void)clearCachedDataWithCompletion:(void (^ _Nullable)(void))completion;
/// Removes only what can be fetched again (disk/memory/fetch caches, service
/// worker caches). Cookies, logins and site storage stay.
+ (void)trimCachesWithCompletion:(void (^ _Nullable)(void))completion;
+ (void)clearCookiesWithCompletion:(void (^ _Nullable)(void))completion;
+ (void)resetWebsiteDataWithCompletion:(void (^ _Nullable)(void))completion;

@end

NS_ASSUME_NONNULL_END

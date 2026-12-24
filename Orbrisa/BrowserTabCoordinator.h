#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class BrowserNavigationService;
@class BrowserPreferencesStore;
@class BrowserSessionStore;
@class BrowserTabViewModel;
@class BrowserTopBarView;
@class BrowserViewModel;
@class BrowserWebView;

NS_ASSUME_NONNULL_BEGIN

@protocol BrowserTabCoordinatorHost <NSObject>

- (void)browserTabCoordinatorPresentViewController:(UIViewController *)viewController;
- (void)browserTabCoordinatorUpdateTextFontSize;
- (BOOL)browserTabCoordinatorIsCursorModeEnabled;
- (BOOL)browserTabCoordinatorIsTabOverviewVisible;

@end

@interface BrowserTabCoordinator : NSObject

@property (nonatomic, readonly, nullable) BrowserWebView *activeWebView;
@property (nonatomic, readonly, nullable) BrowserTabViewModel *activeTab;
@property (nonatomic, copy) NSString *requestURL;
@property (nonatomic, copy) NSString *previousURL;

- (instancetype)initWithHost:(id<BrowserTabCoordinatorHost>)host
                   viewModel:(BrowserViewModel *)viewModel
            preferencesStore:(BrowserPreferencesStore *)preferencesStore
           navigationService:(BrowserNavigationService *)navigationService
                sessionStore:(BrowserSessionStore *)sessionStore
           browserContainerView:(UIView *)browserContainerView
                    rootView:(UIView *)rootView
                  topMenuView:(BrowserTopBarView *)topMenuView
                  cursorView:(UIImageView *)cursorView
     manualScrollPanRecognizer:(UIPanGestureRecognizer *)manualScrollPanRecognizer
             webViewDelegate:(id)webViewDelegate
         scrollViewAllowBounces:(BOOL)scrollViewAllowBounces NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

- (void)restoreInitialStateOrCreateFirstTab;
- (void)webViewDidAppear;
- (void)loadHomePage;
- (void)createNewTabLoadingHomePage:(BOOL)loadHomePage;
- (BOOL)createNewTabWithRequest:(NSURLRequest *)request;
- (void)switchToTabAtIndex:(NSInteger)tabIndex;
/// window.open: a tab around a web view made from WebKit's configuration (nothing is loaded by us). nil if no room.
- (nullable BrowserWebView *)createPopupTabWithConfiguration:(id)configuration request:(nullable NSURLRequest *)request;
/// window.close() on a pop-up: close its tab and return to the tab that opened it.
- (void)closePopupTabForWebView:(BrowserWebView *)webView;
- (void)closeTabAtIndex:(NSInteger)tabIndex;
/// Puts a new tab with no history in place of the active one and loads the
/// request in it, so Back from there cannot return to the old pages.
- (void)replaceActiveTabWithFreshTabLoadingRequest:(NSURLRequest *)request;
- (void)recreateActiveWebViewPreservingCurrentURL;
/// The same with an address: after a page death or a hang the page wanted is the one being loaded, not the one shown.
- (void)recreateActiveWebViewLoadingURLString:(nullable NSString *)URLString;
/// Drops the web views of tabs not on screen (memory warning). Their address
/// and scroll position are kept; switching back loads them again.
- (NSUInteger)releaseBackgroundTabWebViews;
- (void)captureSnapshotForCurrentTab;
- (void)prepareTabOverviewThumbnails;
- (void)persistSession;
- (void)handleWebViewPanGesture:(UIPanGestureRecognizer *)gestureRecognizer;
- (void)webViewDidStartLoad:(id)webView;
- (void)webViewDidFinishLoad:(id)webView;
- (void)webViewDidCommitNavigation:(id)webView;
- (void)prepareTabForRequest:(NSURLRequest *)request webView:(id)webView;
- (void)setTopNavigationVisible:(BOOL)visible;
- (BrowserTabViewModel *)tabForWebView:(id)webView;
- (BOOL)isPrimaryDocumentRequest:(NSURLRequest *)request;
/// Writes the open tabs and the favorites for the Top Shelf (home screen row) and asks tvOS to reload it.
- (void)updateTopShelf;
/// Logs what the Top Shelf extension last saw (diagnostics).
/// Opens a link from the Top Shelf (orbrisa://tab?... or orbrisa://favorite?...): switches to that tab or opens a new one.
- (void)openAppURL:(NSURL *)URL;

@end

NS_ASSUME_NONNULL_END

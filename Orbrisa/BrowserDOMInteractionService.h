#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class BrowserWebView;

NS_ASSUME_NONNULL_BEGIN

@interface BrowserDOMInteractionService : NSObject

- (CGPoint)DOMPointForCursorOrigin:(CGPoint)cursorOrigin
                            inView:(UIView *)containerView
                           webView:(BrowserWebView *)webView;
- (NSString *)evaluateResolvedElementJavaScriptAtPoint:(CGPoint)point
                                                webView:(BrowserWebView *)webView
                                                   body:(NSString *)body;
- (NSString *)evaluateEditableElementJavaScriptAtPoint:(CGPoint)point
                                                webView:(BrowserWebView *)webView
                                                   body:(NSString *)body;
/// On a YouTube page: the player container under the point ("#movie_player", "ytm-player" …), or "" if none.
- (NSString *)youTubePlayerAreaAtDOMPoint:(CGPoint)point webView:(BrowserWebView *)webView;
- (NSString *)evaluateHoverStateJavaScriptAtPoint:(CGPoint)point
                                           webView:(BrowserWebView *)webView;
/// Same question without waiting: the mouse asks it many times a second and must never block the main thread.
- (void)hoverStateAtPoint:(CGPoint)point
                  webView:(BrowserWebView *)webView
               completion:(void (^)(BOOL overLink))completion;
- (NSString *)javaScriptEscapedString:(NSString *)string;
/// Scrolls the scrollable box under the point (or the window), for pages
/// that scroll inside a container. YES when something moved.
/// The same scroll without waiting for the page (mouse wheel and drag). Completion on the main queue.
- (void)scrollActiveContainerByX:(CGFloat)dx
                               y:(CGFloat)dy
                         atPoint:(CGPoint)domPoint
                         webView:(BrowserWebView *)webView
                      completion:(void (^)(BOOL moved))completion;
- (BOOL)scrollActiveContainerByX:(CGFloat)dx
                               y:(CGFloat)dy
                         atPoint:(CGPoint)domPoint
                         webView:(BrowserWebView *)webView;
- (NSDictionary *)videoInfoAtDOMPoint:(CGPoint)point
                               webView:(BrowserWebView *)webView;
- (NSDictionary *)linkInfoAtDOMPoint:(CGPoint)point
                              webView:(BrowserWebView *)webView;
- (NSDictionary *)directVideoInfoAtDOMPoint:(CGPoint)point
                                     webView:(BrowserWebView *)webView;
- (BOOL)isVideoActivationTargetAtDOMPoint:(CGPoint)point
                                   webView:(BrowserWebView *)webView;
- (BOOL)isVideoDismissTargetAtDOMPoint:(CGPoint)point
                                webView:(BrowserWebView *)webView;
- (NSDictionary *)primedVideoInfoAtDOMPoint:(CGPoint)point
                                     webView:(BrowserWebView *)webView;
- (NSDictionary *)activateVideoTargetAtDOMPoint:(CGPoint)point
                                         webView:(BrowserWebView *)webView
                                         timeout:(NSTimeInterval)timeout;

@end

NS_ASSUME_NONNULL_END

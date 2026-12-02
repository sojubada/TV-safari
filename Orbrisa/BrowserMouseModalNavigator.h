#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Mouse use while a window sits on top of the browser (question windows such as the favourites list or
/// "Exit App?", sliders, menus). tvOS has no pointer for these, and there is no API to move focus in a
/// direction, so:
///   - a pointer of its own is drawn above everything in the window;
///   - the focusable item under the pointer is asked for focus through preferredFocusEnvironments
///     (the documented way to request focus; the top window's class gets a small override for it);
///   - left click activates the focused item (alert action, button, table or collection cell);
///   - right click = Menu (the alert's Cancel action, otherwise the window closes);
///   - the wheel steps focus to the previous/next item from top to bottom.
/// Before 1.4.2 every mouse move and left click was dropped while such a window was shown (diag 1.4.1).
@interface BrowserMouseModalNavigator : NSObject

- (instancetype)initWithCursorImage:(nullable UIImage *)image size:(CGSize)size;

/// Called with YES when this pointer appears over a window and NO when it goes away, so the page pointer
/// can step aside: one pointer on screen at a time.
@property (nonatomic, copy, nullable) void (^activeChanged)(BOOL active);

- (void)moveBy:(CGPoint)delta inController:(UIViewController *)controller;
- (void)primaryClickInController:(UIViewController *)controller;
- (void)secondaryClickInController:(UIViewController *)controller;
- (void)wheel:(NSInteger)notches inController:(UIViewController *)controller;
/// The window went away: hide the pointer.
- (void)end;

@end

NS_ASSUME_NONNULL_END

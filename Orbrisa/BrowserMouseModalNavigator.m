#import "BrowserMouseModalNavigator.h"
#import "BrowserDiagnosticsLog.h"
#import <objc/runtime.h>

static const void *kBrowserMouseFocusTargetKey = &kBrowserMouseFocusTargetKey;

/// Gives `cls` a preferredFocusEnvironments that returns the view the mouse asked for (while one is set)
/// and otherwise behaves exactly as before. Installed once per class, only for classes the mouse meets.
static void BrowserInstallMouseFocusOverride(Class cls) {
    static NSMutableSet<NSString *> *installed;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        installed = [NSMutableSet set];
    });
    NSString *name = NSStringFromClass(cls);
    if (name == nil || [installed containsObject:name]) {
        return;
    }
    [installed addObject:name];

    SEL selector = @selector(preferredFocusEnvironments);
    Method method = class_getInstanceMethod(cls, selector);
    if (method == NULL) {
        return;
    }
    IMP original = method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(^NSArray *(id receiver) {
        id target = objc_getAssociatedObject(receiver, kBrowserMouseFocusTargetKey);
        if (target != nil) {
            return @[target];
        }
        return ((NSArray *(*)(id, SEL))original)(receiver, selector);
    });
    // Added on the class itself when inherited (the superclass keeps its own), replaced when the class has one.
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
        method_setImplementation(method, replacement);
    }
}

static BOOL BrowserViewIsShown(UIView *view) {
    for (UIView *v = view; v != nil; v = v.superview) {
        if (v.hidden || v.alpha < 0.01) {
            return NO;
        }
    }
    return view.window != nil;
}

static void BrowserCollectFocusableViews(UIView *view, NSMutableArray<UIView *> *result) {
    if (view.hidden || view.alpha < 0.01) {
        return;
    }
    if (view.canBecomeFocused) {
        [result addObject:view];
    }
    for (UIView *subview in view.subviews) {
        BrowserCollectFocusableViews(subview, result);
    }
}

static void BrowserCollectLabelTexts(UIView *view, NSMutableArray<NSString *> *texts) {
    if ([view isKindOfClass:[UILabel class]] && ((UILabel *)view).text.length > 0) {
        [texts addObject:((UILabel *)view).text];
    }
    if ([view isKindOfClass:[UIButton class]] && [((UIButton *)view) titleForState:UIControlStateNormal].length > 0) {
        [texts addObject:[((UIButton *)view) titleForState:UIControlStateNormal]];
    }
    if (view.accessibilityLabel.length > 0) {
        [texts addObject:view.accessibilityLabel];
    }
    for (UIView *subview in view.subviews) {
        BrowserCollectLabelTexts(subview, texts);
    }
}

@interface BrowserMouseModalNavigator ()
@property (nonatomic, strong) UIImageView *cursorView;
@property (nonatomic) CGPoint position;          // window coordinates
@property (nonatomic) BOOL positioned;
@property (nonatomic, weak) UIViewController *lastController;
@property (nonatomic, weak) UIView *lastRequested;
@property (nonatomic) NSUInteger focusRequests;
@property (nonatomic) NSUInteger focusMisses;
@property (nonatomic) BOOL loggedFirstResult;
@property (nonatomic, strong) NSTimer *watchTimer;
@end

@implementation BrowserMouseModalNavigator

- (instancetype)initWithCursorImage:(UIImage *)image size:(CGSize)size {
    self = [super init];
    if (self) {
        _cursorView = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, MAX(size.width, 24.0), MAX(size.height, 24.0))];
        _cursorView.image = image;
        _cursorView.userInteractionEnabled = NO;
        _cursorView.contentMode = UIViewContentModeScaleAspectFit;
        if (image == nil) {
            _cursorView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.9];
            _cursorView.layer.cornerRadius = 12.0;
            _cursorView.layer.borderColor = UIColor.blackColor.CGColor;
            _cursorView.layer.borderWidth = 2.0;
        }
    }
    return self;
}

#pragma mark - Pointer

- (UIView *)focusedView {
    id focused = UIScreen.mainScreen.focusedItem;
    return [focused isKindOfClass:[UIView class]] ? focused : nil;
}

- (void)beginInController:(UIViewController *)controller {
    UIWindow *window = controller.view.window;
    if (window == nil) {
        return;
    }
    if (self.lastController != controller) {
        self.lastController = controller;
        self.positioned = NO;
        self.lastRequested = nil;
        BrowserInstallMouseFocusOverride(controller.class);
        BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse modal", nil,
                        [NSString stringWithFormat:@"%@ title=%@ focusable=%lu", NSStringFromClass(controller.class),
                         controller.title ?: ([controller isKindOfClass:[UIAlertController class]] ? ((UIAlertController *)controller).title : nil) ?: @"-",
                         (unsigned long)[self focusableViewsInController:controller].count]);
    }
    if (!self.positioned) {
        // Start on the item that has focus, so the first move continues from where the eye already is.
        UIView *focused = [self focusedView];
        CGRect bounds = window.bounds;
        self.position = (focused != nil && focused.window == window)
            ? [focused convertPoint:CGPointMake(CGRectGetMidX(focused.bounds), CGRectGetMidY(focused.bounds)) toView:window]
            : CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
        self.positioned = YES;
    }
    if (self.cursorView.superview != window) {
        [self.cursorView removeFromSuperview];
        [window addSubview:self.cursorView];
        if (self.activeChanged != nil) {
            self.activeChanged(YES);
        }
    }
    if (self.watchTimer == nil) {
        // The window can close without a mouse event (remote Menu, its own button, a timeout): the pointer
        // must go with it instead of staying on the page until the mouse moves again.
        __weak typeof(self) weakSelf = self;
        self.watchTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(__unused NSTimer *timer) {
            UIViewController *controller = weakSelf.lastController;
            if (controller == nil || controller.view.window == nil || controller.isBeingDismissed) {
                [weakSelf end];
            }
        }];
    }
    [window bringSubviewToFront:self.cursorView];
    self.cursorView.hidden = NO;
    self.cursorView.frame = (CGRect){self.position, self.cursorView.bounds.size};
}

- (void)end {
    [self.watchTimer invalidate];
    self.watchTimer = nil;
    if (self.cursorView.superview != nil) {
        [self.cursorView removeFromSuperview];
        if (self.activeChanged != nil) {
            self.activeChanged(NO);
        }
    }
    if (self.lastController != nil) {
        BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse modal", nil,
                        [NSString stringWithFormat:@"closed; focus requests=%lu missed=%lu",
                         (unsigned long)self.focusRequests, (unsigned long)self.focusMisses]);
    }
    self.lastController = nil;
    self.positioned = NO;
    self.focusRequests = 0;
    self.focusMisses = 0;
}

- (NSArray<UIView *> *)focusableViewsInController:(UIViewController *)controller {
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    BrowserCollectFocusableViews(controller.view, views);
    NSMutableArray<UIView *> *shown = [NSMutableArray array];
    for (UIView *view in views) {
        if (BrowserViewIsShown(view)) {
            [shown addObject:view];
        }
    }
    return shown;
}

- (void)moveBy:(CGPoint)delta inController:(UIViewController *)controller {
    [self beginInController:controller];
    UIWindow *window = controller.view.window;
    if (window == nil) {
        return;
    }
    CGRect bounds = window.bounds;
    self.position = CGPointMake(MIN(MAX(self.position.x + delta.x, 0.0), CGRectGetMaxX(bounds) - 2.0),
                                MIN(MAX(self.position.y + delta.y, 0.0), CGRectGetMaxY(bounds) - 2.0));
    self.cursorView.frame = (CGRect){self.position, self.cursorView.bounds.size};

    // The smallest focusable item under the pointer.
    UIView *target = nil;
    CGFloat targetArea = CGFLOAT_MAX;
    for (UIView *view in [self focusableViewsInController:controller]) {
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (CGRectContainsPoint(frame, self.position)) {
            CGFloat area = frame.size.width * frame.size.height;
            if (area < targetArea) {
                target = view;
                targetArea = area;
            }
        }
    }
    if (target != nil && target != [self focusedView] && target != self.lastRequested) {
        [self requestFocusOn:target inController:controller];
    }
}

- (void)requestFocusOn:(UIView *)target inController:(UIViewController *)controller {
    self.lastRequested = target;
    self.focusRequests++;
    objc_setAssociatedObject(controller, kBrowserMouseFocusTargetKey, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [controller setNeedsFocusUpdate];
    [controller updateFocusIfNeeded];
    objc_setAssociatedObject(controller, kBrowserMouseFocusTargetKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BOOL moved = [self focusedView] == target;
    if (!moved) {
        self.focusMisses++;
    }
    if (!self.loggedFirstResult || !moved) {
        // The first answer tells whether the override works at all; misses are always worth a line.
        self.loggedFirstResult = YES;
        if (moved) {
            BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse focus", nil,
                            [NSString stringWithFormat:@"moved to %@ in %@", NSStringFromClass(target.class), NSStringFromClass(controller.class)]);
        } else {
            BrowserDiagWarn(BrowserDiagCategoryInput, @"mouse focus", nil,
                            [NSString stringWithFormat:@"not moved to %@ in %@ (focused %@)", NSStringFromClass(target.class),
                             NSStringFromClass(controller.class), NSStringFromClass([self focusedView].class) ?: @"nothing"]);
        }
    }
}

#pragma mark - Wheel

- (void)wheel:(NSInteger)notches inController:(UIViewController *)controller {
    [self beginInController:controller];
    NSArray<UIView *> *views = [[self focusableViewsInController:controller] sortedArrayUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGRect fa = [a convertRect:a.bounds toView:nil], fb = [b convertRect:b.bounds toView:nil];
        if (fabs(CGRectGetMinY(fa) - CGRectGetMinY(fb)) > 4.0) {
            return CGRectGetMinY(fa) < CGRectGetMinY(fb) ? NSOrderedAscending : NSOrderedDescending;
        }
        return CGRectGetMinX(fa) < CGRectGetMinX(fb) ? NSOrderedAscending : NSOrderedDescending;
    }];
    if (views.count == 0) {
        return;
    }
    UIView *focused = [self focusedView];
    NSInteger index = -1;
    for (NSInteger i = 0; i < (NSInteger)views.count; i++) {
        if (focused == views[i] || [focused isDescendantOfView:views[i]]) {
            index = i;
            break;
        }
    }
    // Wheel away from the user (positive) = up the list.
    NSInteger next = index < 0 ? 0 : MIN(MAX(index - notches, 0), (NSInteger)views.count - 1);
    UIView *target = views[next];
    if (target != focused) {
        [self requestFocusOn:target inController:controller];
    }
    UIWindow *window = controller.view.window;
    if (window != nil) {
        self.position = [target convertPoint:CGPointMake(CGRectGetMidX(target.bounds), CGRectGetMidY(target.bounds)) toView:window];
        self.cursorView.frame = (CGRect){self.position, self.cursorView.bounds.size};
    }
}

#pragma mark - Clicks

- (void)triggerAlertAction:(UIAlertAction *)action inAlert:(UIAlertController *)alert {
    BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse modal click", nil,
                    [NSString stringWithFormat:@"alert action \"%@\"", action.title ?: @"-"]);
    if (!action.enabled) {
        return;
    }
    // The handler UIKit itself calls; running it after the window has gone matches the system order.
    void (^handler)(UIAlertAction *) = nil;
    @try {
        handler = [action valueForKey:@"handler"];
    } @catch (__unused NSException *exception) {
        handler = nil;
    }
    [alert dismissViewControllerAnimated:YES completion:^{
        if (handler != nil) {
            handler(action);
        }
    }];
}

- (void)primaryClickInController:(UIViewController *)controller {
    [self beginInController:controller];
    UIView *focused = [self focusedView];
    if (focused == nil) {
        BrowserDiagWarn(BrowserDiagCategoryInput, @"mouse modal click", nil, @"nothing focused");
        return;
    }
    if ([focused isKindOfClass:[UITextField class]] || [focused isKindOfClass:[UITextView class]]) {
        BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse modal click", nil, @"text field: keyboard");
        [focused becomeFirstResponder];
        return;
    }
    if ([controller isKindOfClass:[UIAlertController class]]) {
        UIAlertController *alert = (UIAlertController *)controller;
        NSMutableArray<NSString *> *texts = [NSMutableArray array];
        BrowserCollectLabelTexts(focused, texts);
        for (UIAlertAction *action in alert.actions) {
            if (action.title.length > 0 && [texts containsObject:action.title]) {
                [self triggerAlertAction:action inAlert:alert];
                return;
            }
        }
        BrowserDiagWarn(BrowserDiagCategoryInput, @"mouse modal click", nil,
                        [NSString stringWithFormat:@"no alert action matches the focused %@ (texts=%@)",
                         NSStringFromClass(focused.class), [texts componentsJoinedByString:@"|"]]);
        return;
    }
    for (UIView *view = focused; view != nil && view != controller.view.superview; view = view.superview) {
        if ([view isKindOfClass:[UIControl class]] && ((UIControl *)view).enabled) {
            BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse modal click", nil, [NSString stringWithFormat:@"control %@", NSStringFromClass(view.class)]);
            [(UIControl *)view sendActionsForControlEvents:UIControlEventPrimaryActionTriggered | UIControlEventTouchUpInside];
            return;
        }
        if ([view isKindOfClass:[UITableViewCell class]]) {
            UITableView *table = nil;
            for (UIView *up = view.superview; up != nil; up = up.superview) {
                if ([up isKindOfClass:[UITableView class]]) { table = (UITableView *)up; break; }
            }
            NSIndexPath *indexPath = [table indexPathForCell:(UITableViewCell *)view];
            if (indexPath != nil && [table.delegate respondsToSelector:@selector(tableView:didSelectRowAtIndexPath:)]) {
                BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse modal click", nil,
                                [NSString stringWithFormat:@"table row %ld/%ld", (long)indexPath.section, (long)indexPath.row]);
                [table.delegate tableView:table didSelectRowAtIndexPath:indexPath];
                return;
            }
        }
        if ([view isKindOfClass:[UICollectionViewCell class]]) {
            UICollectionView *collection = nil;
            for (UIView *up = view.superview; up != nil; up = up.superview) {
                if ([up isKindOfClass:[UICollectionView class]]) { collection = (UICollectionView *)up; break; }
            }
            NSIndexPath *indexPath = [collection indexPathForCell:(UICollectionViewCell *)view];
            if (indexPath != nil && [collection.delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]) {
                BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse modal click", nil,
                                [NSString stringWithFormat:@"collection item %ld/%ld", (long)indexPath.section, (long)indexPath.item]);
                [collection.delegate collectionView:collection didSelectItemAtIndexPath:indexPath];
                return;
            }
        }
    }
    BrowserDiagWarn(BrowserDiagCategoryInput, @"mouse modal click", nil,
                    [NSString stringWithFormat:@"focused %@ in %@ has no action to run", NSStringFromClass(focused.class), NSStringFromClass(controller.class)]);
}

- (void)secondaryClickInController:(UIViewController *)controller {
    if ([controller isKindOfClass:[UIAlertController class]]) {
        UIAlertController *alert = (UIAlertController *)controller;
        for (UIAlertAction *action in alert.actions) {
            if (action.style == UIAlertActionStyleCancel) {
                [self triggerAlertAction:action inAlert:alert];
                return;
            }
        }
    }
    BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse modal click", nil,
                    [NSString stringWithFormat:@"right: close %@", NSStringFromClass(controller.class)]);
    [controller.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

@end

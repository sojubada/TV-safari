//
//  ViewController.m
//  Orbrisa
//
//  Created by Steven Troughton-Smith on 20/09/2015.
//  Improved by Jip van Akker on 14/10/2015 through 10/01/2019
//

#import <errno.h>
#import "BrowserMenuCoordinator.h"
#import "BrowserPagePopups.h"
#import "BrowserLocalization.h"
#import "BrowserLog.h"
#import "BrowserDOMInteractionService.h"
#import "BrowserNavigationService.h"
#import "BrowserPageActionCoordinator.h"
#import "BrowserPreferencesStore.h"
#import "BrowserRemoteInputController.h"
#import "BrowserX1MouseController.h"
#import "BrowserMouseModalNavigator.h"
#import "BrowserNativeVideoPlayerViewController.h"
#import "BrowserSessionStore.h"
#import "BrowserTabViewModel.h"
#import "BrowserTabCoordinator.h"
#import "BrowserTabOverviewController.h"
#import "BrowserVideoPlaybackCoordinator.h"
#import "BrowserViewModel.h"
#import "BrowserReaderViewController.h"
#import "BrowserFeedStore.h"
#import "BrowserFeedsViewController.h"
#import "BrowserHardwareKeyboardController.h"
#import "BrowserDiagnosticsLog.h"
#import "BrowserContentBlockerController.h"
#import "ViewController.h"
#import "AppDelegate.h"

static NSString * const kBrowserGlobalSelectPressEndedNotification = @"BrowserGlobalSelectPressEndedNotification";

#pragma mark - Usage guide (Siri Remote)

typedef NS_ENUM(NSInteger, BrowserRemoteIconKind) {
    BrowserRemoteIconKindSwipe = 0,     // finger on the clickpad surface
    BrowserRemoteIconKindCenter,        // clicking the middle of the clickpad
    BrowserRemoteIconKindRingUp,
    BrowserRemoteIconKindRingDown,
    BrowserRemoteIconKindRingAll,       // clicking the ring up/down/left/right
    BrowserRemoteIconKindBack,          // the "<" back button
    BrowserRemoteIconKindPlayPause,
    BrowserRemoteIconKindRedButton
};

static UIImage *BrowserGuideSymbol(NSArray<NSString *> *names, CGFloat pointSize) {
    if (@available(tvOS 13, *)) {
        UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:pointSize weight:UIImageSymbolWeightSemibold];
        for (NSString *name in names) {
            UIImage *image = [UIImage systemImageNamed:name withConfiguration:configuration];
            if (image != nil) {
                return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            }
        }
    }
    return nil;
}

/// A small drawing of the part of the Siri Remote (silver, clickpad with ring) that is used.
@interface BrowserRemoteIconView : UIView
- (instancetype)initWithKind:(BrowserRemoteIconKind)kind badge:(nullable NSString *)badge;
@end

@implementation BrowserRemoteIconView {
    BrowserRemoteIconKind _kind;
}

- (instancetype)initWithKind:(BrowserRemoteIconKind)kind badge:(NSString *)badge {
    self = [super initWithFrame:CGRectMake(0.0, 0.0, 96.0, 96.0)];
    if (self) {
        _kind = kind;
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        [self.widthAnchor constraintEqualToConstant:96.0].active = YES;
        [self.heightAnchor constraintEqualToConstant:96.0].active = YES;

        UIImage *symbol = nil;
        UIColor *symbolColor = UIColor.whiteColor;
        switch (kind) {
            case BrowserRemoteIconKindSwipe:
                symbol = BrowserGuideSymbol(@[@"hand.draw.fill", @"hand.point.up.left.fill", @"arrow.up.and.down.and.arrow.left.and.right"], 30.0);
                symbolColor = [UIColor colorWithWhite:0.12 alpha:1.0];
                break;
            case BrowserRemoteIconKindBack:
                symbol = BrowserGuideSymbol(@[@"chevron.backward", @"chevron.left"], 30.0);
                break;
            case BrowserRemoteIconKindPlayPause:
                symbol = BrowserGuideSymbol(@[@"playpause.fill", @"playpause"], 28.0);
                break;
            case BrowserRemoteIconKindRedButton:
                symbol = BrowserGuideSymbol(@[@"chevron.down"], 26.0);
                break;
            default:
                break;
        }
        if (symbol != nil) {
            UIImageView *imageView = [[UIImageView alloc] initWithImage:symbol];
            imageView.tintColor = symbolColor;
            imageView.contentMode = UIViewContentModeCenter;
            imageView.frame = CGRectMake(0.0, 0.0, 96.0, 96.0);
            [self addSubview:imageView];
        }

        if (badge.length > 0) {
            UILabel *badgeLabel = [UILabel new];
            badgeLabel.text = badge;
            badgeLabel.font = [UIFont systemFontOfSize:17.0 weight:UIFontWeightBold];
            badgeLabel.textColor = [UIColor colorWithWhite:0.1 alpha:1.0];
            badgeLabel.backgroundColor = [UIColor colorWithRed:1.0 green:0.8 blue:0.0 alpha:1.0];
            badgeLabel.textAlignment = NSTextAlignmentCenter;
            badgeLabel.layer.cornerRadius = 13.0;
            badgeLabel.layer.masksToBounds = YES;
            CGSize size = [badgeLabel sizeThatFits:CGSizeMake(200.0, 26.0)];
            CGFloat width = MAX(34.0, size.width + 16.0);
            badgeLabel.frame = CGRectMake(96.0 - width + 6.0, 96.0 - 26.0, width, 26.0);
            [self addSubview:badgeLabel];
        }
    }
    return self;
}

- (void)drawRect:(CGRect)rect {
    (void)rect;
    CGPoint center = CGPointMake(48.0, 48.0);
    UIColor *line = [UIColor colorWithWhite:1.0 alpha:0.85];
    UIColor *body = [UIColor colorWithWhite:1.0 alpha:0.14];
    UIColor *active = UIColor.whiteColor;

    if (_kind == BrowserRemoteIconKindBack || _kind == BrowserRemoteIconKindPlayPause) {
        // Round button of the remote.
        UIBezierPath *button = [UIBezierPath bezierPathWithArcCenter:center radius:30.0 startAngle:0.0 endAngle:M_PI * 2.0 clockwise:YES];
        [[UIColor colorWithWhite:0.18 alpha:1.0] setFill];
        [button fill];
        [line setStroke];
        button.lineWidth = 2.5;
        [button stroke];
        return;
    }
    if (_kind == BrowserRemoteIconKindRedButton) {
        UIBezierPath *button = [UIBezierPath bezierPathWithArcCenter:center radius:30.0 startAngle:0.0 endAngle:M_PI * 2.0 clockwise:YES];
        [[UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:1.0] setFill];
        [button fill];
        return;
    }

    // Clickpad: outer ring with the touch surface in the middle.
    CGFloat outer = 42.0;
    CGFloat inner = 19.0;
    UIBezierPath *pad = [UIBezierPath bezierPathWithArcCenter:center radius:outer startAngle:0.0 endAngle:M_PI * 2.0 clockwise:YES];
    [(_kind == BrowserRemoteIconKindSwipe ? [UIColor colorWithWhite:1.0 alpha:0.9] : body) setFill];
    [pad fill];
    [line setStroke];
    pad.lineWidth = 2.5;
    [pad stroke];

    if (_kind == BrowserRemoteIconKindSwipe) {
        return;
    }

    UIBezierPath *innerCircle = [UIBezierPath bezierPathWithArcCenter:center radius:inner startAngle:0.0 endAngle:M_PI * 2.0 clockwise:YES];
    innerCircle.lineWidth = 2.0;
    [line setStroke];
    [innerCircle stroke];

    if (_kind == BrowserRemoteIconKindCenter) {
        [active setFill];
        [innerCircle fill];
        return;
    }

    // Highlighted parts of the ring (up = -90°).
    NSArray<NSNumber *> *angles;
    switch (_kind) {
        case BrowserRemoteIconKindRingUp: angles = @[@(-M_PI_2)]; break;
        case BrowserRemoteIconKindRingDown: angles = @[@(M_PI_2)]; break;
        default: angles = @[@(-M_PI_2), @(0.0), @(M_PI_2), @(M_PI)]; break;
    }
    CGFloat half = (_kind == BrowserRemoteIconKindRingAll) ? 0.42 : 0.6;
    [active setFill];
    for (NSNumber *angleNumber in angles) {
        CGFloat angle = angleNumber.doubleValue;
        UIBezierPath *segment = [UIBezierPath bezierPath];
        [segment addArcWithCenter:center radius:outer - 3.0 startAngle:angle - half endAngle:angle + half clockwise:YES];
        [segment addArcWithCenter:center radius:inner + 4.0 startAngle:angle + half endAngle:angle - half clockwise:NO];
        [segment closePath];
        [segment fill];
    }
}

@end

/// Full-screen guide with every remote gesture of the browser, drawn with the Siri Remote parts.
@interface BrowserUsageGuideViewController : UIViewController
@end

@implementation BrowserUsageGuideViewController

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (UIView *)rowWithKind:(BrowserRemoteIconKind)kind badge:(NSString *)badge title:(NSString *)title text:(NSString *)text {
    BrowserRemoteIconView *icon = [[BrowserRemoteIconView alloc] initWithKind:kind badge:badge];

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFont systemFontOfSize:27.0 weight:UIFontWeightSemibold];
    titleLabel.textColor = UIColor.whiteColor;

    UILabel *textLabel = [UILabel new];
    textLabel.text = text;
    textLabel.font = [UIFont systemFontOfSize:21.0 weight:UIFontWeightRegular];
    textLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.7];
    textLabel.numberOfLines = 4;

    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, textLabel]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 3.0;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 24.0;
    return row;
}

- (UILabel *)sectionLabel:(NSString *)text {
    UILabel *label = [UILabel new];
    label.text = text.uppercaseString;
    label.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
    label.textColor = [UIColor colorWithWhite:1.0 alpha:0.5];
    return label;
}

- (UIStackView *)columnWithViews:(NSArray<UIView *> *)views {
    UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:views];
    column.axis = UILayoutConstraintAxisVertical;
    column.spacing = 16.0;
    column.alignment = UIStackViewAlignmentFill;
    return column;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    UIVisualEffectView *backdrop = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    backdrop.frame = self.view.bounds;
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:backdrop];
    UIView *dim = [[UIView alloc] initWithFrame:self.view.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:dim];

    UILabel *title = [UILabel new];
    title.text = BrowserLocalized(@"Using the Siri Remote");
    title.font = [UIFont systemFontOfSize:46.0 weight:UIFontWeightBold];
    title.textColor = UIColor.whiteColor;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:title];

    UIStackView *left = [self columnWithViews:@[
        [self sectionLabel:BrowserLocalized(@"Cursor & Scrolling")],
        [self rowWithKind:BrowserRemoteIconKindSwipe badge:nil
                    title:BrowserLocalized(@"Swipe on the clickpad")
                     text:BrowserLocalized(@"Moves the cursor. In scroll mode the page scrolls – scrolling down hides the bar, scrolling up brings it back.")],
        [self rowWithKind:BrowserRemoteIconKindCenter badge:nil
                    title:BrowserLocalized(@"Press the center")
                     text:BrowserLocalized(@"Clicks at the cursor. Text fields open the keyboard right away, “Search” submits.")],
        [self rowWithKind:BrowserRemoteIconKindCenter badge:@"2×"
                    title:BrowserLocalized(@"Press the center twice")
                     text:BrowserLocalized(@"Switches between cursor mode and scroll mode.")],
        [self rowWithKind:BrowserRemoteIconKindRingAll badge:nil
                    title:BrowserLocalized(@"Ring: scroll and history")
                     text:BrowserLocalized(@"Up / down scrolls a screen, holding keeps scrolling. Left / right: previous / next page. A light tap on the clickpad also clicks.")],
        [self sectionLabel:BrowserLocalized(@"Link Navigation")],
        [self rowWithKind:BrowserRemoteIconKindCenter badge:BrowserLocalized(@"hold")
                    title:BrowserLocalized(@"Hold the center")
                     text:BrowserLocalized(@"Turns link navigation on or off. A white frame shows the selected link.")],
        [self rowWithKind:BrowserRemoteIconKindRingAll badge:nil
                    title:BrowserLocalized(@"Ring up / down / left / right")
                     text:BrowserLocalized(@"Jumps to the next link. At the very top it continues into the bar (or to the red button).")],
        [self rowWithKind:BrowserRemoteIconKindCenter badge:nil
                    title:BrowserLocalized(@"Press the center")
                     text:BrowserLocalized(@"Opens the selected link.")],
    ]];

    UIStackView *right = [self columnWithViews:@[
        [self sectionLabel:BrowserLocalized(@"Top Bar")],
        [self rowWithKind:BrowserRemoteIconKindRingUp badge:nil
                    title:BrowserLocalized(@"Press the top of the ring")
                     text:BrowserLocalized(@"With the cursor near the bar or at the top of the page, jumps into the bar. Sliding the cursor up into the bar does the same. The bottom of the ring or a firm swipe down leaves it.")],
        [self rowWithKind:BrowserRemoteIconKindCenter badge:nil
                    title:BrowserLocalized(@"Click the address")
                     text:BrowserLocalized(@"The keyboard opens right away. An address opens the page, anything else is searched on Google.")],
        [self rowWithKind:BrowserRemoteIconKindRedButton badge:nil
                    title:BrowserLocalized(@"Red button")
                     text:BrowserLocalized(@"When the bar is hidden (full screen), clicking the red button at the top brings it back.")],
        [self sectionLabel:BrowserLocalized(@"Buttons")],
        [self rowWithKind:BrowserRemoteIconKindBack badge:nil
                    title:BrowserLocalized(@"Back button")
                     text:BrowserLocalized(@"Goes back one page. Closes menus, the keyboard and link navigation. On the first page: quits the app.")],
        [self rowWithKind:BrowserRemoteIconKindPlayPause badge:nil
                    title:@"Play/Pause"
                     text:BrowserLocalized(@"Quick menu: forward, enter an address, reload the page.")],
        [self rowWithKind:BrowserRemoteIconKindPlayPause badge:@"2×"
                    title:BrowserLocalized(@"Press Play/Pause twice")
                     text:BrowserLocalized(@"Opens Settings with favorites, history, appearance, font size and more.")],
    ]];

    UIStackView *third = [self columnWithViews:@[
        [self sectionLabel:@"Tabs"],
        [self rowWithKind:BrowserRemoteIconKindCenter badge:nil
                    title:BrowserLocalized(@"Tab icon in the bar")
                     text:BrowserLocalized(@"Shows all tabs with their logos. Ring left/right selects, click switches, Play/Pause closes the tab.")],
        [self sectionLabel:@"Videos"],
        [self rowWithKind:BrowserRemoteIconKindCenter badge:nil
                    title:BrowserLocalized(@"Start a video")
                     text:BrowserLocalized(@"tvOS Browser asks: Full Screen (Apple TV player, without ads), Choose Video or Stay on Page.")],
        [self rowWithKind:BrowserRemoteIconKindSwipe badge:nil
                    title:BrowserLocalized(@"Swipe in the player")
                     text:BrowserLocalized(@"Scrubs forward and back. Press the center to confirm, ring left/right jumps 10 seconds.")],
        [self rowWithKind:BrowserRemoteIconKindBack badge:nil
                    title:BrowserLocalized(@"Back in the player")
                     text:BrowserLocalized(@"Closes the player and takes you back to the page.")],
    ]];

    UIStackView *columns = [[UIStackView alloc] initWithArrangedSubviews:@[left, right, third]];
    columns.axis = UILayoutConstraintAxisHorizontal;
    columns.distribution = UIStackViewDistributionFillEqually;
    columns.alignment = UIStackViewAlignmentTop;
    columns.spacing = 56.0;
    columns.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:columns];

    UILabel *footer = [UILabel new];
    footer.text = BrowserLocalized(@"Press Back to close");
    footer.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightMedium];
    footer.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];
    footer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:footer];

    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:60.0],
        [title.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:80.0],
        [columns.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:30.0],
        [columns.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:80.0],
        [columns.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-80.0],
        [footer.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-40.0],
        [footer.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
    ]];
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self becomeFirstResponder];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    UIPress *press = presses.anyObject;
    if (press.type == UIPressTypeMenu || press.type == UIPressTypeSelect || press.type == UIPressTypePlayPause) {
        [self dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    [super pressesEnded:presses withEvent:event];
}

@end

#pragma mark - What's New

/// Shown once per version (first install or update), like Apple's "What's New" screens; "Weiter" leads to the usage guide.
@interface BrowserWhatsNewViewController : UIViewController
@property (nonatomic, copy) void (^continueHandler)(void);
@property (nonatomic) UIButton *continueButton;
@property (nonatomic) BOOL showsGuideHint; // NO when opened from Settings → Help
@end

@implementation BrowserWhatsNewViewController

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _showsGuideHint = YES;
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (UIView *)featureWithSymbol:(NSString *)symbol color:(UIColor *)color title:(NSString *)title text:(NSString *)text {
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:46.0 weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:symbol withConfiguration:configuration]];
    icon.tintColor = color;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [icon.widthAnchor constraintEqualToConstant:76.0].active = YES;

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFont systemFontOfSize:31.0 weight:UIFontWeightSemibold];
    titleLabel.textColor = UIColor.whiteColor;

    UILabel *textLabel = [UILabel new];
    textLabel.text = text;
    textLabel.font = [UIFont systemFontOfSize:24.0 weight:UIFontWeightRegular];
    textLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    textLabel.numberOfLines = 2;

    UIStackView *texts = [[UIStackView alloc] initWithArrangedSubviews:@[titleLabel, textLabel]];
    texts.axis = UILayoutConstraintAxisVertical;
    texts.spacing = 4.0;

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, texts]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 28.0;
    return row;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    UIVisualEffectView *backdrop = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    backdrop.frame = self.view.bounds;
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:backdrop];
    UIView *dim = [[UIView alloc] initWithFrame:self.view.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.5];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:dim];

    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = BrowserLocalized(@"What's New in tvOS Browser");
    titleLabel.font = [UIFont systemFontOfSize:64.0 weight:UIFontWeightBold];
    titleLabel.textColor = UIColor.whiteColor;
    titleLabel.textAlignment = NSTextAlignmentCenter;

    UILabel *versionLabel = [UILabel new];
    NSString *releaseLabel = [NSBundle.mainBundle objectForInfoDictionaryKey:@"OrbrisaReleaseLabel"];
    NSString *shownVersion = releaseLabel.length > 0 ? [NSString stringWithFormat:@"%@ %@", version, releaseLabel] : version;
    versionLabel.text = [NSString stringWithFormat:BrowserLocalized(@"Version %@"), shownVersion];
    versionLabel.font = [UIFont systemFontOfSize:28.0 weight:UIFontWeightMedium];
    versionLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    versionLabel.textAlignment = NSTextAlignmentCenter;

    UIStackView *features = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self featureWithSymbol:@"text.alignleft" color:UIColor.systemOrangeColor
                          title:BrowserLocalized(@"Reader Mode")
                           text:BrowserLocalized(@"Only the article – large, calm text with your own size, background and font.")],
        [self featureWithSymbol:@"dot.radiowaves.up.forward" color:UIColor.systemBlueColor
                          title:BrowserLocalized(@"RSS Feeds")
                           text:BrowserLocalized(@"Subscribe to your favourite sites and see all new articles in one place.")],
        [self featureWithSymbol:@"ladybug.fill" color:UIColor.systemGreenColor
                          title:BrowserLocalized(@"This Is a Beta")
                           text:BrowserLocalized(@"Found a bug or have an idea? Report it on GitHub – a photo of your TV helps a lot.")],
    ]];
    features.axis = UILayoutConstraintAxisVertical;
    features.spacing = 34.0;
    features.alignment = UIStackViewAlignmentLeading;

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.title = BrowserLocalized(@"Continue");
    configuration.baseBackgroundColor = UIColor.systemBlueColor;
    configuration.baseForegroundColor = UIColor.whiteColor;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(18.0, 140.0, 18.0, 140.0);
    configuration.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *attributes) {
        NSMutableDictionary *updated = [attributes mutableCopy];
        updated[NSFontAttributeName] = [UIFont systemFontOfSize:30.0 weight:UIFontWeightSemibold];
        return updated;
    };
    button.configuration = configuration;
    [button addTarget:self action:@selector(continueTapped) forControlEvents:UIControlEventPrimaryActionTriggered];
    self.continueButton = button;

    UILabel *hintLabel = [UILabel new];
    hintLabel.text = BrowserLocalized(@"Afterwards, tvOS Browser shows you how to use the Siri Remote.");
    hintLabel.font = [UIFont systemFontOfSize:21.0 weight:UIFontWeightRegular];
    hintLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];

    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:(self.showsGuideHint ? @[titleLabel, versionLabel, features, button, hintLabel] : @[titleLabel, versionLabel, features, button])];
    content.axis = UILayoutConstraintAxisVertical;
    content.alignment = UIStackViewAlignmentCenter;
    content.spacing = 18.0;
    [content setCustomSpacing:60.0 afterView:versionLabel];
    [content setCustomSpacing:70.0 afterView:features];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:content];

    [NSLayoutConstraint activateConstraints:@[
        [content.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [content.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [features.widthAnchor constraintEqualToConstant:1000.0],
    ]];
}

- (NSArray<id<UIFocusEnvironment>> *)preferredFocusEnvironments {
    return self.continueButton != nil ? @[self.continueButton] : @[];
}

- (void)continueTapped {
    void (^handler)(void) = self.continueHandler;
    self.continueHandler = nil;
    [self dismissViewControllerAnimated:YES completion:^{
        if (handler != nil) {
            handler();
        }
    }];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if (presses.anyObject.type == UIPressTypeMenu) {
        [self continueTapped];
        return;
    }
    [super pressesEnded:presses withEvent:event];
}

@end

@interface ViewController () <BrowserHardwareKeyboardControllerDelegate, BrowserMenuCoordinatorHost, BrowserPageActionCoordinatorHost, BrowserRemoteInputControllerHost, BrowserTabCoordinatorHost, BrowserTabOverviewControllerHost, BrowserTopBarViewDelegate, BrowserVideoPlaybackCoordinatorHost, BrowserX1MouseControllerDelegate>

@property (nonatomic) BrowserX1MouseController *x1MouseController;
@property (nonatomic) BrowserMouseModalNavigator *mouseModalNavigator;
// YouTube video pages: the full-screen question comes without waiting for the page's own video.
@property (nonatomic, strong) NSTimer *youTubeWatchTimer;
@property (nonatomic, copy) NSString *youTubeWatchCandidate;
@property (nonatomic) CFTimeInterval youTubeWatchCandidateSince;
@property (nonatomic, copy) NSString *youTubeWatchOffered;

@property (nonatomic) BrowserDOMInteractionService *domInteractionService;
@property (nonatomic) BrowserMenuCoordinator *menuCoordinator;
@property (nonatomic) BrowserNavigationService *navigationService;
@property (nonatomic, copy) NSDictionary *pageArticle;
@property (nonatomic, copy) NSString *pageArticleURL;
@property (nonatomic) BOOL pageHasFeed;
@property (nonatomic) NSUInteger pageProbeGeneration;
@property (nonatomic, copy) NSString *autoReaderURL;
@property (nonatomic) BrowserPageActionCoordinator *pageActionCoordinator;
@property (nonatomic) BrowserPreferencesStore *preferencesStore;
@property (nonatomic) BrowserRemoteInputController *remoteInputController;
@property (nonatomic) BrowserSessionStore *sessionStore;
@property (nonatomic) BrowserTabCoordinator *tabCoordinator;
@property (nonatomic) BrowserTabOverviewController *tabOverviewController;
@property (nonatomic) BrowserVideoPlaybackCoordinator *videoPlaybackCoordinator;
@property (nonatomic) BrowserViewModel *viewModel;
@property (nonatomic) BOOL displayedHintsOnLaunch;
@property (nonatomic) BOOL scrollViewAllowBounces;
@property (nonatomic, getter=isTopBarFocusActive) BOOL topBarFocusActive;
@property (nonatomic) UIView *showTopBarButton;
@property (nonatomic) UILabel *linkNavigationHintLabel;
@property (nonatomic) BOOL showTopBarButtonSelected;
/// The bar slides up out of view while scrolling down and comes back when scrolling up (like Safari).
@property (nonatomic) NSTimer *topBarScrollTimer;
@property (nonatomic) CGFloat lastScrollPosition;
@property (nonatomic, weak) UIScrollView *lastScrollView;
@property (nonatomic, getter=isTopBarScrolledAway) BOOL topBarScrolledAway;

// Bluetooth keyboard typing (두벌식 Hangul / English) straight into a field.
@property (nonatomic) BrowserHardwareKeyboardController *hardwareKeyboardController;
@property (nonatomic) CGPoint hardwareTypingDOMPoint;
@property (nonatomic, weak) BrowserWebView *hardwareTypingWebView;
@property (nonatomic, copy) NSString *hardwareTypingFieldType;
/// YES when the address bar is being typed into rather than a page field.
@property (nonatomic) BOOL hardwareTypingIntoAddressBar;
@property (nonatomic) BOOL skipHardwareAddressTypingOnce;
@property (nonatomic, copy) NSString *typingPageURLString;
@property (nonatomic, copy) NSString *pendingTypingText;
@property (nonatomic, copy) NSString *addressTypingText;
@property (nonatomic) NSTimer *typingFlushTimer;
@property (nonatomic) NSTimer *typingProofTimer;
@property (nonatomic) UIView *typingBarView;
@property (nonatomic) UILabel *typingLanguageLabel;
@property (nonatomic) UILabel *typingTextLabel;
@property (nonatomic) UILabel *inputModeLabel;

// Carried over from TV-safari: stuck loads, dying page processes, disk.
@property (nonatomic, nullable) NSTimer *stuckLoadTimer;
@property (nonatomic, copy, nullable) NSString *stuckLoadURLString;
/// The page being watched has started showing (navigation committed).
@property (nonatomic) BOOL stuckLoadCommitted;
/// The last address the web view was replaced for, so it happens once, not in a loop.
@property (nonatomic, copy, nullable) NSString *lastReplacedForURLString;
@property (nonatomic, copy, nullable) NSString *lastWebContentCrashURLString;
@property (nonatomic) NSUInteger consecutiveWebContentCrashes;
/// Set when WebKit reports that the load being watched has begun.
@property (nonatomic) BOOL stuckLoadStarted;
/// Host of the page on screen, as opposed to the one being loaded.
@property (nonatomic, copy, nullable) NSString *shownHost;
@property (nonatomic, copy, nullable) NSString *wwwRetryHost;
/// Sites that refused the desktop page and were asked for the phone page since the app started.
@property (nonatomic, strong, nullable) NSMutableSet<NSString *> *phonePageTriedHosts;
/// When the page process of each host died lately.
@property (nonatomic) NSMutableDictionary<NSString *, NSMutableArray<NSDate *> *> *deathTimesByHost;
/// Layers on the page of `hiddenLayersPage` that had to be hidden because nothing on them closes them.
@property (nonatomic) NSUInteger hiddenLayers;
@property (nonatomic, copy, nullable) NSString *hiddenLayersPage;
@property (nonatomic, nullable) UILabel *noticeLabel;
@property (nonatomic) BOOL cacheTrimInFlight;
@property (nonatomic) NSUInteger loadsSinceDiskCheck;

@end

@implementation ViewController

+ (void)postForceDarkPagesChangeIfFollowingSystem {
    if (BrowserWebView.forceDarkPages && BrowserWebView.appearanceMode == 0) {
        [[NSNotificationCenter defaultCenter] postNotificationName:BrowserForceDarkPagesDidChangeNotification object:nil];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    if (@available(tvOS 17.0, *)) {
        return;
    }
    if (previousTraitCollection.userInterfaceStyle != self.traitCollection.userInterfaceStyle) {
        [ViewController postForceDarkPagesChangeIfFollowingSystem];
    }
}

#pragma mark - Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];
    self.definesPresentationContext = YES;
    self.scrollViewAllowBounces = YES;

    [[BrowserDiagnosticsLog sharedLog] logSessionStart];
    BrowserDiagInfo(BrowserDiagCategoryMedia, @"media-safety", nil, BrowserMediaSafetySummary());
    BrowserDiagInfo(BrowserDiagCategoryStorage, @"storage", nil, BrowserStorageSummary());
    BrowserDiagInfo(BrowserDiagCategoryMedia, @"settings", nil,
                    [NSString stringWithFormat:@"fullscreenVideo=%@ fitPageWidth=%@ pageZoom=%lu%% thickerText=%@",
                     [BrowserPreferencesStore new].fullscreenVideoPlaybackEnabled ? @"on" : @"off", BrowserWebView.fitsPageWidth ? @"on" : @"off",
                     (unsigned long)[BrowserWebView pageZoomPercent], BrowserWebView.thickerText ? @"on" : @"off"]);
    // Compiled in the background and kept by WebKit, so only the first launch pays.
    [[BrowserContentBlockerController sharedController] prepareRuleListIfNeeded];
    [self trimCachesIfDiskIsLow];

    self.preferencesStore = [BrowserPreferencesStore new];
    [self.preferencesStore ensureUserAgentConsistency];

    self.viewModel = [BrowserViewModel new];
    self.viewModel.topNavigationBarVisible = self.preferencesStore.topNavigationBarVisible;
    self.viewModel.textFontSize = self.preferencesStore.textFontSize;
    self.viewModel.fullscreenVideoPlaybackEnabled = self.preferencesStore.fullscreenVideoPlaybackEnabled;

    self.domInteractionService = [BrowserDOMInteractionService new];
    self.navigationService = [[BrowserNavigationService alloc] initWithPreferencesStore:self.preferencesStore];
    self.sessionStore = [BrowserSessionStore new];
    self.menuCoordinator = [[BrowserMenuCoordinator alloc] initWithHost:self preferencesStore:self.preferencesStore];
    self.remoteInputController = [[BrowserRemoteInputController alloc] initWithHost:self rootView:self.view];
    self.hardwareKeyboardController = [BrowserHardwareKeyboardController new];
    self.hardwareKeyboardController.delegate = self;
    [self.hardwareKeyboardController prepareForKeyboardDetection];
    [self.view addSubview:self.remoteInputController.cursorView];
    self.videoPlaybackCoordinator = [[BrowserVideoPlaybackCoordinator alloc] initWithHost:self
                                                                      domInteractionService:self.domInteractionService];
    self.tabCoordinator = [[BrowserTabCoordinator alloc] initWithHost:self
                                                             viewModel:self.viewModel
                                                      preferencesStore:self.preferencesStore
                                                     navigationService:self.navigationService
                                                          sessionStore:self.sessionStore
                                                    browserContainerView:self.browserContainerView
                                                              rootView:self.view
                                                            topMenuView:self.topMenuView
                                                            cursorView:self.remoteInputController.cursorView
                                               manualScrollPanRecognizer:self.remoteInputController.manualScrollPanRecognizer
                                                           webViewDelegate:self
                                                       scrollViewAllowBounces:self.scrollViewAllowBounces];
    self.tabOverviewController = [[BrowserTabOverviewController alloc] initWithHost:self
                                                                            viewModel:self.viewModel
                                                                             rootView:self.view
                                                                           topMenuView:self.topMenuView
                                                                           cursorView:self.remoteInputController.cursorView];
    self.pageActionCoordinator = [[BrowserPageActionCoordinator alloc] initWithHost:self
                                                               domInteractionService:self.domInteractionService
                                                                   navigationService:self.navigationService
                                                            videoPlaybackCoordinator:self.videoPlaybackCoordinator];

    self.topMenuView.delegate = self;
    self.topMenuView.loadingSpinner.hidesWhenStopped = YES;
    [self setUpShowTopBarButton];
    self.remoteInputController.cursorView.hidden = NO;

    // Bluetooth mouse through the ESP32-C3 X1 relay (rd4tvos firmware/x1bridge). Off with BrowserX1MouseEnabled = NO.
    self.x1MouseController = [BrowserX1MouseController new];
    self.x1MouseController.delegate = self;
    [self.x1MouseController start];
    self.mouseModalNavigator = [[BrowserMouseModalNavigator alloc] initWithCursorImage:[UIImage imageNamed:@"Cursor"]
                                                                                 size:self.remoteInputController.cursorView.bounds.size];
    // Once a second: the mobile site changes videos without a page load, so the live address is watched.
    __weak typeof(self) weakSelfForYouTube = self;
    self.youTubeWatchTimer = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(__unused NSTimer *timer) {
        [weakSelfForYouTube checkYouTubeVideoPage];
    }];
    __weak typeof(self) weakSelfForMouse = self;
    self.mouseModalNavigator.activeChanged = ^(BOOL active) {
        [weakSelfForMouse.remoteInputController setPageCursorSuppressed:active];
    };
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleX1MouseSettingsDidChange:)
                                                 name:BrowserX1MouseSettingsDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationDidBecomeActiveForMouse:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationWillResignActive:)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationDidEnterBackground:)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleApplicationWillTerminate:)
                                                 name:UIApplicationWillTerminateNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleGlobalSelectPressEndedNotification:)
                                                 name:kBrowserGlobalSelectPressEndedNotification
                                               object:nil];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleOpenAppURLNotification:)
                                                 name:@"BrowserOpenAppURLNotification"
                                               object:nil];

    [self.tabCoordinator restoreInitialStateOrCreateFirstTab];

    // "Automatic" dark mode: when the Apple TV switches between light and dark, the pages follow right away.
    // registerForTraitChanges: is tvOS 17+. On tvOS 16 calling it ends the app
    // at launch (unrecognised selector), so there traitCollectionDidChange:
    // below does the same job.
    if (@available(tvOS 17.0, *)) {
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withHandler:^(__unused id<UITraitEnvironment> environment, __unused UITraitCollection *previous) {
            [ViewController postForceDarkPagesChangeIfFollowingSystem];
        }];
    }

    __weak typeof(self) weakSelf = self;
    self.topBarScrollTimer = [NSTimer scheduledTimerWithTimeInterval:0.08 repeats:YES block:^(__unused NSTimer *timer) {
        [weakSelf updateTopBarForScrollPosition];
    }];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.tabCoordinator webViewDidAppear];
    [BrowserWebView applyAppearanceToWindows];
    [self openPendingAppURL];
    // The tips dialog used to pop up at every launch; it stays available in Settings → Help.
    self.displayedHintsOnLaunch = YES;
    [self showWhatsNewIfNeeded];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
}

- (void)dealloc {
    [self.topBarScrollTimer invalidate];
    [self.youTubeWatchTimer invalidate];
    [self.typingFlushTimer invalidate];
    [self.typingProofTimer invalidate];
    [self.stuckLoadTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

#pragma mark - Bar hides while scrolling

- (void)updateTopBarForScrollPosition {
    UIScrollView *scrollView = self.webview.scrollView;
    if (scrollView == nil || !self.viewModel.topNavigationBarVisible || self.topMenuView.hidden) {
        [self setTopBarScrolledAway:NO animated:NO];
        self.lastScrollView = scrollView;
        return;
    }
    // Position measured from the very top of the page (0 = start of the page, right under the bar).
    CGFloat position = scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
    if (scrollView != self.lastScrollView) {
        // Another tab or a new web view: start again with the bar visible.
        self.lastScrollView = scrollView;
        self.lastScrollPosition = position;
        [self setTopBarScrolledAway:NO animated:YES];
        return;
    }
    CGFloat delta = position - self.lastScrollPosition;
    BOOL busy = self.topBarFocusActive || self.presentedViewController != nil || self.tabOverviewController.visible;

    if (busy || position < 60.0) {
        [self setTopBarScrolledAway:NO animated:YES];
        self.lastScrollPosition = position;
    } else if (delta > 14.0) {
        [self setTopBarScrolledAway:YES animated:YES];
        self.lastScrollPosition = position;
    } else if (delta < -14.0) {
        [self setTopBarScrolledAway:NO animated:YES];
        self.lastScrollPosition = position;
    } else if (fabs(delta) > 200.0) {
        self.lastScrollPosition = position;
    }
}

- (void)setTopBarScrolledAway:(BOOL)scrolledAway animated:(BOOL)animated {
    if (self.topBarScrolledAway == scrolledAway) {
        return;
    }
    self.topBarScrolledAway = scrolledAway;
    UIView *bar = self.topMenuView;
    CGFloat distance = bar.center.y + (CGRectGetHeight(bar.bounds) / 2.0) + 30.0;
    void (^changes)(void) = ^{
        bar.transform = scrolledAway ? CGAffineTransformMakeTranslation(0.0, -distance) : CGAffineTransformIdentity;
        bar.alpha = scrolledAway ? 0.0 : 1.0;
    };
    bar.userInteractionEnabled = !scrolledAway;
    if (animated) {
        [UIView animateWithDuration:0.3
                              delay:0.0
             usingSpringWithDamping:1.0
              initialSpringVelocity:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:changes
                         completion:nil];
    } else {
        changes();
    }
}

#pragma mark - Notifications

/// A YouTube video page whose address has held for 1.5 s gets the "Full Screen / on the page" question once.
/// The page's own player fails there (diag 1.4.2: err=4 over and over) and never starts, so the question that
/// waits for a running video never came and nothing started playback.
- (void)checkYouTubeVideoPage {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        return;
    }
    if (![self.videoPlaybackCoordinator isOnYouTubeVideoPage]) {
        // Left the video page: coming back to the same video asks again.
        self.youTubeWatchCandidate = nil;
        self.youTubeWatchOffered = nil;
        return;
    }
    NSURLComponents *components = [NSURLComponents componentsWithURL:self.webview.request.URL resolvingAgainstBaseURL:NO];
    NSString *videoID = nil;
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:@"v"]) {
            videoID = item.value;
        }
    }
    NSString *key = videoID.length > 0 ? videoID : (components.path ?: @"");
    if (![key isEqualToString:self.youTubeWatchCandidate]) {
        self.youTubeWatchCandidate = key;
        self.youTubeWatchCandidateSince = CACurrentMediaTime();
        return;
    }
    if ([key isEqualToString:self.youTubeWatchOffered] || CACurrentMediaTime() - self.youTubeWatchCandidateSince < 1.5 ||
        self.presentedViewController != nil || [self browserRemoteInputControllerTabOverviewVisible]) {
        return;
    }
    self.youTubeWatchOffered = key;
    [self.pageActionCoordinator offerFullScreenForYouTubeVideoInWebView:self.webview];
}

- (void)handleApplicationDidBecomeActiveForMouse:(NSNotification *)notification {
    (void)notification;
    [self.x1MouseController start];
}

- (void)handleX1MouseSettingsDidChange:(NSNotification *)notification {
    (void)notification;
    if ([BrowserX1MouseController isEnabledInSettings]) {
        [self.x1MouseController start];
    } else {
        [self.x1MouseController stop];
        [self.mouseModalNavigator end];
    }
}

- (void)handleApplicationWillResignActive:(NSNotification *)notification {
    (void)notification;
    BrowserDiagInfo(BrowserDiagCategoryLifecycle, @"app", nil, @"resign-active");
    [self.tabCoordinator persistSession];
    [self.tabCoordinator updateTopShelf];
}

- (void)handleApplicationDidEnterBackground:(NSNotification *)notification {
    (void)notification;
    BrowserDiagInfo(BrowserDiagCategoryLifecycle, @"app", nil, @"background");
    // The relay serves one Apple TV app at a time and stops advertising while connected: let it go so
    // Moonlight (or any other X1 app) can take it. Not on resign-active alone, which also fires for
    // system overlays that come and go without leaving the app.
    [self.x1MouseController stop];
    [self.tabCoordinator persistSession];
    [self.tabCoordinator updateTopShelf];
}

/// A link from the Top Shelf (the app was already running, or it just started with one).
- (void)handleOpenAppURLNotification:(NSNotification *)notification {
    (void)notification;
    [self openPendingAppURL];
}

- (void)openPendingAppURL {
    NSString *pending = [[NSUserDefaults standardUserDefaults] stringForKey:@"BrowserPendingAppURL"];
    if (pending.length == 0 || self.tabCoordinator == nil) {
        return;
    }
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"BrowserPendingAppURL"];
    [self.tabCoordinator openAppURL:[NSURL URLWithString:pending]];
}

- (void)handleApplicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self.tabCoordinator persistSession];
}

- (void)handleGlobalSelectPressEndedNotification:(NSNotification *)notification {
    (void)notification;
    [self.remoteInputController handleGlobalSelectPressEndedNotification];
}

#pragma mark - Helpers

- (BrowserWebView *)webview {
    return self.tabCoordinator.activeWebView;
}

- (CGPoint)browserDOMPointForCursor {
    return [self.domInteractionService DOMPointForCursorOrigin:self.remoteInputController.cursorView.frame.origin
                                                        inView:self.view
                                                       webView:self.webview];
}

- (void)loadHomePage {
    [self.tabCoordinator loadHomePage];
}

- (void)showAdvancedMenu {
    [self deactivateTopBarFocusMode];
    [self.menuCoordinator showAdvancedMenu];
}

- (BOOL)canActivateTopBarFocusMode {
    return self.presentedViewController == nil &&
        !self.tabOverviewController.visible &&
        self.viewModel.topNavigationBarVisible &&
        !self.topMenuView.hidden;
}

- (void)activateTopBarFocusMode {
    if (![self canActivateTopBarFocusMode]) {
        return;
    }
    [self refreshPageFeatures];
    if (self.topBarFocusActive) {
        return;
    }
    // Going up to the bar always brings it back, even when it slid away while scrolling.
    [self setTopBarScrolledAway:NO animated:YES];
    [self updateFavoriteStar];

    self.topBarFocusActive = YES;
    [self.topMenuView setFocusModeActive:YES];
    [self.remoteInputController refreshInteractionState];
    [self setNeedsFocusUpdate];
    [self updateFocusIfNeeded];
}

- (void)deactivateTopBarFocusMode {
    if (!self.topBarFocusActive) {
        return;
    }

    self.topBarFocusActive = NO;
    [self.topMenuView setFocusModeActive:NO];
    [self.remoteInputController noteTopBarFocusDeactivated];
    [self.remoteInputController refreshInteractionState];
    [self setNeedsFocusUpdate];
    [self updateFocusIfNeeded];
}

- (void)performTopBarAction:(BrowserTopBarAction)action {
    [self deactivateTopBarFocusMode];

    switch (action) {
        case BrowserTopBarActionBack:
            if (self.webview.canGoBack) {
                [self goBackOrCloseTab];
            }
            break;
        case BrowserTopBarActionRefresh:
            [self.webview reload];
            break;
        case BrowserTopBarActionForward:
            if (self.webview.canGoForward) {
                [self.webview goForward];
            }
            break;
        case BrowserTopBarActionHome:
            [self loadHomePage];
            break;
        case BrowserTopBarActionFavorites:
            [self.menuCoordinator presentFavoritesPanel];
            break;
        case BrowserTopBarActionExit:
            [self confirmAndExitApp];
            break;
        case BrowserTopBarActionTabs:
            [self browserShowTabOverview];
            break;
        case BrowserTopBarActionURL:
            [self showInputURLorSearchGoogle];
            break;
        case BrowserTopBarActionFullscreen:
            if (self.viewModel.topNavigationBarVisible) {
                UIAlertController *alertController = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"Hide Top Navigation Bar?")
                                                                                         message:BrowserLocalized(@"You can still open Settings by double-tapping the Play/Pause button.")
                                                                                  preferredStyle:UIAlertControllerStyleAlert];
                [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
                [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Hide Bar")
                                                                    style:UIAlertActionStyleDestructive
                                                                  handler:^(__unused UIAlertAction *action) {
                    [self browserHideTopNav];
                }]];
                [self browserPresentViewController:alertController];
            } else {
                [self browserShowTopNav];
            }
            break;
        case BrowserTopBarActionReader:
            [self deactivateTopBarFocusMode];
            [self browserShowReader];
            break;
        case BrowserTopBarActionFeed:
            [self deactivateTopBarFocusMode];
            if (self.pageHasFeed) {
                [self browserSubscribeToPageFeed];
            } else {
                [self browserShowFeeds];
            }
            break;
        case BrowserTopBarActionMenu:
            [self showAdvancedMenu];
            break;
    }
}

- (void)updateTextFontSize {
    if (self.webview == nil) {
        return;
    }

    NSString *jsString = [[NSString alloc] initWithFormat:
                          @"(function(){"
                           "var value='%lu%%';"
                           "var multiplier=%lu/100;"
                           "if (document.documentElement && document.documentElement.style) {"
                               "document.documentElement.style.setProperty('-webkit-text-size-adjust', value, 'important');"
                               "document.documentElement.style.setProperty('text-size-adjust', value, 'important');"
                           "}"
                           "if (document.body && document.body.style) {"
                               "document.body.style.setProperty('-webkit-text-size-adjust', value, 'important');"
                               "document.body.style.setProperty('text-size-adjust', value, 'important');"
                           "}"
                           "if (!document.body || !window.getComputedStyle) { return value; }"
                           "var elements = document.querySelectorAll('body, body *');"
                           "for (var i = 0; i < elements.length; i++) {"
                               "var element = elements[i];"
                               "if (!element || !element.tagName) { continue; }"
                               "var tagName = element.tagName.toLowerCase();"
                               "if (tagName === 'script' || tagName === 'style' || tagName === 'noscript') { continue; }"
                               "var originalSize = element.getAttribute('data-browser-original-font-size');"
                               "if (!originalSize) {"
                                   "var computedSize = window.getComputedStyle(element).fontSize || '';"
                                   "if (computedSize.indexOf('px') == -1) { continue; }"
                                   "var parsedSize = parseFloat(computedSize);"
                                   "if (!isFinite(parsedSize) || parsedSize <= 0) { continue; }"
                                   "originalSize = String(parsedSize);"
                                   "element.setAttribute('data-browser-original-font-size', originalSize);"
                               "}"
                               "var baseSize = parseFloat(originalSize);"
                               "if (!isFinite(baseSize) || baseSize <= 0) { continue; }"
                               "element.style.setProperty('font-size', (baseSize * multiplier) + 'px', 'important');"
                           "}"
                           "return value;"
                          "})()",
                          (unsigned long)self.viewModel.textFontSize,
                          (unsigned long)self.viewModel.textFontSize];
    [self.webview stringByEvaluatingJavaScriptFromString:jsString];
}

- (void)showInputURLorSearchGoogle {
    // A Bluetooth keyboard types the address in place, Korean included.
    BOOL skipHardwareTyping = self.skipHardwareAddressTypingOnce;
    self.skipHardwareAddressTypingOnce = NO;
    if (!skipHardwareTyping && [self beginAddressBarHardwareTyping]) {
        return;
    }
    // Straight to the Apple TV keyboard, without the "Enter URL or Search Terms" window in between.
    // An almost invisible text field: becoming first responder brings up the full-screen tvOS keyboard.
    UIView *hostView = self.view;
    if (hostView.window == nil) {
        return;
    }
    UITextField *textField = [[UITextField alloc] initWithFrame:CGRectMake(0.0, 0.0, 2.0, 2.0)];
    textField.alpha = 0.02;
    textField.keyboardType = UIKeyboardTypeDefault;
    textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    textField.autocorrectionType = UITextAutocorrectionTypeNo;
    // The keyboard's main key reads "Search": a web address opens the site, anything else is searched on Google.
    textField.returnKeyType = UIReturnKeySearch;

    __weak typeof(self) weakSelf = self;
    __weak UITextField *weakField = textField;
    __block BOOL finished = NO;
    [textField addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        UITextField *field = weakField;
        if (field == nil || finished) {
            return;
        }
        finished = YES;
        NSString *text = [field.text ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [field removeFromSuperview];
        if (text.length > 0) {
            [weakSelf openAddressOrSearch:text];
        }
    }] forControlEvents:UIControlEventEditingDidEndOnExit];
    // Leaving the keyboard with the Menu button: nothing happens.
    [textField addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        UITextField *field = weakField;
        if (field == nil || finished) {
            return;
        }
        finished = YES;
        [field removeFromSuperview];
    }] forControlEvents:UIControlEventEditingDidEnd];

    [hostView addSubview:textField];
    if (![textField becomeFirstResponder]) {
        [textField removeFromSuperview];
    }
}

- (BOOL)textLooksLikeWebAddress:(NSString *)text {
    if ([text rangeOfCharacterFromSet:NSCharacterSet.whitespaceCharacterSet].location != NSNotFound) {
        return NO;
    }
    NSString *lowercase = text.lowercaseString;
    if ([lowercase hasPrefix:@"http://"] || [lowercase hasPrefix:@"https://"] || [lowercase hasPrefix:@"localhost"]) {
        return YES;
    }
    // Something like "apple.com" or "srf.ch/news": a dot with letters on both sides.
    NSRange dot = [text rangeOfString:@"."];
    return dot.location != NSNotFound && dot.location > 0 && dot.location < text.length - 1;
}

- (void)openAddressOrSearch:(NSString *)text {
    NSURLRequest *request = nil;
    if ([self textLooksLikeWebAddress:text]) {
        request = [self.navigationService requestForEnteredAddressString:text];
    }
    if (request == nil) {
        request = [self.navigationService googleSearchRequestForQuery:text];
    }
    if (request != nil) {
        [self.webview loadRequest:request];
    }
}

- (void)requestURLorSearchInput {
    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"Quick Menu")
                                                                             message:@""
                                                                      preferredStyle:UIAlertControllerStyleAlert];

    if (self.webview.canGoForward) {
        [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Go Forward")
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            [self.webview goForward];
        }]];
    }

    [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Enter Address or Search with Google")
                                                        style:UIAlertActionStyleDefault
                                                      handler:^(__unused UIAlertAction *action) {
        [self showInputURLorSearchGoogle];
    }]];

    if (self.webview.request != nil && self.webview.request.URL.absoluteString.length > 0) {
        [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Open in Reader")
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            [self browserShowReader];
        }]];
    }

    if (self.webview.request != nil && self.webview.request.URL.absoluteString.length > 0) {
        [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Reload Page")
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            self.tabCoordinator.previousURL = @"";
            [self.webview reload];
        }]];
    }

    [alertController addAction:[UIAlertAction actionWithTitle:nil style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alertController animated:YES completion:nil];
}

/// First start of a new version: "What's New", then the usage guide.
- (void)showWhatsNewIfNeeded {
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (version.length == 0 || [[defaults stringForKey:@"BrowserWhatsNewShownVersion"] isEqualToString:version]) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ViewController *strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.presentedViewController != nil || strongSelf.view.window == nil) {
            return; // try again at the next start
        }
        [defaults setObject:version forKey:@"BrowserWhatsNewShownVersion"];
        BrowserWhatsNewViewController *whatsNew = [BrowserWhatsNewViewController new];
        whatsNew.continueHandler = ^{
            [weakSelf showHintsAlert];
        };
        [strongSelf presentViewController:whatsNew animated:YES completion:nil];
    });
}

- (void)showHintsAlert {
    BrowserUsageGuideViewController *guide = [BrowserUsageGuideViewController new];
    if (self.presentedViewController != nil) {
        __weak typeof(self) weakSelf = self;
        [self.presentedViewController dismissViewControllerAnimated:NO completion:^{
            [weakSelf presentViewController:guide animated:YES completion:nil];
        }];
        return;
    }
    [self presentViewController:guide animated:YES completion:nil];
}

- (void)browserHandlePrimaryAction {
    if (!self.remoteInputController.cursorModeEnabled || self.webview == nil) {
        return;
    }

    if ([self cursorIsOverShowTopBarButton]) {
        [self browserShowTopNav];
        return;
    }

    // The page now runs underneath the floating bar, so check the bar's own area instead of the web view's top edge.
    CGPoint cursorTip = self.remoteInputController.cursorView.frame.origin;
    if (self.viewModel.topNavigationBarVisible &&
        !self.topMenuView.hidden &&
        !self.topBarScrolledAway &&
        cursorTip.y < CGRectGetMaxY(self.topMenuView.frame)) {
        [self activateTopBarFocusMode];
        return;
    }

    CGPoint domPoint = [self browserDOMPointForCursor];
    [self.pageActionCoordinator handlePageSelectionAtDOMPoint:domPoint webView:self.webview];
}

- (NSArray<id<UIFocusEnvironment>> *)preferredFocusEnvironments {
    if (self.topBarFocusActive) {
        UIView *preferredFocusItem = [self.topMenuView preferredFocusItem];
        if (preferredFocusItem != nil) {
            return @[preferredFocusItem];
        }
    }
    return [super preferredFocusEnvironments];
}

#pragma mark - BrowserTopBarViewDelegate

- (void)browserTopBarView:(__unused BrowserTopBarView *)topBarView didTriggerAction:(BrowserTopBarAction)action {
    [self performTopBarAction:action];
}

#pragma mark - BrowserMenuCoordinatorHost

- (BrowserWebView *)browserWebView {
    return self.webview;
}

- (NSString *)browserPreviousURL {
    return self.tabCoordinator.previousURL;
}

- (void)setBrowserPreviousURL:(NSString *)browserPreviousURL {
    self.tabCoordinator.previousURL = browserPreviousURL ?: @"";
}

- (NSUInteger)browserTextFontSize {
    return self.viewModel.textFontSize;
}

- (void)setBrowserTextFontSize:(NSUInteger)browserTextFontSize {
    self.viewModel.textFontSize = browserTextFontSize;
    self.preferencesStore.textFontSize = self.viewModel.textFontSize;
}

- (BOOL)browserTopMenuShowing {
    return self.viewModel.topNavigationBarVisible;
}

- (BOOL)browserFullscreenVideoPlaybackEnabled {
    return self.viewModel.fullscreenVideoPlaybackEnabled;
}

- (void)setBrowserFullscreenVideoPlaybackEnabled:(BOOL)browserFullscreenVideoPlaybackEnabled {
    self.viewModel.fullscreenVideoPlaybackEnabled = browserFullscreenVideoPlaybackEnabled;
    self.preferencesStore.fullscreenVideoPlaybackEnabled = browserFullscreenVideoPlaybackEnabled;
}

- (void)browserPresentViewController:(UIViewController *)viewController {
    [self deactivateTopBarFocusMode];
    [self presentViewController:viewController animated:YES completion:nil];
}

- (void)browserLoadHomePage {
    [self loadHomePage];
}

- (void)browserSetSettingsTitleShown:(BOOL)shown {
    // While Settings are open the address field reads "Einstellungen", like in the prototype.
    [self.topMenuView setOverrideTitle:(shown ? BrowserLocalized(@"Settings") : nil) subtitle:(shown ? @"Orbrisa" : nil)];
}

#pragma mark - Reader & feeds

- (void)showSimpleAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"OK") style:UIAlertActionStyleCancel handler:nil]];
    [self browserPresentViewController:alert];
}

- (void)refreshPageFeatures {
    // A quick look at the page (a few paragraphs of text? a feed link in the head?) – fast enough to run while it loads.
    if (self.webview == nil || [BrowserWebView isWaitingForPage]) {
        return;
    }
    static NSString * const probe =
        @"(function(){try{var n=0,c=0,ps=document.querySelectorAll('p');"
        @"for(var i=0;i<ps.length&&i<500;i++){var t=(ps[i].textContent||'').trim().length;if(t>=60){n++;c+=t;}}"
        @"var f=document.querySelector('link[rel~=\"alternate\"][type*=\"rss\"],link[rel~=\"alternate\"][type*=\"atom\"],link[rel~=\"alternate\"][type*=\"feed\"]');"
        @"return (n>=3&&c>=600?'1':'0')+(f?'1':'0');}catch(e){return '00';}})()";
    NSString *result = [self.webview stringByEvaluatingJavaScriptFromString:probe] ?: @"";
    BOOL reader = [result hasPrefix:@"1"];
    BOOL feed = result.length >= 2 && [result characterAtIndex:1] == '1';
    self.pageHasFeed = feed;
    [self.topMenuView setReaderAvailable:reader feedAvailable:feed];
    [self openReaderAutomaticallyIfWanted:reader];
}

- (void)openReaderAutomaticallyIfWanted:(BOOL)readerAvailable {
    // "Always Open in Reader" for this site: open each article once, as soon as its text is there.
    NSURL *URL = self.webview.request.URL;
    NSString *page = URL.absoluteString ?: @"";
    if (!readerAvailable || page.length == 0 || [self.autoReaderURL isEqualToString:page] || self.presentedViewController != nil
        || ![BrowserReaderViewController opensAutomaticallyForURL:URL]) {
        return;
    }
    NSString *script = [BrowserReaderViewController extractionScript];
    NSDictionary *article = script.length > 0
        ? [BrowserReaderViewController articleFromJavaScriptResult:[self.webview stringByEvaluatingJavaScriptFromString:script]] : nil;
    if (article == nil) {
        return; // not enough text yet – the next check tries again
    }
    self.autoReaderURL = page;
    self.pageArticle = article;
    self.pageArticleURL = page;
    [self browserPresentViewController:[[BrowserReaderViewController alloc] initWithArticle:article]];
}

- (void)schedulePageFeatureChecksForWebView:(id)webView delays:(NSArray<NSNumber *> *)delays {
    NSUInteger generation = ++self.pageProbeGeneration;
    __weak typeof(self) weakSelf = self;
    for (NSNumber *delay in delays) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ViewController *strongSelf = weakSelf;
            if (strongSelf == nil || generation != strongSelf.pageProbeGeneration || webView != strongSelf.webview) {
                return; // a newer page took over
            }
            [strongSelf refreshPageFeatures];
        });
    }
}

- (void)browserShowReader {
    NSString *page = self.webview.request.URL.absoluteString ?: @"";
    NSDictionary *article = (self.pageArticle != nil && [self.pageArticleURL isEqualToString:page]) ? self.pageArticle : nil;
    if (article == nil) {
        NSString *script = [BrowserReaderViewController extractionScript];
        NSString *result = (script.length > 0 && self.webview != nil) ? [self.webview stringByEvaluatingJavaScriptFromString:script] : nil;
        article = [BrowserReaderViewController articleFromJavaScriptResult:result];
    }
    if (article == nil) {
        [self showSimpleAlertWithTitle:BrowserLocalized(@"Reader Not Available")
                               message:BrowserLocalized(@"This page has no article that tvOS Browser can show in the Reader.")];
        return;
    }
    [self browserPresentViewController:[[BrowserReaderViewController alloc] initWithArticle:article]];
}

- (void)browserShowFeeds {
    BrowserFeedsViewController *feeds = [BrowserFeedsViewController new];
    __weak typeof(self) weakSelf = self;
    // Like the tab overview: the top bar stays, its address field reads "Feeds · 4 new articles".
    feeds.headerChanged = ^(NSString *subtitle) {
        [weakSelf.topMenuView setOverrideTitle:(subtitle != nil ? BrowserLocalized(@"Feeds") : nil)
                                      subtitle:subtitle
                                    symbolName:@"dot.radiowaves.up.forward"];
    };
    feeds.addFeed = ^{
        [weakSelf browserSubscribeToPageFeed];
    };
    feeds.openArticle = ^(NSString *URLString) {
        NSURLRequest *request = [weakSelf.navigationService requestForURLString:URLString];
        if (request != nil) {
            [weakSelf.webview loadRequest:request];
        }
    };
    [self browserPresentViewController:feeds];
}

- (void)browserSubscribeToPageFeed {
    NSString *script = [BrowserFeedStore detectionScript];
    NSString *result = (script.length > 0 && self.webview != nil) ? [self.webview stringByEvaluatingJavaScriptFromString:script] : nil;
    id json = result.length > 0 ? [NSJSONSerialization JSONObjectWithData:[result dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : nil;
    NSArray *feeds = ([json isKindOfClass:[NSDictionary class]] && [json[@"feeds"] isKindOfClass:[NSArray class]]) ? json[@"feeds"] : @[];
    NSString *site = ([json isKindOfClass:[NSDictionary class]] && [json[@"site"] isKindOfClass:[NSString class]]) ? json[@"site"] : @"";
    NSDictionary *feed = [feeds.firstObject isKindOfClass:[NSDictionary class]] ? feeds.firstObject : nil;
    NSString *feedURL = [feed[@"url"] isKindOfClass:[NSString class]] ? feed[@"url"] : @"";
    if (feedURL.length == 0) {
        [self showSimpleAlertWithTitle:BrowserLocalized(@"No Feed Found")
                               message:BrowserLocalized(@"This page doesn't offer an RSS feed.")];
        return;
    }

    BrowserFeedStore *store = [BrowserFeedStore sharedStore];
    __weak typeof(self) weakSelf = self;
    if ([store isSubscribedToURL:feedURL]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"Already Subscribed") message:site
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Open Feeds") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [weakSelf browserShowFeeds];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"OK") style:UIAlertActionStyleCancel handler:nil]];
        [self browserPresentViewController:alert];
        return;
    }

    NSString *announcedTitle = [feed[@"title"] isKindOfClass:[NSString class]] ? feed[@"title"] : @"";
    [store fetchFeedAtURL:feedURL completion:^(NSString *title, NSArray<BrowserFeedItem *> *items, __unused NSError *error) {
        ViewController *strongSelf = weakSelf;
        if (strongSelf == nil) {
            return;
        }
        if (items.count == 0) {
            [strongSelf showSimpleAlertWithTitle:BrowserLocalized(@"Feed Not Readable")
                                         message:BrowserLocalized(@"tvOS Browser found a feed on this page, but couldn't load it.")];
            return;
        }
        NSString *name = title.length > 0 ? title : (announcedTitle.length > 0 ? announcedTitle : site);
        NSMutableString *latest = [NSMutableString string];
        for (NSUInteger i = 0; i < MIN((NSUInteger)3, items.count); i++) {
            [latest appendFormat:@"%@• %@", i > 0 ? @"\n" : @"", items[i].title];
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:BrowserLocalized(@"Feed Found: %@"), name]
                                                                       message:latest
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Subscribe") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            [[BrowserFeedStore sharedStore] subscribeToURL:feedURL title:name];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Not Now") style:UIAlertActionStyleCancel handler:nil]];
        [strongSelf browserPresentViewController:alert];
    }];
}

- (void)browserShowWhatsNew {
    // From the menu: the same screen as after an update; "Weiter" closes it (no usage guide afterwards).
    BrowserWhatsNewViewController *whatsNew = [BrowserWhatsNewViewController new];
    whatsNew.showsGuideHint = NO;
    if (self.presentedViewController != nil) {
        __weak typeof(self) weakSelf = self;
        [self.presentedViewController dismissViewControllerAnimated:NO completion:^{
            [weakSelf presentViewController:whatsNew animated:YES completion:nil];
        }];
        return;
    }
    [self presentViewController:whatsNew animated:YES completion:nil];
}

- (void)browserShowHints {
    [self showHintsAlert];
}

- (void)browserShowTabOverview {
    [self deactivateTopBarFocusMode];
    [self.tabCoordinator prepareTabOverviewThumbnails];
    [self.tabOverviewController show];
}

- (void)browserCreateNewTabLoadingHomePage:(BOOL)loadHomePage {
    [self.tabCoordinator createNewTabLoadingHomePage:loadHomePage];
}

- (void)browserHideTopNav {
    [self deactivateTopBarFocusMode];
    self.viewModel.topNavigationBarVisible = NO;
    self.preferencesStore.topNavigationBarVisible = NO;
    [self.tabCoordinator setTopNavigationVisible:NO];
    [self updateShowTopBarButtonAnimated:YES];
}

- (void)browserShowTopNav {
    [self setShowTopBarButtonSelected:NO animated:NO];
    self.viewModel.topNavigationBarVisible = YES;
    self.preferencesStore.topNavigationBarVisible = YES;
    [self.tabCoordinator setTopNavigationVisible:YES];
    [self updateShowTopBarButtonAnimated:YES];
}

#pragma mark - Link navigation (arrow clicks jump between links)

static NSString *BrowserLinkNavigationScript(void) {
    static NSString *script = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        script =
    @"(function(cmd, topInset){\n"
    @"var N = window.__tvLinkNav;\n"
    @"if (!N) {\n"
    @"  N = window.__tvLinkNav = {cur: null};\n"
    @"}\n"
    @"if (!document.getElementById('__tvLinkNavStyle')) {\n"
    @"  var st = document.createElement('style');\n"
    @"  st.id = '__tvLinkNavStyle';\n"
    @"  st.textContent = '.__tvLinkNavFocus{outline:4px solid #FFFFFF !important;outline-offset:3px !important;border-radius:12px !important;box-shadow:0 0 0 7px rgba(0,0,0,0.55),0 18px 40px rgba(0,0,0,0.45) !important;background-color:rgba(255,255,255,0.14) !important;transition:outline-offset .15s ease, box-shadow .15s ease !important;}';\n"
    @"  (document.head || document.documentElement).appendChild(st);\n"
    @"}\n"
    @"var SELECTOR = 'a[href],button,input:not([type=hidden]),select,textarea,summary,[role=button],[role=link],[role=tab],[role=menuitem],[role=option],[onclick],[tabindex]:not([tabindex=\"-1\"])';\n"
    @"function shown(el){\n"
    @"  var r = el.getBoundingClientRect();\n"
    @"  if (r.width < 4 || r.height < 4) { return false; }\n"
    @"  if (r.bottom <= 0 || r.right <= 0 || r.top >= innerHeight || r.left >= innerWidth) { return false; }\n"
    @"  var s = getComputedStyle(el);\n"
    @"  return s.visibility !== 'hidden' && s.display !== 'none' && parseFloat(s.opacity || '1') > 0.05;\n"
    @"}\n"
    @"function candidates(){ return Array.prototype.filter.call(document.querySelectorAll(SELECTOR), shown); }\n"
    @"function setCur(el){\n"
    @"  if (N.cur && N.cur.classList) { N.cur.classList.remove('__tvLinkNavFocus'); }\n"
    @"  N.cur = el;\n"
    @"  if (!el) { return; }\n"
    @"  el.classList.add('__tvLinkNavFocus');\n"
    @"  var r = el.getBoundingClientRect();\n"
    @"  var hidden = scrollY > 0 ? topInset : 0;\n"
    @"  if (r.top < hidden || r.bottom > innerHeight) { el.scrollIntoView({block: 'center', inline: 'nearest'}); }\n"
    @"}\n"
    @"function mid(r){ return {x: r.left + r.width / 2, y: r.top + r.height / 2}; }\n"
    @"if (cmd === 'clear') { setCur(null); return 'ok'; }\n"
    @"if (cmd === 'activate') {\n"
    @"  var el = N.cur;\n"
    @"  if (!el || !document.contains(el)) { return 'none'; }\n"
    @"  var r = el.getBoundingClientRect();\n"
    @"  var p = mid(r);\n"
    @"  return 'point:' + Math.round(p.x) + ',' + Math.round(p.y);\n"
    @"}\n"
    @"var list = candidates();\n"
    @"if (!N.cur || !document.contains(N.cur) || !shown(N.cur)) {\n"
    @"  if (!list.length) {\n"
    @"    if (cmd === 'down') { scrollBy(0, innerHeight * 0.6); return 'scrolled'; }\n"
    @"    if (cmd === 'up') { if (scrollY <= 0) { return 'top'; } scrollBy(0, -innerHeight * 0.6); return 'scrolled'; }\n"
    @"    return 'none';\n"
    @"  }\n"
    @"  list.sort(function(a, b){\n"
    @"    var ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();\n"
    @"    return cmd === 'up' ? ((rb.bottom - ra.bottom) || (ra.left - rb.left)) : ((ra.top - rb.top) || (ra.left - rb.left));\n"
    @"  });\n"
    @"  setCur(list[0]);\n"
    @"  return 'ok';\n"
    @"}\n"
    @"var cr = N.cur.getBoundingClientRect(), c = mid(cr), best = null, bestScore = Infinity;\n"
    @"list.forEach(function(el){\n"
    @"  if (el === N.cur || el.contains(N.cur) || N.cur.contains(el)) { return; }\n"
    @"  var r = el.getBoundingClientRect(), p = mid(r), dx = p.x - c.x, dy = p.y - c.y, along, across;\n"
    @"  if (cmd === 'down') { if (r.top < cr.bottom - 2) { return; } along = dy; across = Math.abs(dx); }\n"
    @"  else if (cmd === 'up') { if (r.bottom > cr.top + 2) { return; } along = -dy; across = Math.abs(dx); }\n"
    @"  else if (cmd === 'right') { if (r.left < cr.right - 2) { return; } along = dx; across = Math.abs(dy); }\n"
    @"  else { if (r.right > cr.left + 2) { return; } along = -dx; across = Math.abs(dy); }\n"
    @"  var score = along + across * 2.5;\n"
    @"  if (score < bestScore) { bestScore = score; best = el; }\n"
    @"});\n"
    @"if (best) { setCur(best); return 'ok'; }\n"
    @"if (cmd === 'down') {\n"
    @"  if (innerHeight + scrollY >= document.documentElement.scrollHeight - 2) { return 'edge'; }\n"
    @"  scrollBy(0, innerHeight * 0.6); return 'scrolled';\n"
    @"}\n"
    @"if (cmd === 'up') {\n"
    @"  if (scrollY <= 0) { return 'top'; }\n"
    @"  scrollBy(0, -innerHeight * 0.6); return 'scrolled';\n"
    @"}\n"
    @"return 'edge';\n"
    @"})\n";
    });
    return script;
}

- (NSString *)runLinkNavigationCommand:(NSString *)command {
    if (self.webview == nil || self.webview.request == nil) {
        return @"none";
    }
    // Part of the page sits under the floating top bar; the script keeps the highlighted link out of that strip.
    NSInteger innerWidth = [[self.webview stringByEvaluatingJavaScriptFromString:@"window.innerWidth"] integerValue];
    CGFloat scale = innerWidth > 0 ? CGRectGetWidth(self.webview.frame) / (CGFloat)innerWidth : 1.0;
    CGFloat barHeight = (self.viewModel.topNavigationBarVisible && !self.topMenuView.hidden) ? CGRectGetMaxY(self.topMenuView.frame) : 0.0;
    CGFloat topInsetCSS = scale > 0.0 ? barHeight / scale : barHeight;
    NSString *script = [NSString stringWithFormat:@"%@('%@', %.1f)", BrowserLinkNavigationScript(), command, topInsetCSS];
    return [self.webview stringByEvaluatingJavaScriptFromString:script] ?: @"none";
}

- (void)browserRemoteInputControllerLinkNavigationDidChangeActive:(BOOL)active {
    UIImageView *cursorView = self.remoteInputController.cursorView;
    [UIView animateWithDuration:0.2 animations:^{
        cursorView.alpha = active ? 0.0 : 1.0;
    }];
    if (!active) {
        [self setShowTopBarButtonSelected:NO animated:YES];
    }
    if (active) {
        [self runLinkNavigationCommand:@"down"];
        [self showLinkNavigationHint:BrowserLocalized(@"Link navigation on · Arrows: switch · Click: open · Hold center: mouse")];
    } else {
        [self runLinkNavigationCommand:@"clear"];
        [self showLinkNavigationHint:BrowserLocalized(@"Mouse on · Hold center: link navigation")];
    }
}

- (NSString *)browserRemoteInputControllerLinkNavigationMove:(NSString *)direction {
    if (self.showTopBarButtonSelected) {
        if ([direction isEqualToString:@"down"]) {
            [self setShowTopBarButtonSelected:NO animated:YES];
            return [self runLinkNavigationCommand:@"down"];
        }
        return @"ok"; // nothing above or beside the red button
    }
    return [self runLinkNavigationCommand:direction];
}

- (BOOL)browserRemoteInputControllerLinkNavigationSelectShowBarButton {
    UIView *button = self.showTopBarButton;
    if (button == nil || button.hidden || button.alpha < 0.5) {
        return NO;
    }
    [self runLinkNavigationCommand:@"clear"];
    [self setShowTopBarButtonSelected:YES animated:YES];
    return YES;
}

- (void)setShowTopBarButtonSelected:(BOOL)selected animated:(BOOL)animated {
    if (_showTopBarButtonSelected == selected) {
        return;
    }
    _showTopBarButtonSelected = selected;
    UIView *button = self.showTopBarButton;
    // Same focus language as the rest: a white ring, lifted and a little larger.
    void (^changes)(void) = ^{
        button.transform = selected ? CGAffineTransformMakeScale(1.25, 1.25) : CGAffineTransformIdentity;
        button.layer.borderWidth = selected ? 4.0 : 2.0;
        button.layer.borderColor = (selected ? UIColor.whiteColor : [UIColor colorWithWhite:1.0 alpha:0.85]).CGColor;
        button.layer.shadowOpacity = selected ? 0.6 : 0.35;
        button.layer.shadowRadius = selected ? 18.0 : 10.0;
    };
    if (animated) {
        [UIView animateWithDuration:0.2 animations:changes];
    } else {
        changes();
    }
}

- (void)browserRemoteInputControllerLinkNavigationActivate {
    if (self.showTopBarButtonSelected) {
        [self setShowTopBarButtonSelected:NO animated:NO];
        [self browserShowTopNav];
        return;
    }
    NSString *result = [self runLinkNavigationCommand:@"activate"];
    if (![result hasPrefix:@"point:"]) {
        [self runLinkNavigationCommand:@"down"];
        return;
    }
    NSArray<NSString *> *parts = [[result substringFromIndex:6] componentsSeparatedByString:@","];
    if (parts.count != 2) {
        return;
    }
    CGPoint domPoint = CGPointMake(parts[0].doubleValue, parts[1].doubleValue);
    [self runLinkNavigationCommand:@"clear"];
    // Same path as a cursor click, so links, text fields and videos behave exactly as before.
    [self.pageActionCoordinator handlePageSelectionAtDOMPoint:domPoint webView:self.webview];
}

- (void)showLinkNavigationHint:(NSString *)text {
    UILabel *label = self.linkNavigationHintLabel;
    if (label == nil) {
        label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.font = [UIFont systemFontOfSize:26.0 weight:UIFontWeightSemibold];
        label.textColor = UIColor.whiteColor;
        label.textAlignment = NSTextAlignmentCenter;
        label.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.82];
        label.layer.cornerRadius = 30.0;
        label.layer.masksToBounds = YES;
        label.alpha = 0.0;
        label.userInteractionEnabled = NO;
        [self.view addSubview:label];
        self.linkNavigationHintLabel = label;
    }

    label.text = text;
    CGSize textSize = [label sizeThatFits:CGSizeMake(CGRectGetWidth(self.view.bounds) - 160.0, 60.0)];
    CGFloat width = ceil(textSize.width) + 72.0;
    label.frame = CGRectMake(floor((CGRectGetWidth(self.view.bounds) - width) / 2.0),
                             CGRectGetHeight(self.view.bounds) - 140.0,
                             width,
                             60.0);
    [self.view bringSubviewToFront:label];

    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideLinkNavigationHint) object:nil];
    [UIView animateWithDuration:0.2 animations:^{
        label.alpha = 1.0;
    }];
    [self performSelector:@selector(hideLinkNavigationHint) withObject:nil afterDelay:3.0];
}

- (void)hideLinkNavigationHint {
    [UIView animateWithDuration:0.4 animations:^{
        self.linkNavigationHintLabel.alpha = 0.0;
    }];
}

#pragma mark - Red button that brings the hidden top bar back

static CGFloat const kShowTopBarButtonSize = 56.0;
static CGFloat const kShowTopBarButtonTopInset = 60.0; // tvOS top safe area, same line as the bar
static CGFloat const kShowTopBarButtonHitSlop = 24.0;

- (void)setUpShowTopBarButton {
    UIView *button = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, kShowTopBarButtonSize, kShowTopBarButtonSize)];
    button.backgroundColor = UIColor.systemRedColor;
    button.layer.cornerRadius = kShowTopBarButtonSize / 2.0;
    button.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
    button.layer.borderWidth = 2.0;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.35;
    button.layer.shadowRadius = 10.0;
    button.layer.shadowOffset = CGSizeMake(0.0, 4.0);
    button.userInteractionEnabled = NO; // clicks come from the remote's cursor, see -browserHandlePrimaryAction
    button.isAccessibilityElement = YES;
    button.accessibilityLabel = BrowserLocalized(@"Show Top Navigation Bar");
    button.accessibilityTraits = UIAccessibilityTraitButton;

    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration configurationWithPointSize:24.0
                                                                                                weight:UIImageSymbolWeightBold];
    UIImageView *iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.down" withConfiguration:configuration]];
    iconView.tintColor = UIColor.whiteColor;
    iconView.contentMode = UIViewContentModeCenter;
    iconView.frame = button.bounds;
    iconView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [button addSubview:iconView];

    UIView *cursorView = self.remoteInputController.cursorView;
    if (cursorView.superview == self.view) {
        [self.view insertSubview:button belowSubview:cursorView];
    } else {
        [self.view addSubview:button];
    }
    self.showTopBarButton = button;
    [self updateShowTopBarButtonAnimated:NO];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.showTopBarButton == nil) {
        return;
    }
    CGFloat width = CGRectGetWidth(self.view.bounds);
    // bounds + center (not frame): the button is scaled while it fades out.
    self.showTopBarButton.bounds = CGRectMake(0.0, 0.0, kShowTopBarButtonSize, kShowTopBarButtonSize);
    self.showTopBarButton.center = CGPointMake(width / 2.0, kShowTopBarButtonTopInset + (kShowTopBarButtonSize / 2.0));
    UIView *cursorView = self.remoteInputController.cursorView;
    if (cursorView.superview == self.view) {
        [self.view bringSubviewToFront:cursorView];
    }
    [self updateShowTopBarButtonAnimated:NO];
}

- (void)updateShowTopBarButtonAnimated:(BOOL)animated {
    UIView *button = self.showTopBarButton;
    if (button == nil) {
        return;
    }
    BOOL shouldShow = !self.viewModel.topNavigationBarVisible;
    CGFloat targetAlpha = shouldShow ? 1.0 : 0.0;
    if (button.alpha == targetAlpha && button.hidden == !shouldShow) {
        return;
    }

    if (shouldShow) {
        button.hidden = NO;
    }
    void (^changes)(void) = ^{
        button.alpha = targetAlpha;
        button.transform = shouldShow ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.6, 0.6);
    };
    void (^completion)(BOOL) = ^(__unused BOOL finished) {
        button.hidden = self.viewModel.topNavigationBarVisible;
    };
    if (animated) {
        [UIView animateWithDuration:0.25 animations:changes completion:completion];
    } else {
        changes();
        completion(YES);
    }
}

- (BOOL)cursorIsOverShowTopBarButton {
    UIView *button = self.showTopBarButton;
    if (button == nil || button.hidden || button.alpha < 0.5) {
        return NO;
    }
    UIView *cursorView = self.remoteInputController.cursorView;
    // The cursor image's tip is its top-left corner.
    CGPoint cursorTip = [cursorView.superview convertPoint:cursorView.frame.origin toView:self.view];
    CGPoint center = button.center;
    CGFloat half = (kShowTopBarButtonSize / 2.0) + kShowTopBarButtonHitSlop;
    CGRect hitFrame = CGRectMake(center.x - half, center.y - half, half * 2.0, half * 2.0);
    return CGRectContainsPoint(hitFrame, cursorTip);
}

- (void)browserUpdateTextFontSize {
    [self updateTextFontSize];
}

- (void)browserCaptureSnapshotForCurrentTab {
    [self.tabCoordinator captureSnapshotForCurrentTab];
}

- (void)browserRecreateActiveWebViewPreservingCurrentURL {
    [self.tabCoordinator recreateActiveWebViewPreservingCurrentURL];
}

- (void)browserFavoritesDidChange {
    [self updateFavoriteStar];
}

- (void)updateFavoriteStar {
    [self.topMenuView setCurrentPageIsFavorite:[self.menuCoordinator isFavoriteURLString:self.webview.request.URL.absoluteString]];
}

// The log sits in the app's own folder, which nothing else on the box can
// open, so the browser shows it to itself.
- (void)browserShowDiagnosticLog {
    [self cancelStuckLoadWatchdog];
    [self.webview loadHTMLString:[[BrowserDiagnosticsLog sharedLog] logPageHTML]];
}

- (void)browserBringCursorToFront {
    [self.view bringSubviewToFront:self.remoteInputController.cursorView];
}

#pragma mark - BrowserVideoPlaybackCoordinatorHost

- (BOOL)browserIsCursorModeEnabled {
    return self.remoteInputController.cursorModeEnabled;
}

- (CGPoint)browserDOMCursorPoint {
    return [self browserDOMPointForCursor];
}

- (UIViewController *)browserPresentedViewController {
    return self.presentedViewController;
}

- (NSString *)browserCurrentPageTitle {
    return self.webview.title;
}

#pragma mark - BrowserTabCoordinatorHost

- (void)browserTabCoordinatorPresentViewController:(UIViewController *)viewController {
    [self browserPresentViewController:viewController];
}

- (void)browserTabCoordinatorUpdateTextFontSize {
    [self updateTextFontSize];
}

- (BOOL)browserTabCoordinatorIsCursorModeEnabled {
    return self.remoteInputController.cursorModeEnabled;
}

- (BOOL)browserTabCoordinatorIsTabOverviewVisible {
    return self.tabOverviewController.visible;
}

#pragma mark - BrowserTabOverviewControllerHost

- (BOOL)browserTabOverviewControllerCursorModeEnabled {
    return self.remoteInputController.cursorModeEnabled;
}

- (void)browserTabOverviewControllerSetCursorModeEnabled:(BOOL)enabled {
    [self.remoteInputController setCursorModeEnabled:enabled];
}

- (void)browserTabOverviewControllerPresentViewController:(UIViewController *)viewController {
    [self presentViewController:viewController animated:YES completion:nil];
}

- (void)browserTabOverviewControllerCreateNewTabLoadingHomePage:(BOOL)loadHomePage {
    [self.tabCoordinator createNewTabLoadingHomePage:loadHomePage];
}

- (void)browserTabOverviewControllerSwitchToTabAtIndex:(NSInteger)tabIndex {
    [self.tabCoordinator switchToTabAtIndex:tabIndex];
}

- (void)browserTabOverviewControllerCloseTabAtIndex:(NSInteger)tabIndex {
    [self.tabCoordinator closeTabAtIndex:tabIndex];
}

#pragma mark - Hardware keyboard (두벌식 Hangul / English)

- (BOOL)browserPageActionCoordinatorBeginHardwareTypingForFieldType:(NSString *)fieldType
                                                         atDOMPoint:(CGPoint)point
                                                            webView:(BrowserWebView *)webView
                                                       existingText:(NSString *)existingText {
    if (webView == nil || !self.hardwareKeyboardController.isKeyboardConnected) {
        return NO;
    }
    [self endHardwareTypingSession];
    if (![self.hardwareKeyboardController beginCaptureWithExistingText:existingText]) {
        return NO;
    }
    self.hardwareTypingIntoAddressBar = NO;
    self.hardwareTypingDOMPoint = point;
    self.hardwareTypingWebView = webView;
    self.hardwareTypingFieldType = fieldType ?: @"text";
    self.typingPageURLString = webView.request.URL.absoluteString ?: @"";

    // The element has to hold the caret itself, or the page won't show what
    // is typed and won't react to it (search suggestions and the like).
    [self.domInteractionService evaluateEditableElementJavaScriptAtPoint:point
                                                                 webView:webView
                                                                    body:@"var target = browserEditableTarget();"
                                                                         "if (!target) { return 'false'; }"
                                                                         "if (target.focus) { target.focus(); }"
                                                                         "return 'true';"];
    [self showTypingBarWithText:existingText];
    [self armTypingProofTimer];
    return YES;
}

- (BOOL)beginAddressBarHardwareTyping {
    if (!self.hardwareKeyboardController.isKeyboardConnected) {
        return NO;
    }
    [self endHardwareTypingSession];
    if (![self.hardwareKeyboardController beginCaptureWithExistingText:@""]) {
        return NO;
    }
    self.hardwareTypingIntoAddressBar = YES;
    self.hardwareTypingWebView = nil;
    self.addressTypingText = @"";
    [self showTypingBarWithText:@""];
    [self armTypingProofTimer];
    return YES;
}

// A keyboard that has answered once needs no proving; otherwise, if nothing
// is typed for a moment, it isn't really listening and the Apple TV keyboard
// takes over.
- (void)armTypingProofTimer {
    [self.typingProofTimer invalidate];
    self.typingProofTimer = nil;
    if (self.hardwareKeyboardController.isKeyboardProven) {
        return;
    }
    self.typingProofTimer = [NSTimer scheduledTimerWithTimeInterval:2.5
                                                             target:self
                                                           selector:@selector(handleTypingProofTimeout)
                                                           userInfo:nil
                                                            repeats:NO];
}

- (void)handleTypingProofTimeout {
    self.typingProofTimer = nil;
    if (!self.hardwareKeyboardController.isCapturing) {
        return;
    }
    BOOL addressBar = self.hardwareTypingIntoAddressBar;
    CGPoint point = self.hardwareTypingDOMPoint;
    BrowserWebView *webView = self.hardwareTypingWebView;
    NSString *fieldType = self.hardwareTypingFieldType ?: @"text";
    [self endHardwareTypingSession];
    if (addressBar) {
        self.skipHardwareAddressTypingOnce = YES;
        [self showInputURLorSearchGoogle];
    } else if (webView != nil) {
        [self.pageActionCoordinator presentSystemKeyboardForFieldType:fieldType atDOMPoint:point webView:webView];
    }
}

- (void)endHardwareTypingSession {
    [self.typingProofTimer invalidate];
    self.typingProofTimer = nil;
    if (!self.hardwareKeyboardController.isCapturing && self.typingBarView.hidden) {
        return;
    }
    [self flushPendingTypingText];
    self.typingPageURLString = nil;
    [self.hardwareKeyboardController endCapture];
    self.hardwareTypingWebView = nil;
    self.hardwareTypingIntoAddressBar = NO;
    self.addressTypingText = nil;
    self.typingBarView.hidden = YES;
}

#pragma mark Typing bar

- (void)showTypingBarWithText:(NSString *)text {
    if (self.typingBarView == nil) {
        UIView *bar = [[UIView alloc] initWithFrame:CGRectZero];
        bar.backgroundColor = [UIColor colorWithWhite:0.05 alpha:0.94];
        bar.layer.cornerRadius = 22.0;
        bar.userInteractionEnabled = NO;

        UILabel *language = [[UILabel alloc] initWithFrame:CGRectZero];
        language.font = [UIFont systemFontOfSize:30.0 weight:UIFontWeightBold];
        language.textColor = [UIColor colorWithRed:0.45 green:0.76 blue:1.0 alpha:1.0];
        language.textAlignment = NSTextAlignmentCenter;
        [bar addSubview:language];

        UILabel *body = [[UILabel alloc] initWithFrame:CGRectZero];
        body.font = [UIFont systemFontOfSize:36.0 weight:UIFontWeightRegular];
        body.textColor = UIColor.whiteColor;
        body.lineBreakMode = NSLineBreakByTruncatingHead;
        [bar addSubview:body];

        [self.view addSubview:bar];
        self.typingBarView = bar;
        self.typingLanguageLabel = language;
        self.typingTextLabel = body;
    }

    CGFloat width = MIN(1400.0, CGRectGetWidth(self.view.bounds) - 160.0);
    CGFloat height = 96.0;
    // The address goes where the address bar is; a page field near the bottom,
    // clear of the page's own suggestions under the field.
    CGFloat y = self.hardwareTypingIntoAddressBar ? 150.0 : CGRectGetHeight(self.view.bounds) - height - 80.0;
    self.typingBarView.frame = CGRectMake(floor((CGRectGetWidth(self.view.bounds) - width) / 2.0), y, width, height);
    self.typingLanguageLabel.frame = CGRectMake(24.0, 0.0, 110.0, height);
    self.typingTextLabel.frame = CGRectMake(146.0, 0.0, width - 170.0, height);
    [self.view bringSubviewToFront:self.typingBarView];
    self.typingBarView.hidden = NO;
    self.typingBarView.alpha = 1.0;
    [self updateTypingBarWithText:text ?: @""];
}

- (void)updateTypingBarWithText:(NSString *)text {
    self.typingLanguageLabel.text = self.hardwareKeyboardController.isKoreanInputActive ? @"한" : @"EN";

    BOOL secure = !self.hardwareTypingIntoAddressBar && [self.hardwareTypingFieldType isEqualToString:@"password"];
    NSString *shown = text;
    if (secure) {
        shown = [@"" stringByPaddingToLength:text.length withString:@"•" startingAtIndex:0];
    }
    NSString *placeholder = self.hardwareTypingIntoAddressBar ? @"주소 또는 검색어  ·  한/영 키 또는 Caps Lock" : @" ";
    NSMutableAttributedString *attributed =
        [[NSMutableAttributedString alloc] initWithString:shown.length > 0 ? shown : placeholder];
    if (shown.length == 0) {
        [attributed addAttribute:NSForegroundColorAttributeName
                           value:[UIColor colorWithWhite:1.0 alpha:0.4]
                           range:NSMakeRange(0, attributed.length)];
    }
    // The syllable still being composed is the tail of the text: underline it
    // the way an input method does.
    NSString *composing = self.hardwareKeyboardController.composingText ?: @"";
    if (!secure && composing.length > 0 && shown.length >= composing.length) {
        NSRange range = NSMakeRange(shown.length - composing.length, composing.length);
        [attributed addAttribute:NSUnderlineStyleAttributeName value:@(NSUnderlineStyleSingle) range:range];
        [attributed addAttribute:NSForegroundColorAttributeName
                           value:[UIColor colorWithRed:1.0 green:0.86 blue:0.45 alpha:1.0]
                           range:range];
    }
    self.typingTextLabel.attributedText = attributed;
}

// A keyboard carries no sign of which language it is typing, so the app says
// so for a moment when it changes.
- (void)showInputModeNotice:(NSString *)text {
    if (self.inputModeLabel == nil) {
        UILabel *label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.textAlignment = NSTextAlignmentCenter;
        label.font = [UIFont systemFontOfSize:34.0 weight:UIFontWeightSemibold];
        label.textColor = UIColor.whiteColor;
        label.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.78];
        label.layer.cornerRadius = 18.0;
        label.layer.masksToBounds = YES;
        label.userInteractionEnabled = NO;
        [self.view addSubview:label];
        self.inputModeLabel = label;
    }
    UILabel *label = self.inputModeLabel;
    label.text = text;
    CGFloat width = 240.0;
    CGFloat height = 72.0;
    CGFloat y = self.hardwareTypingIntoAddressBar ? 262.0 : CGRectGetHeight(self.view.bounds) - height - 196.0;
    label.frame = CGRectMake(floor((CGRectGetWidth(self.view.bounds) - width) / 2.0), y, width, height);
    [self.view bringSubviewToFront:label];
    [label.layer removeAllAnimations];
    label.alpha = 1.0;
    [UIView animateWithDuration:0.3 delay:1.1 options:UIViewAnimationOptionCurveEaseIn animations:^{
        label.alpha = 0.0;
    } completion:nil];
}

#pragma mark BrowserHardwareKeyboardControllerDelegate

- (void)hardwareKeyboardController:(BrowserHardwareKeyboardController *)controller didChangeText:(NSString *)text {
    (void)controller;
    // A key arrived, so the keyboard has proved itself.
    [self.typingProofTimer invalidate];
    self.typingProofTimer = nil;
    [self updateTypingBarWithText:text];

    if (self.hardwareTypingIntoAddressBar) {
        self.addressTypingText = text;
        return;
    }
    if (self.hardwareTypingWebView == nil) {
        return;
    }
    // Written into the page a moment after the last key, not on every key, so
    // a long word isn't a burst of script calls.
    self.pendingTypingText = text;
    [self.typingFlushTimer invalidate];
    self.typingFlushTimer = [NSTimer scheduledTimerWithTimeInterval:0.25
                                                             target:self
                                                           selector:@selector(flushPendingTypingText)
                                                           userInfo:nil
                                                            repeats:NO];
}

- (void)flushPendingTypingText {
    [self.typingFlushTimer invalidate];
    self.typingFlushTimer = nil;

    NSString *text = self.pendingTypingText;
    self.pendingTypingText = nil;
    BrowserWebView *webView = self.hardwareTypingWebView;
    if (text == nil || webView == nil) {
        return;
    }
    // After a search the page has changed, and writing the old text would land
    // in whatever field now sits at the same spot.
    NSString *currentURLString = webView.request.URL.absoluteString ?: @"";
    if (self.typingPageURLString != nil && ![currentURLString isEqualToString:self.typingPageURLString]) {
        BrowserDiagWarn(BrowserDiagCategoryUI, @"typing-drop", nil, @"page changed under the field");
        return;
    }
    NSString *escaped = [self.domInteractionService javaScriptEscapedString:text];
    [self.domInteractionService evaluateEditableElementJavaScriptAtPoint:self.hardwareTypingDOMPoint
                                                                 webView:webView
                                                                    body:[NSString stringWithFormat:
                                                                          @"var target = browserEditableTarget();"
                                                                          "if (!target) { return 'false'; }"
                                                                          "var val = '%@';"
                                                                          // Controlled inputs (React …) only notice a value set through the
                                                                          // element's own setter; rich editors take inserted text.
                                                                          "if (target.isContentEditable) {"
                                                                              "if (target.focus) { target.focus(); }"
                                                                              "document.execCommand('selectAll', false, null); document.execCommand('insertText', false, val);"
                                                                          "} else if (typeof target.value !== 'undefined') {"
                                                                              "var proto = target.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;"
                                                                              "var desc = Object.getOwnPropertyDescriptor(proto, 'value');"
                                                                              "if (desc && desc.set) { desc.set.call(target, val); } else { target.value = val; }"
                                                                              "if (target.setSelectionRange) {"
                                                                                  "try { target.setSelectionRange(target.value.length, target.value.length); } catch (error) {}"
                                                                              "}"
                                                                          "} else {"
                                                                              "target.textContent = val;"
                                                                          "}"
                                                                          "target.dispatchEvent(new Event('input', { bubbles: true }));"
                                                                          "return 'true';", escaped]];
}

- (void)hardwareKeyboardControllerDidSubmit:(BrowserHardwareKeyboardController *)controller {
    (void)controller;
    if (self.hardwareTypingIntoAddressBar) {
        NSString *text = [self.addressTypingText ?: @"" stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [self endHardwareTypingSession];
        if (text.length > 0) {
            [self openAddressOrSearch:text];
        }
        return;
    }

    BrowserWebView *webView = self.hardwareTypingWebView;
    CGPoint point = self.hardwareTypingDOMPoint;
    NSString *fieldType = self.hardwareTypingFieldType ?: @"text";
    NSString *text = self.pendingTypingText;
    [self.typingFlushTimer invalidate];
    self.typingFlushTimer = nil;
    self.pendingTypingText = nil;
    NSString *pageURL = self.typingPageURLString;
    NSString *currentURL = webView.request.URL.absoluteString ?: @"";
    [self endHardwareTypingSession];
    if (webView == nil || (pageURL != nil && ![currentURL isEqualToString:pageURL])) {
        return;
    }
    if (text == nil) {
        text = [self.domInteractionService evaluateEditableElementJavaScriptAtPoint:point
                                                                             webView:webView
                                                                                body:@"var target = browserEditableTarget();"
                                                                                     "if (!target) { return ''; }"
                                                                                     "if (typeof target.value !== 'undefined') { return target.value; }"
                                                                                     "return target.textContent || '';"] ?: @"";
    }
    // Return in a text box ends the line rather than sending; elsewhere it
    // sends, like Enter on a computer.
    if ([fieldType isEqualToString:@"textarea"]) {
        [self.pageActionCoordinator fillEditableElementAtPoint:point webView:webView text:text];
    } else {
        [self.pageActionCoordinator fillAndSendEditableElementAtPoint:point webView:webView text:text];
    }
}

- (void)hardwareKeyboardControllerDidCancel:(BrowserHardwareKeyboardController *)controller {
    (void)controller;
    [self endHardwareTypingSession];
}

- (void)hardwareKeyboardController:(BrowserHardwareKeyboardController *)controller didChangeKoreanInput:(BOOL)koreanInput {
    (void)controller;
    [self.typingProofTimer invalidate];
    self.typingProofTimer = nil;
    self.typingLanguageLabel.text = koreanInput ? @"한" : @"EN";
    [self showInputModeNotice:koreanInput ? @"한글" : @"English"];
}

#pragma mark - BrowserPageActionCoordinatorHost

- (void)browserPageActionCoordinatorPresentViewController:(UIViewController *)viewController {
    [self browserPresentViewController:viewController];
}

- (BOOL)browserPageActionCoordinatorCreateNewTabWithRequest:(NSURLRequest *)request {
    return [self.tabCoordinator createNewTabWithRequest:request];
}

#pragma mark - BrowserRemoteInputControllerHost

- (UIScrollView *)browserRemoteInputControllerActiveScrollView {
    return self.webview.scrollView;
}

- (UIViewController *)browserRemoteInputControllerPresentedViewController {
    // A screen that is closing or no longer visible (e.g. a full-screen video that was left) must not
    // keep swallowing the remote's presses, otherwise nothing reacts any more.
    UIViewController *presented = self.presentedViewController;
    if ([presented isKindOfClass:[UIAlertController class]]) {
        // A closing question window still counts, so the press that answered it doesn't also click the page.
        return presented;
    }
    if (presented == nil || presented.isBeingDismissed || presented.view.window == nil ||
        presented.view.hidden || presented.view.alpha < 0.01) {
        return nil;
    }
    return presented;
}

- (BOOL)browserRemoteInputControllerTopBarFocusActive {
    return self.topBarFocusActive;
}

- (BOOL)browserRemoteInputControllerCanActivateTopBarFocus {
    return [self canActivateTopBarFocusMode];
}

- (void)browserRemoteInputControllerActivateTopBarFocus {
    [self activateTopBarFocusMode];
}

- (void)browserRemoteInputControllerDeactivateTopBarFocus {
    [self deactivateTopBarFocusMode];
}

- (BOOL)browserRemoteInputControllerTabOverviewVisible {
    return self.tabOverviewController.visible;
}

- (BOOL)browserRemoteInputControllerTabOverviewContainsPoint:(CGPoint)point {
    return [self.tabOverviewController containsPoint:point];
}

- (BOOL)browserRemoteInputControllerHandleTabOverviewSelectionAtPoint:(CGPoint)point {
    return [self.tabOverviewController handleSelectionAtPoint:point];
}

- (void)browserRemoteInputControllerDismissTabOverview {
    [self.tabOverviewController dismiss];
}

- (void)browserRemoteInputControllerHandleTabOverviewAlternateAction {
    [self.tabOverviewController handleAlternateAction];
}

#pragma mark - Mouse (X1 relay)

/// Where mouse input goes: the top window if one is shown (question window, slider, player), else the page.
typedef NS_ENUM(NSInteger, BrowserMouseTarget) {
    BrowserMouseTargetPage = 0,
    BrowserMouseTargetModal,
    BrowserMouseTargetPlayer,
    BrowserMouseTargetIgnore,   // a window is opening or closing
};

- (UIViewController *)topPresentedViewControllerForMouse {
    UIViewController *top = self.presentedViewController;
    while (top.presentedViewController != nil) {
        top = top.presentedViewController;
    }
    return top;
}

- (BrowserMouseTarget)mouseTargetWithController:(UIViewController * _Nullable * _Nonnull)controller {
    UIViewController *top = [self topPresentedViewControllerForMouse];
    *controller = top;
    if (top == nil) {
        [self.mouseModalNavigator end];
        return BrowserMouseTargetPage;
    }
    if (top.isBeingDismissed || top.isBeingPresented || top.view.window == nil) {
        return BrowserMouseTargetIgnore;
    }
    if ([top isKindOfClass:[BrowserNativeVideoPlayerViewController class]] || [top isKindOfClass:[BrowserVLCPlayerViewController class]]) {
        [self.mouseModalNavigator end];
        return BrowserMouseTargetPlayer;
    }
    return BrowserMouseTargetModal;
}

- (void)x1Mouse:(BrowserX1MouseController *)mouse didMoveByDelta:(CGPoint)delta {
    UIViewController *top = nil;
    switch ([self mouseTargetWithController:&top]) {
        case BrowserMouseTargetPage:
            [self.remoteInputController handleExternalPointerDelta:delta];
            break;
        case BrowserMouseTargetModal:
            [self.mouseModalNavigator moveBy:delta inController:top];
            break;
        case BrowserMouseTargetPlayer:
        case BrowserMouseTargetIgnore:
            break;
    }
}

- (void)x1Mouse:(BrowserX1MouseController *)mouse button:(BrowserX1MouseButtons)button pressed:(BOOL)pressed {
    UIViewController *top = nil;
    BrowserMouseTarget target = [self mouseTargetWithController:&top];
    if (pressed) {
        // Acting on release, like a click; the press only arms a drag on the page.
        if (target == BrowserMouseTargetPage && button == BrowserX1MouseButtonLeft) {
            [self.remoteInputController handleExternalPrimaryButtonDown];
        }
        return;
    }
    switch (target) {
        case BrowserMouseTargetPage:
            switch (button) {
                case BrowserX1MouseButtonLeft:
                    [self.remoteInputController handleExternalPrimaryClick];
                    break;
                case BrowserX1MouseButtonRight:
                    [self.remoteInputController handleExternalSecondaryClick];
                    break;
                case BrowserX1MouseButtonMiddle:
                    [self.remoteInputController handleExternalMiddleClick];
                    break;
            }
            break;
        case BrowserMouseTargetModal:
            if (button == BrowserX1MouseButtonLeft) {
                [self.mouseModalNavigator primaryClickInController:top];
            } else if (button == BrowserX1MouseButtonRight) {
                [self.mouseModalNavigator secondaryClickInController:top];
            }
            break;
        case BrowserMouseTargetPlayer:
            [self handleMouseButton:button inPlayer:top];
            break;
        case BrowserMouseTargetIgnore:
            BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse click ignored", nil,
                            [NSString stringWithFormat:@"%@ is opening or closing", NSStringFromClass(top.class)]);
            break;
    }
}

- (void)handleMouseButton:(BrowserX1MouseButtons)button inPlayer:(UIViewController *)player {
    BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse player", nil,
                    [NSString stringWithFormat:@"%@ in %@", button == BrowserX1MouseButtonLeft ? @"play/pause" : (button == BrowserX1MouseButtonRight ? @"close" : @"middle"),
                     NSStringFromClass(player.class)]);
    if ([player isKindOfClass:[BrowserNativeVideoPlayerViewController class]]) {
        BrowserNativeVideoPlayerViewController *native = (BrowserNativeVideoPlayerViewController *)player;
        if (button == BrowserX1MouseButtonLeft) {
            [native togglePlayback];
        } else if (button == BrowserX1MouseButtonRight) {
            [native closePlayer];
        }
    } else if ([player isKindOfClass:[BrowserVLCPlayerViewController class]]) {
        BrowserVLCPlayerViewController *vlc = (BrowserVLCPlayerViewController *)player;
        if (button == BrowserX1MouseButtonLeft) {
            [vlc togglePlayback];
        } else if (button == BrowserX1MouseButtonRight) {
            [vlc close];
        }
    }
}

- (void)x1Mouse:(BrowserX1MouseController *)mouse didScrollWheel:(NSInteger)notches {
    UIViewController *top = nil;
    switch ([self mouseTargetWithController:&top]) {
        case BrowserMouseTargetPage:
            [self.remoteInputController handleExternalWheel:notches];
            break;
        case BrowserMouseTargetModal:
            [self.mouseModalNavigator wheel:notches inController:top];
            break;
        case BrowserMouseTargetPlayer:
            // One notch = 10 s, away from the user = forward.
            if ([top isKindOfClass:[BrowserNativeVideoPlayerViewController class]]) {
                [(BrowserNativeVideoPlayerViewController *)top skipByInterval:10.0 * notches];
            } else if ([top isKindOfClass:[BrowserVLCPlayerViewController class]]) {
                [(BrowserVLCPlayerViewController *)top jumpBy:10.0 * notches];
            }
            break;
        case BrowserMouseTargetIgnore:
            break;
    }
}

- (void)x1Mouse:(BrowserX1MouseController *)mouse connectionDidChange:(BOOL)connected name:(NSString *)name {
    if (connected) {
        // Show where the pointer is the moment the mouse comes in.
        [self.remoteInputController handleExternalPointerDelta:CGPointZero];
    }
}

- (void)browserRemoteInputControllerHoverStateAtCursorPoint:(CGPoint)point completion:(void (^)(BOOL overLink))completion {
    if (self.webview.request == nil) {
        completion(NO);
        return;
    }
    CGPoint webPoint = [self.view convertPoint:point toView:self.webview];
    if (webPoint.y < 0) {
        completion(NO);
        return;
    }
    [self.pageActionCoordinator hoverStateAtDOMPoint:[self browserDOMPointForCursor] webView:self.webview completion:completion];
}

// Mouse drag inside the page (sliders, seek bars, maps, canvases, carousels). tvOS WebKit gets no mouse events
// from UIKit, so the drag is played to the page as pointer + mouse events at the pointer; an <input type=range>
// does not react to synthetic events and has its value set from the pointer position instead (input/change
// events fired). Text selection is not offered: there is nothing to paste it into on the TV.
static NSString * const kBrowserMouseDragScript =
    @"window.__tvbDrag=window.__tvbDrag||(function(){"
    "var st=null;"
    "function at(x,y){return document.elementFromPoint(x,y);}"
    "function rng(e){return e&&e.closest?e.closest('input[type=range]'):null;}"
    "function setR(r,x){var c=r.getBoundingClientRect();if(c.width<=0){return;}"
      "var f=Math.min(1,Math.max(0,(x-c.left)/c.width));var mn=parseFloat(r.min||0),mx=parseFloat(r.max||100),sp=parseFloat(r.step)||1;"
      "r.value=Math.round((mn+f*(mx-mn))/sp)*sp;r.dispatchEvent(new Event('input',{bubbles:true}));}"
    "function fire(t,type,x,y,b){if(!t){return;}"
      "var o={bubbles:true,cancelable:true,composed:true,clientX:x,clientY:y,screenX:x,screenY:y,button:0,buttons:b,view:window};"
      "try{var p=Object.assign({pointerId:1,pointerType:'mouse',isPrimary:true},o);t.dispatchEvent(new PointerEvent(type.replace('mouse','pointer'),p));}catch(e){}"
      "t.dispatchEvent(new MouseEvent(type,o));}"
    "return{"
      "kind:function(x,y){var e=at(x,y);if(!e){return'page';}if(rng(e)){return'range';}"
        "var m=e.closest('[role=slider],[draggable=true],canvas,[class*=slider],[class*=progress],[class*=seek],[class*=scrub],[class*=timeline],[class*=swiper],[class*=carousel],[class*=map_],[class*=_map],[id*=map]');"
        // A page wrapper whose class happens to contain "slider" or "map" must not take every drag of the page.
        "if(m){var c=m.getBoundingClientRect();if(c.width<window.innerWidth*0.8||c.height<window.innerHeight*0.8){return'dom';}}"
        "return'page';},"
      "start:function(x,y){var e=at(x,y);st={t:e,r:rng(e)};if(st.r){setR(st.r,x);return;}fire(e,'mousedown',x,y,1);},"
      "move:function(x,y){if(!st){return;}if(st.r){setR(st.r,x);return;}fire(at(x,y)||st.t,'mousemove',x,y,1);},"
      "end:function(x,y){if(!st){return;}if(st.r){setR(st.r,x);st.r.dispatchEvent(new Event('change',{bubbles:true}));st=null;return;}"
        "fire(at(x,y)||st.t,'mouseup',x,y,0);st=null;}"
    "};})();";

// Hover for menus that open on mouseover / mouseenter. Out and leave go to what the pointer left, enter to every
// ancestor newly entered (enter does not bubble, and menus usually listen on the <li>, not the link inside), so a
// menu opened this way also closes again. CSS :hover cannot be reached from script.
static NSString * const kBrowserMouseHoverScript =
    @"(function(x,y){var H=window.__tvbHover||(window.__tvbHover={last:null,n:0});var e=document.elementFromPoint(x,y);"
    "if(e===H.last){return '0';}"
    "function chain(n){var a=[];while(n&&n.nodeType===1){a.push(n);n=n.parentElement;}return a;}"
    "function fire(t,type,bubbles){try{var p=type.indexOf('pointer')===0;var o={bubbles:bubbles,cancelable:true,composed:true,clientX:x,clientY:y,view:window};"
      "if(p){o.pointerId=1;o.pointerType='mouse';o.isPrimary=true;}t.dispatchEvent(p?new PointerEvent(type,o):new MouseEvent(type,o));}catch(err){}}"
    "var oldC=chain(H.last&&H.last.isConnected?H.last:null),newC=chain(e);"
    "if(oldC.length){fire(oldC[0],'pointerout',true);fire(oldC[0],'mouseout',true);}"
    "oldC.forEach(function(n){if(newC.indexOf(n)<0){fire(n,'pointerleave',false);fire(n,'mouseleave',false);}});"
    "if(e){fire(e,'pointerover',true);fire(e,'mouseover',true);"
      "newC.slice().reverse().forEach(function(n){if(oldC.indexOf(n)<0){fire(n,'pointerenter',false);fire(n,'mouseenter',false);}});"
      "fire(e,'pointermove',true);fire(e,'mousemove',true);}"
    "H.last=e;H.n++;return String(H.n);})";

- (void)browserRemoteInputControllerMouseHoverAtCursorPoint:(CGPoint)point {
    if (self.webview.request == nil) {
        return;
    }
    CGPoint dom = [self.domInteractionService DOMPointForCursorOrigin:point inView:self.view webView:self.webview];
    NSString *script = [kBrowserMouseHoverScript stringByAppendingFormat:@"(%.1f,%.1f)", dom.x, dom.y];
    [self.webview evaluateJavaScript:script completion:^(NSString *result, NSError *error) {
        NSInteger count = result.integerValue;
        // One line for the first hover on a page and every 25th after, so the log shows it works without flooding.
        if (error == nil && (count == 1 || (count > 0 && count % 25 == 0))) {
            BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse hover", nil,
                            [NSString stringWithFormat:@"element changes on this page=%ld dom=(%.0f,%.0f)", (long)count, dom.x, dom.y]);
        }
    }];
}

- (void)browserRemoteInputControllerMouseDragKindAtCursorPoint:(CGPoint)point completion:(void (^)(NSString *kind))completion {
    if (self.webview.request == nil) {
        completion(@"page");
        return;
    }
    CGPoint dom = [self.domInteractionService DOMPointForCursorOrigin:point inView:self.view webView:self.webview];
    NSString *script = [kBrowserMouseDragScript stringByAppendingFormat:@"window.__tvbDrag.kind(%.1f,%.1f)", dom.x, dom.y];
    [self.webview evaluateJavaScript:script completion:^(NSString *result, NSError *error) {
        NSString *kind = (error == nil && ([result isEqualToString:@"range"] || [result isEqualToString:@"dom"])) ? result : @"page";
        if (![kind isEqualToString:@"page"]) {
            BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse drag", nil, [NSString stringWithFormat:@"pressed on a %@ target", kind]);
        }
        completion(kind);
    }];
}

- (void)browserRemoteInputControllerMouseDragPhase:(NSInteger)phase atCursorPoint:(CGPoint)point {
    if (self.webview.request == nil) {
        return;
    }
    CGPoint dom = [self.domInteractionService DOMPointForCursorOrigin:point inView:self.view webView:self.webview];
    NSString *call = phase == 0 ? @"start" : (phase == 1 ? @"move" : @"end");
    NSString *script = [kBrowserMouseDragScript stringByAppendingFormat:@"window.__tvbDrag.%@(%.1f,%.1f);''", call, dom.x, dom.y];
    [self.webview evaluateJavaScript:script completion:^(NSString *result, NSError *error) {
        if (error != nil && phase != 1) {
            BrowserDiagWarn(BrowserDiagCategoryInput, @"mouse drag", nil,
                            [NSString stringWithFormat:@"%@ failed: %@ %ld %@", call, error.domain, (long)error.code, error.localizedDescription]);
        }
    }];
}

- (BOOL)browserRemoteInputControllerHandlePointerClickInTopBarAtPoint:(CGPoint)point {
    if (self.topMenuView == nil || self.topMenuView.hidden) {
        return NO;
    }
    CGPoint local = [self.topMenuView convertPoint:point fromView:self.view];
    UIView *hit = [self.topMenuView hitTest:local withEvent:nil];
    while (hit != nil && hit != self.topMenuView && ![hit isKindOfClass:[UIControl class]]) {
        hit = hit.superview;
    }
    if (![hit isKindOfClass:[UIControl class]] || !((UIControl *)hit).enabled) {
        BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse bar click", nil, [NSString stringWithFormat:@"no button at (%.0f,%.0f)", point.x, point.y]);
        return NO;
    }
    UIControl *control = (UIControl *)hit;
    BrowserDiagInfo(BrowserDiagCategoryInput, @"mouse bar click", nil,
                    [NSString stringWithFormat:@"%@ label=%@", NSStringFromClass(control.class), control.accessibilityLabel ?: @"-"]);
    // The bar's buttons listen to PrimaryActionTriggered (BrowserTopBarView), the same event a clickpad press sends.
    [control sendActionsForControlEvents:UIControlEventPrimaryActionTriggered];
    return YES;
}

- (void)browserRemoteInputControllerHandlePrimaryAction {
    // A click lands somewhere new, so the field being typed into is finished
    // with. A click on another field starts typing again with that one.
    [self endHardwareTypingSession];
    [self browserHandlePrimaryAction];
}

// Carried over from TV-safari.
- (CGFloat)browserRemoteInputControllerTopBarBottomEdge {
    if (!self.viewModel.topNavigationBarVisible || self.topMenuView.hidden || self.topBarScrolledAway) {
        return 0.0;
    }
    return CGRectGetMaxY(self.topMenuView.frame);
}

- (BOOL)browserRemoteInputControllerRevealTopBarIfHidden {
    if (!self.topBarScrolledAway || !self.viewModel.topNavigationBarVisible || self.topMenuView.hidden) {
        return NO;
    }
    [self setTopBarScrolledAway:NO animated:YES];
    return YES;
}

- (BOOL)browserRemoteInputControllerPageAtTop {
    UIScrollView *scrollView = self.webview.scrollView;
    if (scrollView == nil) {
        return YES;
    }
    return scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 2.0;
}

- (BOOL)browserRemoteInputControllerScrollActiveContainerByDelta:(CGPoint)delta atCursorPoint:(CGPoint)cursorPoint {
    if (self.webview == nil) {
        return NO;
    }
    CGPoint domPoint = [self.domInteractionService DOMPointForCursorOrigin:cursorPoint
                                                                    inView:self.view
                                                                   webView:self.webview];
    CGPoint clampedDOMPoint = CGPointMake(MAX(0.0, domPoint.x), MAX(0.0, domPoint.y));
    return [self.domInteractionService scrollActiveContainerByX:delta.x
                                                              y:delta.y
                                                        atPoint:clampedDOMPoint
                                                        webView:self.webview];
}

- (void)browserRemoteInputControllerScrollActiveContainerByDelta:(CGPoint)delta
                                                    atCursorPoint:(CGPoint)cursorPoint
                                                       completion:(void (^)(BOOL moved))completion {
    if (self.webview == nil) {
        completion(NO);
        return;
    }
    CGPoint domPoint = [self.domInteractionService DOMPointForCursorOrigin:cursorPoint inView:self.view webView:self.webview];
    [self.domInteractionService scrollActiveContainerByX:delta.x
                                                       y:delta.y
                                                 atPoint:CGPointMake(MAX(0.0, domPoint.x), MAX(0.0, domPoint.y))
                                                 webView:self.webview
                                              completion:completion];
}

- (BOOL)browserRemoteInputControllerJSScrollFallbackEnabled {
    return self.preferencesStore.jsScrollFallbackEnabled;
}

- (BOOL)browserRemoteInputControllerDpadScrollEnabled {
    return self.preferencesStore.dpadScrollEnabled;
}

- (BOOL)browserRemoteInputControllerEdgeAutoScrollEnabled {
    return self.preferencesStore.edgeAutoScrollEnabled;
}

- (BOOL)browserRemoteInputControllerTapToClickEnabled {
    return self.preferencesStore.tapToClickEnabled;
}

/// Back first closes a pop-up lying over the page; only a page without one is left. The page gets 1.5 s to
/// answer, so Back also works on a page that hangs.
- (void)closePagePopupOrElse:(void (^)(void))goBack {
    BrowserWebView *webView = self.webview;
    if (!BrowserBackClosesPopupsWanted() || webView.request == nil) {
        goBack();
        return;
    }
    NSString *page = webView.request.URL.absoluteString;
    if (![page isEqualToString:self.hiddenLayersPage]) {
        self.hiddenLayersPage = page;
        self.hiddenLayers = 0;
    }
    __block BOOL answered = NO;
    __weak typeof(self) weakSelf = self;
    void (^finish)(NSString *) = ^(NSString *result) {
        if (answered) {
            return;
        }
        answered = YES;
        if (result.length == 0 || [result isEqualToString:@"none"]) {
            goBack();
            return;
        }
        if ([result isEqualToString:@"hidden"]) {
            weakSelf.hiddenLayers += 1;
        }
        // How it went is known once the page had its chance to answer Escape.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [webView evaluateJavaScript:@"window.__tvPopupResult||''" completion:^(NSString *how, __unused NSError *error) {
                BrowserDiagInfo(BrowserDiagCategoryUI, @"page-popup", nil,
                                [NSString stringWithFormat:@"closed=1 by=%@ host=%@", how.length > 0 ? how : result, webView.request.URL.host ?: @"-"]);
            }];
        });
    };
    // Two hidden layers on one page are enough: a third is more likely the page itself, and Back must leave it.
    [webView evaluateJavaScript:BrowserClosePopupScript(self.hiddenLayers < 2) completion:^(NSString *result, __unused NSError *error) {
        finish(result);
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        finish(nil);
    });
}

- (void)browserRemoteInputControllerGoBack {
    __weak typeof(self) weakSelf = self;
    [self closePagePopupOrElse:^{
        [weakSelf goBackOrCloseTab];
    }];
}

- (void)goBackOrCloseTab {
    if (self.webview.canGoBack) {
        __weak typeof(self) weakSelf = self;
        [self.webview goBackPastBounces:^{
            [weakSelf handleBackWithNoHistory];
        }];
    } else {
        [self handleBackWithNoHistory];
    }
}

// Back with nowhere further back in this tab: the tab closes. When it is the
// last tab, a fresh one opens on Google in its place (with no history, so
// Back cannot bounce to the old page). Back on that Google page is left to
// the caller (Menu asks whether to exit; the ring does nothing).
- (BOOL)isGoogleStartPage:(NSURL *)URL {
    NSString *host = URL.host.lowercaseString ?: @"";
    if (![host isEqualToString:@"google.com"] && ![host hasSuffix:@".google.com"] &&
        ![host isEqualToString:@"google.co.kr"] && ![host hasSuffix:@".google.co.kr"]) {
        return NO;
    }
    NSString *path = URL.path ?: @"";
    return path.length == 0 || [path isEqualToString:@"/"] || [path isEqualToString:@"/webhp"];
}

- (BOOL)handleBackWithNoHistory {
    NSUInteger tabCount = self.viewModel.tabs.count;
    if (tabCount > 1) {
        BrowserDiagInfo(BrowserDiagCategoryUI, @"back", nil, @"no history: closing this tab");
        [self endHardwareTypingSession];
        [self cancelStuckLoadWatchdog];
        [self.tabCoordinator closeTabAtIndex:self.viewModel.activeTabIndex];
        [self.view bringSubviewToFront:self.remoteInputController.cursorView];
        return YES;
    }
    if ([self isGoogleStartPage:self.webview.request.URL]) {
        return NO;
    }
    NSURLRequest *googleRequest = [self.navigationService requestForURLString:@"https://www.google.com"];
    if (googleRequest == nil) {
        return NO;
    }
    BrowserDiagInfo(BrowserDiagCategoryUI, @"back", nil, @"no history in the last tab: fresh tab on Google");
    [self endHardwareTypingSession];
    [self cancelStuckLoadWatchdog];
    [self.tabCoordinator replaceActiveTabWithFreshTabLoadingRequest:googleRequest];
    [self.view bringSubviewToFront:self.remoteInputController.cursorView];
    return YES;
}

- (void)browserRemoteInputControllerGoForward {
    if (self.webview.canGoForward) {
        [self.webview goForward];
    }
}

- (BOOL)browserRemoteInputControllerHardwareTypingActive {
    return self.hardwareKeyboardController.isCapturing;
}

- (BOOL)browserRemoteInputControllerHandleHardwareKeyPress:(UIPress *)press {
    return [self.hardwareKeyboardController handleKeyPress:press];
}

- (void)browserRemoteInputControllerHandleMenuPress {
    if (self.hardwareKeyboardController.isCapturing) {
        [self endHardwareTypingSession];
        return;
    }
    UIViewController *presented = self.presentedViewController;
    if (presented != nil) {
        // Already closing (a second Menu press during the animation): nothing more to do.
        if (!presented.isBeingDismissed) {
            [presented dismissViewControllerAnimated:YES completion:nil];
        }
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self closePagePopupOrElse:^{
        [weakSelf leavePageOrAskToExit];
    }];
}

- (void)leavePageOrAskToExit {
    if (self.presentedViewController != nil) {
        return;
    }
    if (self.webview.canGoBack) {
        [self goBackOrCloseTab];
    } else if (![self handleBackWithNoHistory]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"Exit App?")
                                                                       message:nil
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Exit")
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(__unused UIAlertAction *action) {
            [self quitApp:@"exit question"];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Dismiss") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

- (void)confirmAndExitApp {
    // No question: the exit button quits at once.
    [self quitApp:@"exit button"];
}

/// The one way the app quits itself. exit() skips applicationWillTerminate:, so what it would save is
/// saved here first: open tabs and cookies. (Before: the "Exit App?" answer called exit() with nothing saved.)
- (void)quitApp:(NSString *)reason {
    [self.tabCoordinator persistSession];
    id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
    if ([delegate respondsToSelector:@selector(saveCookiesToDefaults)]) {
        [(AppDelegate *)delegate saveCookiesToDefaults];
    }
    [self.x1MouseController stop];
    BrowserDiagInfo(BrowserDiagCategoryLifecycle, @"app", nil, [NSString stringWithFormat:@"quit (%@): tabs and cookies saved", reason]);
    exit(EXIT_SUCCESS);
}

- (void)browserRemoteInputControllerHandlePlayPausePress {
    UIViewController *presented = self.presentedViewController;
    if (presented != nil) {
        if (!presented.isBeingDismissed) {
            [presented dismissViewControllerAnimated:YES completion:nil];
        }
    } else {
        [self requestURLorSearchInput];
    }
}

- (void)browserRemoteInputControllerHandleAdvancedMenuPress {
    [self showAdvancedMenu];
}

- (NSString *)browserRemoteInputControllerHoverStateAtCursorPoint:(CGPoint)point {
    if (self.webview.request == nil) {
        return @"false";
    }
    CGPoint webPoint = [self.view convertPoint:point toView:self.webview];
    if (webPoint.y < 0) {
        return @"false";
    }
    CGPoint domPoint = [self browserDOMPointForCursor];
    return [self.pageActionCoordinator hoverStateAtDOMPoint:domPoint webView:self.webview];
}

- (void)browserRemoteInputControllerSetWebInteractionEnabled:(BOOL)enabled {
    self.webview.userInteractionEnabled = enabled;
}

- (void)browserRemoteInputControllerPersistSession {
    [self.tabCoordinator persistSession];
}

#pragma mark - BrowserWebViewDelegate

- (id)webView:(id)webView createPopupWebViewWithConfiguration:(id)configuration request:(NSURLRequest *)request {
    (void)webView;
    return [self.tabCoordinator createPopupTabWithConfiguration:configuration request:request];
}

- (void)browserWebViewDidRequestClose:(id)webView {
    if ([webView isKindOfClass:[BrowserWebView class]]) {
        [self.tabCoordinator closePopupTabForWebView:(BrowserWebView *)webView];
    }
}

- (BOOL)webView:(id)webView shouldCreateNewTabWithRequest:(NSURLRequest *)request navigationType:(NSInteger)navigationType {
    (void)webView;
    (void)navigationType;
    return [self.tabCoordinator createNewTabWithRequest:request];
}

#pragma mark Storage (B1)

// Below this much free space the caches are trimmed. Apple TV storage is small
// and shared with every other app, and WebKit fills whatever it is given: in
// TV-safari loads started failing with "No space left on device".
static const long long kBrowserLowDiskMegabytes = 1500;

- (void)trimCachesBecause:(NSString *)reason {
    if (self.cacheTrimInFlight) {
        return;
    }
    self.cacheTrimInFlight = YES;
    long long before = [BrowserDiagnosticsLog freeDiskMegabytes];
    __weak typeof(self) weakSelf = self;
    [BrowserWebView trimCachesWithCompletion:^{
        weakSelf.cacheTrimInFlight = NO;
        [[BrowserDiagnosticsLog sharedLog]
            logEvent:@"cache-trim"
              detail:[NSString stringWithFormat:@"%@  disk %lldMB -> %lldMB free",
                      reason, before, [BrowserDiagnosticsLog freeDiskMegabytes]]];
    }];
}

- (void)trimCachesIfDiskIsLow {
    [BrowserDiagnosticsLog trimStandardErrorIfLarge];
    long long free = [BrowserDiagnosticsLog freeDiskMegabytes];
    if (free >= 0 && free < kBrowserLowDiskMegabytes) {
        [self trimCachesBecause:[NSString stringWithFormat:@"low disk (%lldMB)", free]];
    }
}

#pragma mark Stuck loads (A5)

// A page that never finishes keeps the web view, and every address asked for
// afterwards waits behind it. When the page process stops answering, messages
// to it (stopLoading included) wait in the same queue, so the web view is
// replaced instead: the old one goes, and its process with it.
static const NSTimeInterval kStuckLoadTimeout = 30.0;
// A healthy page process reports the start of a load at once, however slow the site is.
static const NSTimeInterval kLoadStartTimeout = 5.0;
// A bare domain that has shown nothing for this long: its www address is asked in the background.
static const NSTimeInterval kSilentSiteTimeout = 4.0;
// This many page deaths of one site within the time below, and it is no longer opened again without asking.
static const NSUInteger kDeathsBeforeAsking = 3;
static const NSTimeInterval kDeathMemory = 300.0;
// A page counts as recovered only after this long without another death: pages that die a few seconds after
// they finish were reloaded for ever.
static const NSTimeInterval kStablePageTime = 20.0;

- (void)armStuckLoadWatchForURL:(NSURL *)URL {
    [self cancelStuckLoadWatchdog];
    self.stuckLoadURLString = URL.absoluteString ?: @"";
    self.stuckLoadCommitted = NO;
    self.stuckLoadStarted = NO;
    [self performSelector:@selector(checkLoadHasStarted) withObject:nil afterDelay:kLoadStartTimeout];
    [self performSelector:@selector(tryWWWForSilentSite) withObject:nil afterDelay:kSilentSiteTimeout];
    self.stuckLoadTimer = [NSTimer scheduledTimerWithTimeInterval:kStuckLoadTimeout
                                                           target:self
                                                         selector:@selector(handleStuckLoad)
                                                         userInfo:nil
                                                          repeats:NO];
}

- (void)cancelStuckLoadWatchdog {
    [self.stuckLoadTimer invalidate];
    self.stuckLoadTimer = nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkLoadHasStarted) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(tryWWWForSilentSite) object:nil];
}

// Many a bare domain has an address but nobody listening there. Only asked whether www answers at all; what it
// answers (sign-in, "forbidden") is the page's business. A certificate error is no answer.
- (void)tryWWWForSilentSite {
    NSString *address = [self.navigationService wwwURLStringForSilentURLString:self.stuckLoadURLString];
    NSURL *URL = address != nil ? [NSURL URLWithString:address] : nil;
    if (URL == nil || self.stuckLoadCommitted || self.stuckLoadTimer == nil || [URL.host isEqualToString:self.wwwRetryHost]) {
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:3.0];
    request.HTTPMethod = @"HEAD";
    [request setValue:self.preferencesStore.userAgent forHTTPHeaderField:@"User-Agent"];
    NSTimer *watched = self.stuckLoadTimer;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]];
    __weak typeof(self) weakSelf = self;
    [[session dataTaskWithRequest:request completionHandler:^(__unused NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            // Sent back to the bare domain, www is no way around it.
            BOOL answers = error == nil && [response.URL.host.lowercaseString hasPrefix:@"www."];
            if (self == nil || !answers || self.stuckLoadCommitted || self.stuckLoadTimer != watched) {
                return;
            }
            self.wwwRetryHost = URL.host;
            BrowserDiagInfo(BrowserDiagCategoryNetwork, @"www-retry", nil, [NSString stringWithFormat:@"code=0 after=%.0fs host=%@", kSilentSiteTimeout, URL.host]);
            [self.webview loadRequest:[self.navigationService requestForURLString:address]];
        });
    }] resume];
    [session finishTasksAndInvalidate];
}

// Asked before it is replaced: a process that still answers is only busy, and the 30 s watchdog stays with it.
- (void)checkLoadHasStarted {
    if (self.stuckLoadStarted || self.stuckLoadCommitted || self.stuckLoadTimer == nil) {
        return;
    }
    if (self.webview.webProcessIdentifier == 0) {
        [[BrowserDiagnosticsLog sharedLog] logEvent:@"stuck" detail:@"no page process web=0"];
        [self handleStuckLoad];
        return;
    }
    NSTimer *watched = self.stuckLoadTimer;
    __block BOOL answered = NO;
    [self.webview evaluateJavaScript:@"1" completion:^(__unused NSString *result, __unused NSError *error) {
        answered = YES;
    }];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil || answered || self.stuckLoadStarted || self.stuckLoadCommitted || self.stuckLoadTimer != watched) {
            return;
        }
        [[BrowserDiagnosticsLog sharedLog] logEvent:@"stuck" detail:@"page process silent for 8s"];
        [self handleStuckLoad];
    });
}

- (void)handleStuckLoad {
    [self cancelStuckLoadWatchdog];
    // A page playing in Orbrisa's own player, or a menu on screen, is not a hang.
    if (self.presentedViewController != nil) {
        return;
    }
    NSString *urlString = self.stuckLoadURLString ?: @"";
    // The page is on screen and still pulling in the last of its parts (ads,
    // trackers): stop that, keep what is shown.
    if (self.stuckLoadCommitted) {
        [[BrowserDiagnosticsLog sharedLog]
            logEvent:@"slow"
              detail:[NSString stringWithFormat:@"not finished in %.0fs, stopped loading  %@",
                      kStuckLoadTimeout, urlString]];
        [self.webview stopLoading];
        return;
    }
    // Never started at all: the page process has stopped answering. Replaced
    // once per address, so a page that cannot load does not loop.
    if ([urlString isEqualToString:self.lastReplacedForURLString]) {
        [[BrowserDiagnosticsLog sharedLog]
            logEvent:@"stuck"
              detail:[NSString stringWithFormat:@"no answer again in %.0fs, left as is  %@",
                      kStuckLoadTimeout, urlString]];
        [self.webview stopLoading];
        return;
    }
    self.lastReplacedForURLString = urlString;
    [[BrowserDiagnosticsLog sharedLog]
        logEvent:@"stuck"
          detail:[NSString stringWithFormat:@"no answer in %.0fs, replacing the web view  %@",
                  kStuckLoadTimeout, urlString]];
    [self endHardwareTypingSession];
    [self.webview stopLoading];
    NSString *wwwURLString = [self.navigationService wwwURLStringForSilentURLString:urlString];
    if (wwwURLString != nil) {
        BrowserDiagInfo(BrowserDiagCategoryNetwork, @"www-retry", nil,
                        [NSString stringWithFormat:@"code=0 host=%@", [NSURL URLWithString:wwwURLString].host]);
        urlString = wwwURLString;
    }
    [self.tabCoordinator recreateActiveWebViewLoadingURLString:urlString.length > 0 ? urlString : self.webview.request.URL.absoluteString];
    [self.view bringSubviewToFront:self.remoteInputController.cursorView];
}

#pragma mark Page process deaths (A2)

// Learned hosts get the phone page. The agent applies to the next load rather
// than the one being decided, so the first request is cancelled and issued
// again once; the agent check stops it repeating.
//
// It works both ways: a tab that was switched to the phone agent for one site
// goes back to the normal agent for the next, so only the learned sites get
// phone pages.
- (BOOL)lightenRequestIfNeeded:(NSURLRequest *)request webView:(id)webView {
    if (![webView isKindOfClass:[BrowserWebView class]] ||
        ![self.tabCoordinator isPrimaryDocumentRequest:request]) {
        return NO;
    }
    NSString *host = request.URL.host;
    if (host.length == 0) {
        return NO;
    }
    [(BrowserWebView *)webView setPageMediaAllowed:![self.preferencesStore isBuiltInPhonePageHost:host] &&
        ![self.preferencesStore isMediaOffHost:host]];
    [(BrowserWebView *)webView setColorMixAllowed:![self.preferencesStore isColorMixOffHost:host]];
    [(BrowserWebView *)webView setContentBlockingAllowed:![self.preferencesStore hasSiteException:BrowserSiteExceptionAdsAllowed forHost:host]];
    NSString *normalAgent = self.preferencesStore.userAgent;
    if (normalAgent.length == 0) {
        return NO;
    }
    // The built-in hosts (YouTube) get the phone page whatever the lighten-sites switch says.
    BOOL wantsPhonePage = [self.preferencesStore isMobileFallbackHost:host] &&
        (self.preferencesStore.lightenHeavySitesEnabled || [self.preferencesStore isBuiltInPhonePageHost:host]);
    NSString *wantedAgent = wantsPhonePage ? BrowserPreferencesStore.mobileUserAgent : normalAgent;
    BrowserWebView *browserWebView = (BrowserWebView *)webView;
    NSString *currentAgent = browserWebView.browserUserAgent;
    // A web view made with no agent of its own uses the normal one.
    if (currentAgent.length == 0) {
        currentAgent = normalAgent;
    }
    if ([currentAgent isEqualToString:wantedAgent]) {
        return NO;
    }
    [browserWebView setUserAgent:wantedAgent];
    NSURLRequest *retry = [request copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        [browserWebView loadRequest:retry];
    });
    return YES;
}

/// The address to go back to after a page death: the one asked for if it has not appeared yet, else the page shown.
- (NSString *)addressToRestoreForWebView:(BrowserWebView *)webView {
    if (webView == self.webview && self.stuckLoadTimer != nil && !self.stuckLoadCommitted && self.stuckLoadURLString.length > 0) {
        return self.stuckLoadURLString;
    }
    return webView.request.URL.absoluteString ?: @"";
}

- (void)forgetWebContentCrashes {
    self.consecutiveWebContentCrashes = 0;
}

// The usual cause of a page death is its media (survey: all 140 deaths came within 2.5 s of the media process
// failing, and with media off 44 of the same 46 sites opened). So that is taken away first, for this site only.
// Returns NO when it is off already and something else must be the cause.
- (BOOL)switchOffMediaForHost:(NSString *)host thenLoad:(NSString *)URLString {
    if (host.length == 0 || !BrowserMediaPlaybackWanted() || [self.preferencesStore isMediaOffHost:host] ||
        [self.preferencesStore isBuiltInPhonePageHost:host]) {
        return NO;
    }
    [self.preferencesStore addSiteException:BrowserSiteExceptionMediaOff forHost:host];
    BrowserDiagInfo(BrowserDiagCategoryMedia, @"media-off-site", nil,
                    [NSString stringWithFormat:@"%@ sites=%lu", host, (unsigned long)self.preferencesStore.siteExceptions.count]);
    [self.tabCoordinator recreateActiveWebViewLoadingURLString:URLString];
    [self.view bringSubviewToFront:self.remoteInputController.cursorView];
    [self showNotice:[NSString stringWithFormat:@"%@ 사이트의 페이지 안 영상을 껐습니다. 설정 > Compatibility > Reset This Site's Exceptions 에서 되돌릴 수 있습니다.", host]];
    return YES;
}

- (void)showNotice:(NSString *)text {
    [self.noticeLabel removeFromSuperview];
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:30.0 weight:UIFontWeightSemibold];
    label.textColor = UIColor.whiteColor;
    label.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.85];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 2;
    label.layer.cornerRadius = 16.0;
    label.layer.masksToBounds = YES;
    CGFloat width = MIN(1500.0, CGRectGetWidth(self.view.bounds) - 200.0);
    CGFloat height = [label sizeThatFits:CGSizeMake(width - 60.0, CGFLOAT_MAX)].height + 40.0;
    label.frame = CGRectMake((CGRectGetWidth(self.view.bounds) - width) / 2.0, CGRectGetHeight(self.view.bounds) - height - 70.0, width, height);
    [self.view addSubview:label];
    self.noticeLabel = label;
    __weak UILabel *weakLabel = label;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakLabel removeFromSuperview];
    });
}

- (void)browserWebViewMediaProcessKeepsDying:(id)webView {
    if (webView != self.webview || self.presentedViewController != nil) {
        return;
    }
    NSString *host = self.shownHost;
    [[BrowserDiagnosticsLog sharedLog] logEvent:@"media-process" detail:[NSString stringWithFormat:@"died 2 times  %@", host ?: @""]];
    [self switchOffMediaForHost:host thenLoad:[self addressToRestoreForWebView:webView]];
}

// Without this the page keeps showing whatever it had drawn — the first
// screen — and nothing below it ever appears. The first death switches the
// site's in-page media off (or, with media off already, is taken as passing
// and reloaded); twice in a row on the same page, the site is asked for its
// phone page from then on; a third time, the choice is offered.
- (void)browserWebViewWebContentProcessDidTerminate:(id)webView {
    BrowserWebView *browserWebView = (BrowserWebView *)webView;
    NSString *urlString = [self addressToRestoreForWebView:browserWebView];
    BOOL wasLoadingAnotherPage = webView == self.webview && self.stuckLoadTimer != nil && !self.stuckLoadCommitted;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(forgetWebContentCrashes) object:nil];

    if ([urlString isEqualToString:self.lastWebContentCrashURLString]) {
        self.consecutiveWebContentCrashes += 1;
    } else {
        self.lastWebContentCrashURLString = urlString;
        self.consecutiveWebContentCrashes = 1;
    }
    [[BrowserDiagnosticsLog sharedLog]
        logEvent:@"CRASH"
          detail:[NSString stringWithFormat:@"deaths=%lu  consecutive=%lu  %@  %@",
                  (unsigned long)browserWebView.webContentTerminationCount,
                  (unsigned long)self.consecutiveWebContentCrashes,
                  [[BrowserDiagnosticsLog sharedLog] memoryFootprintSummary],
                  urlString]];

    if (webView != self.webview) {
        return;
    }
    [self cancelStuckLoadWatchdog];
    [self endHardwareTypingSession];

    NSString *crashedHost = [NSURL URLWithString:urlString].host;
    // A page that dies while the next one is on its way took its own media down with it: the next one is not to blame.
    BOOL blameShownPage = wasLoadingAnotherPage && self.consecutiveWebContentCrashes <= 1 && self.shownHost.length > 0;
    NSString *blamedHost = blameShownPage ? self.shownHost : crashedHost;
    if ([self noteDeathOfHost:blamedHost] >= kDeathsBeforeAsking) {
        [self askAboutDyingPage:urlString host:blamedHost deaths:browserWebView.webContentTerminationCount];
        return;
    }
    if ([self switchOffMediaForHost:blamedHost thenLoad:urlString]) {
        return;
    }

    // Media was not it. One more cause is known, and the page can be opened without it.
    if (crashedHost.length > 0 && ![self.preferencesStore isColorMixOffHost:crashedHost]) {
        [self.preferencesStore addSiteException:BrowserSiteExceptionColorMixOff forHost:crashedHost];
        BrowserDiagInfo(BrowserDiagCategoryUI, @"color-mix-off", nil,
                        [NSString stringWithFormat:@"deaths=%lu host=%@", (unsigned long)browserWebView.webContentTerminationCount, crashedHost]);
        self.consecutiveWebContentCrashes = 0;
        NSURLRequest *request = [self.navigationService requestForURLString:urlString];
        if (request != nil) {
            [browserWebView loadRequest:request];
            return;
        }
    }

    if (self.consecutiveWebContentCrashes <= 1) {
        NSURLRequest *request = [self.navigationService requestForURLString:urlString];
        if (request != nil) {
            [browserWebView loadRequest:request];
        } else {
            [browserWebView reload];
        }
        return;
    }

    if (crashedHost.length > 0 &&
        self.preferencesStore.lightenHeavySitesEnabled &&
        !self.preferencesStore.mobileModeEnabled &&
        ![self.preferencesStore isMobileFallbackHost:crashedHost]) {
        [self.preferencesStore addMobileFallbackHost:crashedHost];
        [[BrowserDiagnosticsLog sharedLog]
            logEvent:@"mobile-fallback"
              detail:[NSString stringWithFormat:@"%@ crashed twice; its phone page from now on", crashedHost]];
        self.consecutiveWebContentCrashes = 0;
        [self.tabCoordinator recreateActiveWebViewLoadingURLString:urlString];
        [self.view bringSubviewToFront:self.remoteInputController.cursorView];
        return;
    }

    [self askAboutDyingPage:urlString host:crashedHost deaths:browserWebView.webContentTerminationCount];
}

/// Notes one more death and answers how many this site has had within the last five minutes.
- (NSUInteger)noteDeathOfHost:(NSString *)host {
    if (host.length == 0) {
        return 0;
    }
    if (self.deathTimesByHost == nil) {
        self.deathTimesByHost = [NSMutableDictionary dictionary];
    }
    NSMutableArray<NSDate *> *times = self.deathTimesByHost[host] ?: [NSMutableArray array];
    [times filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDate *time, __unused NSDictionary *bindings) {
        return -time.timeIntervalSinceNow < kDeathMemory;
    }]];
    [times addObject:[NSDate date]];
    self.deathTimesByHost[host] = times;
    return times.count;
}

// Nothing is loaded again until the viewer has chosen: a page that keeps dying takes the whole browser with it.
- (void)askAboutDyingPage:(NSString *)urlString host:(NSString *)crashedHost deaths:(NSUInteger)deaths {
    [[BrowserDiagnosticsLog sharedLog] logEvent:@"stopped" detail:[NSString stringWithFormat:@"no more automatic loads deaths=%lu  %@", (unsigned long)deaths, urlString]];
    if (self.presentedViewController != nil) {
        return;
    }
    NSString *host = crashedHost ?: urlString;
    if (crashedHost.length > 0) {
        [self.deathTimesByHost removeObjectForKey:crashedHost];  // the viewer's choice starts a new count
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"페이지가 계속 멈춥니다"
                         message:[NSString stringWithFormat:@"%@ 페이지의 처리 프로세스가 연속으로 종료되었습니다 (누적 %lu회).",
                                  host, (unsigned long)deaths]
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    // Reload first: it is the one the remote has focused, and it changes nothing for good.
    [alert addAction:[UIAlertAction actionWithTitle:@"다시 불러오기"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        weakSelf.consecutiveWebContentCrashes = 0;
        [weakSelf.tabCoordinator recreateActiveWebViewLoadingURLString:urlString];
    }]];
    if (crashedHost.length > 0 && ![self.preferencesStore isMobileFallbackHost:crashedHost]) {
        [alert addAction:[UIAlertAction actionWithTitle:@"이 사이트는 모바일 페이지로 열기"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            [weakSelf.preferencesStore addMobileFallbackHost:crashedHost];
            weakSelf.consecutiveWebContentCrashes = 0;
            [weakSelf.tabCoordinator recreateActiveWebViewLoadingURLString:urlString];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"그대로 두기" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

#pragma mark Memory (B2)

- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    // The log simply stops when the system takes the app for memory, so the
    // warnings leading up to it are the only sign of what happened.
    NSUInteger released = [self.tabCoordinator releaseBackgroundTabWebViews];
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    [[BrowserDiagnosticsLog sharedLog]
        logEvent:@"MEMORY-WARNING"
          detail:[NSString stringWithFormat:@"tabs=%lu  released=%lu  cache purged  %@  %@",
                  (unsigned long)self.viewModel.tabs.count,
                  (unsigned long)released,
                  [[BrowserDiagnosticsLog sharedLog] memoryFootprintSummary],
                  self.webview.request.URL.absoluteString ?: @""]];
}

#pragma mark Loads

- (void)webView:(id)webView didRequestLoadOfURL:(NSURL *)URL {
    if (webView == self.webview) {
        [self armStuckLoadWatchForURL:URL];
    }
}

- (BOOL)webView:(id)webView shouldStartLoadWithRequest:(NSURLRequest *)request navigationType:(NSInteger)navigationType {
    (void)navigationType;
    if ([self lightenRequestIfNeeded:request webView:webView]) {
        return NO;
    }
    [self.tabCoordinator prepareTabForRequest:request webView:webView];
    return YES;
}

// Some sites turn away a desktop browser that is really the engine of a phone or TV (survey: ebay.com, macys.com,
// adidas.com and five more answered 403 or 429 to the desktop page and opened as phone pages). Asked once per site; one
// that refuses the phone page too keeps the normal one.
- (BOOL)webView:(id)webView shouldReplaceAnswerWithStatus:(NSInteger)status forURL:(NSURL *)URL {
    NSString *host = URL.host.lowercaseString;
    if (webView != self.webview || host.length == 0) {
        return NO;
    }
    BOOL refused = status == 403 || status == 405 || status == 429;
    BOOL tried = [self.phonePageTriedHosts containsObject:host];
    if (tried && refused && [self.preferencesStore isMobileFallbackHost:host]) {
        [self.preferencesStore removeMobileFallbackHost:host];
        BrowserDiagInfo(BrowserDiagCategoryNetwork, @"phone-page-retry", nil, [NSString stringWithFormat:@"status=%ld again, undone host=%@", (long)status, host]);
        return NO;
    }
    NSString *method = [(BrowserWebView *)webView request].HTTPMethod;
    if (!refused || tried || !self.preferencesStore.lightenHeavySitesEnabled || self.preferencesStore.mobileModeEnabled ||
        [self.preferencesStore isMobileFallbackHost:host] || (method.length > 0 && ![method isEqualToString:@"GET"])) {
        return NO;
    }
    if (self.phonePageTriedHosts == nil) {
        self.phonePageTriedHosts = [NSMutableSet set];
    }
    [self.phonePageTriedHosts addObject:host];
    [self.preferencesStore addMobileFallbackHost:host];
    BrowserDiagInfo(BrowserDiagCategoryNetwork, @"phone-page-retry", nil, [NSString stringWithFormat:@"status=%ld host=%@", (long)status, host]);
    NSURLRequest *request = [self.navigationService requestForURLString:URL.absoluteString];
    dispatch_async(dispatch_get_main_queue(), ^{
        [(BrowserWebView *)webView loadRequest:request];
    });
    return YES;
}

- (void)webViewDidStartLoad:(id)webView {
    [[BrowserDiagnosticsLog sharedLog]
        logEvent:@"load"
          detail:[NSString stringWithFormat:@"nav=%lu  %@  %@",
                  (unsigned long)[(BrowserWebView *)webView navigationNumber],
                  [[BrowserDiagnosticsLog sharedLog] memoryFootprintSummary],
                  [(BrowserWebView *)webView request].URL.absoluteString ?: @""]];
    if (webView == self.webview) {
        self.stuckLoadStarted = YES;
        self.pageArticle = nil;
        self.pageHasFeed = NO;
        [self.topMenuView setReaderAvailable:NO feedAvailable:NO];
        // Check while the page is still loading – articles usually have their text long before the ads and images are done.
        [self schedulePageFeatureChecksForWebView:webView delays:@[@0.9, @1.8, @3.0, @4.5, @6.5]];
    }
    [self.tabCoordinator webViewDidStartLoad:webView];
}

- (void)webViewDidCommitNavigation:(id)webView {
    if (webView == self.webview) {
        // An older load that is shown at the last moment does not end the watch on the newest one.
        self.stuckLoadCommitted = ![(BrowserWebView *)webView hasPendingNavigation];
        self.shownHost = [(BrowserWebView *)webView request].URL.host;
        [self updateFavoriteStar];
    }
    [self.tabCoordinator webViewDidCommitNavigation:webView];
}

- (void)webViewDidFinishLoad:(id)webView {
    if (webView == self.webview) {
        [self cancelStuckLoadWatchdog];
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(forgetWebContentCrashes) object:nil];
        [self performSelector:@selector(forgetWebContentCrashes) withObject:nil afterDelay:kStablePageTime];
        self.wwwRetryHost = nil;
        self.lastReplacedForURLString = nil;
        [[BrowserDiagnosticsLog sharedLog]
            logEvent:@"done"
              detail:[NSString stringWithFormat:@"nav=%lu  %@  %@",
                      (unsigned long)[(BrowserWebView *)webView navigationNumber],
                      [[BrowserDiagnosticsLog sharedLog] memoryFootprintSummary],
                      [(BrowserWebView *)webView request].URL.absoluteString ?: @""]];
        [self updateFavoriteStar];
        self.loadsSinceDiskCheck += 1;
        if (self.loadsSinceDiskCheck >= 25) {
            self.loadsSinceDiskCheck = 0;
            [self trimCachesIfDiskIsLow];
        }
    }
    [self.tabCoordinator webViewDidFinishLoad:webView];
    if (webView == self.webview) {
        [self schedulePageFeatureChecksForWebView:webView delays:@[@0.15, @1.5]];
    }
    if (self.tabOverviewController.visible) {
        BrowserTabViewModel *tab = [self.tabCoordinator tabForWebView:webView];
        NSInteger tabIndex = tab != nil ? [self.viewModel.tabs indexOfObject:tab] : NSNotFound;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.tabOverviewController.visible) {
                return;
            }
            if (tabIndex != NSNotFound) {
                [self.tabOverviewController updateCardAtIndex:tabIndex];
            } else {
                [self.tabOverviewController reload];
            }
        });
    }
}

- (void)webView:(id)webView didFailLoadWithError:(NSError *)error isCurrent:(BOOL)isCurrent {
    [[BrowserDiagnosticsLog sharedLog]
        logEvent:@"load-fail"
          detail:[NSString stringWithFormat:@"nav=%lu%@ %ld %@  %@",
                  (unsigned long)[(BrowserWebView *)webView navigationNumber], isCurrent ? @"" : @" (an older one)",
                  (long)error.code, error.localizedDescription ?: @"",
                  [(BrowserWebView *)webView request].URL.absoluteString ?: @""]];
    // Asking for a page cancels the one before it, and that arrives here too: the watchdog belongs to the new one.
    NSURL *failingURL = error.userInfo[NSURLErrorFailingURLErrorKey];
    BOOL nextLoadRunning = !isCurrent;
    if (webView == self.webview && !nextLoadRunning) {
        [self cancelStuckLoadWatchdog];
    }
    if (error.code == ENOSPC) {
        [self trimCachesBecause:@"a load failed: no space left on device"];
    }
    BrowserTabViewModel *tab = [self.tabCoordinator tabForWebView:webView];
    if (tab == nil) {
        return;
    }

    NSURLRequest *currentRequest = [webView request];
    if (nextLoadRunning) {
        return;  // an older load failed; the newer one goes on
    }

    if (tab == self.tabCoordinator.activeTab) {
        [self.topMenuView.loadingSpinner stopAnimating];
    }
    if (tab != self.tabCoordinator.activeTab) {
        return;
    }
    if ([self.navigationService shouldIgnoreLoadError:error]) {
        return;
    }
    NSURLRequest *wwwRequest = [self.navigationService wwwRequestForFailedURL:failingURL error:error];
    if (wwwRequest != nil && ![wwwRequest.URL.host isEqualToString:self.wwwRetryHost]) {
        self.wwwRetryHost = wwwRequest.URL.host;
        BrowserDiagInfo(BrowserDiagCategoryNetwork, @"www-retry", nil,
                        [NSString stringWithFormat:@"code=%ld host=%@", (long)error.code, self.wwwRetryHost]);
        [webView loadRequest:wwwRequest];
        return;
    }
    NSURLRequest *httpFallback = [self.navigationService httpFallbackRequestForFailedURL:failingURL ?: currentRequest.URL];
    if (httpFallback != nil) {
        BrowserDiagInfo(BrowserDiagCategoryNetwork, @"https-first", nil, @"secure load failed, retrying over http once");
        [webView loadRequest:httpFallback];
        return;
    }

    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"Could Not Load Webpage")
                                                                             message:error.localizedDescription
                                                                      preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    if (tab.requestURL.length > 1) {
        [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Google This Page")
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            NSURLRequest *searchRequest = [weakSelf.navigationService googleSearchRequestForFailedRequestURLString:tab.requestURL];
            if (searchRequest != nil) {
                [weakSelf.webview loadRequest:searchRequest];
            }
        }]];
    }
    if (self.webview.request != nil && self.webview.request.URL.absoluteString.length > 0) {
        [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Reload Page")
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            weakSelf.tabCoordinator.previousURL = @"";
            [weakSelf.webview reload];
        }]];
    } else {
        [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Enter an Address or Search")
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            [weakSelf requestURLorSearchInput];
        }]];
    }
    [alertController addAction:[UIAlertAction actionWithTitle:nil style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alertController animated:YES completion:nil];
}

#pragma mark - Presses / Touches

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    [self.remoteInputController handlePressesBegan:presses withEvent:event];
    [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    if ([self.remoteInputController handlePressesEnded:presses withEvent:event]) {
        return;
    }
    [super pressesEnded:presses withEvent:event];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if ([self.remoteInputController handleTouchesBegan:touches withEvent:event]) {
        return;
    }
    [super touchesBegan:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if ([self.remoteInputController handleTouchesMoved:touches withEvent:event]) {
        return;
    }
    [super touchesMoved:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)touches;
    (void)event;
    [self.remoteInputController handleTouchesEnded];
    [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)touches;
    (void)event;
    // A cancelled touch is not a tap, so it must not click.
    [self.remoteInputController handleTouchesCancelled];
    [super touchesCancelled:touches withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    // A ring hold that is cancelled must stop scrolling.
    [self.remoteInputController handlePressesCancelled:presses withEvent:event];
    [super pressesCancelled:presses withEvent:event];
}

@end

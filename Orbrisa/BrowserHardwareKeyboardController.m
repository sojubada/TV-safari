#import "BrowserHardwareKeyboardController.h"
#import "BrowserDiagnosticsLog.h"

#import <dlfcn.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

#import "BrowserHangulComposer.h"

// USB HID usage ids, which are exactly the values GCKeyCode carries.
static const NSInteger kKeyCodeA = 0x04;
static const NSInteger kKeyCodeZ = 0x1D;
static const NSInteger kKeyCodeOne = 0x1E;
static const NSInteger kKeyCodeZero = 0x27;
static const NSInteger kKeyCodeReturn = 0x28;
static const NSInteger kKeyCodeEscape = 0x29;
static const NSInteger kKeyCodeDeleteBackward = 0x2A;
static const NSInteger kKeyCodeTab = 0x2B;
static const NSInteger kKeyCodeSpacebar = 0x2C;
static const NSInteger kKeyCodeCapsLock = 0x39;
static const NSInteger kKeyCodeKeypadEnter = 0x58;
static const NSInteger kKeyCodeLang1 = 0x90;
static const NSInteger kKeyCodeLeftShift = 0xE1;
static const NSInteger kKeyCodeRightShift = 0xE5;
static const NSInteger kKeyCodeLeftControl = 0xE0;
static const NSInteger kKeyCodeRightControl = 0xE4;
static const NSInteger kKeyCodeRightAlt = 0xE6;

static NSString *const kGameControllerPath =
    @"/System/Library/Frameworks/GameController.framework/GameController";

// The punctuation keys, in key-code order from 0x2D, unshifted then shifted.
static NSString *const kPunctuationUnshifted = @"-=[]\\#;'`,./";
static NSString *const kPunctuationShifted = @"_+{}|~:\"~<>?";

@interface BrowserHardwareKeyboardController ()
@property (nonatomic, readwrite, getter=isCapturing) BOOL capturing;
@property (nonatomic, readwrite, getter=isKoreanInputActive) BOOL koreanInputActive;
@property (nonatomic) BrowserHangulComposer *composer;
@property (nonatomic, copy) NSString *settledText;
@property (nonatomic, nullable) id keyboardInput;
// Set the first time UIKit hands over a real key. Some systems report a
// keyboard through the Game Controller framework and some only through the
// press chain, and this is how the app finds out which it has without
// guessing: once a key has arrived that way, direct typing is on.
@property (nonatomic) BOOL sawUIKitKeyEvent;
// When typing last ended. The key that ended it (Return, Escape) can still be
// on its way through UIKit, and must not then click or go back on the page.
@property (nonatomic) CFTimeInterval captureEndedAt;
@end

@implementation BrowserHardwareKeyboardController

- (instancetype)init {
    self = [super init];
    if (self != nil) {
        _composer = [[BrowserHangulComposer alloc] init];
        _settledText = @"";
        // A keyboard that sleeps and wakes (or is re-paired) comes back as a new GCKeyboard. Without these the
        // old input stayed attached: its handler never fired again, and the UIKit route swallowed every key
        // because "the Game Controller route has it", so typing was dead until the field was opened again.
        // (Names as strings: the framework is loaded at run time.)
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handleKeyboardDidConnect:)
                                                   name:@"GCKeyboardDidConnectNotification" object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(handleKeyboardDidDisconnect:)
                                                   name:@"GCKeyboardDidDisconnectNotification" object:nil];
    }
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self clearKeyChangedHandler];
}

- (void)handleKeyboardDidDisconnect:(NSNotification *)notification {
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL hadInput = self.keyboardInput != nil;
        [self clearKeyChangedHandler];  // keyboardInput = nil: the UIKit route takes keys from now on
        BrowserDiagInfo(BrowserDiagCategoryInput, @"keyboard", nil,
                        [NSString stringWithFormat:@"disconnected%@", hadInput ? @" during typing; UIKit route takes over" : @""]);
    });
}

- (void)handleKeyboardDidConnect:(NSNotification *)notification {
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.capturing) {
            BrowserDiagInfo(BrowserDiagCategoryInput, @"keyboard", nil, @"connected");
            return;
        }
        id keyboardInput = [self currentKeyboardInput];
        [self attachToKeyboardInput:keyboardInput];
        BrowserDiagInfo(BrowserDiagCategoryInput, @"keyboard", nil,
                        [NSString stringWithFormat:@"connected during typing; %@",
                         self.keyboardInput != nil ? @"listening on the new keyboard" : @"UIKit route"]);
    });
}

#pragma mark - Game Controller

+ (void)loadGameControllerFrameworkIfNeeded {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (NSClassFromString(@"GCKeyboard") == Nil) {
            dlopen(kGameControllerPath.UTF8String, RTLD_NOW | RTLD_GLOBAL);
        }
    });
}

// The connected keyboard, or nil. Looked up each time rather than cached: a
// keyboard can be paired or go to sleep between one field and the next.
- (nullable id)currentKeyboardInput {
    [[self class] loadGameControllerFrameworkIfNeeded];
    Class keyboardClass = NSClassFromString(@"GCKeyboard");
    if (keyboardClass == Nil || ![keyboardClass respondsToSelector:@selector(coalesced)]) {
        return nil;
    }
    id keyboard = ((id (*)(id, SEL))objc_msgSend)((id)keyboardClass, @selector(coalesced));
    if (keyboard == nil || ![keyboard respondsToSelector:@selector(keyboardInput)]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(keyboard, @selector(keyboardInput));
}

- (BOOL)isKeyboardConnected {
    return self.sawUIKitKeyEvent || [self currentKeyboardInput] != nil;
}

- (void)prepareForKeyboardDetection {
    [[self class] loadGameControllerFrameworkIfNeeded];
    (void)[self currentKeyboardInput];
}

- (BOOL)isKeyboardProven {
    return self.sawUIKitKeyEvent || [self currentKeyboardInput] != nil;
}

/// The syllable still being built, which the caller underlines.
- (NSString *)composingText {
    return self.composer.composingText;
}

- (NSString *)detectionSummary {
    [[self class] loadGameControllerFrameworkIfNeeded];
    if (self.sawUIKitKeyEvent) {
        return @"키보드: UIKit";
    }
    Class keyboardClass = NSClassFromString(@"GCKeyboard");
    if (keyboardClass == Nil) {
        return @"키보드: GC 없음";
    }
    if (![keyboardClass respondsToSelector:@selector(coalesced)]) {
        return @"키보드: GC 구형";
    }
    id keyboard = ((id (*)(id, SEL))objc_msgSend)((id)keyboardClass, @selector(coalesced));
    if (keyboard == nil) {
        return @"키보드: 미연결";
    }
    if (![keyboard respondsToSelector:@selector(keyboardInput)]) {
        return @"키보드: 입력 없음";
    }
    id input = ((id (*)(id, SEL))objc_msgSend)(keyboard, @selector(keyboardInput));
    if (input == nil) {
        return @"키보드: 프로필 없음";
    }
    if (![input respondsToSelector:@selector(setKeyChangedHandler:)]) {
        return @"키보드: 수신 불가";
    }
    return @"키보드: GC 연결됨";
}

- (BOOL)isKeyCodePressed:(NSInteger)keyCode onInput:(id)keyboardInput {
    if (keyboardInput == nil || ![keyboardInput respondsToSelector:@selector(buttonForKeyCode:)]) {
        return NO;
    }
    id button = ((id (*)(id, SEL, NSInteger))objc_msgSend)(keyboardInput,
                                                           @selector(buttonForKeyCode:),
                                                           keyCode);
    if (button == nil || ![button respondsToSelector:@selector(isPressed)]) {
        return NO;
    }
    return ((BOOL (*)(id, SEL))objc_msgSend)(button, @selector(isPressed));
}

- (void)clearKeyChangedHandler {
    id keyboardInput = self.keyboardInput;
    self.keyboardInput = nil;
    if (keyboardInput == nil || ![keyboardInput respondsToSelector:@selector(setKeyChangedHandler:)]) {
        return;
    }
    ((void (*)(id, SEL, id))objc_msgSend)(keyboardInput, @selector(setKeyChangedHandler:), nil);
}

#pragma mark - Capture

- (BOOL)beginCaptureWithExistingText:(NSString *)text {
    id keyboardInput = [self currentKeyboardInput];
    if (keyboardInput != nil && ![keyboardInput respondsToSelector:@selector(setKeyChangedHandler:)]) {
        keyboardInput = nil;
    }

    [self.composer reset];
    self.settledText = text.length > 0 ? text : @"";
    self.capturing = YES;
    [self attachToKeyboardInput:keyboardInput];
    return YES;
}

/// Listens on `keyboardInput` (nil = none: keys come through UIKit), letting go of any earlier one.
- (void)attachToKeyboardInput:(nullable id)keyboardInput {
    if (keyboardInput != nil && ![keyboardInput respondsToSelector:@selector(setKeyChangedHandler:)]) {
        keyboardInput = nil;
    }
    [self clearKeyChangedHandler];
    self.keyboardInput = keyboardInput;
    if (keyboardInput == nil) {
        return;
    }

    __weak typeof(self) weakSelf = self;
    void (^handler)(id, id, NSInteger, BOOL) = ^(id input, id button, NSInteger keyCode, BOOL pressed) {
        (void)button;
        if (!pressed) {
            return;
        }
        // The handler arrives on the Game Controller queue, and everything it
        // leads to touches the web view.
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf handleKeyCode:keyCode onInput:input];
        });
    };
    ((void (*)(id, SEL, id))objc_msgSend)(keyboardInput, @selector(setKeyChangedHandler:), handler);
}

- (void)endCapture {
    if (!self.capturing) {
        return;
    }
    self.capturing = NO;
    self.captureEndedAt = CACurrentMediaTime();
    [self clearKeyChangedHandler];
    [self.composer reset];
    self.settledText = @"";
}

#pragma mark - Keys

- (NSString *)currentFieldText {
    return [self.settledText stringByAppendingString:self.composer.composingText];
}

- (void)notifyTextChanged {
    [self.delegate hardwareKeyboardController:self didChangeText:[self currentFieldText]];
}

- (void)setKoreanInput:(BOOL)korean {
    if (self.koreanInputActive == korean) {
        return;
    }
    self.settledText = [self.settledText stringByAppendingString:[self.composer flush]];
    self.koreanInputActive = korean;
    [self.delegate hardwareKeyboardController:self didChangeKoreanInput:korean];
    [self notifyTextChanged];
}

- (void)handleKeyCode:(NSInteger)keyCode onInput:(id)keyboardInput {
    if (!self.capturing) {
        return;
    }

    BOOL shift = [self isKeyCodePressed:kKeyCodeLeftShift onInput:keyboardInput] ||
        [self isKeyCodePressed:kKeyCodeRightShift onInput:keyboardInput];
    BOOL control = [self isKeyCodePressed:kKeyCodeLeftControl onInput:keyboardInput] ||
        [self isKeyCodePressed:kKeyCodeRightControl onInput:keyboardInput];

    // Control-space is the switch most people already use for this, and the
    // 한/영 key reports as Lang1 on the keyboards that have one.
    // Right Alt is the 한/영 key on Windows-layout keyboards (it is what they send for it). Latin letters
    // while in Korean stay on the left Alt/Option.
    if (keyCode == kKeyCodeLang1 || keyCode == kKeyCodeCapsLock || keyCode == kKeyCodeRightAlt ||
        (control && keyCode == kKeyCodeSpacebar)) {
        [self setKoreanInput:!self.koreanInputActive];
        return;
    }
    if (control) {
        return;
    }

    [self handleResolvedKeyCode:keyCode shift:shift];
}

- (void)handleResolvedKeyCode:(NSInteger)keyCode shift:(BOOL)shift {
    if (keyCode == kKeyCodeReturn || keyCode == kKeyCodeKeypadEnter) {
        self.settledText = [self.settledText stringByAppendingString:[self.composer flush]];
        [self notifyTextChanged];
        [self.delegate hardwareKeyboardControllerDidSubmit:self];
        return;
    }

    if (keyCode == kKeyCodeEscape) {
        [self.delegate hardwareKeyboardControllerDidCancel:self];
        return;
    }

    if (keyCode == kKeyCodeDeleteBackward) {
        if (![self.composer deleteBackward]) {
            if (self.settledText.length > 0) {
                // By composed character, so one press removes one letter the
                // person can see rather than half a syllable.
                NSRange lastRange = [self.settledText
                                     rangeOfComposedCharacterSequenceAtIndex:self.settledText.length - 1];
                self.settledText = [self.settledText stringByReplacingCharactersInRange:lastRange
                                                                             withString:@""];
            }
        }
        [self notifyTextChanged];
        return;
    }

    NSString *character = [self characterForKeyCode:keyCode shift:shift];
    if (character.length == 0) {
        return;
    }

    [self appendTypedCharacter:character];
}

- (void)appendTypedCharacter:(NSString *)character {
    unichar scalar = [character characterAtIndex:0];

    if (self.koreanInputActive) {
        unichar jamo = [BrowserHangulComposer jamoForLatinCharacter:scalar];
        if (jamo != 0) {
            NSString *settled = [self.composer inputJamo:jamo];
            if (settled.length > 0) {
                self.settledText = [self.settledText stringByAppendingString:settled];
            }
            [self notifyTextChanged];
            return;
        }
        // Spaces and punctuation end the syllable in progress.
        self.settledText = [self.settledText stringByAppendingString:[self.composer flush]];
    }

    self.settledText = [self.settledText stringByAppendingString:character];
    [self notifyTextChanged];
}

- (NSString *)characterForKeyCode:(NSInteger)keyCode shift:(BOOL)shift {
    if (keyCode >= kKeyCodeA && keyCode <= kKeyCodeZ) {
        unichar letter = (unichar)((shift ? 'A' : 'a') + (keyCode - kKeyCodeA));
        return [NSString stringWithCharacters:&letter length:1];
    }

    if (keyCode >= kKeyCodeOne && keyCode <= kKeyCodeZero) {
        NSString *unshifted = @"1234567890";
        NSString *shifted = @"!@#$%^&*()";
        NSUInteger index = (NSUInteger)(keyCode - kKeyCodeOne);
        NSString *source = shift ? shifted : unshifted;
        return [source substringWithRange:NSMakeRange(index, 1)];
    }

    if (keyCode == kKeyCodeSpacebar) {
        return @" ";
    }
    if (keyCode == kKeyCodeTab) {
        return @" ";
    }

    if (keyCode >= 0x2D && keyCode <= 0x38) {
        NSUInteger index = (NSUInteger)(keyCode - 0x2D);
        NSString *source = shift ? kPunctuationShifted : kPunctuationUnshifted;
        if (index < source.length) {
            return [source substringWithRange:NSMakeRange(index, 1)];
        }
    }

    return @"";
}

#pragma mark - UIKit route

- (BOOL)handleKeyPress:(UIPress *)press {
    if (![press respondsToSelector:@selector(key)]) {
        return NO;
    }
    UIKey *key = press.key;
    if (key == nil) {
        return NO;
    }

    NSInteger keyCode = (NSInteger)key.keyCode;
    if (keyCode == 0) {
        return NO;
    }

    // Noted whether or not a field is being typed into, so the app knows keys
    // reach it this way.
    self.sawUIKitKeyEvent = YES;

    if (!self.capturing) {
        return (CACurrentMediaTime() - self.captureEndedAt) < 0.4;
    }
    // When the Game Controller route is live it already reported this key, and
    // taking it twice would double every letter. It is still swallowed, so
    // Return doesn't also click the page and arrows don't move the pointer.
    if (self.keyboardInput != nil) {
        return YES;
    }

    if (keyCode == kKeyCodeRightAlt) {
        [self setKoreanInput:!self.koreanInputActive];
        return YES;
    }
    // Modifier keys on their own do nothing, but they are still ours: letting
    // them through would move the pointer.
    if (keyCode >= kKeyCodeLeftControl && keyCode <= 0xE7) {
        return YES;
    }

    UIKeyModifierFlags flags = key.modifierFlags;
    BOOL shift = (flags & UIKeyModifierShift) != 0;
    BOOL control = (flags & UIKeyModifierControl) != 0;
    BOOL command = (flags & UIKeyModifierCommand) != 0;
    BOOL alternate = (flags & UIKeyModifierAlternate) != 0;

    if (keyCode == kKeyCodeLang1 || keyCode == kKeyCodeCapsLock ||
        (keyCode == kKeyCodeSpacebar && control && !command)) {
        [self setKoreanInput:!self.koreanInputActive];
        return YES;
    }
    if (control || command) {
        return YES;
    }

    // Holding option types the Latin letter even in Korean, the way it does
    // in a Mac input method.
    if (alternate) {
        NSString *latin = [self characterForKeyCode:keyCode shift:shift];
        if (latin.length == 0) {
            return YES;
        }
        self.settledText = [self.settledText stringByAppendingString:[self.composer flush]];
        self.settledText = [self.settledText stringByAppendingString:latin];
        [self notifyTextChanged];
        return YES;
    }

    [self handleResolvedKeyCode:keyCode shift:shift];
    return YES;
}

@end

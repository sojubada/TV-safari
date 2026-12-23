#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// NSUserDefaults keys. Both on unless set to NO.
FOUNDATION_EXPORT NSString * const BrowserBackClosesPopupsDefaultsKey;
FOUNDATION_EXPORT NSString * const BrowserHidePromptsDefaultsKey;
FOUNDATION_EXPORT BOOL BrowserBackClosesPopupsWanted(void);
FOUNDATION_EXPORT BOOL BrowserHidePromptsWanted(void);

/// Closes the pop-up on top of the page: presses its own "do not show again" and close buttons, or hides it when
/// it has none. Never presses agree, buy, install or sign-in. Answers "button", "never" or "hidden", or "none"
/// when nothing covers the page.
FOUNDATION_EXPORT NSString *BrowserClosePopupScript(void);

/// Style sheet script: hides "open in our app" layers and Google's sign-in bubble.
FOUNDATION_EXPORT NSString *BrowserHidePromptsScript(void);

NS_ASSUME_NONNULL_END

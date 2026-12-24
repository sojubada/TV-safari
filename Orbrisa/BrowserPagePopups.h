#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// NSUserDefaults keys. Both on unless set to NO.
FOUNDATION_EXPORT NSString * const BrowserBackClosesPopupsDefaultsKey;
FOUNDATION_EXPORT NSString * const BrowserHidePromptsDefaultsKey;
FOUNDATION_EXPORT BOOL BrowserBackClosesPopupsWanted(void);
FOUNDATION_EXPORT BOOL BrowserHidePromptsWanted(void);

/// Closes the pop-up on top of the page: Escape first, then its own "do not show again" and close buttons, and when
/// it has none it is hidden. Never presses agree, buy, install or sign-in, and never hides a layer that asks for a
/// password, a code or a payment. Answers what it will do ("button", "never" or "hidden"), or "none" when Back
/// should leave the page. What did it in the end ("escape" too) is in window.__tvPopupResult half a second later.
FOUNDATION_EXPORT NSString *BrowserClosePopupScript(BOOL mayHide);

/// Style sheet script: hides "open in our app" layers and Google's sign-in bubble.
FOUNDATION_EXPORT NSString *BrowserHidePromptsScript(void);

NS_ASSUME_NONNULL_END

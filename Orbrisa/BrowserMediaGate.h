#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// NSUserDefaults key: videos on a page start only after a click. On unless set to NO.
FOUNDATION_EXPORT NSString * const BrowserMediaGateDefaultsKey;
FOUNDATION_EXPORT BOOL BrowserMediaGateWanted(void);

/// Runs at document start in every frame. Until the viewer clicks, no <video> or <audio> loads or plays: merely
/// fetching one ends the media process on tvOS 16. The app reports a click with window.__tvClick().
FOUNDATION_EXPORT NSString *BrowserMediaGateScript(void);

NS_ASSUME_NONNULL_END

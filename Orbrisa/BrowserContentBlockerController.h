#import <Foundation/Foundation.h>

@class BrowserWebView;

NS_ASSUME_NONNULL_BEGIN

/// Posted on the main queue when the compiled rule list becomes available (loaded from the store or freshly
/// compiled). Web views made before that add it to themselves; it applies from their next page load.
FOUNDATION_EXPORT NSString * const BrowserContentRuleListDidBecomeAvailableNotification;

@interface BrowserContentBlockerController : NSObject

@property (nonatomic, readonly) BOOL ruleListSupported;
@property (nonatomic, readonly, copy) NSString *compilationStatusString;
@property (nonatomic, readonly) NSUInteger ruleCount;

+ (instancetype)sharedController;
- (void)prepareRuleListIfNeeded;
- (nullable id)compiledRuleList;
/// YES when the block list stops this host and blocking is on. The first call reads the list: not for the main thread.
- (BOOL)blocksHost:(nullable NSString *)host;
- (NSString *)applyContentBlockingToWebView:(nullable BrowserWebView *)webView enabled:(BOOL)enabled;
- (NSString *)diagnosticsReport;

@end

NS_ASSUME_NONNULL_END
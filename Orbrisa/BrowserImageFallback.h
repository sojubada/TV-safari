#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// NSUserDefaults key, on unless set to NO.
FOUNDATION_EXPORT NSString * const BrowserImageFallbackEnabledDefaultsKey;
FOUNDATION_EXPORT BOOL BrowserImageFallbackWanted(void);

/// Images the system decoder cannot read. The site survey found no WebP picture that rendered on tvOS 16.4: every
/// one ended as a broken image. Only <img> elements that have already failed are touched: the app
/// loads the address itself, decodes it with libwebp and gives the page a PNG or JPEG. Where the system
/// reads WebP on its own nothing fails, so nothing here runs.
@interface BrowserImageFallback : NSObject

/// Adds the page script and its message handler to a WKWebViewConfiguration, both in the app's own
/// content world, so the page's scripts cannot call the handler.
+ (void)installInConfiguration:(id)configuration;

@end

NS_ASSUME_NONNULL_END

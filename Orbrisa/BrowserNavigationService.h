#import <Foundation/Foundation.h>

@class BrowserTabViewModel;
@class BrowserPreferencesStore;

@interface BrowserNavigationService : NSObject

@property (nonatomic, copy) NSString *httpsFirstAddress;

- (instancetype)initWithPreferencesStore:(BrowserPreferencesStore *)preferencesStore;
- (NSURLRequest *)homePageRequest;
- (NSURLRequest *)requestForURLString:(NSString *)URLString;
- (NSURLRequest *)requestForEnteredAddressString:(NSString *)addressString;
- (NSURLRequest *)httpFallbackRequestForFailedURL:(NSURL *)failedURL;
- (NSURLRequest *)googleSearchRequestForQuery:(NSString *)query;
- (NSURLRequest *)googleSearchRequestForFailedRequestURLString:(NSString *)requestURLString;
- (void)updateTab:(BrowserTabViewModel *)tab
    withPageTitle:(NSString *)pageTitle
  currentURLString:(NSString *)currentURLString;
/// Many sites answer only at "www.": example.com itself has no address, or a certificate for www alone.
/// Returns that address when `error` is one of those two, nil otherwise.
- (nullable NSURLRequest *)wwwRequestForFailedURL:(nullable NSURL *)failedURL error:(NSError *)error;
- (BOOL)shouldIgnoreLoadError:(NSError *)error;

@end

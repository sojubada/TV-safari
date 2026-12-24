#import "BrowserNavigationService.h"

#import "BrowserPreferencesStore.h"
#import "BrowserTabViewModel.h"

static NSString * const kHistoryDefaultsKey = @"HISTORY";
static NSUInteger const kMaximumHistoryCount = 100;

@interface BrowserNavigationService ()

@property (nonatomic) BrowserPreferencesStore *preferencesStore;

@end

@implementation BrowserNavigationService

- (instancetype)init {
    return [self initWithPreferencesStore:[BrowserPreferencesStore new]];
}

- (instancetype)initWithPreferencesStore:(BrowserPreferencesStore *)preferencesStore {
    self = [super init];
    if (self) {
        _preferencesStore = preferencesStore ?: [BrowserPreferencesStore new];
        [_preferencesStore ensureUserAgentConsistency];
    }
    return self;
}

- (NSURLRequest *)homePageRequest {
    NSString *homePageURLString = self.preferencesStore.homePageURLString;
    if (homePageURLString.length == 0) {
        homePageURLString = @"http://www.google.com";
    }
    return [self requestForURLString:homePageURLString];
}

- (NSURLRequest *)requestForEnteredAddressString:(NSString *)addressString {
    NSString *trimmedAddress = [self trimmedString:addressString];
    if (trimmedAddress.length == 0) {
        return nil;
    }
    
    self.httpsFirstAddress = nil;
    NSString *lowerAddress = trimmedAddress.lowercaseString;  // "HTTPS://…" typed in capitals is a scheme too
    if (![lowerAddress hasPrefix:@"http://"] && ![lowerAddress hasPrefix:@"https://"]) {
        // HTTPS first. An address typed without a scheme is retried once over
        // http:// only if the secure connection cannot be made (see
        // httpFallbackRequestForFailedURL:).
        self.httpsFirstAddress = trimmedAddress;
        trimmedAddress = [@"https://" stringByAppendingString:trimmedAddress];
    }
    return [self requestForURLString:trimmedAddress];
}

- (NSURLRequest *)httpFallbackRequestForFailedURL:(NSURL *)failedURL {
    NSString *address = self.httpsFirstAddress;
    if (address.length == 0 || failedURL == nil || ![failedURL.scheme isEqualToString:@"https"]) {
        return nil;
    }
    NSString *expected = [@"https://" stringByAppendingString:address];
    if (![failedURL.absoluteString isEqualToString:expected] &&
        ![failedURL.absoluteString isEqualToString:[expected stringByAppendingString:@"/"]]) {
        return nil;
    }
    self.httpsFirstAddress = nil; // one retry per typed address
    return [self requestForURLString:[@"http://" stringByAppendingString:address]];
}

- (NSURLRequest *)wwwRequestForFailedURL:(NSURL *)failedURL error:(NSError *)error {
    if (![error.domain isEqualToString:NSURLErrorDomain] ||
        // An untrusted certificate counts too: many a bare domain only has the one of its www address, and that
        // address is then checked in full like any other. No check is skipped.
        ![@[@(NSURLErrorCannotFindHost), @(NSURLErrorCannotConnectToHost), @(NSURLErrorTimedOut), @(NSURLErrorServerCertificateUntrusted)] containsObject:@(error.code)]) {
        return nil;
    }
    NSURLComponents *components = failedURL != nil ? [NSURLComponents componentsWithURL:failedURL resolvingAgainstBaseURL:NO] : nil;
    NSString *host = components.host.lowercaseString;
    NSCharacterSet *digitsAndDots = [NSCharacterSet characterSetWithCharactersInString:@"0123456789."];
    BOOL isNumeric = [host stringByTrimmingCharactersInSet:digitsAndDots].length == 0;
    if (isNumeric || ![host containsString:@"."] || [host containsString:@":"] || [host hasPrefix:@"www."] || [host hasSuffix:@".local"]) {
        return nil;
    }
    components.host = [@"www." stringByAppendingString:host];
    return components.URL != nil ? [self requestForURLString:components.URL.absoluteString] : nil;
}

- (NSString *)wwwURLStringForSilentURLString:(NSString *)URLString {
    NSURLComponents *components = [NSURLComponents componentsWithString:URLString ?: @""];
    NSArray<NSString *> *labels = [components.host.lowercaseString componentsSeparatedByString:@"."];
    // example.com and example.co.kr, but not shop.example.com: that one rarely has a www of its own.
    BOOL isBareDomain = labels.count == 2 || (labels.count == 3 && labels[1].length <= 3 && labels[2].length == 2);
    if (!isBareDomain || [labels.firstObject isEqualToString:@"www"] || [labels.lastObject isEqualToString:@"local"]) {
        return nil;
    }
    components.host = [@"www." stringByAppendingString:components.host];
    return components.URL.absoluteString;
}

- (NSURLRequest *)googleSearchRequestForQuery:(NSString *)query {
    NSString *sanitizedQuery = [self sanitizedSearchQuery:query];
    if (sanitizedQuery.length == 0) {
        return nil;
    }
    
    NSString *searchURLString = [NSString stringWithFormat:@"https://www.google.com/search?q=%@", sanitizedQuery];
    return [self requestForURLString:searchURLString];
}

- (NSURLRequest *)googleSearchRequestForFailedRequestURLString:(NSString *)requestURLString {
    NSString *searchQuery = [self trimmedString:requestURLString];
    if (searchQuery.length == 0) {
        return nil;
    }
    
    if ([searchQuery hasSuffix:@"/"]) {
        searchQuery = [searchQuery substringToIndex:searchQuery.length - 1];
    }
    searchQuery = [searchQuery stringByReplacingOccurrencesOfString:@"http://" withString:@""];
    searchQuery = [searchQuery stringByReplacingOccurrencesOfString:@"https://" withString:@""];
    searchQuery = [searchQuery stringByReplacingOccurrencesOfString:@"www." withString:@""];
    
    return [self googleSearchRequestForQuery:searchQuery];
}

- (void)updateTab:(BrowserTabViewModel *)tab
    withPageTitle:(NSString *)pageTitle
  currentURLString:(NSString *)currentURLString {
    if (tab == nil) {
        return;
    }
    
    NSString *safeTitle = pageTitle ?: @"";
    NSString *safeURLString = currentURLString ?: @"";
    tab.title = safeTitle.length > 0 ? safeTitle : @"New Tab";
    tab.URLString = safeURLString;
    
    [self persistHistoryItemWithURLString:safeURLString title:safeTitle];
}

- (BOOL)shouldIgnoreLoadError:(NSError *)error {
    NSInteger errorCode = error.code;
    // NSURLErrorCancelled is -999 (the check compared 999 and never matched); WebKitErrorDomain 102 is a load
    // the app itself stopped (policy: app links, files the TV cannot show, the phone-page switch).
    if ([error.domain isEqualToString:@"WebKitErrorDomain"] && errorCode == 102) {
        return YES;
    }
    return errorCode == NSURLErrorCancelled || errorCode == 204;
}

- (NSURLRequest *)requestForURLString:(NSString *)URLString {
    NSURL *URL = [NSURL URLWithString:URLString];
    if (URL == nil) {
        return nil;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    NSString *userAgent = self.preferencesStore.userAgent;
    if (userAgent.length > 0) {
        [request setValue:userAgent forHTTPHeaderField:@"User-Agent"];
    }
    return request;
}

- (NSString *)trimmedString:(NSString *)string {
    if (string == nil) {
        return @"";
    }
    return [string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (NSString *)sanitizedSearchQuery:(NSString *)query {
    NSString *trimmedQuery = [self trimmedString:query];
    if (trimmedQuery.length == 0) {
        return @"";
    }
    
    // Each word percent-encoded on its own and joined with '+'. Before: '.' became a space ("3.14", "node.js"
    // were searched as two words) and '+', '&', '#', '=' went through unencoded, so "C++" lost its pluses and
    // "A&B" cut the query at '&'.
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet alphanumericCharacterSet];
    [allowed addCharactersInString:@"-._~"];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *word in [trimmedQuery componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
        if (word.length == 0) {
            continue;
        }
        NSString *encoded = [word stringByAddingPercentEncodingWithAllowedCharacters:allowed];
        if (encoded.length > 0) {
            [words addObject:encoded];
        }
    }
    return [words componentsJoinedByString:@"+"];
}

- (void)persistHistoryItemWithURLString:(NSString *)URLString title:(NSString *)title {
    if (URLString.length == 0) {
        return;
    }
    
    // A revisited page moves to the top with its newest title instead of appearing twice.
    NSArray *historyItem = @[URLString, title ?: @""];
    NSMutableArray *historyItems = [NSMutableArray arrayWithObject:historyItem];
    NSArray *storedHistory = [[NSUserDefaults standardUserDefaults] arrayForKey:kHistoryDefaultsKey];
    for (id storedItem in storedHistory) {
        if ([storedItem isKindOfClass:[NSArray class]] && [storedItem count] > 0 &&
            [[storedItem firstObject] isKindOfClass:[NSString class]] && [[storedItem firstObject] isEqualToString:URLString]) {
            continue;
        }
        [historyItems addObject:storedItem];
    }
    
    while (historyItems.count > kMaximumHistoryCount) {
        [historyItems removeLastObject];
    }
    
    [[NSUserDefaults standardUserDefaults] setObject:historyItems forKey:kHistoryDefaultsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

@end

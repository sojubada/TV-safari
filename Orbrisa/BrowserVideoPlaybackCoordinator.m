#import "BrowserVideoPlaybackCoordinator.h"
#import "BrowserLocalization.h"
#import "BrowserLog.h"

#import "BrowserDiagnosticsLog.h"
#import "BrowserDOMInteractionService.h"
#import "BrowserNativeVideoPlayerViewController.h"
#import "BrowserWebView.h"
#import "BrowserYouTubeExtractor.h"

static NSString * const kUserAgentDefaultsKey = @"UserAgent";
static BOOL const kBrowserYouTubeNativeExtractionEnabled = YES;

/// Reads the head of an answer and stops there, so a server that ignores the asked range does not send a whole film.
@interface BrowserVideoFileCheck : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, copy, nullable) void (^answerHandler)(NSURLResponse *_Nullable response, NSError *_Nullable error);
@end

@implementation BrowserVideoFileCheck

- (void)answerWithResponse:(NSURLResponse *)response error:(NSError *)error {
    void (^handler)(NSURLResponse *, NSError *) = self.answerHandler;
    self.answerHandler = nil;
    if (handler != nil) {
        handler(response, error);
    }
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    (void)session;
    (void)dataTask;
    completionHandler(NSURLSessionResponseCancel);
    [self answerWithResponse:response error:nil];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    (void)session;
    (void)task;
    [self answerWithResponse:nil error:error];
}

@end

@interface BrowserVideoPlaybackCoordinator ()

@property (nonatomic, weak) id<BrowserVideoPlaybackCoordinatorHost> host;
@property (nonatomic) BrowserDOMInteractionService *domInteractionService;
@property (nonatomic) BrowserYouTubeExtractor *youTubeExtractor;
/// Set while the viewer explicitly asked for the Apple TV player (works even with the full-screen setting off).
@property (nonatomic) BOOL forceNativePlayback;
/// Counts playback requests. A wait loop (stream after an advert, stream after starting the page's video) or
/// the 40 s full-screen permission of a YouTube extraction stops as soon as a newer request starts, so an
/// older loop cannot open a player later on its own.
@property (nonatomic) NSUInteger playbackGeneration;
@property (nonatomic) NSTimeInterval pendingStartTime;
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, NSString *> *> *pendingAlternatives;
@property (nonatomic, copy, nullable) NSString *extractingVideoKey;

@end

@implementation BrowserVideoPlaybackCoordinator

- (BOOL)isFullscreenVideoPlaybackEnabled {
    return self.host.browserFullscreenVideoPlaybackEnabled || self.forceNativePlayback;
}

#pragma mark - Streams the page loaded

static NSString * const kBrowserYouTubePageFallbackUserAgent =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Safari/605.1.15";

- (BOOL)isOnYouTubeVideoPage {
    return kBrowserYouTubeNativeExtractionEnabled &&
        [[self youTubeExtractor] canExtractVideoFromPageURL:self.host.browserWebView.request.URL];
}

- (void)logPlaybackPath:(NSString *)path URL:(NSURL *)URL {
    NSString *trace = [path hasPrefix:@"youtube"] || [path containsString:@"->"] ? nil : BrowserDiagBeginTrace(@"play");
    BrowserDiagInfo(BrowserDiagCategoryMedia, @"play-path", trace,
                    [NSString stringWithFormat:@"%@ url=%@ page=%@", path, URL.absoluteString ?: @"-", self.host.browserWebView.request.URL.absoluteString ?: @"-"]);
}

/// A YouTube page hands out streams (and adverts) that the Apple TV player and VLC cannot play
/// (log 1.3.6: HTTP 404, log 1.3.7: -1002 and VLC "missing avcC"). Every way into the player
/// on a YouTube video page therefore goes through the extractor instead.
- (BOOL)redirectToYouTubeExtractorIfNeededForURL:(NSURL *)URL path:(NSString *)path {
    if (![self isOnYouTubeVideoPage]) {
        return NO;
    }
    [self logPlaybackPath:[path stringByAppendingString:@" -> youtube-extract"] URL:URL];
    return [self playYouTubeVideoOfCurrentPage];
}

- (BOOL)playYouTubeVideoOfCurrentPage {
    NSURL *pageURL = self.host.browserWebView.request.URL;
    if (![self isOnYouTubeVideoPage]) {
        return NO;
    }
    [self logPlaybackPath:@"youtube-extract" URL:pageURL];
    // The user just answered "Full Screen"; the extraction is asynchronous, so the permission is kept for a while.
    self.forceNativePlayback = YES;
    self.pendingStartTime = 0;
    NSUInteger generation = ++self.playbackGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(40 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.playbackGeneration == generation) {
            self.forceNativePlayback = NO;  // a newer request manages the permission itself
        }
    });
    [self playYouTubeVideoAtPageURL:pageURL fallbackVideoInfo:@{}];
    return YES;
}

- (BOOL)hasCapturedStream {
    return [self.host.browserWebView bestCapturedMediaStream] != nil;
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)capturedStreamChoices {
    return [self.host.browserWebView playableCapturedMediaStreams] ?: @[];
}

- (NSString *)labelForCapturedStream:(NSDictionary<NSString *, NSString *> *)stream {
    NSURL *URL = [NSURL URLWithString:stream[@"url"] ?: @""];
    NSArray<NSString *> *hostParts = [URL.host componentsSeparatedByString:@"."];
    NSString *host = hostParts.count >= 2 ? [[hostParts subarrayWithRange:NSMakeRange(hostParts.count - 2, 2)] componentsJoinedByString:@"."] : (URL.host ?: @"?");
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:@"(2160|1440|1080|720|480|360|240)[pP]?" options:0 error:nil];
    NSInteger quality = 0;
    NSString *urlString = stream[@"url"] ?: @"";
    for (NSTextCheckingResult *match in [expression matchesInString:urlString options:0 range:NSMakeRange(0, urlString.length)]) {
        quality = MAX(quality, [[urlString substringWithRange:[match rangeAtIndex:1]] integerValue]);
    }
    NSString *kind = [stream[@"type"] isEqualToString:@"hls"] ? BrowserLocalized(@"Stream (all qualities)")
        : ([stream[@"type"] isEqualToString:@"dash"] ? BrowserLocalized(@"DASH stream (VLC)")
        : (URL.pathExtension.length > 0 ? URL.pathExtension.uppercaseString : BrowserLocalized(@"File")));
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:host];
    if (quality > 0) {
        [parts addObject:[NSString stringWithFormat:@"%ldp", (long)quality]];
    }
    [parts addObject:kind];
    return [parts componentsJoinedByString:@" · "];
}

- (BOOL)playCapturedStreamAtTime:(NSTimeInterval)startTime {
    NSDictionary<NSString *, NSString *> *stream = [self.host.browserWebView bestCapturedMediaStream];
    return stream != nil && [self playCapturedStream:stream atTime:startTime];
}

- (BOOL)playCapturedStream:(NSDictionary<NSString *, NSString *> *)stream atTime:(NSTimeInterval)startTime {
    if ([self redirectToYouTubeExtractorIfNeededForURL:[NSURL URLWithString:stream[@"url"] ?: @""] path:@"captured"]) {
        return YES;
    }
    [self logPlaybackPath:@"captured" URL:[NSURL URLWithString:stream[@"url"] ?: @""]];
    BrowserWebView *webView = self.host.browserWebView;
    NSURL *streamURL = stream[@"url"].length > 0 ? [NSURL URLWithString:stream[@"url"]] : nil;
    if (streamURL == nil) {
        return NO;
    }
    NSURL *pageURL = stream[@"page"].length > 0 ? [NSURL URLWithString:stream[@"page"]] : webView.request.URL;
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    if (webView.browserUserAgent.length > 0) {
        headers[@"User-Agent"] = webView.browserUserAgent;
    }
    if (pageURL.absoluteString.length > 0) {
        headers[@"Referer"] = pageURL.absoluteString;
        if (pageURL.host.length > 0) {
            headers[@"Origin"] = [NSString stringWithFormat:@"%@://%@", pageURL.scheme ?: @"https", pageURL.host];
        }
    }
    NSString *streamHost = streamURL.host.lowercaseString ?: @"";
    NSMutableArray<NSHTTPCookie *> *cookies = [NSMutableArray array];
    for (NSHTTPCookie *cookie in [BrowserWebView allCookies]) {
        NSString *domain = cookie.domain.lowercaseString ?: @"";
        NSString *bare = [domain hasPrefix:@"."] ? [domain substringFromIndex:1] : domain;
        if (bare.length > 0 && ([streamHost isEqualToString:bare] || [streamHost hasSuffix:[@"." stringByAppendingString:bare]])) {
            [cookies addObject:cookie];
        }
    }
    BrowserLog(@"[MediaCapture] playing %@ (%@) at %.1fs", stream[@"url"], stream[@"type"], startTime);
    // Formats the Apple TV player can't play at all go straight to the VLC player.
    NSString *extension = streamURL.pathExtension.lowercaseString ?: @"";
    if ([stream[@"type"] isEqualToString:@"dash"] || [@[@"webm", @"mkv", @"flv", @"ogv", @"avi"] containsObject:extension]) {
        [self presentVLCPlayerForURL:streamURL title:self.host.browserCurrentPageTitle requestHeaders:headers startTime:startTime];
        return YES;
    }
    // Every other playable stream of the page, best first, so the player can offer "next video" if this one fails.
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *alternatives = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *candidate in [webView playableCapturedMediaStreams]) {
        if (![candidate[@"url"] isEqualToString:stream[@"url"]]) {
            [alternatives addObject:candidate];
        }
    }
    self.pendingAlternatives = alternatives;
    self.forceNativePlayback = YES;
    self.pendingStartTime = startTime;
    [self presentNativeVideoPlayerForURL:streamURL
                                   title:self.host.browserCurrentPageTitle
                          requestHeaders:headers
                                 cookies:cookies];
    self.forceNativePlayback = NO;
    self.pendingStartTime = 0.0;
    self.pendingAlternatives = nil;
    return YES;
}

/// The Apple TV player just finished a short clip (the advert). The page still sits in front of the real video,
/// so: skip its advert, let it load the real stream, and open that one in the player.
- (void)continueAfterAdvertStream:(NSURL *)advertURL {
    BrowserWebView *webView = self.host.browserWebView;
    if (webView == nil) {
        return;
    }
    [webView markCapturedStreamAsAdvert:advertURL.absoluteString];
    NSSet<NSString *> *knownBefore = [NSSet setWithArray:[[webView playableCapturedMediaStreams] valueForKey:@"url"] ?: @[]];
    [webView skipPageAdvertsAndPlayMainVideo];
    [self waitForRealStreamAttempt:0 knownBefore:knownBefore generation:++self.playbackGeneration
                           webView:webView page:webView.request.URL.absoluteString ?: @""];
}

/// YES while a wait loop started for `generation` on `webView` at `page` is still the one that matters.
- (BOOL)waitStillCurrent:(NSUInteger)generation webView:(BrowserWebView *)webView page:(NSString *)page {
    BrowserWebView *current = self.host.browserWebView;
    BOOL current_ = self.playbackGeneration == generation && current == webView &&
        [(current.request.URL.absoluteString ?: @"") isEqualToString:page];
    if (!current_) {
        BrowserDiagInfo(BrowserDiagCategoryMedia, @"stream wait", nil, @"stopped: newer request, other tab or other page");
    }
    return current_;
}

- (void)waitForRealStreamAttempt:(NSUInteger)attempt knownBefore:(NSSet<NSString *> *)knownBefore
                      generation:(NSUInteger)generation webView:(BrowserWebView *)startWebView page:(NSString *)page {
    __weak typeof(self) weakSelf = self;
    __weak BrowserWebView *weakStartWebView = startWebView;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        BrowserWebView *webView = weakSelf.host.browserWebView;
        if (weakSelf == nil || webView == nil || webView.window == nil ||
            ![weakSelf waitStillCurrent:generation webView:weakStartWebView page:page]) {
            return;
        }
        if (webView.window.rootViewController.presentedViewController != nil) {
            return; // something else opened meanwhile
        }
        NSArray<NSDictionary<NSString *, NSString *> *> *streams = [webView playableCapturedMediaStreams];
        NSDictionary<NSString *, NSString *> *fresh = nil;
        for (NSDictionary<NSString *, NSString *> *stream in streams) {
            if (![knownBefore containsObject:stream[@"url"]]) {
                fresh = stream;
                break;
            }
        }
        // A new stream appeared (the real video), or after a few seconds the best one that isn't the advert.
        if (fresh == nil && attempt >= 6) {
            fresh = streams.firstObject;
        }
        if (fresh != nil) {
            BrowserLog(@"[MediaCapture] after the advert: %@", fresh[@"url"]);
            [weakSelf playCapturedStream:fresh atTime:0.0];
            return;
        }
        if (attempt < 15) {
            if (attempt % 3 == 2) {
                [webView skipPageAdvertsAndPlayMainVideo];
            }
            [weakSelf waitForRealStreamAttempt:attempt + 1 knownBefore:knownBefore
                                    generation:generation webView:weakStartWebView page:page];
            return;
        }
        BrowserLog(@"[MediaCapture] no real stream after the advert; staying on the page");
    });
}

- (instancetype)initWithHost:(id<BrowserVideoPlaybackCoordinatorHost>)host
       domInteractionService:(BrowserDOMInteractionService *)domInteractionService {
    self = [super init];
    if (self) {
        _host = host;
        _domInteractionService = domInteractionService;
    }
    return self;
}

- (BrowserYouTubeExtractor *)youTubeExtractor {
    if (_youTubeExtractor == nil) {
        _youTubeExtractor = [BrowserYouTubeExtractor new];
    }
    return _youTubeExtractor;
}

- (void)playVideoUnderCursorIfAvailable {
    // "Play Active Video" is an explicit request, so it works even with the full-screen setting off.
    self.forceNativePlayback = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.forceNativePlayback = NO;
    });

    UIViewController *presentedViewController = self.host.browserPresentedViewController;
    if (!self.host.browserIsCursorModeEnabled ||
        (presentedViewController != nil && ![presentedViewController isKindOfClass:[UIAlertController class]])) {
        return;
    }

    NSURL *pageURL = self.host.browserWebView.request.URL;
    CGPoint point = self.host.browserDOMCursorPoint;
    NSDictionary *videoInfo = [self.domInteractionService videoInfoAtDOMPoint:point
                                                                       webView:self.host.browserWebView];
    if (kBrowserYouTubeNativeExtractionEnabled && [[self youTubeExtractor] canExtractFromPageURL:pageURL]) {
        [self playYouTubeVideoAtPageURL:pageURL fallbackVideoInfo:videoInfo];
        return;
    }

    NSString *videoURLString = [self nativePlayableURLStringFromVideoInfo:videoInfo];
    if (![self isNativePlayableVideoURLString:videoURLString] &&
        [self.domInteractionService isVideoActivationTargetAtDOMPoint:point webView:self.host.browserWebView]) {
        NSDictionary *activatedVideoInfo = [self.domInteractionService activateVideoTargetAtDOMPoint:point
                                                                                              webView:self.host.browserWebView
                                                                                              timeout:1.5];
        if (activatedVideoInfo.count > 0) {
            videoInfo = activatedVideoInfo;
            videoURLString = [self nativePlayableURLStringFromVideoInfo:videoInfo];
        }
    }

    if (![self isNativePlayableVideoURLString:videoURLString]) {
        [self presentUnsupportedNativeVideoAlertForVideoInfo:videoInfo ?: @{}];
        return;
    }

    NSURL *videoURL = [NSURL URLWithString:videoURLString];
    NSString *title = [videoInfo[@"title"] isKindOfClass:[NSString class]] ? videoInfo[@"title"] : self.host.browserCurrentPageTitle;
    [self presentNativeVideoPlayerForURL:videoURL title:title];
}

- (BOOL)handleSelectPressForVideoAtCursor {
    CGPoint point = self.host.browserDOMCursorPoint;
    // YouTube first and regardless of the "full screen video" setting: the page cannot play its own video on
    // this WebKit (err=4), so with the setting off a click on the player did nothing at all.
    if ([self isOnYouTubeVideoPage] && ![self.domInteractionService isVideoDismissTargetAtDOMPoint:point webView:self.host.browserWebView]) {
        NSDictionary *youTubeVideoInfo = [self.domInteractionService directVideoInfoAtDOMPoint:point webView:self.host.browserWebView];
        // On a YouTube video page a click anywhere in the player area counts: the page's own <video> is often
        // in an error state there (err=4) and 0 px wide at moments, so "is it on the video" missed the click
        // (diag 1.4.2: one click, no play-path line).
        BOOL onVideo = youTubeVideoInfo.count > 0;
        BOOL activation = !onVideo && [self.domInteractionService isVideoActivationTargetAtDOMPoint:point webView:self.host.browserWebView];
        NSString *playerArea = (onVideo || activation) ? @"-" :
            [self.domInteractionService youTubePlayerAreaAtDOMPoint:point webView:self.host.browserWebView];
        BrowserDiagInfo(BrowserDiagCategoryInput, @"page click", nil,
                        [NSString stringWithFormat:@"youtube watch (%.0f,%.0f) video=%@ activation=%@ playerArea=%@ fullscreenSetting=%@",
                         point.x, point.y, onVideo ? @"yes" : @"no", activation ? @"yes" : @"no",
                         playerArea.length > 0 ? playerArea : @"no", self.host.browserFullscreenVideoPlaybackEnabled ? @"on" : @"off"]);
        if (onVideo || activation || playerArea.length > 0) {
            [self logPlaybackPath:@"select" URL:self.host.browserWebView.request.URL];
            return [self playYouTubeVideoOfCurrentPage];
        }
        return NO;
    }

    if (![self isFullscreenVideoPlaybackEnabled]) {
        return NO;
    }

    if ([self.domInteractionService isVideoDismissTargetAtDOMPoint:point webView:self.host.browserWebView]) {
        return NO;
    }

    NSDictionary *directVideoInfo = [self.domInteractionService directVideoInfoAtDOMPoint:point
                                                                                   webView:self.host.browserWebView];
    NSString *directVideoURLString = [self nativePlayableURLStringFromVideoInfo:directVideoInfo];
    if ([self isNativePlayableVideoURLString:directVideoURLString]) {
        NSURL *videoURL = [NSURL URLWithString:directVideoURLString];
        NSString *title = [directVideoInfo[@"title"] isKindOfClass:[NSString class]] ? directVideoInfo[@"title"] : self.host.browserCurrentPageTitle;
        [self presentNativeVideoPlayerForURL:videoURL title:title];
        return YES;
    }

    if (![self.domInteractionService isVideoActivationTargetAtDOMPoint:point webView:self.host.browserWebView]) {
        return NO;
    }

    NSDictionary *videoInfo = [self.domInteractionService primedVideoInfoAtDOMPoint:point webView:self.host.browserWebView];
    if (videoInfo.count == 0) {
        videoInfo = [self.domInteractionService videoInfoAtDOMPoint:point webView:self.host.browserWebView];
    }

    NSString *videoURLString = [self nativePlayableURLStringFromVideoInfo:videoInfo];
    if (![self isNativePlayableVideoURLString:videoURLString]) {
        NSDictionary *activatedVideoInfo = [self.domInteractionService activateVideoTargetAtDOMPoint:point
                                                                                              webView:self.host.browserWebView
                                                                                              timeout:1.5];
        if (activatedVideoInfo.count > 0) {
            videoInfo = activatedVideoInfo;
            videoURLString = [self nativePlayableURLStringFromVideoInfo:videoInfo];
        }
    }

    if ([self isNativePlayableVideoURLString:videoURLString]) {
        NSURL *videoURL = [NSURL URLWithString:videoURLString];
        NSString *title = [videoInfo[@"title"] isKindOfClass:[NSString class]] ? videoInfo[@"title"] : self.host.browserCurrentPageTitle;
        [self presentNativeVideoPlayerForURL:videoURL title:title];
    } else {
        [self presentUnsupportedNativeVideoAlertForVideoInfo:videoInfo ?: @{}];
    }
    return YES;
}

- (NSString *)nativePlayableURLStringFromVideoInfo:(NSDictionary *)videoInfo {
    NSString *primarySource = [videoInfo[@"src"] isKindOfClass:[NSString class]] ? videoInfo[@"src"] : @"";
    if ([self isNativePlayableVideoURLString:primarySource]) {
        return primarySource;
    }

    NSArray *sources = [videoInfo[@"sources"] isKindOfClass:[NSArray class]] ? videoInfo[@"sources"] : @[];
    for (id sourceValue in sources) {
        if (![sourceValue isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *source = (NSString *)sourceValue;
        if ([self isNativePlayableVideoURLString:source]) {
            return source;
        }
    }

    return primarySource;
}

- (BOOL)isNativePlayableVideoURLString:(NSString *)URLString {
    if (URLString.length == 0) {
        return NO;
    }

    NSString *lowercaseURLString = URLString.lowercaseString;
    if ([lowercaseURLString hasPrefix:@"blob:"] ||
        [lowercaseURLString hasPrefix:@"data:"] ||
        [lowercaseURLString hasPrefix:@"mediastream:"]) {
        return NO;
    }

    NSURL *URL = [NSURL URLWithString:URLString];
    if (URL == nil) {
        return NO;
    }

    NSString *scheme = URL.scheme.lowercaseString;
    return [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"];
}

- (void)presentNativeVideoPlayerForURL:(NSURL *)URL title:(NSString *)title {
    if ([self redirectToYouTubeExtractorIfNeededForURL:URL path:@"page-video"]) {
        return;
    }
    [self logPlaybackPath:@"page-video" URL:URL];
    [self presentNativeVideoPlayerForURL:URL title:title requestHeaders:nil cookies:nil];
}

- (void)presentNativeVideoPlayerForURL:(NSURL *)URL
                                 title:(NSString *)title
                        requestHeaders:(NSDictionary<NSString *, NSString *> *)requestHeaders
                               cookies:(NSArray<NSHTTPCookie *> *)cookies {
    if (![self isFullscreenVideoPlaybackEnabled]) {
        return;
    }

    if (URL == nil) {
        return;
    }

    [self.host.browserWebView pauseAllMediaPlayback];

    // Playlists go through the app's own loader; everything else AVPlayer fetches itself, and it throws, taking
    // the app down, when a server answers without saying what the file is (site survey: vimeo.com).
    if ([URL.absoluteString.lowercaseString containsString:@"m3u8"] || ![@[@"http", @"https"] containsObject:URL.scheme.lowercaseString ?: @""]) {
        [self openNativeVideoPlayerForURL:URL title:title requestHeaders:requestHeaders cookies:cookies startTime:self.pendingStartTime alternatives:self.pendingAlternatives];
        return;
    }
    // Kept for the moment the answer comes: the caller clears both as soon as this returns.
    NSTimeInterval startTime = self.pendingStartTime;
    NSArray<NSDictionary<NSString *, NSString *> *> *alternatives = self.pendingAlternatives;
    NSUInteger generation = self.playbackGeneration;
    __weak typeof(self) weakChecker = self;
    [self checkVideoFileAtURL:URL requestHeaders:requestHeaders cookies:cookies completion:^(BOOL playable) {
        if (weakChecker == nil || weakChecker.playbackGeneration != generation) {
            return;
        }
        if (playable) {
            [weakChecker openNativeVideoPlayerForURL:URL title:title requestHeaders:requestHeaders cookies:cookies startTime:startTime alternatives:alternatives];
            return;
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"This video cannot be played")
                                                                       message:URL.host
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [weakChecker.host browserPresentViewController:alert];
    }];
}

/// Asks for the first two bytes and looks at the answer only. An answer that never comes counts as playable: the
/// player has its own message for a server that is down.
- (void)checkVideoFileAtURL:(NSURL *)URL
             requestHeaders:(NSDictionary<NSString *, NSString *> *)requestHeaders
                    cookies:(NSArray<NSHTTPCookie *> *)cookies
                 completion:(void (^)(BOOL playable))completion {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:6.0];
    [requestHeaders enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, __unused BOOL *stop) {
        [request setValue:value forHTTPHeaderField:name];
    }];
    NSString *cookieHeader = cookies.count > 0 ? [NSHTTPCookie requestHeaderFieldsWithCookies:cookies][@"Cookie"] : nil;
    if (cookieHeader.length > 0) {
        [request setValue:cookieHeader forHTTPHeaderField:@"Cookie"];
    }
    [request setValue:@"bytes=0-1" forHTTPHeaderField:@"Range"];
    BrowserVideoFileCheck *check = [BrowserVideoFileCheck new];
    check.answerHandler = ^(NSURLResponse *response, NSError *error) {
        BOOL playable = YES;
        NSString *detail = [NSString stringWithFormat:@"no answer code=%ld", (long)error.code];
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSHTTPURLResponse *answer = (NSHTTPURLResponse *)response;
            NSString *type = [answer valueForHTTPHeaderField:@"Content-Type"].lowercaseString ?: @"";
            BOOL isPage = [type hasPrefix:@"text/html"] || [type hasPrefix:@"application/json"];
            playable = (answer.statusCode < 400 || answer.statusCode == 416) && type.length > 0 && !isPage;
            detail = [NSString stringWithFormat:@"status=%ld type=%@", (long)answer.statusCode, type.length > 0 ? type : @"none"];
        }
        BrowserDiagInfo(BrowserDiagCategoryMedia, @"file-check", nil, [NSString stringWithFormat:@"playable=%d %@ host=%@", playable, detail, URL.host ?: @"-"]);
        completion(playable);
    };
    NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                          delegate:check
                                                     delegateQueue:[NSOperationQueue mainQueue]];
    [[session dataTaskWithRequest:request] resume];
    [session finishTasksAndInvalidate];
}

- (void)openNativeVideoPlayerForURL:(NSURL *)URL
                              title:(NSString *)title
                     requestHeaders:(NSDictionary<NSString *, NSString *> *)requestHeaders
                            cookies:(NSArray<NSHTTPCookie *> *)cookies
                          startTime:(NSTimeInterval)startTime
                       alternatives:(NSArray<NSDictionary<NSString *, NSString *> *> *)alternatives {
    BrowserNativeVideoPlayerViewController *playerViewController = [[BrowserNativeVideoPlayerViewController alloc] initWithURL:URL
                                                                                                                          title:title
                                                                                                                  requestHeaders:requestHeaders
                                                                                                                         cookies:cookies];
    playerViewController.startTimeSeconds = startTime;
    // If the Apple TV player can't play it, the VLC player takes over automatically.
    __weak typeof(self) weakSelf = self;
    NSString *playerTitle = title;
    NSDictionary<NSString *, NSString *> *playerHeaders = requestHeaders;
    playerViewController.playWithVLCHandler = ^(NSURL *streamURL, NSTimeInterval currentTime) {
        [weakSelf presentVLCPlayerForURL:streamURL title:playerTitle requestHeaders:playerHeaders startTime:currentTime];
    };
    playerViewController.alternativeStreams = alternatives;
    if (alternatives != nil) {
        // Played one of the page's streams: if it was only the advert, fetch the real video afterwards.
        playerViewController.shortClipEndedHandler = ^(NSURL *streamURL) {
            [weakSelf continueAfterAdvertStream:streamURL];
        };
    }
    [self.host browserPresentViewController:playerViewController];
}

- (void)presentVLCPlayerForURL:(NSURL *)URL
                         title:(NSString *)title
                requestHeaders:(NSDictionary<NSString *, NSString *> *)requestHeaders
                     startTime:(NSTimeInterval)startTime {
    if (URL == nil) {
        return;
    }
    if (![BrowserVLCPlayerViewController isAvailable]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"VLC Player Missing")
                                                                       message:BrowserLocalized(@"The universal player is not included in this build.")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
        [self.host browserPresentViewController:alert];
        return;
    }
    [self.host.browserWebView pauseAllMediaPlayback];
    BrowserVLCPlayerViewController *player = [[BrowserVLCPlayerViewController alloc] initWithURL:URL
                                                                                           title:title
                                                                                  requestHeaders:requestHeaders
                                                                                       startTime:startTime];
    [self.host browserPresentViewController:player];
}

- (NSDictionary<NSString *, NSString *> *)browserHeadersForYouTubePlaybackURL:(NSURL *)playbackURL
                                                                       pageURL:(NSURL *)pageURL {
    if (playbackURL == nil || pageURL == nil) {
        return nil;
    }

    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    NSString *userAgent = [[NSUserDefaults standardUserDefaults] stringForKey:kUserAgentDefaultsKey];
    if (userAgent.length > 0) {
        headers[@"User-Agent"] = userAgent;
    }

    NSString *origin = [NSString stringWithFormat:@"%@://%@", pageURL.scheme ?: @"https", pageURL.host ?: @"www.youtube.com"];
    // Referrer minimisation: the origin only, never the watch URL with its video id and query.
    headers[@"Referer"] = [origin stringByAppendingString:@"/"];
    headers[@"Origin"] = origin;

    NSArray<NSHTTPCookie *> *cookies = [[NSHTTPCookieStorage sharedHTTPCookieStorage] cookiesForURL:pageURL];
    if (cookies.count > 0) {
        NSDictionary<NSString *, NSString *> *cookieHeaders = [NSHTTPCookie requestHeaderFieldsWithCookies:cookies];
        NSString *cookieHeader = cookieHeaders[@"Cookie"];
        if (cookieHeader.length > 0) {
            headers[@"Cookie"] = cookieHeader;
        }
    }

    return headers.count > 0 ? headers : nil;
}

- (BOOL)cookie:(NSHTTPCookie *)cookie matchesHost:(NSString *)host {
    if (cookie == nil || host.length == 0) {
        return NO;
    }

    NSString *cookieDomain = cookie.domain.lowercaseString ?: @"";
    NSString *lowercaseHost = host.lowercaseString;
    if (cookieDomain.length == 0) {
        return NO;
    }

    if ([cookieDomain hasPrefix:@"."]) {
        cookieDomain = [cookieDomain substringFromIndex:1];
    }

    return [lowercaseHost isEqualToString:cookieDomain] || [lowercaseHost hasSuffix:[@"." stringByAppendingString:cookieDomain]];
}

- (NSArray<NSHTTPCookie *> *)browserCookiesForYouTubePlaybackURL:(NSURL *)playbackURL
                                                          pageURL:(NSURL *)pageURL {
    NSMutableArray<NSHTTPCookie *> *matchingCookies = [NSMutableArray array];
    NSMutableSet<NSString *> *seenCookieKeys = [NSMutableSet set];
    NSArray<NSHTTPCookie *> *allCookies = [BrowserWebView allCookies];
    NSString *pageHost = pageURL.host.lowercaseString ?: @"";
    NSString *playbackHost = playbackURL.host.lowercaseString ?: @"";

    for (NSHTTPCookie *cookie in allCookies) {
        BOOL matches = [self cookie:cookie matchesHost:pageHost] ||
            [self cookie:cookie matchesHost:playbackHost] ||
            [self cookie:cookie matchesHost:@"youtube.com"] ||
            [self cookie:cookie matchesHost:@"googlevideo.com"];
        if (!matches) {
            continue;
        }

        NSString *cookieKey = [NSString stringWithFormat:@"%@|%@|%@", cookie.domain ?: @"", cookie.path ?: @"", cookie.name ?: @""];
        if ([seenCookieKeys containsObject:cookieKey]) {
            continue;
        }
        [seenCookieKeys addObject:cookieKey];
        [matchingCookies addObject:cookie];
    }

    return matchingCookies;
}

- (void)presentUnsupportedNativeVideoAlertForVideoInfo:(NSDictionary *)videoInfo {
    // The video element only has a "blob:" address, but the page may have loaded a real stream in the background.
    if ([self playCapturedStreamAtTime:0.0]) {
        return;
    }
    // Many pages only load the real stream once the video starts: start it on the page and wait a few seconds for it.
    BrowserWebView *webView = self.host.browserWebView;
    [webView stringByEvaluatingJavaScriptFromString:
     @"(function(){ var best = null, area = 0; document.querySelectorAll('video').forEach(function(v){"
      "var r = v.getBoundingClientRect(); var a = r.width * r.height; if (a > area) { area = a; best = v; } });"
      "if (best && best.paused) { try { var p = best.play(); if (p && p.catch) { p.catch(function(){}); } } catch (e) {} }"
      "return 'ok'; })()"];
    [self waitForCapturedStreamWithVideoInfo:videoInfo ?: @{} attempt:0 generation:++self.playbackGeneration
                                     webView:webView page:webView.request.URL.absoluteString ?: @""];
}

- (void)waitForCapturedStreamWithVideoInfo:(NSDictionary *)videoInfo attempt:(NSUInteger)attempt
                                generation:(NSUInteger)generation webView:(BrowserWebView *)startWebView page:(NSString *)page {
    __weak typeof(self) weakSelf = self;
    __weak BrowserWebView *weakStartWebView = startWebView;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil || ![strongSelf waitStillCurrent:generation webView:weakStartWebView page:page]) {
            return;
        }
        if (strongSelf.host.browserPresentedViewController != nil) {
            return;
        }
        if ([strongSelf.host.browserWebView bestCapturedMediaStream] != nil) {
            NSString *time = [strongSelf.host.browserWebView stringByEvaluatingJavaScriptFromString:
                              @"(function(){ var t = 0; document.querySelectorAll('video').forEach(function(v){ if (v.currentTime > t) { t = v.currentTime; } }); return String(t); })()"];
            [strongSelf playCapturedStreamAtTime:time.doubleValue];
            return;
        }
        if (attempt < 16) {
            [strongSelf waitForCapturedStreamWithVideoInfo:videoInfo attempt:attempt + 1
                                                generation:generation webView:weakStartWebView page:page];
            return;
        }
        [strongSelf presentNoStreamFoundAlertForVideoInfo:videoInfo];
    });
}

/// When nothing playable was found: what the page really has (video elements and their state, frames, recent
/// media-looking requests). This is what the next fix needs, without adding code for each site.
- (void)logPageMediaInventory {
    NSString *script = @"(function(){try{var o={};"
        "o.videos=[].slice.call(document.querySelectorAll('video')).slice(0,6).map(function(v){var s=v.currentSrc||v.src||'';return {src:s.indexOf('blob:')===0?'blob':s.slice(0,160),rs:v.readyState,ns:v.networkState,err:v.error?v.error.code:0,dur:isFinite(v.duration)?Math.round(v.duration):-1,paused:v.paused,w:Math.round(v.getBoundingClientRect().width),src2:[].slice.call(v.querySelectorAll('source')).map(function(x){return (x.src||'').slice(0,120);})};});"
        "o.frames=[].slice.call(document.querySelectorAll('iframe')).slice(0,8).map(function(f){return (f.src||'').slice(0,120);});"
        "var re=/m3u8|mp4|mpd|m4s|\\.ts(\\?|$)|vod|video|play|media|stream|rmcnmv/i;"
        "o.requests=performance.getEntriesByType('resource').filter(function(r){return re.test(r.name);}).slice(-25).map(function(r){return (r.initiatorType||'?')+' '+r.name.slice(0,160);});"
        "o.players=[].slice.call(document.querySelectorAll('[class*=player i],[id*=player i],[data-video-id],[data-vid],[data-src*=video]')).slice(0,6).map(function(e){return e.tagName+'.'+String(e.className||'').slice(0,40)+' '+[].slice.call(e.attributes).filter(function(a){return /^data-/.test(a.name);}).map(function(a){return a.name+'='+String(a.value).slice(0,60);}).join(',');});"
        "o.pageStreams=(window.__browserPageStreams||[]).slice(0,6);"
        "return JSON.stringify(o);}catch(e){return 'inventory failed: '+e;}})()";
    NSString *inventory = [self.host.browserWebView stringByEvaluatingJavaScriptFromString:script] ?: @"";
    NSArray *captured = self.host.browserWebView.capturedMediaStreams;
    BrowserDiagWarn(BrowserDiagCategoryMedia, @"no playable video: page inventory", nil,
                    [NSString stringWithFormat:@"page=%@ captured=%lu %@", self.host.browserWebView.request.URL.absoluteString ?: @"-",
                     (unsigned long)captured.count, inventory.length > 3000 ? [inventory substringToIndex:3000] : inventory]);
    for (NSDictionary *stream in [captured.reverseObjectEnumerator.allObjects subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)8, captured.count))]) {
        BrowserDiagInfo(BrowserDiagCategoryMedia, @"captured stream", nil,
                        [NSString stringWithFormat:@"type=%@ source=%@ url=%@", stream[@"type"] ?: @"?", stream[@"source"] ?: @"?", stream[@"url"] ?: @"?"]);
    }
}

- (void)presentNoStreamFoundAlertForVideoInfo:(NSDictionary *)videoInfo {
    (void)videoInfo;
    [self logPageMediaInventory];
    // What the page did load, so the reason is visible (e.g. only adverts, or only DASH).
    NSArray<NSDictionary<NSString *, NSString *> *> *all = self.host.browserWebView.capturedMediaStreams;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *stream in [all reverseObjectEnumerator]) {
        if (lines.count >= 5) {
            break;
        }
        NSURL *URL = [NSURL URLWithString:stream[@"url"] ?: @""];
        [lines addObject:[NSString stringWithFormat:@"• %@ · %@ (%@)", URL.host ?: @"?", stream[@"type"] ?: @"?", URL.lastPathComponent ?: @""]];
    }
    NSString *found = lines.count > 0
        ? [NSString stringWithFormat:BrowserLocalized(@"Found (%lu), but nothing playable:\n%@"), (unsigned long)all.count, [lines componentsJoinedByString:@"\n"]]
        : BrowserLocalized(@"The page didn't load a video address the app could see.");
    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"No Video for the Apple TV Player")
                                                                             message:[NSString stringWithFormat:BrowserLocalized(@"Start the video on the page first and try again – or choose “Full Screen”.\n\n%@"), found]
                                                                      preferredStyle:UIAlertControllerStyleAlert];
    [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self.host browserPresentViewController:alertController];
}

- (void)presentYouTubeExtractionError:(NSError *)error fallbackVideoInfo:(NSDictionary *)videoInfo {
    BrowserDiagInfo(BrowserDiagCategoryMedia, @"yt-extract", nil, [NSString stringWithFormat:@"FAILED (shown to viewer): %@", error.localizedDescription ?: @"?"]);
    NSString *message = error.localizedDescription ?: BrowserLocalized(@"Could not extract a better YouTube playback URL.");
    UIAlertController *alertController = [UIAlertController alertControllerWithTitle:BrowserLocalized(@"YouTube Extraction Failed")
                                                                             message:message
                                                                      preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    NSString *fallbackURLString = [videoInfo[@"src"] isKindOfClass:[NSString class]] ? videoInfo[@"src"] : @"";
    if ([self isNativePlayableVideoURLString:fallbackURLString]) {
        [alertController addAction:[UIAlertAction actionWithTitle:BrowserLocalized(@"Play Current URL")
                                                            style:UIAlertActionStyleDefault
                                                          handler:^(__unused UIAlertAction *action) {
            NSURL *fallbackURL = [NSURL URLWithString:fallbackURLString];
            NSString *title = [videoInfo[@"title"] isKindOfClass:[NSString class]] ? videoInfo[@"title"] : weakSelf.host.browserCurrentPageTitle;
            // Chosen by hand after the extractor failed: play exactly this address, no second extraction.
            [weakSelf presentNativeVideoPlayerForURL:fallbackURL title:title requestHeaders:nil cookies:nil];
        }]];
    }
    [alertController addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self.host browserPresentViewController:alertController];
}

- (void)playYouTubeVideoAtPageURL:(NSURL *)pageURL fallbackVideoInfo:(NSDictionary *)videoInfo {
    // One press used to start the extraction three or four times at once (log 1.3.9: four parallel runs, four
    // identical error boxes). While one runs for this video, further requests are dropped.
    NSString *videoKey = pageURL.absoluteString ?: @"";
    if ([self.extractingVideoKey isEqualToString:videoKey]) {
        BrowserDiagInfo(BrowserDiagCategoryMedia, @"yt-extract skipped", nil, @"already running for this video");
        return;
    }
    self.extractingVideoKey = videoKey;
    NSString *trace = BrowserDiagBeginTrace(@"yt");
    BrowserDiagInfo(BrowserDiagCategoryMedia, @"yt-extract start", trace, pageURL.absoluteString);
    __weak typeof(self) weakSelf = self;
    [[self youTubeExtractor] extractPlaybackInfoFromPageURL:pageURL webView:self.host.browserWebView completion:^(BrowserYouTubeExtractionResult *result, NSError *error) {
        weakSelf.extractingVideoKey = nil;
        if (result.playbackURL != nil) {
            BrowserDiagInfo(BrowserDiagCategoryMedia, @"yt-extract done", trace,
                            [NSString stringWithFormat:@"source=%@ host=%@", result.sourceDescription ?: @"?", result.playbackURL.host ?: @"?"]);
        } else {
            BrowserDiagError(BrowserDiagCategoryMedia, @"yt-extract failed", trace, error, nil);
        }
        if (result.playbackURL != nil) {
            NSString *title = result.title.length > 0 ? result.title : weakSelf.host.browserCurrentPageTitle;
            NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionaryWithDictionary:result.requestHeaders ?: @{}];
            NSDictionary<NSString *, NSString *> *fallbackHeaders = [weakSelf browserHeadersForYouTubePlaybackURL:result.playbackURL pageURL:pageURL];
            [fallbackHeaders enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, __unused BOOL *stop) {
                if (headers[key].length == 0 && value.length > 0) {
                    headers[key] = value;
                }
            }];

            NSArray<NSHTTPCookie *> *cookies = [weakSelf browserCookiesForYouTubePlaybackURL:result.playbackURL pageURL:pageURL];
            if (cookies.count > 0) {
                NSDictionary<NSString *, NSString *> *cookieHeaders = [NSHTTPCookie requestHeaderFieldsWithCookies:cookies];
                NSString *cookieHeader = cookieHeaders[@"Cookie"];
                if (cookieHeader.length > 0) {
                    headers[@"Cookie"] = cookieHeader;
                }
            }

            [weakSelf presentNativeVideoPlayerForURL:result.playbackURL
                                               title:title
                                      requestHeaders:headers.count > 0 ? headers : nil
                                             cookies:cookies];
            return;
        }

        // The extraction failed, but the page itself may already have been handed a playable HLS manifest
        // (diag 1.4.2: "Stream in Seite gefunden: manifest.googlevideo.com/api/manifest/hls_variant" twice on
        // m.youtube.com/watch). That manifest is signed in its address and plays without cookies.
        NSDictionary<NSString *, NSString *> *pageManifest = nil;
        for (NSDictionary<NSString *, NSString *> *stream in weakSelf.host.browserWebView.capturedMediaStreams.reverseObjectEnumerator) {
            NSURL *streamURL = [NSURL URLWithString:stream[@"url"] ?: @""];
            if ([streamURL.host.lowercaseString isEqualToString:@"manifest.googlevideo.com"] &&
                [streamURL.path containsString:@"hls_variant"]) {
                pageManifest = stream;
                break;
            }
        }
        if (pageManifest != nil) {
            NSURL *manifestURL = [NSURL URLWithString:pageManifest[@"url"]];
            BrowserDiagInfo(BrowserDiagCategoryMedia, @"yt-fallback", trace,
                            @"extraction failed: playing the HLS manifest the page itself received");
            [weakSelf presentNativeVideoPlayerForURL:manifestURL
                                               title:weakSelf.host.browserCurrentPageTitle
                                      requestHeaders:@{@"User-Agent": kBrowserYouTubePageFallbackUserAgent}
                                             cookies:@[]];
            return;
        }
        [weakSelf presentYouTubeExtractionError:error fallbackVideoInfo:videoInfo ?: @{}];
    }];
}

@end

#import "BrowserImageFallback.h"

#import "BrowserContentBlockerController.h"
#import "BrowserDiagnosticsLog.h"
#import "BrowserPreferencesStore.h"
#import "BrowserWebView.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <webp/decode.h>
#import <webp/demux.h>

NSString * const BrowserImageFallbackEnabledDefaultsKey = @"ImageFallbackEnabled";
static NSString * const kHandlerName = @"tvImage";
static const NSUInteger kMaxImageBytes = 12 * 1024 * 1024;
static const int kMaxImageSide = 1920;
// Asked for without WebP and AVIF, most picture servers send the JPEG or PNG they keep for older browsers.
static NSString * const kAcceptWithoutWebP = @"image/jpeg,image/png,image/gif,*/*;q=0.8";

BOOL BrowserImageFallbackWanted(void) {
    NSNumber *value = [[NSUserDefaults standardUserDefaults] objectForKey:BrowserImageFallbackEnabledDefaultsKey];
    return value == nil ? YES : value.boolValue;
}

// Runs at document start in every frame. The capture listener on window sees a failed <img> before the
// page's own onerror does and holds that back until the app has tried; if the app cannot help, the event
// is sent again and the page's handler runs as usual.
static NSString * const kImageFallbackScript =
    @"(function(){try{\n"
    "if(window.__tvImage){return;}window.__tvImage=1;\n"
    "var busy=0,queue=[],count=0,passing=false,tried=new WeakMap(),spare=new WeakMap();\n"
    "function address(i){return i.currentSrc||i.src||'';}\n"
    "function giveUp(i){passing=true;try{i.dispatchEvent(new Event('error'));}catch(e){}passing=false;}\n"
    "function dropSources(i,all){var p=i.parentElement,n=0;if(!p||p.tagName!=='PICTURE'){return 0;}\n"
    " [].slice.call(p.querySelectorAll('source')).forEach(function(s){if(all||/webp|avif|jxl/i.test(s.type||'')){s.remove();n++;}});return n;}\n"
    // A large picture goes in as a blob: a data: address of it would stay in the page as a string of megabytes.
    // Where the site's rules allow data: but not blob:, the data: address is still there to fall back on.
    "function place(i,d){dropSources(i,true);i.removeAttribute('srcset');\n"
    " if(d.length>60000){try{var c=d.indexOf(','),b=atob(d.slice(c+1)),a=new Uint8Array(b.length);\n"
    "  for(var k=0;k<b.length;k++){a[k]=b.charCodeAt(k);}\n"
    "  var o=URL.createObjectURL(new Blob([a],{type:d.slice(5,d.indexOf(';'))}));spare.set(i,{o:o,d:d});i.src=o;return;}catch(e){}}\n"
    " i.src=d;}\n"
    "function next(){while(busy<3&&queue.length){run(queue.shift());}}\n"
    "function run(job){var i=job.i,u=job.u;busy++;\n"
    " window.webkit.messageHandlers.tvImage.postMessage({u:u,p:location.href}).then(function(d){busy--;\n"
    "  if(address(i)===u){if(d){place(i,d);}else{giveUp(i);}}next();},\n"
    " function(){busy--;if(address(i)===u){giveUp(i);}next();});}\n"
    "function fix(i){var u=address(i);\n"
    " if(!/^https?:/.test(u)||tried.get(i)===u||count>=200){return false;}\n"
    " if(i.getAttribute('width')==='1'||i.getAttribute('height')==='1'){return false;}\n"
    " tried.set(i,u);\n"
    // A <picture> usually carries a JPEG or PNG next to the WebP: without the WebP the page loads that itself.
    " if(i.getAttribute('src')&&dropSources(i,false)&&i.src!==u){return true;}\n"
    " count++;queue.push({i:i,u:u});next();return true;}\n"
    "window.addEventListener('error',function(e){var t=e.target;\n"
    " if(passing||!t||t.tagName!=='IMG'){return;}\n"
    " var s=spare.get(t);if(s&&t.src===s.o){spare.delete(t);e.stopImmediatePropagation();t.src=s.d;return;}\n"
    " if(fix(t)){e.stopImmediatePropagation();}},true);\n"
    "window.addEventListener('load',function(e){if(e.target&&e.target.tagName==='IMG'){spare.delete(e.target);}},true);\n"
    // Pictures made by a script fail before they are in the page, where no listener sees it.
    "function scan(){[].slice.call(document.images).forEach(function(i){if(i.complete&&i.naturalWidth===0&&address(i)){fix(i);}});}\n"
    "window.addEventListener('load',function(){[0,2000,6000].forEach(function(t){setTimeout(scan,t);});});\n"
    "}catch(e){}})();";

static UIImage *BrowserImageFromRGBA(const uint8_t *rgba, int width, int height, int stride, BOOL alpha) {
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo info = (alpha ? (CGBitmapInfo)kCGImageAlphaPremultipliedLast : (CGBitmapInfo)kCGImageAlphaNoneSkipLast) | kCGBitmapByteOrder32Big;
    CGContextRef context = CGBitmapContextCreate((void *)rgba, width, height, 8, stride, space, info);
    CGColorSpaceRelease(space);
    if (context == NULL) {
        return nil;
    }
    CGImageRef image = CGBitmapContextCreateImage(context); // copies the pixels
    CGContextRelease(context);
    UIImage *result = image != NULL ? [UIImage imageWithCGImage:image] : nil;
    CGImageRelease(image);
    return result;
}

static UIImage *BrowserDecodeWebP(NSData *data, BOOL *alphaOut) {
    WebPDecoderConfig config;
    if (!WebPInitDecoderConfig(&config) ||
        WebPGetFeatures(data.bytes, data.length, &config.input) != VP8_STATUS_OK) {
        return nil;
    }
    int width = config.input.width;
    int height = config.input.height;
    if (width <= 0 || height <= 0 || (long long)width * height > 40000000LL) {
        return nil;
    }
    *alphaOut = config.input.has_alpha != 0;
    if (config.input.has_animation) {
        // Only the first picture of an animation.
        if ((long long)width * height > 4000000LL) {
            return nil;
        }
        WebPAnimDecoderOptions options;
        WebPAnimDecoderOptionsInit(&options);
        options.color_mode = MODE_rgbA;
        WebPData webp = { data.bytes, data.length };
        WebPAnimDecoder *decoder = WebPAnimDecoderNew(&webp, &options);
        uint8_t *frame = NULL;
        int timestamp = 0;
        UIImage *image = nil;
        if (decoder != NULL && WebPAnimDecoderGetNext(decoder, &frame, &timestamp)) {
            image = BrowserImageFromRGBA(frame, width, height, width * 4, *alphaOut);
        }
        WebPAnimDecoderDelete(decoder);
        return image;
    }
    if (MAX(width, height) > kMaxImageSide) {
        double scale = (double)kMaxImageSide / MAX(width, height);
        config.options.use_scaling = 1;
        config.options.scaled_width = MAX(1, (int)(width * scale));
        config.options.scaled_height = MAX(1, (int)(height * scale));
    }
    config.output.colorspace = MODE_rgbA;
    UIImage *image = nil;
    if (WebPDecode(data.bytes, data.length, &config) == VP8_STATUS_OK) {
        image = BrowserImageFromRGBA(config.output.u.RGBA.rgba, config.output.width, config.output.height,
                                     config.output.u.RGBA.stride, *alphaOut);
    }
    WebPFreeDecBuffer(&config.output);
    return image;
}

/// A data: address of a picture the page can show, or nil when the bytes are not a WebP picture.
static NSString *BrowserDataAddressForImage(NSData *data) {
    const uint8_t *bytes = data.bytes;
    if (data.length < 16) {
        return nil;
    }
    NSString *plainType = memcmp(bytes, "\xFF\xD8\xFF", 3) == 0 ? @"jpeg" : (memcmp(bytes, "\x89PNG", 4) == 0 ? @"png" : (memcmp(bytes, "GIF8", 4) == 0 ? @"gif" : nil));
    if (plainType != nil) {
        return [NSString stringWithFormat:@"data:image/%@;base64,%@", plainType, [data base64EncodedStringWithOptions:0]];
    }
    if ( memcmp(bytes, "RIFF", 4) != 0 || memcmp(bytes + 8, "WEBP", 4) != 0) {
        return nil;
    }
    BOOL alpha = NO;
    UIImage *image = BrowserDecodeWebP(data, &alpha);
    if (image == nil) {
        return nil;
    }
    NSData *encoded = alpha ? UIImagePNGRepresentation(image) : UIImageJPEGRepresentation(image, 0.85);
    if (encoded.length == 0) {
        return nil;
    }
    return [NSString stringWithFormat:@"data:image/%@;base64,%@", alpha ? @"png" : @"jpeg", [encoded base64EncodedStringWithOptions:0]];
}

@interface BrowserImageFallback ()
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic) NSUInteger repaired;
@property (nonatomic) NSUInteger refused;
@end

@implementation BrowserImageFallback

+ (instancetype)sharedHandler {
    static BrowserImageFallback *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [BrowserImageFallback new];
        // No cookies and no stored sign-ins: only what anyone could load.
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.HTTPShouldSetCookies = NO;
        configuration.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        configuration.timeoutIntervalForRequest = 10.0;
        configuration.timeoutIntervalForResource = 20.0;
        configuration.HTTPMaximumConnectionsPerHost = 4;
        shared.session = [NSURLSession sessionWithConfiguration:configuration];
        Protocol *protocol = objc_getProtocol("WKScriptMessageHandlerWithReply");
        if (protocol != NULL) {
            class_addProtocol([BrowserImageFallback class], protocol);
        }
    });
    return shared;
}

+ (void)installInConfiguration:(id)configuration {
    if (configuration == nil || !BrowserImageFallbackWanted()) {
        return;
    }
    Class worldClass = NSClassFromString(@"WKContentWorld");
    Class scriptClass = NSClassFromString(@"WKUserScript");
    SEL worldSelector = NSSelectorFromString(@"defaultClientWorld");
    SEL controllerSelector = NSSelectorFromString(@"userContentController");
    SEL scriptInitializer = NSSelectorFromString(@"initWithSource:injectionTime:forMainFrameOnly:inContentWorld:");
    SEL addScriptSelector = NSSelectorFromString(@"addUserScript:");
    SEL addHandlerSelector = NSSelectorFromString(@"addScriptMessageHandlerWithReply:contentWorld:name:");
    id controller = [configuration respondsToSelector:controllerSelector] ? ((id (*)(id, SEL))objc_msgSend)(configuration, controllerSelector) : nil;
    if (controller == nil || worldClass == Nil || ![worldClass respondsToSelector:worldSelector] ||
        ![scriptClass instancesRespondToSelector:scriptInitializer] ||
        ![controller respondsToSelector:addScriptSelector] || ![controller respondsToSelector:addHandlerSelector]) {
        BrowserDiagWarn(BrowserDiagCategoryUI, @"image-fallback", nil, @"not available in this WebKit installed=0");
        return;
    }
    id world = ((id (*)(id, SEL))objc_msgSend)((id)worldClass, worldSelector);
    @try {
        ((void (*)(id, SEL, id, id, id))objc_msgSend)(controller, addHandlerSelector, [self sharedHandler], world, kHandlerName);
        id script = ((id (*)(id, SEL))objc_msgSend)((id)scriptClass, @selector(alloc));
        script = ((id (*)(id, SEL, id, NSInteger, BOOL, id))objc_msgSend)(script, scriptInitializer, kImageFallbackScript, 0, NO, world);
        ((void (*)(id, SEL, id))objc_msgSend)(controller, addScriptSelector, script);
    } @catch (NSException *exception) {
        BrowserDiagWarn(BrowserDiagCategoryUI, @"image-fallback", nil,
                        [NSString stringWithFormat:@"installed=0 %@: %@", exception.name, exception.reason ?: @""]);
    }
}

- (void)userContentController:(id)userContentController didReceiveScriptMessage:(id)message replyHandler:(void (^)(id reply, NSString *errorMessage))replyHandler {
    (void)userContentController;
    id body = ((id (*)(id, SEL))objc_msgSend)(message, NSSelectorFromString(@"body"));
    NSString *address = [body isKindOfClass:[NSDictionary class]] ? body[@"u"] : nil;
    NSString *page = [body isKindOfClass:[NSDictionary class]] ? body[@"p"] : nil;
    NSURL *URL = [address isKindOfClass:[NSString class]] ? [NSURL URLWithString:address] : nil;
    if (URL.host.length == 0 || ![@[@"http", @"https"] containsObject:URL.scheme.lowercaseString]) {
        replyHandler([NSNull null], nil);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    [request setValue:kAcceptWithoutWebP forHTTPHeaderField:@"Accept"];
    [request setValue:[BrowserPreferencesStore desktopUserAgent] forHTTPHeaderField:@"User-Agent"];
    NSURL *pageURL = [page isKindOfClass:[NSString class]] ? [NSURL URLWithString:page] : nil;
    if (pageURL.host.length > 0 && !([pageURL.scheme isEqualToString:@"https"] && [URL.scheme isEqualToString:@"http"])) {
        // As a browser does by default: another site learns only the origin.
        BOOL sameHost = [pageURL.host isEqualToString:URL.host];
        [request setValue:sameHost ? page : [NSString stringWithFormat:@"%@://%@/", pageURL.scheme, pageURL.host] forHTTPHeaderField:@"Referer"];
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        // An advert the blocker stopped also arrives here as a failed picture; it stays blocked.
        if ([[BrowserContentBlockerController sharedController] blocksHost:URL.host]) {
            dispatch_async(dispatch_get_main_queue(), ^{ replyHandler([NSNull null], nil); });
            return;
        }
        NSURLSessionDataTask *task = [weakSelf.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            (void)response;
            (void)error;
            NSString *result = nil;
            if (data.length > 0 && data.length <= kMaxImageBytes) {
                @autoreleasepool {
                    result = BrowserDataAddressForImage(data);
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf countResult:result != nil host:URL.host];
                replyHandler(result ?: (id)[NSNull null], nil);
            });
        }];
        if (task == nil) {
            dispatch_async(dispatch_get_main_queue(), ^{ replyHandler([NSNull null], nil); });
            return;
        }
        [task resume];
    });
}

// The first picture and then every 25th: enough to see that it works without filling the log.
- (void)countResult:(BOOL)repaired host:(NSString *)host {
    if (repaired) {
        self.repaired += 1;
    } else {
        self.refused += 1;
    }
    if ((self.repaired + self.refused) % 25 == 1) {
        BrowserDiagInfo(BrowserDiagCategoryUI, @"image-fallback", nil,
                        [NSString stringWithFormat:@"repaired=%lu refused=%lu host=%@", (unsigned long)self.repaired, (unsigned long)self.refused, host]);
    }
}

@end

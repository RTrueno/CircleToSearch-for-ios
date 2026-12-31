#import "CTSLensUploader.h"
#import <Vision/Vision.h>
#import <dlfcn.h>
#import <objc/message.h>

typedef CFTypeRef (*CTSCreateScreenImageFn)(void);

@interface CTSLensRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@property (nonatomic, strong, nullable) NSURL *redirectURL;
@end

@implementation CTSLensRedirectDelegate

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    if (request.URL) {
        self.redirectURL = request.URL;
    }
    // Stop redirect chain here so Safari opens the final Google Lens URL directly
    completionHandler(nil);
}

@end

@implementation CTSLensUploader

+ (NSString *)percentEncodeQueryValue:(NSString *)value {
    static NSCharacterSet *allowed = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableCharacterSet *set = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
        [set removeCharactersInString:@"&=+#%?"];
        allowed = [set copy];
    });
    return [value stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

+ (nullable UIImage *)captureScreenImage {
    static CTSCreateScreenImageFn createScreenImageFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        createScreenImageFn = (CTSCreateScreenImageFn)dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
    });

    if (createScreenImageFn) {
        CFTypeRef rawImage = createScreenImageFn();
        if (rawImage) {
            UIImage *image = (__bridge_transfer UIImage *)rawImage;
            if (image && image.CGImage) {
                return image;
            }
        }
    }

    // Safe fallback: render visible scene windows
    CGRect bounds = [UIScreen mainScreen].bounds;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = [UIScreen mainScreen].scale;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:bounds.size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull ctx) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            for (UIWindow *win in windowScene.windows) {
                if (!win.hidden && win.alpha > 0.01) {
                    [win drawViewHierarchyInRect:win.bounds afterScreenUpdates:NO];
                }
            }
        }
    }];
}

+ (UIImage *)downscaleIfNeeded:(UIImage *)image maxDimension:(CGFloat)maxDim {
    CGSize size = image.size;
    CGFloat maxSide = MAX(size.width, size.height);
    if (maxSide <= maxDim || maxSide <= 0.0) {
        return image;
    }

    CGFloat ratio = maxDim / maxSide;
    CGSize targetSize = CGSizeMake(floor(size.width * ratio), floor(size.height * ratio));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull ctx) {
        [image drawInRect:CGRectMake(0, 0, targetSize.width, targetSize.height)];
    }];
}

+ (nullable UIImage *)cropImage:(UIImage *)image toRect:(CGRect)rect inViewBounds:(CGRect)bounds {
    if (!image || !image.CGImage || bounds.size.width <= 0 || bounds.size.height <= 0) {
        return nil;
    }

    CGImageRef sourceCG = image.CGImage;
    CGFloat imgW = (CGFloat)CGImageGetWidth(sourceCG);
    CGFloat imgH = (CGFloat)CGImageGetHeight(sourceCG);

    CGFloat scaleX = imgW / bounds.size.width;
    CGFloat scaleY = imgH / bounds.size.height;

    CGRect pixelRect = CGRectMake(
        floor(rect.origin.x * scaleX),
        floor(rect.origin.y * scaleY),
        ceil(rect.size.width * scaleX),
        ceil(rect.size.height * scaleY)
    );

    CGRect imageBounds = CGRectMake(0, 0, imgW, imgH);
    pixelRect = CGRectIntersection(pixelRect, imageBounds);
    if (CGRectIsEmpty(pixelRect) || pixelRect.size.width < 16 || pixelRect.size.height < 16) {
        return nil;
    }

    CGImageRef croppedCG = CGImageCreateWithImageInRect(sourceCG, pixelRect);
    if (!croppedCG) {
        return nil;
    }

    UIImage *cropped = [UIImage imageWithCGImage:croppedCG scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(croppedCG);

    return [self downscaleIfNeeded:cropped maxDimension:1080.0];
}

+ (void)uploadImage:(UIImage *)image completion:(CTSLensUploadCompletion)completion {
    NSData *jpegData = UIImageJPEGRepresentation(image, 0.80);
    if (!jpegData) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSError *err = [NSError errorWithDomain:@"CTSLensUploader" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"Не удалось сжать изображение"}];
            completion(nil, nil, err);
        });
        return;
    }

    long long timestampMs = (long long)([[NSDate date] timeIntervalSince1970] * 1000.0);
    NSString *urlString = [NSString stringWithFormat:@"https://lens.google.com/v3/upload?hl=ru&re=df&st=%lld", timestampMs];
    NSURL *url = [NSURL URLWithString:urlString];

    NSString *boundary = [NSString stringWithFormat:@"----CTSLensBoundary%@", [[NSUUID UUID] UUIDString]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 12.0;

    [request setValue:[NSString stringWithFormat:@"multipart/form-data; boundary=%@", boundary] forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"ru-RU,ru;q=0.9,en;q=0.8" forHTTPHeaderField:@"Accept-Language"];
    [request setValue:@"https://lens.google.com" forHTTPHeaderField:@"Origin"];
    [request setValue:@"https://lens.google.com/" forHTTPHeaderField:@"Referer"];
    [request setValue:@"SOCS=CAESHAgBEhJnd3NfMjAyMzA4MTAtMF9SQzIaAmVuIAEaBgiAo_CmBg" forHTTPHeaderField:@"Cookie"];

    NSMutableData *body = [NSMutableData data];
    [body appendData:[[NSString stringWithFormat:@"--%@\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:[@"Content-Disposition: form-data; name=\"encoded_image\"; filename=\"circle.jpg\"\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:[@"Content-Type: image/jpeg\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:jpegData];
    [body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
    request.HTTPBody = body;

    CTSLensRedirectDelegate *delegate = [CTSLensRedirectDelegate new];
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 12.0;
    config.timeoutIntervalForResource = 15.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];

    NSURLSessionDataTask *task = [session dataTaskWithRequest:request completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        NSURL *finalURL = delegate.redirectURL;
        NSString *html = nil;

        if (!finalURL && [response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
            NSString *loc = httpResp.allHeaderFields[@"Location"] ?: httpResp.allHeaderFields[@"location"];
            if (loc.length > 0) {
                finalURL = [NSURL URLWithString:loc relativeToURL:url].absoluteURL;
            }
        }

        if (!finalURL && [response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)response;
            if (httpResp.statusCode >= 200 && httpResp.statusCode < 400 && response.URL && ![response.URL.path isEqualToString:@"/v3/upload"]) {
                finalURL = response.URL;
            }
        }

        if (!finalURL && data.length > 0 && !error) {
            html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            completion(finalURL, html, error);
        });
    }];

    [task resume];
    [session finishTasksAndInvalidate];
}

+ (void)recognizeTextInImage:(UIImage *)image completion:(CTSTextOCRCompletion)completion {
    CGImageRef cgImage = image.CGImage;
    if (!cgImage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil);
        });
        return;
    }

    CFRetain(cgImage);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest * _Nonnull req, NSError * _Nullable err) {
            if (err || req.results.count == 0) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(nil);
                });
                return;
            }

            NSMutableArray<NSString *> *lines = [NSMutableArray array];
            for (VNRecognizedTextObservation *obs in req.results) {
                VNRecognizedText *top = [obs topCandidates:1].firstObject;
                if (top.string.length > 0) {
                    [lines addObject:top.string];
                }
            }

            NSString *joined = lines.count > 0 ? [lines componentsJoinedByString:@"\n"] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(joined);
            });
        }];

        request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        request.recognitionLanguages = @[@"ru-RU", @"en-US"];
        request.usesLanguageCorrection = YES;

        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:cgImage options:@{}];
        NSError *performError = nil;
        [handler performRequests:@[request] error:&performError];
        CFRelease(cgImage);

        if (performError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil);
            });
        }
    });
}

+ (void)translateText:(NSString *)text targetLanguage:(NSString *)targetLang completion:(CTSTranslateCompletion)completion {
    if (text.length == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, nil, nil);
        });
        return;
    }

    NSString *trimmed = text.length > 1500 ? [text substringToIndex:1500] : text;
    NSString *encodedText = [self percentEncodeQueryValue:trimmed];
    NSString *encodedTarget = [self percentEncodeQueryValue:targetLang.length > 0 ? targetLang : @"ru"];
    NSString *urlString = [NSString stringWithFormat:@"https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=%@&dt=t&q=%@", encodedTarget, encodedText];
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSError *err = [NSError errorWithDomain:@"CTSLensUploader" code:-2 userInfo:@{NSLocalizedDescriptionKey: @"Некорректный URL перевода"}];
            completion(nil, nil, err);
        });
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    request.timeoutInterval = 12.0;
    [request setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_7 like Mac OS X) AppleWebKit/605.1.15" forHTTPHeaderField:@"User-Agent"];

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 12.0;
    config.timeoutIntervalForResource = 15.0;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];

    NSURLSessionDataTask *task = [session dataTaskWithRequest:request completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        if (error || data.length == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, nil, error ?: [NSError errorWithDomain:@"CTSLensUploader" code:-3 userInfo:@{NSLocalizedDescriptionKey: @"Пустой ответ от сервера перевода"}]);
            });
            return;
        }

        NSError *jsonError = nil;
        id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
        if (jsonError || ![root isKindOfClass:[NSArray class]]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, nil, jsonError ?: [NSError errorWithDomain:@"CTSLensUploader" code:-4 userInfo:@{NSLocalizedDescriptionKey: @"Не удалось разобрать перевод"}]);
            });
            return;
        }

        NSArray *rootArr = (NSArray *)root;
        NSMutableString *translated = [NSMutableString string];
        if (rootArr.count > 0 && [rootArr[0] isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)rootArr[0]) {
                if ([item isKindOfClass:[NSArray class]]) {
                    NSArray *seg = (NSArray *)item;
                    if (seg.count > 0 && [seg[0] isKindOfClass:[NSString class]]) {
                        [translated appendString:(NSString *)seg[0]];
                    }
                }
            }
        }

        NSString *detectedLang = nil;
        if (rootArr.count > 2 && [rootArr[2] isKindOfClass:[NSString class]]) {
            detectedLang = (NSString *)rootArr[2];
        }

        NSString *finalText = translated.length > 0 ? [translated copy] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(finalText, detectedLang, nil);
        });
    }];

    [task resume];
    [session finishTasksAndInvalidate];
}

+ (void)openURLFromSpringBoard:(NSURL *)url {
    if (!url) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIApplication *app = [UIApplication sharedApplication];
        SEL sel = @selector(applicationOpenURL:);
        if ([app respondsToSelector:sel]) {
            ((void (*)(id, SEL, NSURL *))objc_msgSend)(app, sel, url);
            return;
        }
        [app openURL:url options:@{} completionHandler:nil];
    });
}

@end

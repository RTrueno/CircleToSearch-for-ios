#import "CTSLensUploader.h"
#import <CoreImage/CoreImage.h>
#import <Vision/Vision.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <stdlib.h>

@implementation CTSVisualMatch
@end

@implementation CTSVisualSearchResult
@end

@implementation CTSTextBlock
@end

typedef CFTypeRef (*CTSCreateScreenImageFn)(void);

static NSString *const CTSMobileUserAgent = @"Mozilla/5.0 (iPhone; CPU iPhone OS 16_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1";

static NSString *CTSUnescapeHTML(NSString *raw) {
    if (raw.length == 0) return @"";
    NSString *s = raw;
    s = [s stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
    s = [s stringByReplacingOccurrencesOfString:@"&#39;" withString:@"'"];
    s = [s stringByReplacingOccurrencesOfString:@"&#x27;" withString:@"'"];
    s = [s stringByReplacingOccurrencesOfString:@"&apos;" withString:@"'"];
    s = [s stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"];
    s = [s stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"];
    s = [s stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    return s;
}

static NSString *CTSStripHTMLTags(NSString *raw) {
    if (raw.length == 0) return @"";
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<[^>]+>" options:0 error:nil];
    NSString *cleaned = [re stringByReplacingMatchesInString:raw options:0 range:NSMakeRange(0, raw.length) withTemplate:@""];
    return [CTSUnescapeHTML(cleaned) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *CTSCleanMarkdownText(NSString *raw) {
    if (raw.length == 0) return @"";
    NSString *s = [raw stringByReplacingOccurrencesOfString:@"**" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"__" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"`" withString:@""];
    NSRegularExpression *hdrRe = [NSRegularExpression regularExpressionWithPattern:@"(?m)^#{1,6}\\s*" options:0 error:nil];
    s = [hdrRe stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@""];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *CTSTrimSummaryText(NSString *text, NSUInteger maxLen) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length <= maxLen) return trimmed;

    NSString *slice = [trimmed substringToIndex:maxLen];
    NSRange lastDot = [slice rangeOfString:@". " options:NSBackwardsSearch];
    if (lastDot.location != NSNotFound && lastDot.location > 80) {
        return [slice substringToIndex:lastDot.location + 1];
    }
    NSRange lastSpace = [slice rangeOfString:@" " options:NSBackwardsSearch];
    if (lastSpace.location != NSNotFound && lastSpace.location > 60) {
        return [[slice substringToIndex:lastSpace.location] stringByAppendingString:@"..."];
    }
    return [slice stringByAppendingString:@"..."];
}

static NSURL * _Nullable CTSNormalizeYandexURL(NSString * _Nullable raw) {
    if (![raw isKindOfClass:[NSString class]] || raw.length == 0) return nil;
    NSString *s = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([s hasPrefix:@"//"]) {
        s = [@"https:" stringByAppendingString:s];
    } else if ([s hasPrefix:@"/"]) {
        s = [@"https://yandex.ru" stringByAppendingString:s];
    }
    return [NSURL URLWithString:s];
}

static NSURL * _Nullable CTSExtractTargetURLFromThumbLink(NSString * _Nullable rawLink) {
    if (![rawLink isKindOfClass:[NSString class]] || rawLink.length == 0) return nil;
    NSURL *full = CTSNormalizeYandexURL(rawLink);
    if (!full) return nil;

    NSURLComponents *comp = [NSURLComponents componentsWithURL:full resolvingAgainstBaseURL:NO];
    for (NSURLQueryItem *item in comp.queryItems) {
        if ([item.name isEqualToString:@"img_url"] && item.value.length > 0) {
            NSURL *imgURL = [NSURL URLWithString:item.value];
            if (imgURL && (imgURL.host.length > 0)) {
                return imgURL;
            }
        }
    }
    return full;
}

static BOOL CTSStringContainsLetters(NSString *text) {
    return [text rangeOfCharacterFromSet:[NSCharacterSet letterCharacterSet]].location != NSNotFound;
}

static BOOL CTSStringContainsASCIILatin(NSString *text) {
    static NSCharacterSet *latinSet = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        latinSet = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"];
    });
    return [text rangeOfCharacterFromSet:latinSet].location != NSNotFound;
}

static BOOL CTSIsRussianCyrillicChar(unichar ch) {
    if (ch == 0x0401 || ch == 0x0451) return YES; // Ё, ё
    if (ch >= 0x0410 && ch <= 0x044F) return YES; // А..я
    return NO;
}

static BOOL CTSLooksLikeURLOrHandle(NSString *trimmed) {
    NSString *lc = trimmed.lowercaseString;
    if ([lc hasPrefix:@"http://"] || [lc hasPrefix:@"https://"] || [lc hasPrefix:@"www."] || [lc hasPrefix:@"ftp://"]) {
        return YES;
    }
    if ([lc rangeOfString:@"://"].location != NSNotFound && [lc rangeOfString:@" "].location == NSNotFound) {
        return YES;
    }
    if ([lc rangeOfString:@" "].location == NSNotFound &&
        ([lc hasSuffix:@".com"] || [lc hasSuffix:@".ru"] || [lc hasSuffix:@".org"] ||
         [lc hasSuffix:@".net"] || [lc hasSuffix:@".io"] || [lc hasSuffix:@".app"] ||
         [lc hasSuffix:@".me"] || [lc hasSuffix:@".space"] || [lc rangeOfString:@".com/"].location != NSNotFound ||
         [lc rangeOfString:@".org/"].location != NSNotFound || [lc rangeOfString:@".io/"].location != NSNotFound)) {
        return YES;
    }
    return NO;
}

static NSArray<NSString *> *CTSAlignLines(NSString *translatedFull, NSArray<NSString *> *chunkLines) {
    NSArray<NSString *> *split = [translatedFull componentsSeparatedByString:@"\n"];
    NSMutableArray<NSString *> *aligned = [NSMutableArray arrayWithCapacity:chunkLines.count];
    for (NSUInteger i = 0; i < chunkLines.count; i++) {
        if (i < split.count) {
            NSString *line = [split[i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            [aligned addObject:(line.length > 0 ? line : chunkLines[i])];
        } else {
            [aligned addObject:chunkLines[i]];
        }
    }
    return [aligned copy];
}

static void CTSSampleColorsForRect(CGImageRef cgImage, CGRect pixelRect, UIColor **outBg, UIColor **outFg) {
    UIColor *defaultBg = [UIColor colorWithWhite:0.10 alpha:1.0];
    UIColor *defaultFg = [UIColor colorWithWhite:0.97 alpha:1.0];

    if (!cgImage) {
        *outBg = defaultBg;
        *outFg = defaultFg;
        return;
    }

    size_t imgW = CGImageGetWidth(cgImage);
    size_t imgH = CGImageGetHeight(cgImage);
    if (imgW == 0 || imgH == 0) {
        *outBg = defaultBg;
        *outFg = defaultFg;
        return;
    }

    CGRect expanded = CGRectInset(pixelRect, -5.0, -4.0);
    CGRect clamped = CGRectIntersection(CGRectIntegral(expanded), CGRectMake(0, 0, (CGFloat)imgW, (CGFloat)imgH));
    size_t w = (size_t)MAX(1.0, clamped.size.width);
    size_t h = (size_t)MAX(1.0, clamped.size.height);

    const size_t sampleW = MIN((size_t)16, w);
    const size_t sampleH = MIN((size_t)16, h);
    size_t bytesPerRow = sampleW * 4;
    uint8_t *buf = (uint8_t *)calloc(sampleH * bytesPerRow, 1);
    if (!buf) {
        *outBg = defaultBg;
        *outFg = defaultFg;
        return;
    }

    CGImageRef patch = CGImageCreateWithImageInRect(cgImage, clamped);
    if (!patch) {
        free(buf);
        *outBg = defaultBg;
        *outFg = defaultFg;
        return;
    }

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, sampleW, sampleH, 8, bytesPerRow, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (ctx) {
        CGContextDrawImage(ctx, CGRectMake(0, 0, (CGFloat)sampleW, (CGFloat)sampleH), patch);
        CGContextRelease(ctx);
    } else {
        CGColorSpaceRelease(cs);
        CGImageRelease(patch);
        free(buf);
        *outBg = defaultBg;
        *outFg = defaultFg;
        return;
    }
    CGColorSpaceRelease(cs);
    CGImageRelease(patch);

    double sumR = 0, sumG = 0, sumB = 0;
    int count = 0;
    for (size_t y = 0; y < sampleH; y++) {
        for (size_t x = 0; x < sampleW; x++) {
            BOOL onBorder = (y == 0 || y == sampleH - 1 || x == 0 || x == sampleW - 1);
            if (!onBorder) continue;
            size_t offset = y * bytesPerRow + x * 4;
            sumR += buf[offset];
            sumG += buf[offset + 1];
            sumB += buf[offset + 2];
            count++;
        }
    }
    free(buf);

    if (count == 0) {
        *outBg = defaultBg;
        *outFg = defaultFg;
        return;
    }

    CGFloat r = (CGFloat)(sumR / (count * 255.0));
    CGFloat g = (CGFloat)(sumG / (count * 255.0));
    CGFloat b = (CGFloat)(sumB / (count * 255.0));
    CGFloat luminance = 0.299 * r + 0.587 * g + 0.114 * b;

    // Fully opaque (alpha 1.0) so original text underneath never ghosts through
    *outBg = [UIColor colorWithRed:r green:g blue:b alpha:1.0];
    *outFg = (luminance > 0.55)
        ? [UIColor colorWithWhite:0.07 alpha:1.0]
        : [UIColor colorWithWhite:0.97 alpha:1.0];
}

static NSString *CTSSynthesizeFallbackOverview(CTSVisualSearchResult * _Nullable result, NSString * _Nullable ocrText) {
    if (result.entityOverview.length > 25) {
        return result.entityOverview;
    }

    NSMutableString *out = [NSMutableString string];
    if (result.tags.count > 0) {
        NSUInteger tagCount = MIN((NSUInteger)4, result.tags.count);
        NSArray<NSString *> *topTags = [result.tags subarrayWithRange:NSMakeRange(0, tagCount)];
        [out appendFormat:@"На выделенном участке распознано: %@.", [topTags componentsJoinedByString:@", "]];
    }
    if (result.siteMatches.count > 0) {
        CTSVisualMatch *first = result.siteMatches[0];
        if (first.snippet.length > 20) {
            if (out.length > 0) [out appendString:@" "];
            [out appendString:CTSTrimSummaryText(first.snippet, 210)];
        } else if (first.title.length > 0) {
            if (out.length > 0) [out appendString:@" "];
            [out appendFormat:@"Ближайшее совпадение (%@): %@.", first.domain ?: @"источник", first.title];
        }
    }
    if (out.length == 0 && ocrText.length > 0) {
        NSString *oneLine = [[ocrText componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" • "];
        [out appendFormat:@"Распознан текст в выделенной области: «%@».", CTSTrimSummaryText(oneLine, 200)];
    }
    return out.length > 0 ? [out copy] : @"Объект отправлен в визуальный поиск. Посмотрите найденные совпадения ниже или задайте вопрос об изображении.";
}

@implementation CTSLensUploader

+ (CIContext *)sharedCIContext {
    static CIContext *ctx = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        ctx = [CIContext contextWithOptions:@{
            kCIContextUseSoftwareRenderer: @NO,
            kCIContextCacheIntermediates: @NO
        }];
    });
    return ctx;
}

+ (NSCache<NSURL *, UIImage *> *)imageCache {
    static NSCache<NSURL *, UIImage *> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 40;
    });
    return cache;
}

+ (NSURLSession *)sharedSession {
    static NSURLSession *session = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 14.0;
        config.timeoutIntervalForResource = 22.0;
        config.HTTPMaximumConnectionsPerHost = 6;
        session = [NSURLSession sessionWithConfiguration:config];
    });
    return session;
}

+ (NSString *)percentEncodeQueryValue:(NSString *)value {
    if (value.length == 0) return @"";
    static NSCharacterSet *unreserved = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        unreserved = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"];
    });
    return [value stringByAddingPercentEncodingWithAllowedCharacters:unreserved] ?: @"";
}

#pragma mark - Screen Capture & Safe Bitmap Normalization (Fixes Black Crop Bug)

+ (nullable UIImage *)normalizeScreenUIImage:(UIImage *)rawImage targetBounds:(CGRect)bounds scale:(CGFloat)scale {
    if (!rawImage) return nil;

    // 1. Primary path: CoreImage GPU readback materializes IOSurface-backed _UICreateScreenUIImage
    // into a standard uncompressed RGBA CGImage so sub-cropping & Vision OCR never see black pixels.
    CIImage *ci = nil;
    if (rawImage.CGImage) {
        ci = [CIImage imageWithCGImage:rawImage.CGImage];
    }
    if (!ci) {
        ci = [[CIImage alloc] initWithImage:rawImage];
    }
    if (ci && !CGRectIsEmpty(ci.extent)) {
        CGImageRef cleanCG = [[self sharedCIContext] createCGImage:ci fromRect:ci.extent];
        if (cleanCG) {
            UIImage *cleanImg = [UIImage imageWithCGImage:cleanCG scale:scale orientation:UIImageOrientationUp];
            CGImageRelease(cleanCG);
            return cleanImg;
        }
    }

    // 2. Fallback path: UIGraphicsImageRenderer drawInRect
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = scale;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:bounds.size format:format];
    UIImage *drawn = [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull ctx) {
        [rawImage drawInRect:CGRectMake(0, 0, bounds.size.width, bounds.size.height)];
    }];
    return drawn ?: rawImage;
}

+ (nullable UIImage *)captureScreenImage {
    static CTSCreateScreenImageFn createScreenImageFn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        createScreenImageFn = (CTSCreateScreenImageFn)dlsym(RTLD_DEFAULT, "_UICreateScreenUIImage");
    });

    CGRect bounds = [UIScreen mainScreen].bounds;
    CGFloat scale = [UIScreen mainScreen].scale;

    if (createScreenImageFn) {
        CFTypeRef rawRef = createScreenImageFn();
        if (rawRef) {
            UIImage *rawImage = (__bridge_transfer UIImage *)rawRef;
            UIImage *normalized = [self normalizeScreenUIImage:rawImage targetBounds:bounds scale:scale];
            if (normalized && normalized.CGImage) {
                return normalized;
            }
        }
    }

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = scale;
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

+ (UIImage *)downscaleIfNeeded:(UIImage *)image maxPixelDimension:(CGFloat)maxDim {
    CGFloat pixelW = image.size.width * image.scale;
    CGFloat pixelH = image.size.height * image.scale;
    CGFloat maxSide = MAX(pixelW, pixelH);
    if (maxSide <= maxDim || maxSide <= 0.0) {
        return image;
    }

    CGFloat ratio = maxDim / maxSide;
    CGSize targetPixels = CGSizeMake(MAX(1.0, floor(pixelW * ratio)), MAX(1.0, floor(pixelH * ratio)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:targetPixels format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull ctx) {
        [image drawInRect:CGRectMake(0, 0, targetPixels.width, targetPixels.height)];
    }];
}

+ (nullable UIImage *)cropFullScaleImage:(UIImage *)image toRect:(CGRect)rect inViewBounds:(CGRect)bounds {
    if (!image || bounds.size.width <= 0 || bounds.size.height <= 0) {
        return nil;
    }

    CGRect clamped = CGRectIntersection(rect, bounds);
    if (CGRectIsEmpty(clamped) || clamped.size.width < 12.0 || clamped.size.height < 12.0) {
        return nil;
    }

    CGFloat scale = image.scale > 0.0 ? image.scale : [UIScreen mainScreen].scale;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = scale;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:clamped.size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext * _Nonnull ctx) {
        [image drawInRect:CGRectMake(-clamped.origin.x, -clamped.origin.y, bounds.size.width, bounds.size.height)];
    }];
}

+ (nullable UIImage *)cropImage:(UIImage *)image toRect:(CGRect)rect inViewBounds:(CGRect)bounds {
    UIImage *cropped = [self cropFullScaleImage:image toRect:rect inViewBounds:bounds];
    if (!cropped) return nil;
    return [self downscaleIfNeeded:cropped maxPixelDimension:1080.0];
}

#pragma mark - Yandex CBIR Visual Search

+ (void)searchVisualMatchesForImage:(UIImage *)image completion:(CTSVisualSearchCompletion)completion {
    UIImage *prepared = [self downscaleIfNeeded:image maxPixelDimension:1080.0];
    NSData *jpegData = UIImageJPEGRepresentation(prepared, 0.82);
    if (!jpegData) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, [NSError errorWithDomain:@"CTSLensUploader" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"Не удалось подготовить изображение"}]);
        });
        return;
    }

    NSString *uploadURLString = @"https://yandex.ru/images/search?rpt=imageview&format=json&request=%7B%22blocks%22%3A%5B%7B%22block%22%3A%22b-page_type_search-by-image__link%22%7D%5D%7D";
    NSURL *uploadURL = [NSURL URLWithString:uploadURLString];

    NSString *boundary = [NSString stringWithFormat:@"----CTSYandex%@", [[NSUUID UUID] UUIDString]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:uploadURL];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 14.0;
    [req setValue:[NSString stringWithFormat:@"multipart/form-data; boundary=%@", boundary] forHTTPHeaderField:@"Content-Type"];
    [req setValue:CTSMobileUserAgent forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"ru-RU,ru;q=0.9,en;q=0.8" forHTTPHeaderField:@"Accept-Language"];

    NSMutableData *body = [NSMutableData data];
    [body appendData:[[NSString stringWithFormat:@"--%@\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:[@"Content-Disposition: form-data; name=\"upfile\"; filename=\"blob\"\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:[@"Content-Type: image/jpeg\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:jpegData];
    [body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];
    req.HTTPBody = body;

    NSURLSessionDataTask *uploadTask = [[self sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        if (error || data.length == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, error ?: [NSError errorWithDomain:@"CTSLensUploader" code:-10 userInfo:@{NSLocalizedDescriptionKey: @"Сервер поиска не ответил"}]);
            });
            return;
        }

        NSError *jsonErr = nil;
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonErr];
        NSString *cbirId = nil;
        NSString *origUrlStr = nil;

        if ([obj isKindOfClass:[NSDictionary class]]) {
            NSArray *blocks = obj[@"blocks"];
            if ([blocks isKindOfClass:[NSArray class]] && blocks.count > 0) {
                NSDictionary *firstBlock = blocks[0];
                NSDictionary *params = [firstBlock isKindOfClass:[NSDictionary class]] ? firstBlock[@"params"] : nil;
                if ([params isKindOfClass:[NSDictionary class]]) {
                    cbirId = [params[@"cbirId"] isKindOfClass:[NSString class]] ? params[@"cbirId"] : nil;
                    origUrlStr = [params[@"originalImageUrl"] isKindOfClass:[NSString class]] ? params[@"originalImageUrl"] : nil;
                }
            }
        }

        if (cbirId.length == 0 || origUrlStr.length == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, jsonErr ?: [NSError errorWithDomain:@"CTSLensUploader" code:-11 userInfo:@{NSLocalizedDescriptionKey: @"Не удалось загрузить картинку в поиск"}]);
            });
            return;
        }

        NSString *searchURLStr = [NSString stringWithFormat:@"https://yandex.ru/images/touch/search?rpt=imageview&cbir_id=%@&url=%@",
                                  [self percentEncodeQueryValue:cbirId],
                                  [self percentEncodeQueryValue:origUrlStr]];
        NSURL *searchURL = [NSURL URLWithString:searchURLStr];
        NSURL *origURL = [NSURL URLWithString:origUrlStr];
        NSURL *googleLensURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://lens.google.com/uploadbyurl?url=%@&hl=ru",
                                                     [self percentEncodeQueryValue:origUrlStr]]];

        [self fetchYandexResultsPage:searchURL originalImageURL:origURL googleLensURL:googleLensURL completion:completion];
    }];
    [uploadTask resume];
}

+ (void)fetchYandexResultsPage:(NSURL *)searchURL
              originalImageURL:(nullable NSURL *)originalImageURL
                 googleLensURL:(nullable NSURL *)googleLensURL
                    completion:(CTSVisualSearchCompletion)completion {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:searchURL];
    req.HTTPMethod = @"GET";
    req.timeoutInterval = 14.0;
    [req setValue:CTSMobileUserAgent forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"ru-RU,ru;q=0.9,en;q=0.8" forHTTPHeaderField:@"Accept-Language"];

    NSURLSessionDataTask *task = [[self sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        if (error || data.length == 0) {
            CTSVisualSearchResult *partial = [CTSVisualSearchResult new];
            partial.tags = @[];
            partial.similarMatches = @[];
            partial.siteMatches = @[];
            partial.originalImageURL = originalImageURL;
            partial.yandexPageURL = searchURL;
            partial.googleLensURL = googleLensURL;
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(partial, nil);
            });
            return;
        }

        NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        CTSVisualSearchResult *parsed = [self parseYandexCBIRHTML:html ?: @""];
        parsed.originalImageURL = originalImageURL;
        parsed.yandexPageURL = searchURL;
        parsed.googleLensURL = googleLensURL;

        dispatch_async(dispatch_get_main_queue(), ^{
            completion(parsed, nil);
        });
    }];
    [task resume];
}

+ (void)extractObjectOverviewFromState:(NSDictionary *)initialState intoResult:(CTSVisualSearchResult *)result {
    NSDictionary *objResp = [initialState[@"cbirObjectResponses"] isKindOfClass:[NSDictionary class]] ? initialState[@"cbirObjectResponses"] : nil;
    NSArray *responses = [objResp[@"objectResponses"] isKindOfClass:[NSArray class]] ? objResp[@"objectResponses"] : nil;
    for (id item in responses) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = (NSDictionary *)item;
        NSString *title = [d[@"title"] isKindOfClass:[NSString class]] ? d[@"title"] : nil;
        NSString *text = [d[@"text"] isKindOfClass:[NSString class]] ? d[@"text"] : ([d[@"description"] isKindOfClass:[NSString class]] ? d[@"description"] : nil);
        if (text.length > 25) {
            result.entityTitle = title;
            result.entityOverview = CTSTrimSummaryText(CTSStripHTMLTags(text), 320);
            return;
        }
    }

    NSDictionary *metadoc = [initialState[@"cbirMetadoc"] isKindOfClass:[NSDictionary class]] ? initialState[@"cbirMetadoc"] : nil;
    NSArray *records = [metadoc[@"records"] isKindOfClass:[NSArray class]] ? metadoc[@"records"] : nil;
    for (id item in records) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = (NSDictionary *)item;
        NSString *title = [d[@"title"] isKindOfClass:[NSString class]] ? d[@"title"] : ([d[@"label"] isKindOfClass:[NSString class]] ? d[@"label"] : nil);
        NSString *desc = [d[@"description"] isKindOfClass:[NSString class]] ? d[@"description"] : ([d[@"value"] isKindOfClass:[NSString class]] ? d[@"value"] : nil);
        if (desc.length > 25) {
            result.entityTitle = title;
            result.entityOverview = CTSTrimSummaryText(CTSStripHTMLTags(desc), 320);
            return;
        }
    }
}

+ (CTSVisualSearchResult *)parseYandexCBIRHTML:(NSString *)html {
    CTSVisualSearchResult *result = [CTSVisualSearchResult new];
    NSMutableArray<NSString *> *tags = [NSMutableArray array];
    NSMutableArray<CTSVisualMatch *> *similarMatches = [NSMutableArray array];
    NSMutableArray<CTSVisualMatch *> *siteMatches = [NSMutableArray array];

    NSError *regexErr = nil;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"data-state=\"([^\"]+)\"" options:0 error:&regexErr];
    NSArray<NSTextCheckingResult *> *matches = [regex matchesInString:html options:0 range:NSMakeRange(0, html.length)];

    NSDictionary *initialState = nil;
    for (NSTextCheckingResult *m in matches) {
        if (m.numberOfRanges < 2) continue;
        NSString *encoded = [html substringWithRange:[m rangeAtIndex:1]];
        if (encoded.length < 500) continue;
        NSString *decoded = CTSUnescapeHTML(encoded);
        NSData *jsonData = [decoded dataUsingEncoding:NSUTF8StringEncoding];
        if (!jsonData) continue;
        id jsonObj = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
        if ([jsonObj isKindOfClass:[NSDictionary class]]) {
            NSDictionary *dict = (NSDictionary *)jsonObj;
            if ([dict[@"initialState"] isKindOfClass:[NSDictionary class]]) {
                initialState = dict[@"initialState"];
                break;
            }
        }
    }

    if (initialState) {
        [self extractObjectOverviewFromState:initialState intoResult:result];

        NSDictionary *cbirTags = [initialState[@"cbirTags"] isKindOfClass:[NSDictionary class]] ? initialState[@"cbirTags"] : nil;
        NSArray *rawTags = [cbirTags[@"tags"] isKindOfClass:[NSArray class]] ? cbirTags[@"tags"] : nil;
        for (id item in rawTags) {
            if (tags.count >= 8) break;
            if ([item isKindOfClass:[NSDictionary class]]) {
                NSString *text = item[@"text"];
                if ([text isKindOfClass:[NSString class]] && text.length > 0) {
                    [tags addObject:text];
                }
            }
        }

        NSDictionary *cbirSimilar = [initialState[@"cbirSimilar"] isKindOfClass:[NSDictionary class]] ? initialState[@"cbirSimilar"] : nil;
        NSArray *rawThumbs = [cbirSimilar[@"thumbs"] isKindOfClass:[NSArray class]] ? cbirSimilar[@"thumbs"] : nil;
        for (id item in rawThumbs) {
            if (similarMatches.count >= 16) break;
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *d = (NSDictionary *)item;
            NSURL *thumbURL = CTSNormalizeYandexURL(d[@"imageUrl"]);
            NSString *title = [d[@"title"] isKindOfClass:[NSString class]] ? d[@"title"] : @"Совпадение";
            NSURL *pageURL = CTSExtractTargetURLFromThumbLink(d[@"linkUrl"]);
            if (!thumbURL && !pageURL) continue;

            CTSVisualMatch *match = [CTSVisualMatch new];
            match.title = title.length > 0 ? title : @"Совпадение";
            match.domain = pageURL.host;
            match.thumbnailURL = thumbURL;
            match.pageURL = pageURL ?: thumbURL;
            match.isExactSite = NO;
            [similarMatches addObject:match];
        }

        NSDictionary *cbirSites = [initialState[@"cbirSites"] isKindOfClass:[NSDictionary class]] ? initialState[@"cbirSites"] : nil;
        NSArray *rawSites = [cbirSites[@"sites"] isKindOfClass:[NSArray class]] ? cbirSites[@"sites"] : nil;
        for (id item in rawSites) {
            if (siteMatches.count >= 12) break;
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *d = (NSDictionary *)item;
            NSString *title = [d[@"title"] isKindOfClass:[NSString class]] ? d[@"title"] : @"Сайт";
            NSString *domain = [d[@"domain"] isKindOfClass:[NSString class]] ? d[@"domain"] : nil;
            NSString *desc = [d[@"description"] isKindOfClass:[NSString class]] ? d[@"description"] : nil;
            NSURL *pageURL = CTSNormalizeYandexURL(d[@"url"]);
            NSURL *thumbURL = nil;
            if ([d[@"thumb"] isKindOfClass:[NSDictionary class]]) {
                NSString *rawThumb = d[@"thumb"][@"url"];
                if ([rawThumb isKindOfClass:[NSString class]] && rawThumb.length > 0) {
                    if ([rawThumb rangeOfString:@"&n="].location == NSNotFound) {
                        rawThumb = [rawThumb stringByAppendingString:@"&n=13"];
                    }
                    thumbURL = CTSNormalizeYandexURL(rawThumb);
                }
            }
            if (!pageURL) continue;

            CTSVisualMatch *match = [CTSVisualMatch new];
            match.title = title.length > 0 ? title : (domain ?: @"Результат");
            match.domain = domain.length > 0 ? domain : pageURL.host;
            match.snippet = desc;
            match.thumbnailURL = thumbURL;
            match.pageURL = pageURL;
            match.isExactSite = YES;
            [siteMatches addObject:match];
        }
    }

    result.tags = [tags copy];
    result.similarMatches = [similarMatches copy];
    result.siteMatches = [siteMatches copy];
    return result;
}

#pragma mark - Real LLM «Обзор от ИИ» (Pollinations OpenAI Endpoint + Visual & OCR Context)

+ (void)generateAIOverviewForResult:(nullable CTSVisualSearchResult *)result
                            ocrText:(nullable NSString *)ocrText
                       userQuestion:(nullable NSString *)userQuestion
                         completion:(CTSOverviewCompletion)completion {
    NSMutableString *context = [NSMutableString string];

    if (ocrText.length > 0) {
        NSString *clippedOCR = ocrText.length > 650 ? [ocrText substringToIndex:650] : ocrText;
        [context appendFormat:@"Текст внутри обведённой области (OCR):\n%@\n\n", clippedOCR];
    }
    if (result.entityTitle.length > 0 || result.entityOverview.length > 0) {
        [context appendFormat:@"Распознанный объект: %@ — %@\n\n", result.entityTitle ?: @"", result.entityOverview ?: @""];
    }
    if (result.tags.count > 0) {
        NSUInteger n = MIN((NSUInteger)6, result.tags.count);
        [context appendFormat:@"Визуальные теги изображения: %@\n", [[result.tags subarrayWithRange:NSMakeRange(0, n)] componentsJoinedByString:@", "]];
    }
    if (result.siteMatches.count > 0) {
        [context appendString:@"Найденные страницы с этим изображением:\n"];
        NSUInteger n = MIN((NSUInteger)4, result.siteMatches.count);
        for (NSUInteger i = 0; i < n; i++) {
            CTSVisualMatch *m = result.siteMatches[i];
            [context appendFormat:@"- %@ (%@): %@\n", m.title ?: @"", m.domain ?: @"", m.snippet ?: @""];
        }
    } else if (result.similarMatches.count > 0) {
        [context appendString:@"Похожие визуальные совпадения:\n"];
        NSUInteger n = MIN((NSUInteger)4, result.similarMatches.count);
        for (NSUInteger i = 0; i < n; i++) {
            CTSVisualMatch *m = result.similarMatches[i];
            [context appendFormat:@"- %@ (%@)\n", m.title ?: @"", m.domain ?: @""];
        }
    }

    NSString *trimmedQuestion = [userQuestion stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (context.length == 0 && trimmedQuestion.length == 0) {
        NSString *fallback = CTSSynthesizeFallbackOverview(result, ocrText);
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(result.entityTitle, fallback);
        });
        return;
    }

    NSString *userPrompt = nil;
    if (trimmedQuestion.length > 0) {
        userPrompt = [NSString stringWithFormat:@"Данные о выделенной области экрана:\n%@\nВопрос пользователя: %@\nОтветь точно, понятно и по существу на русском языке (2–4 предложения, без символов Markdown).", context, trimmedQuestion];
    } else {
        userPrompt = [NSString stringWithFormat:@"Данные о выделенной пользователем области экрана:\n%@\nОбъясни человеку простым и понятным русским языком (2–4 предложения, без символов Markdown * и #), что именно он обвёл (что это за объект, товар, персонаж, интерфейс, репозиторий или текст и для чего он нужен). Не пиши фразы вроде «судя по OCR» или «по тегам поиска» — сразу давай готовый умный обзор.", context];
    }

    NSDictionary *payload = @{
        @"model": @"openai-fast",
        @"temperature": @0.3,
        @"messages": @[
            @{
                @"role": @"system",
                @"content": @"Ты — встроенный ИИ-ассистент «Обзор от ИИ» функции Circle to Search. Отвечай всегда на русском языке, кратко (2–4 предложения), информативно, естественно и без Markdown-разметки."
            },
            @{
                @"role": @"user",
                @"content": userPrompt
            }
        ]
    };

    NSData *jsonBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    NSURL *url = [NSURL URLWithString:@"https://text.pollinations.ai/openai"];
    if (!jsonBody || !url) {
        NSString *fallback = CTSSynthesizeFallbackOverview(result, ocrText);
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(result.entityTitle, fallback);
        });
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 12.0;
    [req setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    [req setValue:CTSMobileUserAgent forHTTPHeaderField:@"User-Agent"];
    req.HTTPBody = jsonBody;

    NSURLSessionDataTask *task = [[self sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        NSString *aiAnswer = nil;
        if (!error && data.length > 0) {
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([root isKindOfClass:[NSDictionary class]]) {
                NSArray *choices = [root[@"choices"] isKindOfClass:[NSArray class]] ? root[@"choices"] : nil;
                if (choices.count > 0 && [choices[0] isKindOfClass:[NSDictionary class]]) {
                    NSDictionary *msg = [choices[0][@"message"] isKindOfClass:[NSDictionary class]] ? choices[0][@"message"] : nil;
                    if ([msg[@"content"] isKindOfClass:[NSString class]]) {
                        aiAnswer = CTSCleanMarkdownText(msg[@"content"]);
                    }
                }
            }
        }

        NSString *title = trimmedQuestion.length > 0 ? nil : result.entityTitle;
        NSString *finalText = (aiAnswer.length >= 16) ? aiAnswer : CTSSynthesizeFallbackOverview(result, ocrText);
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(title, finalText);
        });
    }];
    [task resume];
}

+ (void)loadImageFromURL:(NSURL *)url completion:(CTSImageLoadCompletion)completion {
    if (!url) {
        completion(nil);
        return;
    }

    UIImage *cached = [[self imageCache] objectForKey:url];
    if (cached) {
        completion(cached);
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 10.0;
    [req setValue:CTSMobileUserAgent forHTTPHeaderField:@"User-Agent"];

    NSURLSessionDataTask *task = [[self sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        UIImage *img = (data.length > 0 && !error) ? [UIImage imageWithData:data] : nil;
        if (img) {
            [[self imageCache] setObject:img forKey:url];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(img);
        });
    }];
    [task resume];
}

#pragma mark - Positioned Vision OCR + Background Color Sampling

+ (void)recognizeTextBlocksInImage:(UIImage *)image
                        viewBounds:(CGRect)bounds
                  regionOfInterest:(CGRect)roi
                        completion:(CTSTextBlocksCompletion)completion {
    if (!image || !image.CGImage || bounds.size.width <= 0 || bounds.size.height <= 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(@[]);
        });
        return;
    }

    BOOL hasROI = (!CGRectIsEmpty(roi) && roi.size.width >= 16.0 && roi.size.height >= 16.0);
    CGRect targetViewRect = bounds;
    UIImage *workImage = image;

    if (hasROI) {
        CGRect clampedROI = CGRectIntersection(roi, bounds);
        if (!CGRectIsEmpty(clampedROI)) {
            UIImage *cropped = [self cropFullScaleImage:image toRect:clampedROI inViewBounds:bounds];
            if (cropped && cropped.CGImage) {
                targetViewRect = clampedROI;
                workImage = cropped;
            }
        }
    }

    CGImageRef workCG = CGImageRetain(workImage.CGImage);
    if (!workCG) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(@[]);
        });
        return;
    }

    CGFloat workW = (CGFloat)CGImageGetWidth(workCG);
    CGFloat workH = (CGFloat)CGImageGetHeight(workCG);

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSMutableArray<CTSTextBlock *> *blocks = [NSMutableArray array];

        VNRecognizeTextRequest *request = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest * _Nonnull req, NSError * _Nullable err) {
            if (err || req.results.count == 0) {
                return;
            }

            for (VNRecognizedTextObservation *obs in req.results) {
                VNRecognizedText *top = [obs topCandidates:1].firstObject;
                NSString *txt = [top.string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (txt.length == 0) continue;
                // Keep URLs/numbers inside regional OCR for easy copying, require letters only for full-screen scan
                if (!hasROI && !CTSStringContainsLetters(txt)) continue;

                CGRect bbox = obs.boundingBox;
                CGFloat vx = targetViewRect.origin.x + bbox.origin.x * targetViewRect.size.width;
                CGFloat vy = targetViewRect.origin.y + (1.0 - bbox.origin.y - bbox.size.height) * targetViewRect.size.height;
                CGFloat vw = bbox.size.width * targetViewRect.size.width;
                CGFloat vh = bbox.size.height * targetViewRect.size.height;
                CGRect viewFrame = CGRectMake(vx, vy, vw, vh);

                if (!hasROI && CGRectGetMaxY(viewFrame) < 42.0) continue;
                if (viewFrame.size.width < 10.0 || viewFrame.size.height < 7.0) continue;

                CGRect obsPixelRect = CGRectMake(
                    bbox.origin.x * workW,
                    (1.0 - bbox.origin.y - bbox.size.height) * workH,
                    bbox.size.width * workW,
                    bbox.size.height * workH
                );

                UIColor *bg = nil;
                UIColor *fg = nil;
                CTSSampleColorsForRect(workCG, obsPixelRect, &bg, &fg);

                CTSTextBlock *block = [CTSTextBlock new];
                block.text = txt;
                block.viewFrame = viewFrame;
                block.backgroundColor = bg;
                block.textColor = fg;
                [blocks addObject:block];
            }
        }];

        request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        request.recognitionLanguages = @[@"ru-RU", @"en-US", @"de-DE", @"fr-FR", @"es-ES", @"it-IT", @"pt-BR"];
        request.usesLanguageCorrection = YES;

        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:workCG options:@{}];
        NSError *performErr = nil;
        [handler performRequests:@[request] error:&performErr];
        CGImageRelease(workCG);

        [blocks sortUsingComparator:^NSComparisonResult(CTSTextBlock *a, CTSTextBlock *b) {
            if (fabs(a.viewFrame.origin.y - b.viewFrame.origin.y) > 8.0) {
                return a.viewFrame.origin.y < b.viewFrame.origin.y ? NSOrderedAscending : NSOrderedDescending;
            }
            return a.viewFrame.origin.x < b.viewFrame.origin.x ? NSOrderedAscending : NSOrderedDescending;
        }];

        dispatch_async(dispatch_get_main_queue(), ^{
            completion([blocks copy]);
        });
    });
}

#pragma mark - Foreign Language Filter & Reliable Translation (clients5 POST + MyMemory Fallback)

+ (BOOL)textNeedsTranslationToRussian:(NSString *)text {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 2) return NO;
    if (CTSLooksLikeURLOrHandle(trimmed)) return NO;

    NSCharacterSet *letterSet = [NSCharacterSet letterCharacterSet];
    NSUInteger rusCount = 0;
    NSUInteger foreignCount = 0;

    for (NSUInteger i = 0; i < trimmed.length; i++) {
        unichar ch = [trimmed characterAtIndex:i];
        if (CTSIsRussianCyrillicChar(ch)) {
            rusCount++;
        } else if ([letterSet characterIsMember:ch]) {
            foreignCount++;
        }
    }

    if (foreignCount == 0) return NO;
    if (rusCount > foreignCount && foreignCount <= 2) return NO;
    return YES;
}

+ (void)requestClients5TranslationForChunk:(NSArray<NSString *> *)chunkLines
                            sourceLanguage:(NSString *)sourceLang
                            targetLanguage:(NSString *)targetLang
                                completion:(void (^)(NSArray<NSString *> * _Nullable outLines, NSString * _Nullable lang, NSError * _Nullable err))completion {
    NSString *joined = [chunkLines componentsJoinedByString:@"\n"];
    NSString *urlStr = [NSString stringWithFormat:@"https://clients5.google.com/translate_a/t?client=dict-chrome-ex&sl=%@&tl=%@",
                        [self percentEncodeQueryValue:sourceLang],
                        [self percentEncodeQueryValue:targetLang]];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        completion(nil, nil, [NSError errorWithDomain:@"CTSLensUploader" code:-33 userInfo:@{NSLocalizedDescriptionKey: @"Invalid clients5 URL"}]);
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 10.0;
    [req setValue:@"application/x-www-form-urlencoded; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    [req setValue:CTSMobileUserAgent forHTTPHeaderField:@"User-Agent"];
    NSString *bodyStr = [NSString stringWithFormat:@"q=%@", [self percentEncodeQueryValue:joined]];
    req.HTTPBody = [bodyStr dataUsingEncoding:NSUTF8StringEncoding];

    NSURLSessionDataTask *task = [[self sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        NSHTTPURLResponse *httpResp = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        if (error || data.length == 0 || (httpResp && httpResp.statusCode != 200)) {
            completion(nil, nil, error ?: [NSError errorWithDomain:@"CTSLensUploader" code:(httpResp ? httpResp.statusCode : -34) userInfo:@{NSLocalizedDescriptionKey: @"Ошибка сервера перевода"}]);
            return;
        }

        id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSString *full = nil;
        NSString *detected = nil;
        if ([root isKindOfClass:[NSArray class]]) {
            NSArray *arr = (NSArray *)root;
            if (arr.count > 0 && [arr[0] isKindOfClass:[NSArray class]]) {
                NSArray *inner = (NSArray *)arr[0];
                if (inner.count > 0 && [inner[0] isKindOfClass:[NSString class]]) full = inner[0];
                if (inner.count > 1 && [inner[1] isKindOfClass:[NSString class]]) detected = inner[1];
            } else if (arr.count > 0 && [arr[0] isKindOfClass:[NSString class]]) {
                full = arr[0];
            }
        }

        if (full.length == 0) {
            completion(nil, nil, [NSError errorWithDomain:@"CTSLensUploader" code:-35 userInfo:@{NSLocalizedDescriptionKey: @"Не удалось разобрать перевод"}]);
            return;
        }

        // If sl=auto misclassified English/Latin text as Russian ("ru"), immediately retry with explicit sl=en
        if ([sourceLang isEqualToString:@"auto"] &&
            CTSStringContainsASCIILatin(joined) &&
            (detected.length == 0 || [detected.lowercaseString hasPrefix:@"ru"])) {
            [self requestClients5TranslationForChunk:chunkLines sourceLanguage:@"en" targetLanguage:targetLang completion:^(NSArray<NSString *> * _Nullable retryLines, NSString * _Nullable retryLang, NSError * _Nullable retryErr) {
                if (retryLines && !retryErr) {
                    completion(retryLines, @"en", nil);
                } else {
                    completion(CTSAlignLines(full, chunkLines), @"en", nil);
                }
            }];
            return;
        }

        NSString *finalLang = detected.length > 0 ? detected : ([sourceLang isEqualToString:@"auto"] ? @"en" : sourceLang);
        completion(CTSAlignLines(full, chunkLines), finalLang, nil);
    }];
    [task resume];
}

+ (void)translateChunkFallbackMyMemory:(NSArray<NSString *> *)chunkLines
                        targetLanguage:(NSString *)targetLang
                            completion:(void (^)(NSArray<NSString *> * _Nullable outLines, NSString * _Nullable lang, NSError * _Nullable err))completion {
    NSString *joined = [chunkLines componentsJoinedByString:@"\n"];
    NSString *src = CTSStringContainsASCIILatin(joined) ? @"en" : @"autodetect";
    NSString *pair = [NSString stringWithFormat:@"%@|%@", src, targetLang];
    NSString *urlStr = [NSString stringWithFormat:@"https://api.mymemory.translated.net/get?q=%@&langpair=%@",
                        [self percentEncodeQueryValue:joined],
                        [self percentEncodeQueryValue:pair]];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        completion(nil, nil, [NSError errorWithDomain:@"CTSLensUploader" code:-40 userInfo:@{NSLocalizedDescriptionKey: @"Invalid fallback URL"}]);
        return;
    }

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 10.0;
    [req setValue:CTSMobileUserAgent forHTTPHeaderField:@"User-Agent"];

    NSURLSessionDataTask *task = [[self sharedSession] dataTaskWithRequest:req completionHandler:^(NSData * _Nullable data, NSURLResponse * _Nullable response, NSError * _Nullable error) {
        if (!error && data.length > 0) {
            id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([root isKindOfClass:[NSDictionary class]]) {
                NSDictionary *respData = [root[@"responseData"] isKindOfClass:[NSDictionary class]] ? root[@"responseData"] : nil;
                NSString *tr = [respData[@"translatedText"] isKindOfClass:[NSString class]] ? respData[@"translatedText"] : nil;
                if (tr.length > 0) {
                    NSString *unescaped = CTSUnescapeHTML(tr);
                    completion(CTSAlignLines(unescaped, chunkLines), ([src isEqualToString:@"en"] ? @"en" : nil), nil);
                    return;
                }
            }
        }
        completion(nil, nil, error ?: [NSError errorWithDomain:@"CTSLensUploader" code:-41 userInfo:@{NSLocalizedDescriptionKey: @"Сервис перевода недоступен"}]);
    }];
    [task resume];
}

+ (void)translateChunk:(NSArray<NSString *> *)chunkLines
        targetLanguage:(NSString *)targetLang
            completion:(void (^)(NSArray<NSString *> * _Nullable outLines, NSString * _Nullable lang, NSError * _Nullable err))completion {
    NSString *target = targetLang.length > 0 ? targetLang : @"ru";
    [self requestClients5TranslationForChunk:chunkLines sourceLanguage:@"auto" targetLanguage:target completion:^(NSArray<NSString *> * _Nullable outLines, NSString * _Nullable lang, NSError * _Nullable err) {
        if (outLines && !err) {
            completion(outLines, lang, nil);
            return;
        }
        [self translateChunkFallbackMyMemory:chunkLines targetLanguage:target completion:completion];
    }];
}

+ (void)translateLines:(NSArray<NSString *> *)lines
        targetLanguage:(NSString *)targetLang
            completion:(CTSLinesTranslateCompletion)completion {
    if (lines.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(@[], nil, nil);
        });
        return;
    }

    NSMutableArray<NSArray<NSString *> *> *chunks = [NSMutableArray array];
    NSMutableArray<NSString *> *current = [NSMutableArray array];
    NSUInteger currentLen = 0;

    for (NSString *raw in lines) {
        NSString *clean = [raw stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        if (current.count > 0 && (currentLen + clean.length + 1) > 420) {
            [chunks addObject:[current copy]];
            [current removeAllObjects];
            currentLen = 0;
        }
        [current addObject:clean];
        currentLen += clean.length + 1;
    }
    if (current.count > 0) {
        [chunks addObject:[current copy]];
    }

    NSMutableArray<NSArray<NSString *> *> *results = [NSMutableArray arrayWithCapacity:chunks.count];
    for (NSUInteger i = 0; i < chunks.count; i++) {
        [results addObject:chunks[i]];
    }

    __block NSString *detectedLang = nil;
    __block NSError *lastError = nil;
    __block BOOL anySuccess = NO;

    dispatch_group_t group = dispatch_group_create();
    for (NSUInteger i = 0; i < chunks.count; i++) {
        dispatch_group_enter(group);
        NSArray<NSString *> *chunk = chunks[i];
        [self translateChunk:chunk targetLanguage:targetLang completion:^(NSArray<NSString *> * _Nullable outLines, NSString * _Nullable lang, NSError * _Nullable err) {
            if (outLines) {
                @synchronized (results) {
                    results[i] = outLines;
                    anySuccess = YES;
                    if (lang.length > 0 && (!detectedLang || [detectedLang.lowercaseString hasPrefix:@"ru"])) {
                        detectedLang = lang;
                    }
                }
            } else if (err) {
                @synchronized (results) {
                    lastError = err;
                }
            }
            dispatch_group_leave(group);
        }];
    }

    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (!anySuccess) {
            completion(nil, nil, lastError);
            return;
        }
        NSMutableArray<NSString *> *flat = [NSMutableArray arrayWithCapacity:lines.count];
        for (NSArray<NSString *> *chunkOut in results) {
            [flat addObjectsFromArray:chunkOut];
        }
        completion([flat copy], detectedLang ?: @"en", nil);
    });
}

+ (NSString *)russianNameForLanguageCode:(nullable NSString *)code {
    if (code.length == 0) return @"авто";
    NSString *lc = code.lowercaseString;
    if ([lc hasPrefix:@"en"]) return @"английский";
    if ([lc hasPrefix:@"ru"]) return @"русский";
    if ([lc hasPrefix:@"de"]) return @"немецкий";
    if ([lc hasPrefix:@"fr"]) return @"французский";
    if ([lc hasPrefix:@"es"]) return @"испанский";
    if ([lc hasPrefix:@"it"]) return @"итальянский";
    if ([lc hasPrefix:@"pt"]) return @"португальский";
    if ([lc hasPrefix:@"zh"]) return @"китайский";
    if ([lc hasPrefix:@"ja"]) return @"японский";
    if ([lc hasPrefix:@"ko"]) return @"корейский";
    if ([lc hasPrefix:@"tr"]) return @"турецкий";
    if ([lc hasPrefix:@"uk"]) return @"украинский";
    if ([lc hasPrefix:@"pl"]) return @"польский";
    if ([lc hasPrefix:@"ar"]) return @"арабский";
    if ([lc hasPrefix:@"hi"]) return @"хинди";
    if ([lc hasPrefix:@"nl"]) return @"нидерландский";
    if ([lc hasPrefix:@"sv"]) return @"шведский";
    if ([lc hasPrefix:@"cs"]) return @"чешский";
    if ([lc hasPrefix:@"kk"]) return @"казахский";
    return lc;
}

#pragma mark - Open URL from SpringBoard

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

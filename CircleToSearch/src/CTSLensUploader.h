#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface CTSVisualMatch : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) NSString *domain;
@property (nonatomic, copy, nullable) NSString *snippet;
@property (nonatomic, strong, nullable) NSURL *thumbnailURL;
@property (nonatomic, strong, nullable) NSURL *pageURL;
@property (nonatomic, assign) BOOL isExactSite;
@end

@interface CTSVisualSearchResult : NSObject
@property (nonatomic, copy) NSArray<NSString *> *tags;
@property (nonatomic, copy) NSArray<CTSVisualMatch *> *similarMatches;
@property (nonatomic, copy) NSArray<CTSVisualMatch *> *siteMatches;
@property (nonatomic, copy, nullable) NSString *entityTitle;
@property (nonatomic, copy, nullable) NSString *entityOverview;
@property (nonatomic, copy, nullable) NSString *aiOverviewTitle;
@property (nonatomic, copy, nullable) NSString *aiOverviewText;
@property (nonatomic, strong, nullable) NSURL *originalImageURL;
@property (nonatomic, strong, nullable) NSURL *yandexPageURL;
@property (nonatomic, strong, nullable) NSURL *googleLensURL;
@end

@interface CTSTextBlock : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) CGRect viewFrame;
@property (nonatomic, strong) UIColor *backgroundColor;
@property (nonatomic, strong) UIColor *textColor;
@end

typedef void (^CTSVisualSearchCompletion)(CTSVisualSearchResult * _Nullable result, NSError * _Nullable error);
typedef void (^CTSImageLoadCompletion)(UIImage * _Nullable image);
typedef void (^CTSTextBlocksCompletion)(NSArray<CTSTextBlock *> *blocks);
typedef void (^CTSLinesTranslateCompletion)(NSArray<NSString *> * _Nullable translatedLines, NSString * _Nullable detectedLangCode, NSError * _Nullable error);
typedef void (^CTSOverviewCompletion)(NSString * _Nullable title, NSString * _Nullable summary);

@interface CTSLensUploader : NSObject

+ (nullable UIImage *)captureScreenImage;
+ (nullable UIImage *)cropImage:(UIImage *)image toRect:(CGRect)rect inViewBounds:(CGRect)bounds;
+ (void)searchVisualMatchesForImage:(UIImage *)image completion:(CTSVisualSearchCompletion)completion;
+ (void)generateAIOverviewForResult:(nullable CTSVisualSearchResult *)result
                            ocrText:(nullable NSString *)ocrText
                       userQuestion:(nullable NSString *)userQuestion
                         completion:(CTSOverviewCompletion)completion;
+ (void)loadImageFromURL:(NSURL *)url completion:(CTSImageLoadCompletion)completion;
+ (void)recognizeTextBlocksInImage:(UIImage *)image
                        viewBounds:(CGRect)bounds
                  regionOfInterest:(CGRect)roi
                        completion:(CTSTextBlocksCompletion)completion;
+ (BOOL)textNeedsTranslationToRussian:(NSString *)text;
+ (void)translateLines:(NSArray<NSString *> *)lines
        targetLanguage:(NSString *)targetLang
            completion:(CTSLinesTranslateCompletion)completion;
+ (NSString *)russianNameForLanguageCode:(nullable NSString *)code;
+ (void)openURLFromSpringBoard:(NSURL *)url;
+ (NSString *)percentEncodeQueryValue:(NSString *)value;

@end

NS_ASSUME_NONNULL_END

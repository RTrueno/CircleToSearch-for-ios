#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^CTSLensUploadCompletion)(NSURL * _Nullable resultURL, NSString * _Nullable htmlBody, NSError * _Nullable error);
typedef void (^CTSTextOCRCompletion)(NSString * _Nullable text);

@interface CTSLensUploader : NSObject

+ (nullable UIImage *)captureScreenImage;
+ (nullable UIImage *)cropImage:(UIImage *)image toRect:(CGRect)rect inViewBounds:(CGRect)bounds;
+ (void)uploadImage:(UIImage *)image completion:(CTSLensUploadCompletion)completion;
+ (void)recognizeTextInImage:(UIImage *)image completion:(CTSTextOCRCompletion)completion;

@end

NS_ASSUME_NONNULL_END

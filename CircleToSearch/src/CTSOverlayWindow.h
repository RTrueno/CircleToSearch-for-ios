#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface CTSOverlayManager : NSObject

+ (instancetype)sharedManager;
- (BOOL)isPresented;
- (void)presentInScene:(nullable UIWindowScene *)scene;
- (void)dismiss;

@end

NS_ASSUME_NONNULL_END

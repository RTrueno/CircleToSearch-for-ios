#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "CTSOverlayWindow.h"

static UIWindowScene *CTSActiveWindowScene(void) {
    UIWindowScene *fallback = nil;
    NSSet<UIScene *> *scenes = [UIApplication sharedApplication].connectedScenes;
    for (UIScene *scene in scenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        if (!fallback) {
            fallback = windowScene;
        }
        if (windowScene.activationState == UISceneActivationStateForegroundActive) {
            return windowScene;
        }
    }
    return fallback;
}

static BOOL CTSIsDeviceLocked(void) {
    Class lockMgrClass = objc_getClass("SBLockScreenManager");
    if (!lockMgrClass) {
        return NO;
    }

    SEL sharedSel = @selector(sharedInstance);
    if (![lockMgrClass respondsToSelector:sharedSel]) {
        return NO;
    }

    id lockMgr = ((id (*)(Class, SEL))objc_msgSend)(lockMgrClass, sharedSel);
    if (!lockMgr) {
        return NO;
    }

    SEL lockedSel = @selector(isUILocked);
    if (![lockMgr respondsToSelector:lockedSel]) {
        return NO;
    }

    return ((BOOL (*)(id, SEL))objc_msgSend)(lockMgr, lockedSel);
}

@interface CTSActivatorWindow : UIWindow
@end

@implementation CTSActivatorWindow

+ (BOOL)_isSecure {
    return NO;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if ([[CTSOverlayManager sharedManager] isPresented] || CTSIsDeviceLocked()) {
        return NO;
    }

    CGFloat width = 160.0;
    CGFloat height = 24.0;
    CGRect hotZone = CGRectMake(
        (self.bounds.size.width - width) * 0.5,
        self.bounds.size.height - height,
        width,
        height
    );
    return CGRectContainsPoint(hotZone, point);
}

@end

@interface CTSActivatorController : UIViewController <UIGestureRecognizerDelegate>
@end

@implementation CTSActivatorController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleHomeBarLongPress:)];
    longPress.minimumPressDuration = 0.45;
    longPress.allowableMovement = 14.0;
    longPress.cancelsTouchesInView = NO;
    longPress.delaysTouchesBegan = NO;
    longPress.delegate = self;
    [self.view addGestureRecognizer:longPress];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (void)handleHomeBarLongPress:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }
    if ([[CTSOverlayManager sharedManager] isPresented] || CTSIsDeviceLocked()) {
        return;
    }
    [[CTSOverlayManager sharedManager] presentInScene:CTSActiveWindowScene()];
}

@end

static CTSActivatorWindow *gActivatorWindow = nil;

static void CTSInstallActivatorWindow(void) {
    if (gActivatorWindow) {
        return;
    }

    UIWindowScene *scene = CTSActiveWindowScene();
    if (scene) {
        gActivatorWindow = [[CTSActivatorWindow alloc] initWithWindowScene:scene];
    } else {
        gActivatorWindow = [[CTSActivatorWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }

    gActivatorWindow.frame = [UIScreen mainScreen].bounds;
    gActivatorWindow.windowLevel = UIWindowLevelAlert + 50.0;
    gActivatorWindow.backgroundColor = [UIColor clearColor];
    gActivatorWindow.rootViewController = [CTSActivatorController new];
    gActivatorWindow.hidden = NO;
}

%hook SpringBoard

- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        CTSInstallActivatorWindow();
    });
}

%end

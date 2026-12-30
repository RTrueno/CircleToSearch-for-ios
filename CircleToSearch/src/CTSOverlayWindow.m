#import "CTSOverlayWindow.h"
#import "CTSLensUploader.h"
#import <QuartzCore/QuartzCore.h>
#import <WebKit/WebKit.h>

typedef NS_ENUM(NSInteger, CTSCornerHandle) {
    CTSCornerHandleNone = 0,
    CTSCornerHandleTopLeft,
    CTSCornerHandleTopRight,
    CTSCornerHandleBottomLeft,
    CTSCornerHandleBottomRight
};

#pragma mark - Selection View (Freehand Circle + Adjustable Android Crop Box)

@protocol CTSSelectionViewDelegate <NSObject>
- (void)selectionViewDidBeginDrawing;
- (void)selectionViewDidSelectRect:(CGRect)rect;
@end

@interface CTSSelectionView : UIView
@property (nonatomic, weak, nullable) id<CTSSelectionViewDelegate> delegate;
@property (nonatomic, assign, readonly) CGRect selectionRect;
@property (nonatomic, assign, readonly) BOOL hasSelection;
- (void)clearSelection;
@end

@implementation CTSSelectionView {
    CAShapeLayer *_dimLayer;
    CAShapeLayer *_strokeLayer;
    CAShapeLayer *_handlesLayer;
    UIBezierPath *_freehandPath;
    CGPoint _lastPoint;
    CGRect _selectionRect;
    BOOL _hasSelection;
    CTSCornerHandle _activeHandle;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.multipleTouchEnabled = NO;

        _dimLayer = [CAShapeLayer layer];
        _dimLayer.fillRule = kCAFillRuleEvenOdd;
        _dimLayer.fillColor = [[UIColor blackColor] colorWithAlphaComponent:0.32].CGColor;
        [self.layer addSublayer:_dimLayer];

        _strokeLayer = [CAShapeLayer layer];
        _strokeLayer.fillColor = [UIColor clearColor].CGColor;
        _strokeLayer.strokeColor = [UIColor whiteColor].CGColor;
        _strokeLayer.lineWidth = 4.5;
        _strokeLayer.lineCap = kCALineCapRound;
        _strokeLayer.lineJoin = kCALineJoinRound;
        _strokeLayer.shadowColor = [UIColor colorWithRed:0.26 green:0.52 blue:0.96 alpha:1.0].CGColor;
        _strokeLayer.shadowOpacity = 0.95;
        _strokeLayer.shadowRadius = 7.0;
        _strokeLayer.shadowOffset = CGSizeZero;
        [self.layer addSublayer:_strokeLayer];

        _handlesLayer = [CAShapeLayer layer];
        _handlesLayer.fillColor = [UIColor clearColor].CGColor;
        _handlesLayer.strokeColor = [UIColor whiteColor].CGColor;
        _handlesLayer.lineWidth = 4.0;
        _handlesLayer.lineCap = kCALineCapRound;
        _handlesLayer.lineJoin = kCALineJoinRound;
        _handlesLayer.shadowColor = [UIColor blackColor].CGColor;
        _handlesLayer.shadowOpacity = 0.55;
        _handlesLayer.shadowRadius = 3.0;
        _handlesLayer.shadowOffset = CGSizeMake(0, 1);
        [self.layer addSublayer:_handlesLayer];

        [self updateMaskAndHandles];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _dimLayer.frame = self.bounds;
    _strokeLayer.frame = self.bounds;
    _handlesLayer.frame = self.bounds;
    [self updateMaskAndHandles];
}

- (void)clearSelection {
    _hasSelection = NO;
    _selectionRect = CGRectZero;
    _freehandPath = nil;
    _strokeLayer.path = NULL;
    [self updateMaskAndHandles];
}

- (CTSCornerHandle)hitTestHandleAtPoint:(CGPoint)pt {
    if (!_hasSelection) return CTSCornerHandleNone;
    CGFloat hitRadius = 30.0;
    CGPoint tl = CGPointMake(CGRectGetMinX(_selectionRect), CGRectGetMinY(_selectionRect));
    CGPoint tr = CGPointMake(CGRectGetMaxX(_selectionRect), CGRectGetMinY(_selectionRect));
    CGPoint bl = CGPointMake(CGRectGetMinX(_selectionRect), CGRectGetMaxY(_selectionRect));
    CGPoint br = CGPointMake(CGRectGetMaxX(_selectionRect), CGRectGetMaxY(_selectionRect));

    if (hypot(pt.x - tl.x, pt.y - tl.y) <= hitRadius) return CTSCornerHandleTopLeft;
    if (hypot(pt.x - tr.x, pt.y - tr.y) <= hitRadius) return CTSCornerHandleTopRight;
    if (hypot(pt.x - bl.x, pt.y - bl.y) <= hitRadius) return CTSCornerHandleBottomLeft;
    if (hypot(pt.x - br.x, pt.y - br.y) <= hitRadius) return CTSCornerHandleBottomRight;
    return CTSCornerHandleNone;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint pt = [touch locationInView:self];

    _activeHandle = [self hitTestHandleAtPoint:pt];
    if (_activeHandle != CTSCornerHandleNone) {
        return;
    }

    _hasSelection = NO;
    _handlesLayer.path = NULL;
    _dimLayer.fillColor = [[UIColor blackColor] colorWithAlphaComponent:0.28].CGColor;
    [self updateMaskAndHandles];

    _freehandPath = [UIBezierPath bezierPath];
    [_freehandPath moveToPoint:pt];
    _lastPoint = pt;
    [_strokeLayer removeAnimationForKey:@"ctsFadeStroke"];
    _strokeLayer.opacity = 1.0;
    _strokeLayer.path = _freehandPath.CGPath;

    [self.delegate selectionViewDidBeginDrawing];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint pt = [touch locationInView:self];

    if (_activeHandle != CTSCornerHandleNone) {
        CGRect r = _selectionRect;
        CGFloat minSize = 48.0;
        CGFloat pad = 6.0;
        pt.x = MAX(pad, MIN(self.bounds.size.width - pad, pt.x));
        pt.y = MAX(pad, MIN(self.bounds.size.height - pad, pt.y));

        switch (_activeHandle) {
            case CTSCornerHandleTopLeft: {
                CGFloat newX = MIN(pt.x, CGRectGetMaxX(r) - minSize);
                CGFloat newY = MIN(pt.y, CGRectGetMaxY(r) - minSize);
                r = CGRectMake(newX, newY, CGRectGetMaxX(r) - newX, CGRectGetMaxY(r) - newY);
                break;
            }
            case CTSCornerHandleTopRight: {
                CGFloat newMaxX = MAX(pt.x, CGRectGetMinX(r) + minSize);
                CGFloat newY = MIN(pt.y, CGRectGetMaxY(r) - minSize);
                r = CGRectMake(CGRectGetMinX(r), newY, newMaxX - CGRectGetMinX(r), CGRectGetMaxY(r) - newY);
                break;
            }
            case CTSCornerHandleBottomLeft: {
                CGFloat newX = MIN(pt.x, CGRectGetMaxX(r) - minSize);
                CGFloat newMaxY = MAX(pt.y, CGRectGetMinY(r) + minSize);
                r = CGRectMake(newX, CGRectGetMinY(r), CGRectGetMaxX(r) - newX, newMaxY - CGRectGetMinY(r));
                break;
            }
            case CTSCornerHandleBottomRight: {
                CGFloat newMaxX = MAX(pt.x, CGRectGetMinX(r) + minSize);
                CGFloat newMaxY = MAX(pt.y, CGRectGetMinY(r) + minSize);
                r = CGRectMake(CGRectGetMinX(r), CGRectGetMinY(r), newMaxX - CGRectGetMinX(r), newMaxY - CGRectGetMinY(r));
                break;
            }
            default:
                break;
        }
        _selectionRect = r;
        [self updateMaskAndHandles];
        return;
    }

    if (!_freehandPath) return;
    CGPoint mid = CGPointMake((_lastPoint.x + pt.x) * 0.5, (_lastPoint.y + pt.y) * 0.5);
    [_freehandPath addQuadCurveToPoint:mid controlPoint:_lastPoint];
    _lastPoint = pt;
    _strokeLayer.path = _freehandPath.CGPath;
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_activeHandle != CTSCornerHandleNone) {
        _activeHandle = CTSCornerHandleNone;
        [self.delegate selectionViewDidSelectRect:_selectionRect];
        return;
    }

    if (!_freehandPath) return;
    CGRect bbox = CGPathGetPathBoundingBox(_freehandPath.CGPath);

    // Tap-to-select: expand tiny taps into a smart 130x130 target box
    if (CGRectIsEmpty(bbox) || (bbox.size.width < 28.0 && bbox.size.height < 28.0)) {
        CGPoint center = _lastPoint;
        bbox = CGRectMake(center.x - 65.0, center.y - 65.0, 130.0, 130.0);
    } else {
        bbox = CGRectInset(bbox, -8.0, -8.0);
    }

    CGRect safeBounds = CGRectInset(self.bounds, 6.0, 6.0);
    bbox = CGRectIntersection(bbox, safeBounds);
    if (bbox.size.width < 40.0) {
        CGFloat cx = CGRectGetMidX(bbox);
        bbox.origin.x = MAX(6.0, MIN(self.bounds.size.width - 46.0, cx - 20.0));
        bbox.size.width = 40.0;
    }
    if (bbox.size.height < 40.0) {
        CGFloat cy = CGRectGetMidY(bbox);
        bbox.origin.y = MAX(6.0, MIN(self.bounds.size.height - 46.0, cy - 20.0));
        bbox.size.height = 40.0;
    }

    _selectionRect = bbox;
    _hasSelection = YES;
    _dimLayer.fillColor = [[UIColor blackColor] colorWithAlphaComponent:0.48].CGColor;

    // Fade freehand trail smoothly into the clean Android corner frame
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(1.0);
    fade.toValue = @(0.0);
    fade.duration = 0.22;
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;
    [_strokeLayer addAnimation:fade forKey:@"ctsFadeStroke"];

    [self updateMaskAndHandles];

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];

    [self.delegate selectionViewDidSelectRect:_selectionRect];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    _activeHandle = CTSCornerHandleNone;
    _freehandPath = nil;
    _strokeLayer.path = NULL;
}

- (void)updateMaskAndHandles {
    UIBezierPath *maskPath = [UIBezierPath bezierPathWithRect:self.bounds];
    if (_hasSelection && !CGRectIsEmpty(_selectionRect)) {
        CGFloat radius = MIN(18.0, MIN(_selectionRect.size.width, _selectionRect.size.height) * 0.25);
        UIBezierPath *hole = [UIBezierPath bezierPathWithRoundedRect:_selectionRect cornerRadius:radius];
        [maskPath appendPath:hole];

        // Draw Android-style 4 white rounded corner brackets
        UIBezierPath *corners = [UIBezierPath bezierPath];
        CGFloat x0 = CGRectGetMinX(_selectionRect);
        CGFloat y0 = CGRectGetMinY(_selectionRect);
        CGFloat x1 = CGRectGetMaxX(_selectionRect);
        CGFloat y1 = CGRectGetMaxY(_selectionRect);
        CGFloat arm = MIN(22.0, MIN(_selectionRect.size.width, _selectionRect.size.height) * 0.32);
        CGFloat r = MIN(14.0, arm * 0.65);

        // Top-Left
        [corners moveToPoint:CGPointMake(x0, y0 + arm)];
        [corners addLineToPoint:CGPointMake(x0, y0 + r)];
        [corners addQuadCurveToPoint:CGPointMake(x0 + r, y0) controlPoint:CGPointMake(x0, y0)];
        [corners addLineToPoint:CGPointMake(x0 + arm, y0)];

        // Top-Right
        [corners moveToPoint:CGPointMake(x1 - arm, y0)];
        [corners addLineToPoint:CGPointMake(x1 - r, y0)];
        [corners addQuadCurveToPoint:CGPointMake(x1, y0 + r) controlPoint:CGPointMake(x1, y0)];
        [corners addLineToPoint:CGPointMake(x1, y0 + arm)];

        // Bottom-Right
        [corners moveToPoint:CGPointMake(x1, y1 - arm)];
        [corners addLineToPoint:CGPointMake(x1, y1 - r)];
        [corners addQuadCurveToPoint:CGPointMake(x1 - r, y1) controlPoint:CGPointMake(x1, y1)];
        [corners addLineToPoint:CGPointMake(x1 - arm, y1)];

        // Bottom-Left
        [corners moveToPoint:CGPointMake(x0 + arm, y1)];
        [corners addLineToPoint:CGPointMake(x0 + r, y1)];
        [corners addQuadCurveToPoint:CGPointMake(x0, y1 - r) controlPoint:CGPointMake(x0, y1)];
        [corners addLineToPoint:CGPointMake(x0, y1 - arm)];

        _handlesLayer.path = corners.CGPath;
    } else {
        _handlesLayer.path = NULL;
    }
    _dimLayer.path = maskPath.CGPath;
}

@end

#pragma mark - Overlay View Controller

@interface CTSOverlayViewController : UIViewController <CTSSelectionViewDelegate, WKNavigationDelegate>
@property (nonatomic, strong) UIImage *capturedImage;
@property (nonatomic, copy) void (^onDismiss)(void);
@end

@implementation CTSOverlayViewController {
    UIImageView *_screenshotView;
    CAGradientLayer *_glowLayer;
    CAShapeLayer *_glowMaskLayer;
    CTSSelectionView *_selectionView;
    UIView *_topHintPill;
    UIButton *_closeButton;
    UIView *_bottomBar;

    // Draggable Results Bottom Sheet
    UIView *_sheetView;
    UIImageView *_sheetThumbView;
    UILabel *_sheetTitleLabel;
    WKWebView *_webView;
    UIActivityIndicatorView *_spinner;
    UILabel *_statusLabel;
    UIView *_ocrContainerView;
    UITextView *_ocrTextView;

    UIImage *_lastCroppedImage;
    NSURL *_currentResultURL;
    BOOL _sheetVisible;
    CGFloat _sheetStartTop;
    NSUInteger _requestGeneration;
}

- (BOOL)prefersStatusBarHidden {
    return NO;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return UIStatusBarStyleLightContent;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    // 1. Frozen screenshot background
    _screenshotView = [[UIImageView alloc] initWithFrame:self.view.bounds];
    _screenshotView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _screenshotView.contentMode = UIViewContentModeScaleToFill;
    _screenshotView.image = self.capturedImage;
    [self.view addSubview:_screenshotView];

    // 2. Selection & mask overlay
    _selectionView = [[CTSSelectionView alloc] initWithFrame:self.view.bounds];
    _selectionView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _selectionView.delegate = self;
    [self.view addSubview:_selectionView];

    // 3. Lightweight Google 4-color glowing border (GPU CAGradientLayer, zero particle lag)
    [self setupEdgeGlow];

    // 4. Top close button & Android hint pill
    [self setupTopControls];

    // 5. Bottom Android floating search/OCR/translate bar
    [self setupBottomBar];

    // 6. Draggable results bottom sheet
    [self setupBottomSheet];

    // Entrance animation
    self.view.alpha = 0.0;
    [UIView animateWithDuration:0.18 animations:^{
        self.view.alpha = 1.0;
    }];
}

- (void)setupEdgeGlow {
    _glowLayer = [CAGradientLayer layer];
    _glowLayer.frame = self.view.bounds;
    _glowLayer.colors = @[
        (id)[UIColor colorWithRed:0.26 green:0.52 blue:0.96 alpha:0.95].CGColor,
        (id)[UIColor colorWithRed:0.92 green:0.26 blue:0.21 alpha:0.90].CGColor,
        (id)[UIColor colorWithRed:0.98 green:0.74 blue:0.02 alpha:0.90].CGColor,
        (id)[UIColor colorWithRed:0.20 green:0.66 blue:0.33 alpha:0.95].CGColor
    ];
    _glowLayer.startPoint = CGPointMake(0.0, 0.0);
    _glowLayer.endPoint = CGPointMake(1.0, 1.0);

    _glowMaskLayer = [CAShapeLayer layer];
    _glowMaskLayer.frame = self.view.bounds;
    _glowMaskLayer.fillColor = [UIColor clearColor].CGColor;
    _glowMaskLayer.strokeColor = [UIColor whiteColor].CGColor;
    _glowMaskLayer.lineWidth = 7.0;
    _glowMaskLayer.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.view.bounds, 2.0, 2.0) cornerRadius:39.0].CGPath;
    _glowLayer.mask = _glowMaskLayer;

    [self.view.layer addSublayer:_glowLayer];

    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @(0.95);
    pulse.toValue = @(0.40);
    pulse.duration = 1.1;
    pulse.autoreverses = YES;
    pulse.repeatCount = 2;
    [_glowLayer addAnimation:pulse forKey:@"ctsGlowPulse"];
}

- (void)setupTopControls {
    CGFloat topY = 52.0;

    _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _closeButton.frame = CGRectMake(16.0, topY, 38.0, 38.0);
    _closeButton.backgroundColor = [UIColor colorWithRed:0.12 green:0.12 blue:0.14 alpha:0.86];
    _closeButton.tintColor = [UIColor whiteColor];
    _closeButton.layer.cornerRadius = 19.0;
    [_closeButton setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    [_closeButton addTarget:self action:@selector(handleDismiss) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_closeButton];

    _topHintPill = [[UIView alloc] initWithFrame:CGRectMake(66.0, topY + 2.0, self.view.bounds.size.width - 132.0, 34.0)];
    _topHintPill.backgroundColor = [UIColor colorWithRed:0.12 green:0.12 blue:0.14 alpha:0.86];
    _topHintPill.layer.cornerRadius = 17.0;
    _topHintPill.userInteractionEnabled = NO;

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectInset(_topHintPill.bounds, 10.0, 0.0)];
    hint.text = @"Обведите объект для поиска";
    hint.textColor = [UIColor whiteColor];
    hint.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.adjustsFontSizeToFitWidth = YES;
    [_topHintPill addSubview:hint];
    [self.view addSubview:_topHintPill];
}

- (UIButton *)makePillActionButtonWithTitle:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.tintColor = [UIColor whiteColor];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightMedium];
    [btn setImage:[UIImage systemImageNamed:symbol withConfiguration:cfg] forState:UIControlStateNormal];
    [btn setTitle:[NSString stringWithFormat:@" %@", title] forState:UIControlStateNormal];
    btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.11];
    btn.layer.cornerRadius = 19.0;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)setupBottomBar {
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;
    CGFloat barH = 54.0;
    CGFloat margin = 16.0;

    _bottomBar = [[UIView alloc] initWithFrame:CGRectMake(margin, h - barH - 36.0, w - margin * 2.0, barH)];
    _bottomBar.backgroundColor = [UIColor colorWithRed:0.11 green:0.11 blue:0.13 alpha:0.93];
    _bottomBar.layer.cornerRadius = 27.0;
    _bottomBar.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    _bottomBar.layer.borderWidth = 1.0;

    UIStackView *stack = [[UIStackView alloc] initWithFrame:CGRectInset(_bottomBar.bounds, 8.0, 8.0)];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.distribution = UIStackViewDistributionFillEqually;
    stack.spacing = 8.0;

    UIButton *searchBtn = [self makePillActionButtonWithTitle:@"Поиск" symbol:@"magnifyingglass" action:@selector(handleSearchFullOrSelected)];
    UIButton *ocrBtn = [self makePillActionButtonWithTitle:@"Текст" symbol:@"doc.text.viewfinder" action:@selector(handleOCRButton)];
    UIButton *translateBtn = [self makePillActionButtonWithTitle:@"Перевод" symbol:@"character.bubble" action:@selector(handleTranslateButton)];

    [stack addArrangedSubview:searchBtn];
    [stack addArrangedSubview:ocrBtn];
    [stack addArrangedSubview:translateBtn];

    [_bottomBar addSubview:stack];
    [self.view addSubview:_bottomBar];
}

- (void)setupBottomSheet {
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;

    _sheetView = [[UIView alloc] initWithFrame:CGRectMake(0.0, h, w, h * 0.90)];
    _sheetView.backgroundColor = [UIColor colorWithRed:0.10 green:0.10 blue:0.12 alpha:1.0];
    _sheetView.layer.cornerRadius = 24.0;
    _sheetView.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    _sheetView.clipsToBounds = YES;

    // Header + drag area
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, w, 58.0)];
    header.backgroundColor = [UIColor colorWithRed:0.13 green:0.13 blue:0.16 alpha:1.0];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleSheetPan:)];
    [header addGestureRecognizer:pan];

    UIView *grabber = [[UIView alloc] initWithFrame:CGRectMake((w - 38.0) * 0.5, 8.0, 38.0, 4.0)];
    grabber.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    grabber.layer.cornerRadius = 2.0;
    [header addSubview:grabber];

    _sheetThumbView = [[UIImageView alloc] initWithFrame:CGRectMake(14.0, 18.0, 32.0, 32.0)];
    _sheetThumbView.contentMode = UIViewContentModeScaleAspectFill;
    _sheetThumbView.clipsToBounds = YES;
    _sheetThumbView.layer.cornerRadius = 8.0;
    _sheetThumbView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
    _sheetThumbView.layer.borderWidth = 1.0;
    [header addSubview:_sheetThumbView];

    _sheetTitleLabel = [[UILabel alloc] initWithFrame:CGRectMake(54.0, 18.0, w - 180.0, 32.0)];
    _sheetTitleLabel.text = @"Google Объектив";
    _sheetTitleLabel.textColor = [UIColor whiteColor];
    _sheetTitleLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
    [header addSubview:_sheetTitleLabel];

    UIButton *sheetOcrBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    sheetOcrBtn.frame = CGRectMake(w - 118.0, 18.0, 32.0, 32.0);
    sheetOcrBtn.tintColor = [UIColor whiteColor];
    [sheetOcrBtn setImage:[UIImage systemImageNamed:@"doc.text.viewfinder"] forState:UIControlStateNormal];
    [sheetOcrBtn addTarget:self action:@selector(handleOCRButton) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:sheetOcrBtn];

    UIButton *safariBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    safariBtn.frame = CGRectMake(w - 80.0, 18.0, 32.0, 32.0);
    safariBtn.tintColor = [UIColor whiteColor];
    [safariBtn setImage:[UIImage systemImageNamed:@"safari"] forState:UIControlStateNormal];
    [safariBtn addTarget:self action:@selector(handleOpenInSafari) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:safariBtn];

    UIButton *collapseBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    collapseBtn.frame = CGRectMake(w - 42.0, 18.0, 32.0, 32.0);
    collapseBtn.tintColor = [UIColor whiteColor];
    [collapseBtn setImage:[UIImage systemImageNamed:@"chevron.down.circle.fill"] forState:UIControlStateNormal];
    [collapseBtn addTarget:self action:@selector(hideBottomSheet) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:collapseBtn];

    [_sheetView addSubview:header];

    // WKWebView for Google Lens / Translate results
    WKWebViewConfiguration *wkCfg = [WKWebViewConfiguration new];
    wkCfg.allowsInlineMediaPlayback = YES;
    _webView = [[WKWebView alloc] initWithFrame:CGRectMake(0.0, 58.0, w, _sheetView.bounds.size.height - 58.0) configuration:wkCfg];
    _webView.navigationDelegate = self;
    _webView.opaque = NO;
    _webView.backgroundColor = [UIColor colorWithRed:0.10 green:0.10 blue:0.12 alpha:1.0];
    _webView.customUserAgent = @"Mozilla/5.0 (iPhone; CPU iPhone OS 16_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1";
    [_sheetView addSubview:_webView];

    // Loading spinner & status
    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    _spinner.color = [UIColor whiteColor];
    _spinner.center = CGPointMake(w * 0.5, 160.0);
    _spinner.hidesWhenStopped = YES;
    [_sheetView addSubview:_spinner];

    _statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(24.0, 195.0, w - 48.0, 60.0)];
    _statusLabel.textColor = [UIColor colorWithWhite:0.82 alpha:1.0];
    _statusLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightRegular];
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    _statusLabel.numberOfLines = 3;
    _statusLabel.hidden = YES;
    [_sheetView addSubview:_statusLabel];

    // Offline Vision OCR panel (hidden by default)
    _ocrContainerView = [[UIView alloc] initWithFrame:_webView.frame];
    _ocrContainerView.backgroundColor = [UIColor colorWithRed:0.10 green:0.10 blue:0.12 alpha:1.0];
    _ocrContainerView.hidden = YES;

    _ocrTextView = [[UITextView alloc] initWithFrame:CGRectMake(16.0, 14.0, w - 32.0, 220.0)];
    _ocrTextView.backgroundColor = [UIColor colorWithRed:0.16 green:0.16 blue:0.19 alpha:1.0];
    _ocrTextView.textColor = [UIColor whiteColor];
    _ocrTextView.font = [UIFont systemFontOfSize:16.0];
    _ocrTextView.editable = NO;
    _ocrTextView.selectable = YES;
    _ocrTextView.layer.cornerRadius = 14.0;
    _ocrTextView.textContainerInset = UIEdgeInsetsMake(12.0, 12.0, 12.0, 12.0);
    [_ocrContainerView addSubview:_ocrTextView];

    UIButton *copyBtn = [self makePillActionButtonWithTitle:@"Копировать" symbol:@"doc.on.doc" action:@selector(handleCopyOCR)];
    copyBtn.frame = CGRectMake(16.0, 248.0, (w - 42.0) * 0.5, 42.0);
    copyBtn.backgroundColor = [UIColor colorWithRed:0.26 green:0.52 blue:0.96 alpha:1.0];
    [_ocrContainerView addSubview:copyBtn];

    UIButton *trBtn = [self makePillActionButtonWithTitle:@"Перевести" symbol:@"character.bubble" action:@selector(handleTranslateOCR)];
    trBtn.frame = CGRectMake(26.0 + (w - 42.0) * 0.5, 248.0, (w - 42.0) * 0.5, 42.0);
    [_ocrContainerView addSubview:trBtn];

    [_sheetView addSubview:_ocrContainerView];
    [self.view addSubview:_sheetView];
}

#pragma mark - Sheet Animations & Gestures

- (void)showBottomSheetHalf {
    _sheetVisible = YES;
    CGFloat h = self.view.bounds.size.height;
    [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.4 options:UIViewAnimationOptionCurveEaseOut animations:^{
        CGRect f = self->_sheetView.frame;
        f.origin.y = h * 0.45;
        self->_sheetView.frame = f;
        self->_bottomBar.alpha = 0.0;
    } completion:nil];
}

- (void)hideBottomSheet {
    _sheetVisible = NO;
    CGFloat h = self.view.bounds.size.height;
    [UIView animateWithDuration:0.24 animations:^{
        CGRect f = self->_sheetView.frame;
        f.origin.y = h;
        self->_sheetView.frame = f;
        self->_bottomBar.alpha = 1.0;
    }];
}

- (void)handleSheetPan:(UIPanGestureRecognizer *)pan {
    CGFloat h = self.view.bounds.size.height;
    if (pan.state == UIGestureRecognizerStateBegan) {
        _sheetStartTop = _sheetView.frame.origin.y;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [pan translationInView:self.view];
        CGFloat minTop = h * 0.10;
        CGFloat newY = MAX(minTop, _sheetStartTop + t.y);
        CGRect f = _sheetView.frame;
        f.origin.y = newY;
        _sheetView.frame = f;
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat currentY = _sheetView.frame.origin.y;
        CGFloat velY = [pan velocityInView:self.view].y;

        if (velY > 700.0 || currentY > h * 0.72) {
            [self hideBottomSheet];
            return;
        }

        CGFloat targetY = (velY < -500.0 || currentY < h * 0.28) ? (h * 0.10) : (h * 0.45);
        [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.3 options:UIViewAnimationOptionCurveEaseOut animations:^{
            CGRect f = self->_sheetView.frame;
            f.origin.y = targetY;
            self->_sheetView.frame = f;
        } completion:nil];
    }
}

#pragma mark - CTSSelectionViewDelegate

- (void)selectionViewDidBeginDrawing {
    if (_sheetVisible) {
        [self hideBottomSheet];
    }
    if (_topHintPill.alpha > 0.0) {
        [UIView animateWithDuration:0.2 animations:^{
            self->_topHintPill.alpha = 0.0;
            self->_glowLayer.opacity = 0.22;
        }];
    }
}

- (void)selectionViewDidSelectRect:(CGRect)rect {
    UIImage *cropped = [CTSLensUploader cropImage:self.capturedImage toRect:rect inViewBounds:self.view.bounds];
    if (!cropped) return;
    _lastCroppedImage = cropped;
    [self performLensSearchWithImage:cropped];
}

#pragma mark - Search, OCR & Translate Actions

- (UIImage *)activeTargetImage {
    if (_lastCroppedImage) return _lastCroppedImage;
    if (_selectionView.hasSelection) {
        UIImage *cropped = [CTSLensUploader cropImage:self.capturedImage toRect:_selectionView.selectionRect inViewBounds:self.view.bounds];
        if (cropped) return cropped;
    }
    return self.capturedImage;
}

- (void)performLensSearchWithImage:(UIImage *)image {
    _requestGeneration++;
    NSUInteger gen = _requestGeneration;

    _ocrContainerView.hidden = YES;
    _webView.hidden = NO;
    _sheetThumbView.image = image;
    _sheetTitleLabel.text = @"Google Объектив";
    _statusLabel.text = @"Поиск в Google Объектив...";
    _statusLabel.hidden = NO;
    [_spinner startAnimating];
    [self showBottomSheetHalf];

    __weak typeof(self) weakSelf = self;
    [CTSLensUploader uploadImage:image completion:^(NSURL * _Nullable resultURL, NSString * _Nullable htmlBody, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_requestGeneration != gen) return;

        if (error && !resultURL && htmlBody.length == 0) {
            [strongSelf->_spinner stopAnimating];
            strongSelf->_statusLabel.text = @"Не удалось подключиться к Google Lens.\nПроверьте интернет/VPN или нажмите «Текст».";
            strongSelf->_statusLabel.hidden = NO;
            return;
        }

        strongSelf->_currentResultURL = resultURL;
        if (htmlBody.length > 0 && resultURL) {
            [strongSelf->_webView loadHTMLString:htmlBody baseURL:resultURL];
        } else if (resultURL) {
            NSURLRequest *req = [NSURLRequest requestWithURL:resultURL];
            [strongSelf->_webView loadRequest:req];
        } else {
            [strongSelf->_spinner stopAnimating];
            strongSelf->_statusLabel.text = @"Google не вернул ссылку. Попробуйте ещё раз.";
            strongSelf->_statusLabel.hidden = NO;
        }
    }];
}

- (void)handleSearchFullOrSelected {
    UIImage *target = [self activeTargetImage];
    if (target) {
        [self performLensSearchWithImage:target];
    }
}

- (void)handleOCRButton {
    UIImage *target = [self activeTargetImage];
    if (!target) return;

    _requestGeneration++;
    NSUInteger gen = _requestGeneration;

    _sheetThumbView.image = target;
    _sheetTitleLabel.text = @"Распознанный текст";
    _webView.hidden = YES;
    _ocrContainerView.hidden = NO;
    _ocrTextView.text = @"Распознаю текст...";
    [_spinner startAnimating];
    _statusLabel.hidden = YES;
    [self showBottomSheetHalf];

    __weak typeof(self) weakSelf = self;
    [CTSLensUploader recognizeTextInImage:target completion:^(NSString * _Nullable text) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_requestGeneration != gen) return;
        [strongSelf->_spinner stopAnimating];
        if (text.length > 0) {
            strongSelf->_ocrTextView.text = text;
        } else {
            strongSelf->_ocrTextView.text = @"Текст на выбранной области не найден.";
        }
    }];
}

- (void)handleTranslateButton {
    UIImage *target = [self activeTargetImage];
    if (!target) return;

    _requestGeneration++;
    NSUInteger gen = _requestGeneration;

    _sheetThumbView.image = target;
    _sheetTitleLabel.text = @"Google Переводчик";
    _ocrContainerView.hidden = YES;
    _webView.hidden = NO;
    _statusLabel.text = @"Распознаю и перевожу текст...";
    _statusLabel.hidden = NO;
    [_spinner startAnimating];
    [self showBottomSheetHalf];

    __weak typeof(self) weakSelf = self;
    [CTSLensUploader recognizeTextInImage:target completion:^(NSString * _Nullable text) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_requestGeneration != gen) return;

        if (text.length == 0) {
            [strongSelf->_spinner stopAnimating];
            strongSelf->_statusLabel.text = @"Текст для перевода не найден.\nОбведите нужную фразу поточнее.";
            strongSelf->_statusLabel.hidden = NO;
            return;
        }
        [strongSelf openGoogleTranslateForText:text];
    }];
}

- (void)openGoogleTranslateForText:(NSString *)text {
    NSString *trimmed = text.length > 1500 ? [text substringToIndex:1500] : text;
    NSString *encoded = [trimmed stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    NSString *urlStr = [NSString stringWithFormat:@"https://translate.google.com/?sl=auto&tl=ru&text=%@&op=translate", encoded ?: @""];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return;

    _ocrContainerView.hidden = YES;
    _webView.hidden = NO;
    _sheetTitleLabel.text = @"Google Переводчик";
    _currentResultURL = url;
    [_webView loadRequest:[NSURLRequest requestWithURL:url]];
}

- (void)handleCopyOCR {
    if (_ocrTextView.text.length > 0) {
        [UIPasteboard generalPasteboard].string = _ocrTextView.text;
        UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [haptic impactOccurred];
        _sheetTitleLabel.text = @"Скопировано!";
    }
}

- (void)handleTranslateOCR {
    if (_ocrTextView.text.length > 0) {
        [self openGoogleTranslateForText:_ocrTextView.text];
    }
}

- (void)handleOpenInSafari {
    NSURL *url = _webView.URL ?: _currentResultURL;
    if (!url) return;
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
    [self handleDismiss];
}

- (void)handleDismiss {
    [_webView stopLoading];
    _webView.navigationDelegate = nil;
    [UIView animateWithDuration:0.16 animations:^{
        self.view.alpha = 0.0;
    } completion:^(BOOL finished) {
        if (self.onDismiss) {
            self.onDismiss();
        }
    }];
}

#pragma mark - WKNavigationDelegate

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    [_spinner stopAnimating];
    _statusLabel.hidden = YES;
    _currentResultURL = webView.URL ?: _currentResultURL;
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [_spinner stopAnimating];
    if (error.code == NSURLErrorCancelled) return;
    _statusLabel.text = @"Ошибка загрузки страницы.";
    _statusLabel.hidden = NO;
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [_spinner stopAnimating];
    if (error.code == NSURLErrorCancelled) return;
    _statusLabel.text = @"Нет соединения с Google.\nПроверьте интернет или VPN.";
    _statusLabel.hidden = NO;
}

@end

#pragma mark - Overlay Window & Singleton Manager

@interface CTSOverlayWindow : UIWindow
@end

@implementation CTSOverlayWindow
+ (BOOL)_isSecure {
    return NO;
}
@end

@implementation CTSOverlayManager {
    CTSOverlayWindow *_overlayWindow;
}

+ (instancetype)sharedManager {
    static CTSOverlayManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [CTSOverlayManager new];
    });
    return instance;
}

- (BOOL)isPresented {
    return _overlayWindow != nil;
}

- (void)presentInScene:(nullable UIWindowScene *)scene {
    if (_overlayWindow) return;

    UIImage *screenImage = [CTSLensUploader captureScreenImage];
    if (!screenImage) return;

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];

    CTSOverlayViewController *vc = [CTSOverlayViewController new];
    vc.capturedImage = screenImage;
    __weak typeof(self) weakSelf = self;
    vc.onDismiss = ^{
        [weakSelf dismiss];
    };

    if (scene) {
        _overlayWindow = [[CTSOverlayWindow alloc] initWithWindowScene:scene];
    } else {
        _overlayWindow = [[CTSOverlayWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    }

    _overlayWindow.frame = [UIScreen mainScreen].bounds;
    _overlayWindow.windowLevel = UIWindowLevelAlert + 500.0;
    _overlayWindow.backgroundColor = [UIColor clearColor];
    _overlayWindow.rootViewController = vc;
    [_overlayWindow makeKeyAndVisible];
}

- (void)dismiss {
    if (!_overlayWindow) return;
    _overlayWindow.hidden = YES;
    _overlayWindow.rootViewController = nil;
    _overlayWindow = nil;
}

@end

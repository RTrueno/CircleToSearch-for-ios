#import "CTSOverlayWindow.h"
#import "CTSLensUploader.h"
#import <QuartzCore/QuartzCore.h>

typedef NS_ENUM(NSInteger, CTSCornerHandle) {
    CTSCornerHandleNone = 0,
    CTSCornerHandleTopLeft,
    CTSCornerHandleTopRight,
    CTSCornerHandleBottomLeft,
    CTSCornerHandleBottomRight
};

typedef NS_ENUM(NSInteger, CTSSheetTab) {
    CTSSheetTabAll = 0,
    CTSSheetTabExact,
    CTSSheetTabText
};

static UIColor *CTSGoogleBlue(void) { return [UIColor colorWithRed:0.26 green:0.52 blue:0.96 alpha:1.0]; }
static UIColor *CTSGoogleRed(void) { return [UIColor colorWithRed:0.92 green:0.26 blue:0.21 alpha:1.0]; }
static UIColor *CTSGoogleYellow(void) { return [UIColor colorWithRed:0.98 green:0.74 blue:0.02 alpha:1.0]; }
static UIColor *CTSGoogleGreen(void) { return [UIColor colorWithRed:0.20 green:0.66 blue:0.33 alpha:1.0]; }

#pragma mark - Selection View (Freehand Circle + Adjustable Android Corner Box)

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
        _strokeLayer.shadowColor = CTSGoogleBlue().CGColor;
        _strokeLayer.shadowOpacity = 0.95;
        _strokeLayer.shadowRadius = 7.0;
        _strokeLayer.shadowOffset = CGSizeZero;
        [self.layer addSublayer:_strokeLayer];

        _handlesLayer = [CAShapeLayer layer];
        _handlesLayer.fillColor = [UIColor clearColor].CGColor;
        _handlesLayer.strokeColor = [UIColor whiteColor].CGColor;
        _handlesLayer.lineWidth = 4.2;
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
    _dimLayer.fillColor = [[UIColor blackColor] colorWithAlphaComponent:0.50].CGColor;

    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(1.0);
    fade.toValue = @(0.0);
    fade.duration = 0.20;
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

        UIBezierPath *corners = [UIBezierPath bezierPath];
        CGFloat x0 = CGRectGetMinX(_selectionRect);
        CGFloat y0 = CGRectGetMinY(_selectionRect);
        CGFloat x1 = CGRectGetMaxX(_selectionRect);
        CGFloat y1 = CGRectGetMaxY(_selectionRect);
        CGFloat arm = MIN(22.0, MIN(_selectionRect.size.width, _selectionRect.size.height) * 0.32);
        CGFloat r = MIN(14.0, arm * 0.65);

        [corners moveToPoint:CGPointMake(x0, y0 + arm)];
        [corners addLineToPoint:CGPointMake(x0, y0 + r)];
        [corners addQuadCurveToPoint:CGPointMake(x0 + r, y0) controlPoint:CGPointMake(x0, y0)];
        [corners addLineToPoint:CGPointMake(x0 + arm, y0)];

        [corners moveToPoint:CGPointMake(x1 - arm, y0)];
        [corners addLineToPoint:CGPointMake(x1 - r, y0)];
        [corners addQuadCurveToPoint:CGPointMake(x1, y0 + r) controlPoint:CGPointMake(x1, y0)];
        [corners addLineToPoint:CGPointMake(x1, y0 + arm)];

        [corners moveToPoint:CGPointMake(x1, y1 - arm)];
        [corners addLineToPoint:CGPointMake(x1, y1 - r)];
        [corners addQuadCurveToPoint:CGPointMake(x1 - r, y1) controlPoint:CGPointMake(x1, y1)];
        [corners addLineToPoint:CGPointMake(x1 - arm, y1)];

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

#pragma mark - Helper Button carrying URL / Text payload

@interface CTSActionControl : UIControl
@property (nonatomic, strong, nullable) NSURL *targetURL;
@property (nonatomic, copy, nullable) NSString *payloadText;
@end

@implementation CTSActionControl
@end

#pragma mark - Overlay View Controller (Android Visual Search Sheet + In-Place Translation)

@interface CTSOverlayViewController : UIViewController <CTSSelectionViewDelegate, UITextFieldDelegate, UIScrollViewDelegate>
@property (nonatomic, strong) UIImage *capturedImage;
@property (nonatomic, copy) void (^onDismiss)(void);
@end

@implementation CTSOverlayViewController {
    UIImageView *_screenshotView;
    UIView *_translationOverlayView;
    CTSSelectionView *_selectionView;
    CAGradientLayer *_glowLayer;
    CAShapeLayer *_glowMaskLayer;

    // Top controls
    UIButton *_closeButton;
    UILabel *_brandLabel;
    UIView *_topHintPill;

    // Default floating action bar
    UIView *_bottomBar;

    // Android Translation Pill (shown in Translate mode)
    UIView *_translationPill;
    UILabel *_detectedLangLabel;
    UIButton *_translateToggleOffButton;

    // White Android-style Visual Search Bottom Sheet
    UIView *_sheetView;
    UIImageView *_sheetThumbView;
    UITextField *_searchField;
    NSArray<UIButton *> *_tabButtons;
    UIView *_tabIndicator;
    UIScrollView *_contentScrollView;
    UIView *_contentContainerView;
    UIActivityIndicatorView *_spinner;
    UILabel *_statusLabel;

    UIImage *_lastCroppedImage;
    CTSVisualSearchResult *_searchResult;
    NSArray<CTSTextBlock *> *_lastOCRBlocks;
    NSString *_lastOCRText;
    CTSSheetTab _activeTab;
    BOOL _sheetVisible;
    BOOL _translationActive;
    BOOL _isLoadingSearch;
    BOOL _searchErrorOccurred;
    CGFloat _sheetStartTop;
    NSUInteger _requestGeneration;
    NSUInteger _translateGeneration;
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

    // 1. Frozen screenshot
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

    // 3. In-place screen translation overlay (sits over screenshot when Translate is active)
    _translationOverlayView = [[UIView alloc] initWithFrame:self.view.bounds];
    _translationOverlayView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _translationOverlayView.backgroundColor = [UIColor clearColor];
    _translationOverlayView.hidden = YES;
    [self.view addSubview:_translationOverlayView];

    // 4. Rainbow Google edge glow
    [self setupEdgeGlow];

    // 5. Top close button, Google label & hint pill
    [self setupTopControls];

    // 6. Floating bottom bar & Android translation pill
    [self setupBottomBar];
    [self setupTranslationPill];

    // 7. White Android-style visual search bottom sheet
    [self setupBottomSheet];

    self.view.alpha = 0.0;
    [UIView animateWithDuration:0.18 animations:^{
        self.view.alpha = 1.0;
    }];
}

- (void)setupEdgeGlow {
    _glowLayer = [CAGradientLayer layer];
    _glowLayer.frame = self.view.bounds;
    _glowLayer.colors = @[
        (id)CTSGoogleBlue().CGColor,
        (id)CTSGoogleRed().CGColor,
        (id)CTSGoogleYellow().CGColor,
        (id)CTSGoogleGreen().CGColor
    ];
    _glowLayer.startPoint = CGPointMake(0.0, 0.0);
    _glowLayer.endPoint = CGPointMake(1.0, 1.0);

    _glowMaskLayer = [CAShapeLayer layer];
    _glowMaskLayer.frame = self.view.bounds;
    _glowMaskLayer.fillColor = [UIColor clearColor].CGColor;
    _glowMaskLayer.strokeColor = [UIColor whiteColor].CGColor;
    _glowMaskLayer.lineWidth = 8.0;
    _glowMaskLayer.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(self.view.bounds, 2.0, 2.0) cornerRadius:39.0].CGPath;
    _glowLayer.mask = _glowMaskLayer;

    [self.view.layer addSublayer:_glowLayer];

    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @(0.95);
    pulse.toValue = @(0.45);
    pulse.duration = 1.0;
    pulse.autoreverses = YES;
    pulse.repeatCount = 2;
    [_glowLayer addAnimation:pulse forKey:@"ctsGlowPulse"];
}

- (void)setupTopControls {
    CGFloat w = self.view.bounds.size.width;
    CGFloat topY = 50.0;

    _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _closeButton.frame = CGRectMake(16.0, topY, 38.0, 38.0);
    _closeButton.backgroundColor = [UIColor colorWithRed:0.12 green:0.12 blue:0.14 alpha:0.80];
    _closeButton.tintColor = [UIColor whiteColor];
    _closeButton.layer.cornerRadius = 19.0;
    UIImageSymbolConfiguration *xCfg = [UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightSemibold];
    [_closeButton setImage:[UIImage systemImageNamed:@"xmark" withConfiguration:xCfg] forState:UIControlStateNormal];
    [_closeButton addTarget:self action:@selector(handleDismiss) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_closeButton];

    _brandLabel = [[UILabel alloc] initWithFrame:CGRectMake((w - 140.0) * 0.5, topY + 2.0, 140.0, 34.0)];
    _brandLabel.text = @"Google";
    _brandLabel.textColor = [UIColor whiteColor];
    _brandLabel.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightSemibold];
    _brandLabel.textAlignment = NSTextAlignmentCenter;
    _brandLabel.layer.shadowColor = [UIColor blackColor].CGColor;
    _brandLabel.layer.shadowOpacity = 0.55;
    _brandLabel.layer.shadowRadius = 4.0;
    _brandLabel.layer.shadowOffset = CGSizeMake(0, 1);
    [self.view addSubview:_brandLabel];

    _topHintPill = [[UIView alloc] initWithFrame:CGRectMake((w - 230.0) * 0.5, topY + 46.0, 230.0, 32.0)];
    _topHintPill.backgroundColor = [UIColor colorWithRed:0.10 green:0.10 blue:0.12 alpha:0.82];
    _topHintPill.layer.cornerRadius = 16.0;
    _topHintPill.userInteractionEnabled = NO;

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectInset(_topHintPill.bounds, 10.0, 0.0)];
    hint.text = @"Обведите объект для поиска";
    hint.textColor = [UIColor whiteColor];
    hint.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    hint.textAlignment = NSTextAlignmentCenter;
    [_topHintPill addSubview:hint];
    [self.view addSubview:_topHintPill];
}

- (UIButton *)makePillActionButtonWithTitle:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.tintColor = [UIColor whiteColor];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    btn.titleLabel.adjustsFontSizeToFitWidth = YES;
    btn.titleLabel.minimumScaleFactor = 0.8;
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:14.0 weight:UIImageSymbolWeightMedium];
    [btn setImage:[UIImage systemImageNamed:symbol withConfiguration:cfg] forState:UIControlStateNormal];
    [btn setTitle:[NSString stringWithFormat:@" %@", title] forState:UIControlStateNormal];
    btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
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
    UIButton *ocrBtn = [self makePillActionButtonWithTitle:@"Текст" symbol:@"doc.text.viewfinder" action:@selector(handleOpenTextTab)];
    UIButton *translateBtn = [self makePillActionButtonWithTitle:@"Перевод" symbol:@"character.bubble" action:@selector(handleActivateInPlaceTranslation)];

    [stack addArrangedSubview:searchBtn];
    [stack addArrangedSubview:ocrBtn];
    [stack addArrangedSubview:translateBtn];

    [_bottomBar addSubview:stack];
    [self.view addSubview:_bottomBar];
}

- (void)setupTranslationPill {
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;
    CGFloat pillW = MIN(w - 32.0, 356.0);
    CGFloat pillH = 56.0;

    _translationPill = [[UIView alloc] initWithFrame:CGRectMake((w - pillW) * 0.5, h - pillH - 36.0, pillW, pillH)];
    _translationPill.backgroundColor = [UIColor whiteColor];
    _translationPill.layer.cornerRadius = 28.0;
    _translationPill.layer.shadowColor = [UIColor blackColor].CGColor;
    _translationPill.layer.shadowOpacity = 0.25;
    _translationPill.layer.shadowRadius = 12.0;
    _translationPill.layer.shadowOffset = CGSizeMake(0, 4);
    _translationPill.hidden = YES;

    // Source language chip (left)
    UIView *srcChip = [[UIView alloc] initWithFrame:CGRectMake(8.0, 8.0, (pillW - 96.0) * 0.5, 40.0)];
    srcChip.backgroundColor = [UIColor colorWithRed:0.93 green:0.95 blue:0.99 alpha:1.0];
    srcChip.layer.cornerRadius = 20.0;
    _detectedLangLabel = [[UILabel alloc] initWithFrame:CGRectInset(srcChip.bounds, 10.0, 0.0)];
    _detectedLangLabel.text = @"определяю...";
    _detectedLangLabel.textColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
    _detectedLangLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    _detectedLangLabel.textAlignment = NSTextAlignmentCenter;
    _detectedLangLabel.adjustsFontSizeToFitWidth = YES;
    _detectedLangLabel.minimumScaleFactor = 0.75;
    [srcChip addSubview:_detectedLangLabel];
    [_translationPill addSubview:srcChip];

    // Arrow
    UILabel *arrow = [[UILabel alloc] initWithFrame:CGRectMake(CGRectGetMaxX(srcChip.frame), 8.0, 26.0, 40.0)];
    arrow.text = @"→";
    arrow.textColor = [UIColor colorWithRed:0.35 green:0.37 blue:0.42 alpha:1.0];
    arrow.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightMedium];
    arrow.textAlignment = NSTextAlignmentCenter;
    [_translationPill addSubview:arrow];

    // Target language chip (русский)
    UIView *dstChip = [[UIView alloc] initWithFrame:CGRectMake(CGRectGetMaxX(arrow.frame), 8.0, (pillW - 96.0) * 0.5, 40.0)];
    dstChip.backgroundColor = [UIColor colorWithRed:0.91 green:0.94 blue:0.99 alpha:1.0];
    dstChip.layer.cornerRadius = 20.0;
    UILabel *dstLbl = [[UILabel alloc] initWithFrame:CGRectInset(dstChip.bounds, 10.0, 0.0)];
    dstLbl.text = @"русский";
    dstLbl.textColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
    dstLbl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    dstLbl.textAlignment = NSTextAlignmentCenter;
    [dstChip addSubview:dstLbl];
    [_translationPill addSubview:dstChip];

    // Circular blue toggle-off button (文A)
    _translateToggleOffButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _translateToggleOffButton.frame = CGRectMake(pillW - 50.0, 6.0, 44.0, 44.0);
    _translateToggleOffButton.backgroundColor = [UIColor colorWithRed:0.04 green:0.34 blue:0.82 alpha:1.0];
    _translateToggleOffButton.tintColor = [UIColor whiteColor];
    _translateToggleOffButton.layer.cornerRadius = 22.0;
    UIImageSymbolConfiguration *trCfg = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightSemibold];
    [_translateToggleOffButton setImage:[UIImage systemImageNamed:@"character.bubble.fill" withConfiguration:trCfg] forState:UIControlStateNormal];
    [_translateToggleOffButton addTarget:self action:@selector(handleExitInPlaceTranslation) forControlEvents:UIControlEventTouchUpInside];
    [_translationPill addSubview:_translateToggleOffButton];

    [self.view addSubview:_translationPill];
}

- (void)setupBottomSheet {
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;

    _sheetView = [[UIView alloc] initWithFrame:CGRectMake(0.0, h, w, h * 0.88)];
    _sheetView.backgroundColor = [UIColor whiteColor];
    _sheetView.layer.cornerRadius = 26.0;
    _sheetView.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    _sheetView.clipsToBounds = YES;

    // Header (grabber + search pill + tabs) with drag gesture
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, w, 118.0)];
    header.backgroundColor = [UIColor whiteColor];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleSheetPan:)];
    [header addGestureRecognizer:pan];

    UIView *grabber = [[UIView alloc] initWithFrame:CGRectMake((w - 38.0) * 0.5, 9.0, 38.0, 4.0)];
    grabber.backgroundColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    grabber.layer.cornerRadius = 2.0;
    [header addSubview:grabber];

    // Android search pill: [ G ] [ mini thumb ] "Спросите об этом изображении"
    UIView *searchPill = [[UIView alloc] initWithFrame:CGRectMake(14.0, 22.0, w - 28.0, 46.0)];
    searchPill.backgroundColor = [UIColor colorWithRed:0.945 green:0.953 blue:0.961 alpha:1.0];
    searchPill.layer.cornerRadius = 23.0;

    UILabel *gBadge = [[UILabel alloc] initWithFrame:CGRectMake(12.0, 7.0, 26.0, 32.0)];
    gBadge.text = @"G";
    gBadge.textColor = CTSGoogleBlue();
    gBadge.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightBold];
    gBadge.textAlignment = NSTextAlignmentCenter;
    [searchPill addSubview:gBadge];

    _sheetThumbView = [[UIImageView alloc] initWithFrame:CGRectMake(42.0, 6.0, 34.0, 34.0)];
    _sheetThumbView.contentMode = UIViewContentModeScaleAspectFill;
    _sheetThumbView.clipsToBounds = YES;
    _sheetThumbView.layer.cornerRadius = 8.0;
    _sheetThumbView.backgroundColor = [UIColor colorWithWhite:0.86 alpha:1.0];
    [searchPill addSubview:_sheetThumbView];

    _searchField = [[UITextField alloc] initWithFrame:CGRectMake(86.0, 5.0, searchPill.bounds.size.width - 100.0, 36.0)];
    _searchField.placeholder = @"Спросите об этом изображении";
    _searchField.textColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
    _searchField.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    _searchField.returnKeyType = UIReturnKeySearch;
    _searchField.clearButtonMode = UITextFieldViewModeWhileEditing;
    _searchField.delegate = self;
    [searchPill addSubview:_searchField];
    [header addSubview:searchPill];

    // Tabs: Все | Точные совпадения | Текст
    NSArray<NSString *> *titles = @[@"Все", @"Точные совпадения", @"Текст"];
    NSMutableArray<UIButton *> *btns = [NSMutableArray array];
    CGFloat x = 16.0;
    CGFloat tabY = 76.0;
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSString *t = titles[i];
        CGFloat textW = [t sizeWithAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold]}].width;
        UIButton *tb = [UIButton buttonWithType:UIButtonTypeSystem];
        tb.tag = (NSInteger)i;
        tb.frame = CGRectMake(x, tabY, textW + 10.0, 36.0);
        [tb setTitle:t forState:UIControlStateNormal];
        tb.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        [tb addTarget:self action:@selector(handleTabTap:) forControlEvents:UIControlEventTouchUpInside];
        [header addSubview:tb];
        [btns addObject:tb];
        x += textW + 28.0;
    }
    _tabButtons = [btns copy];

    UIView *divider = [[UIView alloc] initWithFrame:CGRectMake(0.0, 117.0, w, 1.0)];
    divider.backgroundColor = [UIColor colorWithWhite:0.90 alpha:1.0];
    [header addSubview:divider];

    _tabIndicator = [[UIView alloc] initWithFrame:CGRectMake(16.0, 114.5, 40.0, 2.5)];
    _tabIndicator.backgroundColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
    _tabIndicator.layer.cornerRadius = 1.25;
    [header addSubview:_tabIndicator];

    [_sheetView addSubview:header];

    // Scrollable native results body
    _contentScrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(0.0, 118.0, w, _sheetView.bounds.size.height - 118.0)];
    _contentScrollView.backgroundColor = [UIColor whiteColor];
    _contentScrollView.alwaysBounceVertical = YES;
    _contentScrollView.delegate = self;
    _contentScrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    _contentContainerView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, w, 200.0)];
    _contentContainerView.backgroundColor = [UIColor whiteColor];
    [_contentScrollView addSubview:_contentContainerView];
    [_sheetView addSubview:_contentScrollView];

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.color = CTSGoogleBlue();
    _spinner.center = CGPointMake(w * 0.5, 70.0);
    _spinner.hidesWhenStopped = YES;
    [_contentScrollView addSubview:_spinner];

    _statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(24.0, 96.0, w - 48.0, 52.0)];
    _statusLabel.textColor = [UIColor colorWithRed:0.35 green:0.37 blue:0.42 alpha:1.0];
    _statusLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightRegular];
    _statusLabel.textAlignment = NSTextAlignmentCenter;
    _statusLabel.numberOfLines = 3;
    _statusLabel.hidden = YES;
    [_contentScrollView addSubview:_statusLabel];

    [self updateTabStylesAnimated:NO];
    [self.view addSubview:_sheetView];
}

#pragma mark - Sheet Animations & Tabs

- (void)showBottomSheetHalf {
    _sheetVisible = YES;
    CGFloat h = self.view.bounds.size.height;
    [UIView animateWithDuration:0.30 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.35 options:UIViewAnimationOptionCurveEaseOut animations:^{
        CGRect f = self->_sheetView.frame;
        f.origin.y = h * 0.48;
        self->_sheetView.frame = f;
        self->_bottomBar.alpha = 0.0;
        self->_translationPill.alpha = 0.0;
    } completion:nil];
}

- (void)hideBottomSheet {
    [_searchField resignFirstResponder];
    _sheetVisible = NO;
    CGFloat h = self.view.bounds.size.height;
    [UIView animateWithDuration:0.22 animations:^{
        CGRect f = self->_sheetView.frame;
        f.origin.y = h;
        self->_sheetView.frame = f;
        if (self->_translationActive) {
            self->_translationPill.alpha = 1.0;
        } else {
            self->_bottomBar.alpha = 1.0;
        }
    }];
}

- (void)handleSheetPan:(UIPanGestureRecognizer *)pan {
    CGFloat h = self.view.bounds.size.height;
    if (pan.state == UIGestureRecognizerStateBegan) {
        [_searchField resignFirstResponder];
        _sheetStartTop = _sheetView.frame.origin.y;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [pan translationInView:self.view];
        CGFloat minTop = h * 0.12;
        CGFloat newY = MAX(minTop, _sheetStartTop + t.y);
        CGRect f = _sheetView.frame;
        f.origin.y = newY;
        _sheetView.frame = f;
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        CGFloat currentY = _sheetView.frame.origin.y;
        CGFloat velY = [pan velocityInView:self.view].y;

        if (velY > 650.0 || currentY > h * 0.72) {
            [self hideBottomSheet];
            return;
        }

        CGFloat targetY = (velY < -450.0 || currentY < h * 0.30) ? (h * 0.12) : (h * 0.48);
        [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.3 options:UIViewAnimationOptionCurveEaseOut animations:^{
            CGRect f = self->_sheetView.frame;
            f.origin.y = targetY;
            self->_sheetView.frame = f;
        } completion:nil];
    }
}

- (void)handleTabTap:(UIButton *)sender {
    _activeTab = (CTSSheetTab)sender.tag;
    [self updateTabStylesAnimated:YES];
    [self renderActiveTab];
}

- (void)updateTabStylesAnimated:(BOOL)animated {
    UIButton *activeBtn = nil;
    for (UIButton *b in _tabButtons) {
        BOOL active = (b.tag == (NSInteger)_activeTab);
        [b setTitleColor:(active ? [UIColor colorWithRed:0.10 green:0.11 blue:0.14 alpha:1.0] : [UIColor colorWithRed:0.42 green:0.44 blue:0.49 alpha:1.0])
                forState:UIControlStateNormal];
        if (active) activeBtn = b;
    }
    if (!activeBtn) return;

    void (^move)(void) = ^{
        self->_tabIndicator.frame = CGRectMake(activeBtn.frame.origin.x + 2.0, 114.5, activeBtn.frame.size.width - 4.0, 2.5);
    };
    if (animated) {
        [UIView animateWithDuration:0.20 animations:move];
    } else {
        move();
    }
}

#pragma mark - CTSSelectionViewDelegate

- (void)selectionViewDidBeginDrawing {
    if (_translationActive) {
        [self handleExitInPlaceTranslation];
    }
    if (_sheetVisible) {
        [self hideBottomSheet];
    }
    if (_topHintPill.alpha > 0.0) {
        [UIView animateWithDuration:0.18 animations:^{
            self->_topHintPill.alpha = 0.0;
            self->_glowLayer.opacity = 0.25;
        }];
    }
}

- (void)selectionViewDidSelectRect:(CGRect)rect {
    UIImage *cropped = [CTSLensUploader cropImage:self.capturedImage toRect:rect inViewBounds:self.view.bounds];
    if (!cropped) return;
    _lastCroppedImage = cropped;
    _lastOCRBlocks = nil;
    _lastOCRText = nil;
    [self performVisualSearchWithImage:cropped];
}

#pragma mark - Visual Search (Native In-Sheet Results, Zero Auto-Redirect)

- (UIImage *)activeTargetImage {
    if (_lastCroppedImage) return _lastCroppedImage;
    if (_selectionView.hasSelection) {
        UIImage *cropped = [CTSLensUploader cropImage:self.capturedImage toRect:_selectionView.selectionRect inViewBounds:self.view.bounds];
        if (cropped) return cropped;
    }
    return self.capturedImage;
}

- (void)handleSearchFullOrSelected {
    if (_translationActive) {
        [self handleExitInPlaceTranslation];
    }
    UIImage *target = [self activeTargetImage];
    if (target) {
        [self performVisualSearchWithImage:target];
    }
}

- (void)performVisualSearchWithImage:(UIImage *)image {
    _requestGeneration++;
    NSUInteger gen = _requestGeneration;

    _isLoadingSearch = YES;
    _searchErrorOccurred = NO;
    _searchResult = nil;
    _sheetThumbView.image = image;
    _activeTab = CTSSheetTabAll;
    [self updateTabStylesAnimated:NO];
    [self renderActiveTab];
    [self showBottomSheetHalf];

    __weak typeof(self) weakSelf = self;

    // Parallel offline Vision OCR for the Text tab
    CGRect roi = _selectionView.hasSelection ? _selectionView.selectionRect : CGRectZero;
    [CTSLensUploader recognizeTextBlocksInImage:self.capturedImage viewBounds:self.view.bounds regionOfInterest:roi completion:^(NSArray<CTSTextBlock *> *blocks) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_requestGeneration != gen) return;
        strongSelf->_lastOCRBlocks = blocks;
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        for (CTSTextBlock *b in blocks) {
            [lines addObject:b.text];
        }
        strongSelf->_lastOCRText = lines.count > 0 ? [lines componentsJoinedByString:@"\n"] : nil;
        if (strongSelf->_activeTab == CTSSheetTabText) {
            [strongSelf renderActiveTab];
        }
    }];

    // Yandex CBIR upload + JSON result parsing (no auto Safari open!)
    [CTSLensUploader searchVisualMatchesForImage:image completion:^(CTSVisualSearchResult * _Nullable result, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_requestGeneration != gen) return;

        strongSelf->_isLoadingSearch = NO;
        if (result && !error) {
            strongSelf->_searchResult = result;
            strongSelf->_searchErrorOccurred = NO;
        } else {
            strongSelf->_searchErrorOccurred = YES;
        }
        [strongSelf renderActiveTab];
    }];
}

#pragma mark - In-Place Screen Translation (Android Screenshot #2 Style)

- (void)handleActivateInPlaceTranslation {
    if (_sheetVisible) {
        [self hideBottomSheet];
    }

    _translateGeneration++;
    NSUInteger gen = _translateGeneration;

    _translationActive = YES;
    _topHintPill.alpha = 0.0;
    _brandLabel.alpha = 1.0;

    // Clear old translated patches
    for (UIView *sub in _translationOverlayView.subviews) {
        [sub removeFromSuperview];
    }
    _translationOverlayView.hidden = NO;

    // Full vibrant rainbow edge glow like Android Translate mode
    [_glowLayer removeAnimationForKey:@"ctsGlowPulse"];
    _glowLayer.opacity = 0.95;

    _detectedLangLabel.text = @"определяю...";
    _bottomBar.alpha = 0.0;
    _translationPill.hidden = NO;
    _translationPill.alpha = 1.0;

    CGRect roi = _selectionView.hasSelection ? _selectionView.selectionRect : CGRectZero;
    __weak typeof(self) weakSelf = self;

    [CTSLensUploader recognizeTextBlocksInImage:self.capturedImage
                                     viewBounds:self.view.bounds
                               regionOfInterest:roi
                                     completion:^(NSArray<CTSTextBlock *> *blocks) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_translateGeneration != gen || !strongSelf->_translationActive) return;

        strongSelf->_lastOCRBlocks = blocks;
        if (blocks.count == 0) {
            strongSelf->_detectedLangLabel.text = @"текст не найден";
            return;
        }

        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:blocks.count];
        for (CTSTextBlock *b in blocks) {
            [lines addObject:b.text];
        }
        strongSelf->_lastOCRText = [lines componentsJoinedByString:@"\n"];

        [CTSLensUploader translateLines:lines targetLanguage:@"ru" completion:^(NSArray<NSString *> * _Nullable translatedLines, NSString * _Nullable detectedLangCode, NSError * _Nullable error) {
            __strong typeof(weakSelf) inner = weakSelf;
            if (!inner || inner->_translateGeneration != gen || !inner->_translationActive) return;

            if (error || !translatedLines) {
                inner->_detectedLangLabel.text = @"ошибка сети";
                return;
            }

            inner->_detectedLangLabel.text = [CTSLensUploader russianNameForLanguageCode:detectedLangCode];
            [inner renderTranslatedOverlaysForBlocks:blocks translatedLines:translatedLines];
        }];
    }];
}

- (void)renderTranslatedOverlaysForBlocks:(NSArray<CTSTextBlock *> *)blocks translatedLines:(NSArray<NSString *> *)translatedLines {
    for (UIView *sub in _translationOverlayView.subviews) {
        [sub removeFromSuperview];
    }

    NSUInteger count = MIN(blocks.count, translatedLines.count);
    for (NSUInteger i = 0; i < count; i++) {
        CTSTextBlock *block = blocks[i];
        NSString *tr = translatedLines[i];
        if (tr.length == 0) continue;

        CGRect f = CGRectInset(block.viewFrame, -3.0, -2.0);
        // Clamp within screen bounds
        f = CGRectIntersection(f, CGRectInset(self.view.bounds, 2.0, 2.0));
        if (CGRectIsEmpty(f)) continue;

        CTSActionControl *patch = [[CTSActionControl alloc] initWithFrame:f];
        patch.backgroundColor = block.backgroundColor;
        patch.layer.cornerRadius = 3.5;
        patch.payloadText = tr;
        [patch addTarget:self action:@selector(handleCopyPayloadControl:) forControlEvents:UIControlEventTouchUpInside];

        CGFloat baseFontSize = MAX(9.5, MIN(22.0, block.viewFrame.size.height * 0.72));
        UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectInset(patch.bounds, 2.0, 1.0)];
        lbl.text = tr;
        lbl.textColor = block.textColor;
        lbl.font = [UIFont systemFontOfSize:baseFontSize weight:UIFontWeightMedium];
        lbl.numberOfLines = 0;
        lbl.adjustsFontSizeToFitWidth = YES;
        lbl.minimumScaleFactor = 0.40;
        lbl.lineBreakMode = NSLineBreakByWordWrapping;
        lbl.userInteractionEnabled = NO;
        [patch addSubview:lbl];

        patch.alpha = 0.0;
        [_translationOverlayView addSubview:patch];
        [UIView animateWithDuration:0.20 delay:MIN(0.25, i * 0.015) options:0 animations:^{
            patch.alpha = 1.0;
        } completion:nil];
    }
}

- (void)handleExitInPlaceTranslation {
    _translateGeneration++;
    _translationActive = NO;
    _translationOverlayView.hidden = YES;
    for (UIView *sub in _translationOverlayView.subviews) {
        [sub removeFromSuperview];
    }
    _translationPill.hidden = YES;
    _bottomBar.alpha = 1.0;
    _glowLayer.opacity = 0.30;
}

- (void)handleOpenTextTab {
    if (_translationActive) {
        [self handleExitInPlaceTranslation];
    }
    UIImage *target = [self activeTargetImage];
    if (!target) return;

    _sheetThumbView.image = target;
    _activeTab = CTSSheetTabText;
    [self updateTabStylesAnimated:NO];
    [self showBottomSheetHalf];

    if (_lastOCRText.length == 0) {
        _requestGeneration++;
        NSUInteger gen = _requestGeneration;
        _isLoadingSearch = YES;
        [self renderActiveTab];

        CGRect roi = _selectionView.hasSelection ? _selectionView.selectionRect : CGRectZero;
        __weak typeof(self) weakSelf = self;
        [CTSLensUploader recognizeTextBlocksInImage:self.capturedImage viewBounds:self.view.bounds regionOfInterest:roi completion:^(NSArray<CTSTextBlock *> *blocks) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf->_requestGeneration != gen) return;
            strongSelf->_isLoadingSearch = NO;
            strongSelf->_lastOCRBlocks = blocks;
            NSMutableArray<NSString *> *lines = [NSMutableArray array];
            for (CTSTextBlock *b in blocks) {
                [lines addObject:b.text];
            }
            strongSelf->_lastOCRText = lines.count > 0 ? [lines componentsJoinedByString:@"\n"] : nil;
            [strongSelf renderActiveTab];
        }];
    } else {
        [self renderActiveTab];
    }
}

#pragma mark - Native Sheet Rendering

- (void)clearContentContainer {
    for (UIView *sub in _contentContainerView.subviews) {
        [sub removeFromSuperview];
    }
}

- (void)renderActiveTab {
    [self clearContentContainer];
    CGFloat w = self.view.bounds.size.width;
    _statusLabel.hidden = YES;
    [_spinner stopAnimating];

    if (_activeTab == CTSSheetTabText) {
        [self renderTextTabWithWidth:w];
        return;
    }

    if (_isLoadingSearch) {
        [_spinner startAnimating];
        _statusLabel.text = @"Поиск визуальных совпадений...";
        _statusLabel.hidden = NO;
        _contentContainerView.frame = CGRectMake(0, 0, w, 160.0);
        _contentScrollView.contentSize = CGSizeMake(w, 200.0);
        return;
    }

    if (_searchErrorOccurred || !_searchResult) {
        _statusLabel.text = @"Не удалось загрузить совпадения.\nПроверьте интернет и попробуйте ещё раз.";
        _statusLabel.hidden = NO;
        UIButton *retryBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        retryBtn.frame = CGRectMake((w - 180.0) * 0.5, 160.0, 180.0, 42.0);
        retryBtn.backgroundColor = CTSGoogleBlue();
        [retryBtn setTitle:@"Повторить поиск" forState:UIControlStateNormal];
        [retryBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        retryBtn.titleLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightSemibold];
        retryBtn.layer.cornerRadius = 21.0;
        [retryBtn addTarget:self action:@selector(handleSearchFullOrSelected) forControlEvents:UIControlEventTouchUpInside];
        [_contentContainerView addSubview:retryBtn];
        _contentContainerView.frame = CGRectMake(0, 0, w, 240.0);
        _contentScrollView.contentSize = CGSizeMake(w, 260.0);
        return;
    }

    if (_activeTab == CTSSheetTabExact) {
        [self renderExactSitesTabWithWidth:w];
    } else {
        [self renderAllMatchesTabWithWidth:w];
    }
}

- (void)renderAllMatchesTabWithWidth:(CGFloat)w {
    CGFloat y = 14.0;

    // Tag chips horizontal strip
    if (_searchResult.tags.count > 0) {
        UIScrollView *tagScroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, y, w, 38.0)];
        tagScroll.showsHorizontalScrollIndicator = NO;
        CGFloat tx = 14.0;
        for (NSString *tag in _searchResult.tags) {
            CGFloat tw = [tag sizeWithAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium]}].width + 26.0;
            CTSActionControl *chip = [[CTSActionControl alloc] initWithFrame:CGRectMake(tx, 2.0, tw, 34.0)];
            chip.backgroundColor = [UIColor colorWithRed:0.945 green:0.953 blue:0.961 alpha:1.0];
            chip.layer.cornerRadius = 17.0;
            NSString *q = [CTSLensUploader percentEncodeQueryValue:tag];
            chip.targetURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://www.google.com/search?q=%@", q]];
            [chip addTarget:self action:@selector(handleOpenActionURL:) forControlEvents:UIControlEventTouchUpInside];

            UILabel *lbl = [[UILabel alloc] initWithFrame:chip.bounds];
            lbl.text = tag;
            lbl.textColor = [UIColor colorWithRed:0.14 green:0.15 blue:0.18 alpha:1.0];
            lbl.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
            lbl.textAlignment = NSTextAlignmentCenter;
            lbl.userInteractionEnabled = NO;
            [chip addSubview:lbl];

            [tagScroll addSubview:chip];
            tx += tw + 8.0;
        }
        tagScroll.contentSize = CGSizeMake(tx + 6.0, 38.0);
        [_contentContainerView addSubview:tagScroll];
        y += 50.0;
    }

    // 2-column visual match grid
    NSArray<CTSVisualMatch *> *cards = _searchResult.similarMatches.count > 0 ? _searchResult.similarMatches : _searchResult.siteMatches;
    if (cards.count > 0) {
        UILabel *secLbl = [[UILabel alloc] initWithFrame:CGRectMake(14.0, y, w - 28.0, 22.0)];
        secLbl.text = @"Визуальные совпадения";
        secLbl.textColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
        secLbl.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
        [_contentContainerView addSubview:secLbl];
        y += 30.0;

        CGFloat gap = 10.0;
        CGFloat cardW = (w - 28.0 - gap) * 0.5;
        CGFloat imgH = 132.0;
        CGFloat cardH = imgH + 58.0;

        for (NSUInteger i = 0; i < cards.count; i++) {
            CTSVisualMatch *m = cards[i];
            NSUInteger col = i % 2;
            NSUInteger row = i / 2;
            CGFloat cx = 14.0 + col * (cardW + gap);
            CGFloat cy = y + row * (cardH + gap);

            CTSActionControl *card = [[CTSActionControl alloc] initWithFrame:CGRectMake(cx, cy, cardW, cardH)];
            card.backgroundColor = [UIColor colorWithRed:0.975 green:0.977 blue:0.982 alpha:1.0];
            card.layer.cornerRadius = 14.0;
            card.layer.borderColor = [UIColor colorWithWhite:0.90 alpha:1.0].CGColor;
            card.layer.borderWidth = 1.0;
            card.clipsToBounds = YES;
            card.targetURL = m.pageURL;
            [card addTarget:self action:@selector(handleOpenActionURL:) forControlEvents:UIControlEventTouchUpInside];

            UIImageView *thumb = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, cardW, imgH)];
            thumb.contentMode = UIViewContentModeScaleAspectFill;
            thumb.clipsToBounds = YES;
            thumb.backgroundColor = [UIColor colorWithWhite:0.91 alpha:1.0];
            thumb.userInteractionEnabled = NO;
            [card addSubview:thumb];

            if (m.thumbnailURL) {
                __weak UIImageView *weakThumb = thumb;
                [CTSLensUploader loadImageFromURL:m.thumbnailURL completion:^(UIImage * _Nullable image) {
                    UIImageView *strongThumb = weakThumb;
                    if (strongThumb && image) {
                        strongThumb.image = image;
                    }
                }];
            }

            UILabel *domainLbl = [[UILabel alloc] initWithFrame:CGRectMake(8.0, imgH + 6.0, cardW - 16.0, 14.0)];
            domainLbl.text = m.domain ?: @"";
            domainLbl.textColor = [UIColor colorWithRed:0.42 green:0.44 blue:0.49 alpha:1.0];
            domainLbl.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightMedium];
            domainLbl.userInteractionEnabled = NO;
            [card addSubview:domainLbl];

            UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(8.0, imgH + 21.0, cardW - 16.0, 32.0)];
            titleLbl.text = m.title;
            titleLbl.textColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
            titleLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
            titleLbl.numberOfLines = 2;
            titleLbl.userInteractionEnabled = NO;
            [card addSubview:titleLbl];

            [_contentContainerView addSubview:card];
        }

        NSUInteger rows = (cards.count + 1) / 2;
        y += rows * (cardH + gap) + 8.0;
    } else {
        UILabel *empty = [[UILabel alloc] initWithFrame:CGRectMake(20.0, y + 10.0, w - 40.0, 44.0)];
        empty.text = @"Совпадений не найдено — откройте поиск в Google Объектив или Яндексе ниже.";
        empty.textColor = [UIColor colorWithRed:0.40 green:0.42 blue:0.47 alpha:1.0];
        empty.font = [UIFont systemFontOfSize:13.5];
        empty.textAlignment = NSTextAlignmentCenter;
        empty.numberOfLines = 2;
        [_contentContainerView addSubview:empty];
        y += 66.0;
    }

    // Footer buttons: open full results in Google Lens (working uploadbyurl!) or Yandex
    CGFloat halfW = (w - 38.0) * 0.5;
    if (_searchResult.googleLensURL) {
        CTSActionControl *gBtn = [self makeFooterButtonWithTitle:@"Google Объектив" frame:CGRectMake(14.0, y, halfW, 42.0) bg:CTSGoogleBlue() fg:[UIColor whiteColor] url:_searchResult.googleLensURL];
        [_contentContainerView addSubview:gBtn];
    }
    if (_searchResult.yandexPageURL) {
        CTSActionControl *yBtn = [self makeFooterButtonWithTitle:@"Яндекс Картинки" frame:CGRectMake(24.0 + halfW, y, halfW, 42.0) bg:[UIColor colorWithRed:0.945 green:0.953 blue:0.961 alpha:1.0] fg:[UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0] url:_searchResult.yandexPageURL];
        [_contentContainerView addSubview:yBtn];
    }
    y += 84.0;

    _contentContainerView.frame = CGRectMake(0, 0, w, y);
    _contentScrollView.contentSize = CGSizeMake(w, y);
}

- (void)renderExactSitesTabWithWidth:(CGFloat)w {
    CGFloat y = 14.0;
    NSArray<CTSVisualMatch *> *sites = _searchResult.siteMatches;
    if (sites.count == 0) {
        UILabel *empty = [[UILabel alloc] initWithFrame:CGRectMake(24.0, 40.0, w - 48.0, 48.0)];
        empty.text = @"Точных совпадений на сайтах не найдено.";
        empty.textColor = [UIColor colorWithRed:0.42 green:0.44 blue:0.49 alpha:1.0];
        empty.font = [UIFont systemFontOfSize:14.0];
        empty.textAlignment = NSTextAlignmentCenter;
        [_contentContainerView addSubview:empty];
        _contentContainerView.frame = CGRectMake(0, 0, w, 140.0);
        _contentScrollView.contentSize = CGSizeMake(w, 160.0);
        return;
    }

    for (CTSVisualMatch *m in sites) {
        CTSActionControl *row = [[CTSActionControl alloc] initWithFrame:CGRectMake(14.0, y, w - 28.0, 84.0)];
        row.backgroundColor = [UIColor colorWithRed:0.975 green:0.977 blue:0.982 alpha:1.0];
        row.layer.cornerRadius = 14.0;
        row.layer.borderColor = [UIColor colorWithWhite:0.90 alpha:1.0].CGColor;
        row.layer.borderWidth = 1.0;
        row.targetURL = m.pageURL;
        [row addTarget:self action:@selector(handleOpenActionURL:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *thumb = [[UIImageView alloc] initWithFrame:CGRectMake(10.0, 10.0, 64.0, 64.0)];
        thumb.contentMode = UIViewContentModeScaleAspectFill;
        thumb.clipsToBounds = YES;
        thumb.layer.cornerRadius = 10.0;
        thumb.backgroundColor = [UIColor colorWithWhite:0.90 alpha:1.0];
        thumb.userInteractionEnabled = NO;
        [row addSubview:thumb];

        if (m.thumbnailURL) {
            __weak UIImageView *weakThumb = thumb;
            [CTSLensUploader loadImageFromURL:m.thumbnailURL completion:^(UIImage * _Nullable image) {
                UIImageView *strongThumb = weakThumb;
                if (strongThumb && image) {
                    strongThumb.image = image;
                }
            }];
        }

        CGFloat tx = 84.0;
        CGFloat tw = row.bounds.size.width - tx - 10.0;

        UILabel *dom = [[UILabel alloc] initWithFrame:CGRectMake(tx, 10.0, tw, 14.0)];
        dom.text = m.domain ?: @"";
        dom.textColor = CTSGoogleBlue();
        dom.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
        dom.userInteractionEnabled = NO;
        [row addSubview:dom];

        UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(tx, 25.0, tw, 20.0)];
        title.text = m.title;
        title.textColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
        title.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
        title.userInteractionEnabled = NO;
        [row addSubview:title];

        UILabel *snip = [[UILabel alloc] initWithFrame:CGRectMake(tx, 45.0, tw, 30.0)];
        snip.text = m.snippet ?: @"";
        snip.textColor = [UIColor colorWithRed:0.42 green:0.44 blue:0.49 alpha:1.0];
        snip.font = [UIFont systemFontOfSize:12.0];
        snip.numberOfLines = 2;
        snip.userInteractionEnabled = NO;
        [row addSubview:snip];

        [_contentContainerView addSubview:row];
        y += 94.0;
    }

    y += 40.0;
    _contentContainerView.frame = CGRectMake(0, 0, w, y);
    _contentScrollView.contentSize = CGSizeMake(w, y);
}

- (void)renderTextTabWithWidth:(CGFloat)w {
    CGFloat y = 14.0;
    if (_isLoadingSearch) {
        [_spinner startAnimating];
        _statusLabel.text = @"Распознаю текст локально...";
        _statusLabel.hidden = NO;
        _contentContainerView.frame = CGRectMake(0, 0, w, 160.0);
        _contentScrollView.contentSize = CGSizeMake(w, 180.0);
        return;
    }

    if (_lastOCRText.length == 0) {
        UILabel *empty = [[UILabel alloc] initWithFrame:CGRectMake(24.0, 40.0, w - 48.0, 48.0)];
        empty.text = @"Текст на выбранной области не найден.";
        empty.textColor = [UIColor colorWithRed:0.42 green:0.44 blue:0.49 alpha:1.0];
        empty.font = [UIFont systemFontOfSize:14.0];
        empty.textAlignment = NSTextAlignmentCenter;
        [_contentContainerView addSubview:empty];
        _contentContainerView.frame = CGRectMake(0, 0, w, 140.0);
        _contentScrollView.contentSize = CGSizeMake(w, 160.0);
        return;
    }

    UITextView *tv = [[UITextView alloc] initWithFrame:CGRectMake(14.0, y, w - 28.0, 210.0)];
    tv.backgroundColor = [UIColor colorWithRed:0.955 green:0.961 blue:0.970 alpha:1.0];
    tv.textColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
    tv.font = [UIFont systemFontOfSize:15.5];
    tv.text = _lastOCRText;
    tv.editable = NO;
    tv.selectable = YES;
    tv.layer.cornerRadius = 14.0;
    tv.textContainerInset = UIEdgeInsetsMake(12.0, 12.0, 12.0, 12.0);
    [_contentContainerView addSubview:tv];
    y += 224.0;

    CGFloat halfW = (w - 38.0) * 0.5;
    CTSActionControl *copyBtn = [[CTSActionControl alloc] initWithFrame:CGRectMake(14.0, y, halfW, 44.0)];
    copyBtn.backgroundColor = CTSGoogleBlue();
    copyBtn.layer.cornerRadius = 22.0;
    copyBtn.payloadText = _lastOCRText;
    [copyBtn addTarget:self action:@selector(handleCopyPayloadControl:) forControlEvents:UIControlEventTouchUpInside];
    UILabel *cl = [[UILabel alloc] initWithFrame:copyBtn.bounds];
    cl.text = @"Копировать текст";
    cl.textColor = [UIColor whiteColor];
    cl.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    cl.textAlignment = NSTextAlignmentCenter;
    cl.userInteractionEnabled = NO;
    [copyBtn addSubview:cl];
    [_contentContainerView addSubview:copyBtn];

    UIButton *trBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    trBtn.frame = CGRectMake(24.0 + halfW, y, halfW, 44.0);
    trBtn.backgroundColor = [UIColor colorWithRed:0.93 green:0.95 blue:0.99 alpha:1.0];
    [trBtn setTitle:@"Перевести экран" forState:UIControlStateNormal];
    [trBtn setTitleColor:CTSGoogleBlue() forState:UIControlStateNormal];
    trBtn.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    trBtn.layer.cornerRadius = 22.0;
    [trBtn addTarget:self action:@selector(handleActivateInPlaceTranslation) forControlEvents:UIControlEventTouchUpInside];
    [_contentContainerView addSubview:trBtn];

    y += 80.0;
    _contentContainerView.frame = CGRectMake(0, 0, w, y);
    _contentScrollView.contentSize = CGSizeMake(w, y);
}

- (CTSActionControl *)makeFooterButtonWithTitle:(NSString *)title frame:(CGRect)frame bg:(UIColor *)bg fg:(UIColor *)fg url:(NSURL *)url {
    CTSActionControl *btn = [[CTSActionControl alloc] initWithFrame:frame];
    btn.backgroundColor = bg;
    btn.layer.cornerRadius = frame.size.height * 0.5;
    btn.targetURL = url;
    [btn addTarget:self action:@selector(handleOpenActionURL:) forControlEvents:UIControlEventTouchUpInside];

    UILabel *lbl = [[UILabel alloc] initWithFrame:btn.bounds];
    lbl.text = title;
    lbl.textColor = fg;
    lbl.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    lbl.textAlignment = NSTextAlignmentCenter;
    lbl.userInteractionEnabled = NO;
    [btn addSubview:lbl];
    return btn;
}

#pragma mark - Actions & Delegates

- (void)handleOpenActionURL:(CTSActionControl *)sender {
    if (!sender.targetURL) return;
    [CTSLensUploader openURLFromSpringBoard:sender.targetURL];
    [self handleDismiss];
}

- (void)handleCopyPayloadControl:(CTSActionControl *)sender {
    if (sender.payloadText.length == 0) return;
    [UIPasteboard generalPasteboard].string = sender.payloadText;
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];

    // Subtle visual confirmation pulse
    [UIView animateWithDuration:0.10 animations:^{
        sender.transform = CGAffineTransformMakeScale(0.96, 0.96);
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.12 animations:^{
            sender.transform = CGAffineTransformIdentity;
        }];
    }];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    NSString *query = [textField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (query.length == 0) return YES;

    NSString *context = (_searchResult.tags.count > 0) ? _searchResult.tags[0] : (_lastOCRText.length > 0 ? [_lastOCRText substringToIndex:MIN((NSUInteger)60, _lastOCRText.length)] : @"");
    NSString *combined = context.length > 0 ? [NSString stringWithFormat:@"%@ %@", context, query] : query;
    NSString *encoded = [CTSLensUploader percentEncodeQueryValue:combined];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://www.google.com/search?q=%@", encoded]];
    if (url) {
        [CTSLensUploader openURLFromSpringBoard:url];
        [self handleDismiss];
    }
    return YES;
}

- (void)handleDismiss {
    _requestGeneration++;
    _translateGeneration++;
    [_searchField resignFirstResponder];
    [UIView animateWithDuration:0.16 animations:^{
        self.view.alpha = 0.0;
    } completion:^(BOOL finished) {
        if (self.onDismiss) {
            self.onDismiss();
        }
    }];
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

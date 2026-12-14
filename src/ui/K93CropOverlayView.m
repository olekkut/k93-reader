#import "K93CropOverlayView.h"
#import "K93ArticleFlow.h"
#import <math.h>

static const CGFloat kK93CropTopBarH     = 56.0;
static const CGFloat kK93CropBottomBarH  = 64.0;
static const CGFloat kK93CropCanvasPad   = 24.0;
static const CGFloat kK93CropHandleHit   = 48.0;
static const CGFloat kK93CropMinNormSize = 0.12;

typedef NS_ENUM(NSInteger, K93CropDragRegion) {
    K93CropDragNone   = 0,
    K93CropDragTop    = 1,
    K93CropDragBottom = 2,
    K93CropDragLeft   = 3,
    K93CropDragRight  = 4,
    K93CropDragCenter = 5
};

static CGFloat k93_cropOnePx(void) {
    CGFloat s = [UIScreen mainScreen].scale;
    return (s > 1.0) ? (1.0 / s) : 1.0;
}

@interface K93CropMaskCanvasView : UIView
@property (nonatomic, assign) CGRect pageFrame;
@property (nonatomic, assign) CGRect normalizedCropRect;
@property (nonatomic, assign) K93ArticleFlowMode articleFlowMode;
@property (nonatomic, assign) K93ReadingDirection readingDirection;
@property (nonatomic, strong) UIColor *accentColor;
@property (nonatomic, strong) UIColor *handleFillColor;
@end

@implementation K93CropMaskCanvasView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.opaque = NO;
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        _accentColor = [UIColor colorWithRed:0.18 green:0.35 blue:0.47 alpha:1.0];
        _handleFillColor = [UIColor whiteColor];
    }
    return self;
}

- (CGRect)cropRectInBounds {
    if (CGRectIsEmpty(self.pageFrame)) return CGRectZero;
    CGRect p = self.pageFrame;
    CGRect n = self.normalizedCropRect;
    return CGRectMake(p.origin.x + n.origin.x * p.size.width,
                      p.origin.y + n.origin.y * p.size.height,
                      n.size.width * p.size.width,
                      n.size.height * p.size.height);
}

- (void)drawRect:(CGRect)rect {
    (void)rect;
    if (CGRectIsEmpty(self.pageFrame)) return;

    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    CGRect p = self.pageFrame;
    CGRect crop = [self cropRectInBounds];
    CGFloat px = k93_cropOnePx();

    /* 1. Dim cropped-out margins outside crop rect within pageFrame */
    CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:0.0 alpha:0.42].CGColor);
    /* Top band */
    CGContextFillRect(ctx, CGRectMake(p.origin.x, p.origin.y, p.size.width, MAX(0.0, crop.origin.y - p.origin.y)));
    /* Bottom band */
    CGFloat cropMaxY = CGRectGetMaxY(crop);
    CGContextFillRect(ctx, CGRectMake(p.origin.x, cropMaxY, p.size.width, MAX(0.0, CGRectGetMaxY(p) - cropMaxY)));
    /* Left band */
    CGContextFillRect(ctx, CGRectMake(p.origin.x, crop.origin.y, MAX(0.0, crop.origin.x - p.origin.x), crop.size.height));
    /* Right band */
    CGFloat cropMaxX = CGRectGetMaxX(crop);
    CGContextFillRect(ctx, CGRectMake(cropMaxX, crop.origin.y, MAX(0.0, CGRectGetMaxX(p) - cropMaxX), crop.size.height));

    /* 2. Faint Article Flow slice preview lines inside crop box */
    if (self.articleFlowMode != K93ArticleFlowModeOff) {
        K93NormRect norm = {
            (double)self.normalizedCropRect.origin.x,
            (double)self.normalizedCropRect.origin.y,
            (double)self.normalizedCropRect.size.width,
            (double)self.normalizedCropRect.size.height
        };
        K93ArticleFlowPlan plan;
        K93ArticleFlowKind kind = (self.articleFlowMode == K93ArticleFlowModeQuadrant)
            ? K93ArticleFlowQuadrant : K93ArticleFlowTwoColumn;
        K93ArticleFlowDirection dir = (self.readingDirection == K93ReadingDirectionRTL)
            ? K93ArticleFlowRTL : K93ArticleFlowLTR;
        size_t count = k93_article_flow_compute_default(norm, kind, dir, &plan);
        if (count > 1) {
            CGContextSaveGState(ctx);
            CGFloat dash[2] = { 4.0, 4.0 };
            CGContextSetLineDash(ctx, 0.0, dash, 2);
            CGContextSetLineWidth(ctx, px);
            CGContextSetStrokeColorWithColor(ctx, [self.accentColor colorWithAlphaComponent:0.55].CGColor);
            for (size_t i = 0; i < count; i++) {
                K93NormRect sr = plan.rects[i];
                CGRect r = CGRectMake(p.origin.x + (CGFloat)sr.x * p.size.width,
                                      p.origin.y + (CGFloat)sr.y * p.size.height,
                                      (CGFloat)sr.w * p.size.width,
                                      (CGFloat)sr.h * p.size.height);
                CGContextStrokeRect(ctx, CGRectInset(r, px * 0.5, px * 0.5));
            }
            CGContextRestoreGState(ctx);
        }
    }

    /* 3. Crisp flat 1px border around active crop box (zero shadow) */
    CGContextSetLineWidth(ctx, MAX(1.0, px));
    CGContextSetStrokeColorWithColor(ctx, self.accentColor.CGColor);
    CGContextStrokeRect(ctx, CGRectInset(crop, 0.5, 0.5));

    /* 4. 4 flat edge-midpoint pill handles (visual bars centered inside >=44x44pt hit targets) */
    CGFloat barLong = 28.0;
    CGFloat barThick = 6.0;
    CGRect handles[4] = {
        CGRectMake(CGRectGetMidX(crop) - barLong * 0.5, crop.origin.y - barThick * 0.5, barLong, barThick),
        CGRectMake(CGRectGetMidX(crop) - barLong * 0.5, CGRectGetMaxY(crop) - barThick * 0.5, barLong, barThick),
        CGRectMake(crop.origin.x - barThick * 0.5, CGRectGetMidY(crop) - barLong * 0.5, barThick, barLong),
        CGRectMake(CGRectGetMaxX(crop) - barThick * 0.5, CGRectGetMidY(crop) - barLong * 0.5, barThick, barLong)
    };
    for (int i = 0; i < 4; i++) {
        CGContextSetFillColorWithColor(ctx, self.handleFillColor.CGColor);
        CGContextFillRect(ctx, handles[i]);
        CGContextSetStrokeColorWithColor(ctx, self.accentColor.CGColor);
        CGContextSetLineWidth(ctx, 1.5);
        CGContextStrokeRect(ctx, handles[i]);
    }
}

@end

@interface K93CropOverlayView ()
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, strong) UIView *topBar;
@property (nonatomic, strong) UIView *topDivider;
@property (nonatomic, strong) UIButton *cancelButton;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *resetButton;

@property (nonatomic, strong) UIView *canvasArea;
@property (nonatomic, strong) UIImageView *pageImageView;
@property (nonatomic, strong) K93CropMaskCanvasView *maskCanvas;

@property (nonatomic, strong) UIView *bottomBar;
@property (nonatomic, strong) UIView *bottomDivider;
@property (nonatomic, strong) UILabel *applyLabel;
@property (nonatomic, strong) UIButton *applyOddButton;
@property (nonatomic, strong) UIButton *applyEvenButton;
@property (nonatomic, strong) UIButton *applyBothButton;

@property (nonatomic, assign) K93CropDragRegion activeDrag;
@property (nonatomic, assign) CGPoint dragStartPoint;
@property (nonatomic, assign) CGRect dragStartNormRect;
@end

@implementation K93CropOverlayView

- (instancetype)initWithFrame:(CGRect)frame
                    pageImage:(nullable UIImage *)pageImage
        initialNormalizedCrop:(CGRect)initialCrop
                  articleFlow:(K93ArticleFlowMode)articleFlow
             readingDirection:(K93ReadingDirection)direction
                        theme:(K93Theme *)theme {
    self = [super initWithFrame:frame];
    if (self) {
        _theme = theme ?: [K93Theme currentGlobalTheme];
        _articleFlowMode = articleFlow;
        _readingDirection = direction;
        _pageNumberOneBased = 1;
        _normalizedCropRect = [self clampedNormRect:initialCrop];

        self.opaque = YES;
        self.userInteractionEnabled = YES;

        [self buildSubviewsWithImage:pageImage];
        [self applyTheme:_theme];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        pan.maximumNumberOfTouches = 1;
        [self.canvasArea addGestureRecognizer:pan];
    }
    return self;
}

- (CGRect)clampedNormRect:(CGRect)r {
    K93NormRect raw = { (double)r.origin.x, (double)r.origin.y, (double)r.size.width, (double)r.size.height };
    K93NormRect c = k93_norm_rect_clamp(raw);
    return CGRectMake((CGFloat)c.x, (CGFloat)c.y, (CGFloat)c.w, (CGFloat)c.h);
}

- (void)setPageNumberOneBased:(NSInteger)pageNumberOneBased {
    _pageNumberOneBased = MAX(1, pageNumberOneBased);
    NSString *parity = ((_pageNumberOneBased % 2) == 1) ? @"Odd" : @"Even";
    self.titleLabel.text = [NSString stringWithFormat:@"Manual Crop (p. %ld, %@)", (long)_pageNumberOneBased, parity];
}

- (void)setNormalizedCropRect:(CGRect)normalizedCropRect {
    _normalizedCropRect = [self clampedNormRect:normalizedCropRect];
    self.maskCanvas.normalizedCropRect = _normalizedCropRect;
    [self.maskCanvas setNeedsDisplay];
}

- (void)buildSubviewsWithImage:(nullable UIImage *)pageImage {
    self.topBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.topBar.opaque = YES;
    [self addSubview:self.topBar];

    self.cancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.cancelButton setTitle:@"Cancel" forState:UIControlStateNormal];
    self.cancelButton.titleLabel.font = [UIFont systemFontOfSize:15.0];
    [self.cancelButton addTarget:self action:@selector(handleCancel) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.cancelButton];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.text = @"Manual Crop";
    self.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    [self.topBar addSubview:self.titleLabel];

    self.resetButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.resetButton setTitle:@"Reset" forState:UIControlStateNormal];
    self.resetButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    [self.resetButton addTarget:self action:@selector(handleReset) forControlEvents:UIControlEventTouchUpInside];
    [self.topBar addSubview:self.resetButton];

    self.topDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.topBar addSubview:self.topDivider];

    self.canvasArea = [[UIView alloc] initWithFrame:CGRectZero];
    self.canvasArea.opaque = YES;
    self.canvasArea.userInteractionEnabled = YES;
    [self addSubview:self.canvasArea];

    self.pageImageView = [[UIImageView alloc] initWithImage:pageImage];
    self.pageImageView.contentMode = UIViewContentModeScaleToFill;
    self.pageImageView.userInteractionEnabled = NO;
    self.pageImageView.layer.borderWidth = k93_cropOnePx();
    [self.canvasArea addSubview:self.pageImageView];

    self.maskCanvas = [[K93CropMaskCanvasView alloc] initWithFrame:CGRectZero];
    self.maskCanvas.normalizedCropRect = self.normalizedCropRect;
    self.maskCanvas.articleFlowMode = self.articleFlowMode;
    self.maskCanvas.readingDirection = self.readingDirection;
    [self.canvasArea addSubview:self.maskCanvas];

    self.bottomBar = [[UIView alloc] initWithFrame:CGRectZero];
    self.bottomBar.opaque = YES;
    [self addSubview:self.bottomBar];

    self.bottomDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.bottomBar addSubview:self.bottomDivider];

    self.applyLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.applyLabel.text = @"APPLY TO";
    self.applyLabel.font = [UIFont boldSystemFontOfSize:11.0];
    [self.bottomBar addSubview:self.applyLabel];

    self.applyOddButton = [self makeActionButtonWithTitle:@"Odd Pages" target:self action:@selector(handleApplyOdd)];
    self.applyEvenButton = [self makeActionButtonWithTitle:@"Even Pages" target:self action:@selector(handleApplyEven)];
    self.applyBothButton = [self makeActionButtonWithTitle:@"Both (All)" target:self action:@selector(handleApplyBoth)];
    [self.bottomBar addSubview:self.applyOddButton];
    [self.bottomBar addSubview:self.applyEvenButton];
    [self.bottomBar addSubview:self.applyBothButton];
}

- (UIButton *)makeActionButtonWithTitle:(NSString *)title target:(id)target action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont boldSystemFontOfSize:13.5];
    btn.layer.cornerRadius = 6.0;
    btn.layer.borderWidth = k93_cropOnePx();
    [btn addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)applyTheme:(K93Theme *)theme {
    self.theme = theme ?: [K93Theme currentGlobalTheme];
    self.backgroundColor = self.theme.canvasColor;
    self.canvasArea.backgroundColor = self.theme.canvasColor;
    self.topBar.backgroundColor = self.theme.elevatedColor;
    self.bottomBar.backgroundColor = self.theme.elevatedColor;
    self.topDivider.backgroundColor = self.theme.hairlineColor;
    self.bottomDivider.backgroundColor = self.theme.hairlineColor;

    [self.cancelButton setTitleColor:self.theme.inkColor forState:UIControlStateNormal];
    self.titleLabel.textColor = self.theme.inkColor;
    [self.resetButton setTitleColor:self.theme.accentColor forState:UIControlStateNormal];
    self.applyLabel.textColor = self.theme.mutedColor;

    self.pageImageView.layer.borderColor = self.theme.hairlineColor.CGColor;
    self.maskCanvas.accentColor = self.theme.accentColor;
    self.maskCanvas.handleFillColor = self.theme.elevatedColor;
    [self.maskCanvas setNeedsDisplay];

    NSArray<UIButton *> *secondary = @[self.applyOddButton, self.applyEvenButton];
    for (UIButton *b in secondary) {
        b.backgroundColor = self.theme.canvasColor;
        [b setTitleColor:self.theme.inkColor forState:UIControlStateNormal];
        b.layer.borderColor = self.theme.hairlineColor.CGColor;
    }

    self.applyBothButton.backgroundColor = self.theme.accentColor;
    [self.applyBothButton setTitleColor:self.theme.libraryChipSelectedTextColor forState:UIControlStateNormal];
    self.applyBothButton.layer.borderColor = self.theme.accentColor.CGColor;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat bw = CGRectGetWidth(self.bounds);
    CGFloat bh = CGRectGetHeight(self.bounds);
    CGFloat px = k93_cropOnePx();

    self.topBar.frame = CGRectMake(0.0, 0.0, bw, kK93CropTopBarH);
    self.topDivider.frame = CGRectMake(0.0, kK93CropTopBarH - px, bw, px);
    self.cancelButton.frame = CGRectMake(12.0, 6.0, 76.0, 44.0);
    self.resetButton.frame = CGRectMake(bw - 88.0, 6.0, 76.0, 44.0);
    self.titleLabel.frame = CGRectMake(92.0, 6.0, MAX(100.0, bw - 184.0), 44.0);

    self.bottomBar.frame = CGRectMake(0.0, bh - kK93CropBottomBarH, bw, kK93CropBottomBarH);
    self.bottomDivider.frame = CGRectMake(0.0, 0.0, bw, px);

    CGFloat btnH = 44.0;
    CGFloat btnY = floor((kK93CropBottomBarH - btnH) * 0.5);
    CGFloat labelW = (bw >= 560.0) ? 74.0 : 0.0;
    self.applyLabel.hidden = (labelW <= 0.0);
    self.applyLabel.frame = CGRectMake(16.0, btnY, labelW, btnH);

    CGFloat buttonsX = (labelW > 0.0) ? (16.0 + labelW + 8.0) : 16.0;
    CGFloat buttonsAvail = MAX(180.0, bw - buttonsX - 16.0);
    CGFloat gap = 10.0;
    CGFloat eachW = floor((buttonsAvail - gap * 2.0) / 3.0);
    self.applyOddButton.frame = CGRectMake(buttonsX, btnY, eachW, btnH);
    self.applyEvenButton.frame = CGRectMake(buttonsX + eachW + gap, btnY, eachW, btnH);
    self.applyBothButton.frame = CGRectMake(buttonsX + (eachW + gap) * 2.0, btnY, buttonsAvail - (eachW + gap) * 2.0, btnH);

    CGFloat canvasH = MAX(100.0, bh - kK93CropTopBarH - kK93CropBottomBarH);
    self.canvasArea.frame = CGRectMake(0.0, kK93CropTopBarH, bw, canvasH);
    self.maskCanvas.frame = self.canvasArea.bounds;

    /* Aspect-fit page preview image inside canvasArea with generous handle margin */
    CGFloat availW = MAX(80.0, bw - kK93CropCanvasPad * 2.0);
    CGFloat availH = MAX(80.0, canvasH - kK93CropCanvasPad * 2.0);
    CGSize imgSz = self.pageImageView.image ? self.pageImageView.image.size : CGSizeMake(612.0, 792.0);
    CGFloat aspect = (imgSz.height > 1.0) ? (imgSz.width / imgSz.height) : 0.75;

    CGFloat pageW = availW;
    CGFloat pageH = pageW / fmax(0.2, aspect);
    if (pageH > availH) {
        pageH = availH;
        pageW = pageH * aspect;
    }
    CGRect pageFrame = CGRectMake(floor((bw - pageW) * 0.5),
                                  floor((canvasH - pageH) * 0.5),
                                  floor(pageW),
                                  floor(pageH));
    self.pageImageView.frame = pageFrame;
    self.maskCanvas.pageFrame = pageFrame;
    [self.maskCanvas setNeedsDisplay];
}

#pragma mark - Touch Hit-Testing & Dragging (>= 44x44pt handles + center drag)

- (K93CropDragRegion)dragRegionForPoint:(CGPoint)pt {
    CGRect crop = [self.maskCanvas cropRectInBounds];
    if (CGRectIsEmpty(crop)) return K93CropDragNone;

    CGFloat halfHit = kK93CropHandleHit * 0.5;
    CGRect topHit    = CGRectMake(CGRectGetMidX(crop) - halfHit, crop.origin.y - halfHit, kK93CropHandleHit, kK93CropHandleHit);
    CGRect bottomHit = CGRectMake(CGRectGetMidX(crop) - halfHit, CGRectGetMaxY(crop) - halfHit, kK93CropHandleHit, kK93CropHandleHit);
    CGRect leftHit   = CGRectMake(crop.origin.x - halfHit, CGRectGetMidY(crop) - halfHit, kK93CropHandleHit, kK93CropHandleHit);
    CGRect rightHit  = CGRectMake(CGRectGetMaxX(crop) - halfHit, CGRectGetMidY(crop) - halfHit, kK93CropHandleHit, kK93CropHandleHit);

    if (CGRectContainsPoint(topHit, pt))    return K93CropDragTop;
    if (CGRectContainsPoint(bottomHit, pt)) return K93CropDragBottom;
    if (CGRectContainsPoint(leftHit, pt))   return K93CropDragLeft;
    if (CGRectContainsPoint(rightHit, pt))  return K93CropDragRight;

    /* Also allow grabbing anywhere along the 4 edges (within 22pt band) */
    if (fabs(pt.y - crop.origin.y) <= 22.0 && pt.x >= crop.origin.x - 16.0 && pt.x <= CGRectGetMaxX(crop) + 16.0) {
        return K93CropDragTop;
    }
    if (fabs(pt.y - CGRectGetMaxY(crop)) <= 22.0 && pt.x >= crop.origin.x - 16.0 && pt.x <= CGRectGetMaxX(crop) + 16.0) {
        return K93CropDragBottom;
    }
    if (fabs(pt.x - crop.origin.x) <= 22.0 && pt.y >= crop.origin.y - 16.0 && pt.y <= CGRectGetMaxY(crop) + 16.0) {
        return K93CropDragLeft;
    }
    if (fabs(pt.x - CGRectGetMaxX(crop)) <= 22.0 && pt.y >= crop.origin.y - 16.0 && pt.y <= CGRectGetMaxY(crop) + 16.0) {
        return K93CropDragRight;
    }

    if (CGRectContainsPoint(crop, pt)) {
        return K93CropDragCenter;
    }
    return K93CropDragNone;
}

- (void)handlePan:(UIPanGestureRecognizer *)gr {
    CGRect pageFrame = self.pageImageView.frame;
    if (pageFrame.size.width <= 1.0 || pageFrame.size.height <= 1.0) return;

    CGPoint pt = [gr locationInView:self.canvasArea];

    if (gr.state == UIGestureRecognizerStateBegan) {
        self.activeDrag = [self dragRegionForPoint:pt];
        self.dragStartPoint = pt;
        self.dragStartNormRect = self.normalizedCropRect;
    } else if (gr.state == UIGestureRecognizerStateChanged) {
        if (self.activeDrag == K93CropDragNone) return;

        CGFloat dx = (pt.x - self.dragStartPoint.x) / pageFrame.size.width;
        CGFloat dy = (pt.y - self.dragStartPoint.y) / pageFrame.size.height;
        CGRect r = self.dragStartNormRect;
        CGFloat x0 = r.origin.x;
        CGFloat y0 = r.origin.y;
        CGFloat x1 = CGRectGetMaxX(r);
        CGFloat y1 = CGRectGetMaxY(r);

        switch (self.activeDrag) {
            case K93CropDragTop:
                y0 = fmax(0.0, fmin(y1 - kK93CropMinNormSize, y0 + dy));
                break;
            case K93CropDragBottom:
                y1 = fmin(1.0, fmax(y0 + kK93CropMinNormSize, y1 + dy));
                break;
            case K93CropDragLeft:
                x0 = fmax(0.0, fmin(x1 - kK93CropMinNormSize, x0 + dx));
                break;
            case K93CropDragRight:
                x1 = fmin(1.0, fmax(x0 + kK93CropMinNormSize, x1 + dx));
                break;
            case K93CropDragCenter: {
                CGFloat w = x1 - x0;
                CGFloat h = y1 - y0;
                x0 = fmax(0.0, fmin(1.0 - w, x0 + dx));
                y0 = fmax(0.0, fmin(1.0 - h, y0 + dy));
                x1 = x0 + w;
                y1 = y0 + h;
                break;
            }
            case K93CropDragNone:
                return;
        }

        self.normalizedCropRect = CGRectMake(x0, y0, x1 - x0, y1 - y0);
    } else {
        self.activeDrag = K93CropDragNone;
    }
}

#pragma mark - Button Actions

- (void)handleCancel {
    if (self.onCancel) {
        self.onCancel();
    }
}

- (void)handleReset {
    self.normalizedCropRect = CGRectMake(0.0, 0.0, 1.0, 1.0);
    if (self.onResetCrop) {
        self.onResetCrop();
    }
}

- (void)handleApplyOdd {
    if (self.onApplyCrop) {
        self.onApplyCrop(self.normalizedCropRect, K93CropApplyTargetOdd);
    }
}

- (void)handleApplyEven {
    if (self.onApplyCrop) {
        self.onApplyCrop(self.normalizedCropRect, K93CropApplyTargetEven);
    }
}

- (void)handleApplyBoth {
    if (self.onApplyCrop) {
        self.onApplyCrop(self.normalizedCropRect, K93CropApplyTargetBoth);
    }
}

@end

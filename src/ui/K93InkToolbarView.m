#import "K93InkToolbarView.h"
#import "K93GlassAssetFactory.h"
#import <math.h>

const CGFloat kK93InkToolbarWidth  = 422.0;
const CGFloat kK93InkToolbarHeight = 48.0;

typedef NS_ENUM(NSInteger, K93InkPickerTrayMode) {
    K93InkPickerTrayModeNone  = 0,
    K93InkPickerTrayModeColor = 1,
    K93InkPickerTrayModeWidth = 2
};

static const uint32_t kK93PresetColors[5] = {
    0xFF1B1B1DU, /* Black / Ink */
    0xFFC62828U, /* Crimson */
    0xFF1565C0U, /* Cobalt */
    0xFF2E7D32U, /* Forest */
    0xFFD97706U  /* Amber */
};

static UIColor *k93_colorFromARGB(uint32_t argb) {
    CGFloat a = (CGFloat)((argb >> 24) & 0xFFU) / 255.0;
    CGFloat r = (CGFloat)((argb >> 16) & 0xFFU) / 255.0;
    CGFloat g = (CGFloat)((argb >> 8) & 0xFFU) / 255.0;
    CGFloat b = (CGFloat)(argb & 0xFFU) / 255.0;
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}

static UIFont *k93_inkFontMedium(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue-Medium" size:size] ?: [UIFont boldSystemFontOfSize:size];
}

static UIFont *k93_inkFontBold(CGFloat size) {
    return [UIFont fontWithName:@"HelveticaNeue-Bold" size:size] ?: [UIFont boldSystemFontOfSize:size];
}

#pragma mark - Crisp 1x CoreGraphics Vector Icons (20x20)

static UIImage *k93_inkIconPen(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.6);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    /* Angled classic pen / nib */
    CGContextMoveToPoint(ctx, 3.5, 16.5);
    CGContextAddLineToPoint(ctx, 5.2, 11.8);
    CGContextAddLineToPoint(ctx, 13.8, 3.2);
    CGContextAddLineToPoint(ctx, 16.8, 6.2);
    CGContextAddLineToPoint(ctx, 8.2, 14.8);
    CGContextClosePath(ctx);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 11.6, 5.4);
    CGContextAddLineToPoint(ctx, 14.6, 8.4);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_inkIconHighlighter(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.6);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    /* Chisel-tip marker body + baseline stroke */
    CGContextMoveToPoint(ctx, 4.5, 14.0);
    CGContextAddLineToPoint(ctx, 6.8, 10.0);
    CGContextAddLineToPoint(ctx, 12.8, 4.0);
    CGContextAddLineToPoint(ctx, 16.0, 7.2);
    CGContextAddLineToPoint(ctx, 10.0, 13.2);
    CGContextAddLineToPoint(ctx, 6.5, 14.8);
    CGContextClosePath(ctx);
    CGContextStrokePath(ctx);

    /* Highlight bar underline */
    CGContextFillRect(ctx, CGRectMake(3.0, 16.5, 14.0, 2.0));

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_inkIconEraser(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.6);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    /* Angled block eraser + surface line */
    CGContextMoveToPoint(ctx, 5.5, 15.5);
    CGContextAddLineToPoint(ctx, 3.0, 13.0);
    CGContextAddLineToPoint(ctx, 11.2, 4.8);
    CGContextAddLineToPoint(ctx, 16.5, 10.1);
    CGContextAddLineToPoint(ctx, 11.1, 15.5);
    CGContextClosePath(ctx);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 7.8, 8.2);
    CGContextAddLineToPoint(ctx, 13.1, 13.5);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 4.0, 16.5);
    CGContextAddLineToPoint(ctx, 17.0, 16.5);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_inkIconUndo(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.7);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    CGContextMoveToPoint(ctx, 7.5, 5.0);
    CGContextAddLineToPoint(ctx, 3.5, 8.5);
    CGContextAddLineToPoint(ctx, 7.5, 12.0);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 4.2, 8.5);
    CGContextAddLineToPoint(ctx, 12.2, 8.5);
    CGContextAddArc(ctx, 12.2, 12.2, 3.7, (CGFloat)(-M_PI * 0.5), (CGFloat)(M_PI * 0.5), 0);
    CGContextAddLineToPoint(ctx, 8.0, 15.9);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_inkIconRedo(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.7);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    CGContextMoveToPoint(ctx, 12.5, 5.0);
    CGContextAddLineToPoint(ctx, 16.5, 8.5);
    CGContextAddLineToPoint(ctx, 12.5, 12.0);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 15.8, 8.5);
    CGContextAddLineToPoint(ctx, 7.8, 8.5);
    CGContextAddArc(ctx, 7.8, 12.2, 3.7, (CGFloat)(-M_PI * 0.5), (CGFloat)(M_PI * 0.5), 1);
    CGContextAddLineToPoint(ctx, 12.0, 15.9);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static UIImage *k93_inkIconClearTrash(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(20.0, 20.0), NO, 1.0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    CGContextSetStrokeColorWithColor(ctx, [UIColor blackColor].CGColor);
    CGContextSetLineWidth(ctx, 1.5);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    /* Lid & handle */
    CGContextMoveToPoint(ctx, 3.5, 5.5);
    CGContextAddLineToPoint(ctx, 16.5, 5.5);
    CGContextMoveToPoint(ctx, 7.5, 5.5);
    CGContextAddLineToPoint(ctx, 7.5, 3.5);
    CGContextAddLineToPoint(ctx, 12.5, 3.5);
    CGContextAddLineToPoint(ctx, 12.5, 5.5);
    CGContextStrokePath(ctx);

    /* Bin body */
    CGContextMoveToPoint(ctx, 5.2, 5.5);
    CGContextAddLineToPoint(ctx, 6.2, 16.5);
    CGContextAddLineToPoint(ctx, 13.8, 16.5);
    CGContextAddLineToPoint(ctx, 14.8, 5.5);
    CGContextStrokePath(ctx);

    /* Vertical ribs */
    CGContextMoveToPoint(ctx, 8.5, 8.5);
    CGContextAddLineToPoint(ctx, 8.5, 13.8);
    CGContextMoveToPoint(ctx, 11.5, 8.5);
    CGContextAddLineToPoint(ctx, 11.5, 13.8);
    CGContextStrokePath(ctx);

    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

#pragma mark - K93InkToolbarView

@interface K93InkToolbarView ()
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, strong) UIImageView *capsuleBackgroundView;
@property (nonatomic, strong) UIView *activeToolPillView;
@property (nonatomic, strong) UIView *activeToolUnderlineView;

@property (nonatomic, strong, readwrite) UIButton *penButton;
@property (nonatomic, strong, readwrite) UIButton *highlighterButton;
@property (nonatomic, strong, readwrite) UIButton *eraserButton;
@property (nonatomic, strong, readwrite) UIButton *colorButton;
@property (nonatomic, strong) UIView *colorButtonDot;
@property (nonatomic, strong, readwrite) UIButton *widthButton;
@property (nonatomic, strong) UIView *widthButtonDot;
@property (nonatomic, strong) UIView *dividerLeft;
@property (nonatomic, strong, readwrite) UIButton *undoButton;
@property (nonatomic, strong, readwrite) UIButton *redoButton;
@property (nonatomic, strong, readwrite) UIButton *clearButton;
@property (nonatomic, strong) UIView *dividerRight;
@property (nonatomic, strong, readwrite) UIButton *doneButton;

@property (nonatomic, assign) K93InkPickerTrayMode trayMode;
@property (nonatomic, strong) UIView *pickerTrayView;
@property (nonatomic, strong) UIImageView *pickerTrayBgView;
@property (nonatomic, strong) NSMutableArray<UIButton *> *colorSwatchButtons;
@property (nonatomic, strong) NSMutableArray<UIView *> *colorSwatchDots;
@property (nonatomic, strong) NSMutableArray<UIButton *> *widthOptionButtons;
@property (nonatomic, strong) NSMutableArray<UIView *> *widthOptionDots;
@end

@implementation K93InkToolbarView

+ (NSArray<NSNumber *> *)presetColorARGBValues {
    return @[
        @(kK93PresetColors[0]),
        @(kK93PresetColors[1]),
        @(kK93PresetColors[2]),
        @(kK93PresetColors[3]),
        @(kK93PresetColors[4])
    ];
}

+ (NSArray<NSString *> *)presetColorNames {
    return @[ @"Black", @"Crimson", @"Cobalt", @"Forest", @"Amber" ];
}

+ (CGFloat)normalizedWidthForTool:(K93InkToolType)tool widthIndex:(NSInteger)widthIndex {
    NSInteger idx = MAX(0, MIN(2, widthIndex));
    if (tool == K93InkToolHighlighter) {
        static const CGFloat kHLWidths[3] = { 0.014, 0.022, 0.032 };
        return kHLWidths[idx];
    }
    static const CGFloat kPenWidths[3] = { 0.0022, 0.0042, 0.0075 };
    return kPenWidths[idx];
}

- (instancetype)initWithTheme:(nullable K93Theme *)theme {
    self = [super initWithFrame:CGRectMake(0.0, 0.0, kK93InkToolbarWidth, kK93InkToolbarHeight)];
    if (self) {
        _theme = theme ?: [K93Theme currentGlobalTheme];
        _selectedTool = K93InkToolPen;
        _selectedColorIndex = 0;
        _selectedWidthIndex = 1; /* Medium default */
        _trayMode = K93InkPickerTrayModeNone;

        self.backgroundColor = [UIColor clearColor];
        self.clipsToBounds = NO;

        _capsuleBackgroundView = [[UIImageView alloc] initWithFrame:self.bounds];
        _capsuleBackgroundView.userInteractionEnabled = NO;
        [self addSubview:_capsuleBackgroundView];

        _activeToolPillView = [[UIView alloc] initWithFrame:CGRectZero];
        _activeToolPillView.layer.cornerRadius = 17.0;
        _activeToolPillView.userInteractionEnabled = NO;
        [self addSubview:_activeToolPillView];

        _activeToolUnderlineView = [[UIView alloc] initWithFrame:CGRectZero];
        _activeToolUnderlineView.layer.cornerRadius = 1.0;
        _activeToolUnderlineView.userInteractionEnabled = NO;
        [self addSubview:_activeToolUnderlineView];

        _penButton = [self makeToolButtonWithImage:k93_inkIconPen() action:@selector(handlePenTapped) label:@"Pen"];
        _highlighterButton = [self makeToolButtonWithImage:k93_inkIconHighlighter() action:@selector(handleHighlighterTapped) label:@"Highlighter"];
        _eraserButton = [self makeToolButtonWithImage:k93_inkIconEraser() action:@selector(handleEraserTapped) label:@"Eraser"];

        _colorButton = [self makeToolButtonWithImage:nil action:@selector(handleColorButtonTapped) label:@"Ink Color"];
        _colorButtonDot = [[UIView alloc] initWithFrame:CGRectMake(11.0, 13.0, 18.0, 18.0)];
        _colorButtonDot.layer.cornerRadius = 9.0;
        _colorButtonDot.layer.borderWidth = 1.5;
        _colorButtonDot.userInteractionEnabled = NO;
        [_colorButton addSubview:_colorButtonDot];

        _widthButton = [self makeToolButtonWithImage:nil action:@selector(handleWidthButtonTapped) label:@"Stroke Width"];
        _widthButtonDot = [[UIView alloc] initWithFrame:CGRectMake(16.0, 18.0, 8.0, 8.0)];
        _widthButtonDot.layer.cornerRadius = 4.0;
        _widthButtonDot.userInteractionEnabled = NO;
        [_widthButton addSubview:_widthButtonDot];

        _dividerLeft = [[UIView alloc] initWithFrame:CGRectZero];
        _dividerLeft.userInteractionEnabled = NO;

        _undoButton = [self makeToolButtonWithImage:k93_inkIconUndo() action:@selector(handleUndoTapped) label:@"Undo"];
        _redoButton = [self makeToolButtonWithImage:k93_inkIconRedo() action:@selector(handleRedoTapped) label:@"Redo"];
        _clearButton = [self makeToolButtonWithImage:k93_inkIconClearTrash() action:@selector(handleClearTapped) label:@"Clear Page"];

        _dividerRight = [[UIView alloc] initWithFrame:CGRectZero];
        _dividerRight.userInteractionEnabled = NO;

        _doneButton = [UIButton buttonWithType:UIButtonTypeCustom];
        [_doneButton setTitle:@"Done" forState:UIControlStateNormal];
        _doneButton.titleLabel.font = k93_inkFontBold(14.0);
        _doneButton.accessibilityLabel = @"Done drawing";
        [_doneButton addTarget:self action:@selector(handleDoneTapped) forControlEvents:UIControlEventTouchUpInside];

        [self addSubview:_penButton];
        [self addSubview:_highlighterButton];
        [self addSubview:_eraserButton];
        [self addSubview:_colorButton];
        [self addSubview:_widthButton];
        [self addSubview:_dividerLeft];
        [self addSubview:_undoButton];
        [self addSubview:_redoButton];
        [self addSubview:_clearButton];
        [self addSubview:_dividerRight];
        [self addSubview:_doneButton];

        /* Floating Picker Sub-Pill (5 ink colors OR 3 stroke widths) */
        _pickerTrayView = [[UIView alloc] initWithFrame:CGRectZero];
        _pickerTrayView.backgroundColor = [UIColor clearColor];
        _pickerTrayView.hidden = YES;
        _pickerTrayView.alpha = 0.0;
        [self addSubview:_pickerTrayView];

        _pickerTrayBgView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _pickerTrayBgView.userInteractionEnabled = NO;
        [_pickerTrayView addSubview:_pickerTrayBgView];

        _colorSwatchButtons = [NSMutableArray arrayWithCapacity:5];
        _colorSwatchDots = [NSMutableArray arrayWithCapacity:5];
        NSArray<NSString *> *colorNames = [K93InkToolbarView presetColorNames];
        for (NSInteger i = 0; i < 5; i++) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
            b.tag = i;
            b.accessibilityLabel = [NSString stringWithFormat:@"%@ ink", colorNames[(NSUInteger)i]];
            [b addTarget:self action:@selector(handlePickColor:) forControlEvents:UIControlEventTouchUpInside];

            UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(11.0, 11.0, 22.0, 22.0)];
            dot.layer.cornerRadius = 11.0;
            dot.layer.borderWidth = 1.5;
            dot.backgroundColor = k93_colorFromARGB(kK93PresetColors[i]);
            dot.userInteractionEnabled = NO;
            [b addSubview:dot];

            [_pickerTrayView addSubview:b];
            [_colorSwatchButtons addObject:b];
            [_colorSwatchDots addObject:dot];
        }

        _widthOptionButtons = [NSMutableArray arrayWithCapacity:3];
        _widthOptionDots = [NSMutableArray arrayWithCapacity:3];
        NSArray<NSString *> *widthTitles = @[ @"Fine", @"Med", @"Bold" ];
        CGFloat dotSizes[3] = { 4.0, 8.0, 12.0 };
        for (NSInteger i = 0; i < 3; i++) {
            UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
            b.tag = i;
            [b setTitle:widthTitles[(NSUInteger)i] forState:UIControlStateNormal];
            b.titleLabel.font = k93_inkFontMedium(12.5);
            b.contentEdgeInsets = UIEdgeInsetsMake(0.0, 18.0, 0.0, 6.0);
            b.layer.cornerRadius = 16.0;
            b.accessibilityLabel = [NSString stringWithFormat:@"%@ width", widthTitles[(NSUInteger)i]];
            [b addTarget:self action:@selector(handlePickWidth:) forControlEvents:UIControlEventTouchUpInside];

            CGFloat ds = dotSizes[i];
            UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(10.0, floor((40.0 - ds) * 0.5), ds, ds)];
            dot.layer.cornerRadius = ds * 0.5;
            dot.userInteractionEnabled = NO;
            [b addSubview:dot];

            [_pickerTrayView addSubview:b];
            [_widthOptionButtons addObject:b];
            [_widthOptionDots addObject:dot];
        }

        [self applyTheme:_theme];
        [self updateControlsState];
    }
    return self;
}

- (UIButton *)makeToolButtonWithImage:(nullable UIImage *)image action:(SEL)action label:(NSString *)label {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    if (image) {
        [btn setImage:image forState:UIControlStateNormal];
    }
    btn.accessibilityLabel = label;
    btn.adjustsImageWhenHighlighted = YES;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

#pragma mark - Hit Testing (Allow Floating Picker Tray Above 422x48 Bounds)

- (BOOL)pointInside:(CGPoint)point withEvent:(nullable UIEvent *)event {
    if (CGRectContainsPoint(self.bounds, point)) {
        return YES;
    }
    if (!self.pickerTrayView.hidden && self.pickerTrayView.alpha > 0.01) {
        CGPoint trayPt = [self convertPoint:point toView:self.pickerTrayView];
        if (CGRectContainsPoint(self.pickerTrayView.bounds, trayPt)) {
            return YES;
        }
    }
    return [super pointInside:point withEvent:event];
}

- (nullable UIView *)hitTest:(CGPoint)point withEvent:(nullable UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled || self.alpha < 0.01) {
        return nil;
    }
    if (!self.pickerTrayView.hidden && self.pickerTrayView.alpha > 0.01) {
        CGPoint trayPt = [self convertPoint:point toView:self.pickerTrayView];
        if (CGRectContainsPoint(self.pickerTrayView.bounds, trayPt)) {
            return [self.pickerTrayView hitTest:trayPt withEvent:event];
        }
    }
    return [super hitTest:point withEvent:event];
}

#pragma mark - Properties

- (uint32_t)selectedColorARGB {
    NSInteger idx = MAX(0, MIN(4, self.selectedColorIndex));
    return kK93PresetColors[idx];
}

- (CGFloat)selectedWidthNorm {
    return [K93InkToolbarView normalizedWidthForTool:self.selectedTool widthIndex:self.selectedWidthIndex];
}

- (void)setSelectedTool:(K93InkToolType)selectedTool {
    _selectedTool = selectedTool;
    [self updateControlsState];
    [self setNeedsLayout];
}

- (void)setSelectedColorIndex:(NSInteger)selectedColorIndex {
    _selectedColorIndex = MAX(0, MIN(4, selectedColorIndex));
    [self updateControlsState];
}

- (void)setSelectedWidthIndex:(NSInteger)selectedWidthIndex {
    _selectedWidthIndex = MAX(0, MIN(2, selectedWidthIndex));
    [self updateControlsState];
}

- (void)setCanUndo:(BOOL)canUndo {
    _canUndo = canUndo;
    [self updateControlsState];
}

- (void)setCanRedo:(BOOL)canRedo {
    _canRedo = canRedo;
    [self updateControlsState];
}

- (void)setCanClear:(BOOL)canClear {
    _canClear = canClear;
    [self updateControlsState];
}

#pragma mark - Theme & Layout

- (void)applyTheme:(K93Theme *)theme {
    if (!theme) return;
    self.theme = theme;

    UIImage *capsuleBg = [K93GlassAssetFactory capsulePillImageForTheme:theme];
    self.capsuleBackgroundView.image = capsuleBg;
    self.pickerTrayBgView.image = capsuleBg;

    self.activeToolPillView.backgroundColor = theme.activePillFillColor;
    self.activeToolUnderlineView.backgroundColor = theme.accentOnGlassColor;

    self.dividerLeft.backgroundColor = theme.outerBorderColor;
    self.dividerRight.backgroundColor = theme.outerBorderColor;

    NSArray<UIButton *> *iconBtns = @[
        self.penButton,
        self.highlighterButton,
        self.eraserButton,
        self.undoButton,
        self.redoButton,
        self.clearButton
    ];
    for (UIButton *b in iconBtns) {
        b.tintColor = theme.primaryOnGlassColor;
    }
    [self.doneButton setTitleColor:theme.accentOnGlassColor forState:UIControlStateNormal];

    for (NSUInteger i = 0; i < self.widthOptionButtons.count; i++) {
        UIButton *wb = self.widthOptionButtons[i];
        [wb setTitleColor:theme.primaryOnGlassColor forState:UIControlStateNormal];
        self.widthOptionDots[i].backgroundColor = theme.primaryOnGlassColor;
    }
    self.widthButtonDot.backgroundColor = theme.primaryOnGlassColor;

    [self updateControlsState];
}

- (void)updateControlsState {
    K93Theme *t = self.theme ?: [K93Theme currentGlobalTheme];

    self.colorButtonDot.backgroundColor = k93_colorFromARGB(self.selectedColorARGB);
    self.colorButtonDot.layer.borderColor = t.primaryOnGlassColor.CGColor;

    CGFloat dotSizes[3] = { 4.0, 8.0, 12.0 };
    CGFloat ds = dotSizes[MAX(0, MIN(2, self.selectedWidthIndex))];
    self.widthButtonDot.frame = CGRectMake(floor((40.0 - ds) * 0.5), floor((44.0 - ds) * 0.5), ds, ds);
    self.widthButtonDot.layer.cornerRadius = ds * 0.5;

    self.undoButton.enabled = self.canUndo;
    self.undoButton.alpha = self.canUndo ? 1.0 : 0.34;
    self.redoButton.enabled = self.canRedo;
    self.redoButton.alpha = self.canRedo ? 1.0 : 0.34;
    self.clearButton.enabled = self.canClear;
    self.clearButton.alpha = self.canClear ? 1.0 : 0.34;

    for (NSUInteger i = 0; i < self.colorSwatchDots.count; i++) {
        UIView *dot = self.colorSwatchDots[i];
        BOOL sel = ((NSInteger)i == self.selectedColorIndex);
        dot.layer.borderWidth = sel ? 2.5 : 1.0;
        dot.layer.borderColor = sel ? t.accentOnGlassColor.CGColor : t.outerBorderColor.CGColor;
    }

    for (NSUInteger i = 0; i < self.widthOptionButtons.count; i++) {
        UIButton *wb = self.widthOptionButtons[i];
        BOOL sel = ((NSInteger)i == self.selectedWidthIndex);
        wb.backgroundColor = sel ? t.activePillFillColor : [UIColor clearColor];
    }

    [self positionActiveToolIndicator];
}

- (void)positionActiveToolIndicator {
    UIButton *activeBtn = self.penButton;
    if (self.selectedTool == K93InkToolHighlighter) {
        activeBtn = self.highlighterButton;
    } else if (self.selectedTool == K93InkToolEraser) {
        activeBtn = self.eraserButton;
    }
    CGRect f = activeBtn.frame;
    if (CGRectIsEmpty(f)) return;
    self.activeToolPillView.frame = CGRectMake(floor(f.origin.x + 2.0), 6.0, floor(f.size.width - 4.0), 36.0);
    self.activeToolUnderlineView.frame = CGRectMake(floor(CGRectGetMidX(f) - 9.0), 40.0, 18.0, 2.0);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floor(CGRectGetWidth(self.bounds));
    CGFloat h = floor(CGRectGetHeight(self.bounds));
    self.capsuleBackgroundView.frame = CGRectMake(0.0, 0.0, w, h);

    /* Exact 422x48 px integer-snapped row:
     * 8 + 40*5 + 4 + 1 + 4 + 40*3 + 4 + 1 + 4 + 68 + 8 = 422 px */
    CGFloat btnW = 40.0;
    CGFloat btnH = 44.0;
    CGFloat btnY = floor((h - btnH) * 0.5);
    CGFloat x = 8.0;

    self.penButton.frame = CGRectMake(x, btnY, btnW, btnH);          x += btnW;
    self.highlighterButton.frame = CGRectMake(x, btnY, btnW, btnH);  x += btnW;
    self.eraserButton.frame = CGRectMake(x, btnY, btnW, btnH);       x += btnW;
    self.colorButton.frame = CGRectMake(x, btnY, btnW, btnH);        x += btnW;
    self.widthButton.frame = CGRectMake(x, btnY, btnW, btnH);        x += btnW;

    self.dividerLeft.frame = CGRectMake(x + 4.0, floor((h - 24.0) * 0.5), 1.0, 24.0);
    x += 9.0;

    self.undoButton.frame = CGRectMake(x, btnY, btnW, btnH);         x += btnW;
    self.redoButton.frame = CGRectMake(x, btnY, btnW, btnH);         x += btnW;
    self.clearButton.frame = CGRectMake(x, btnY, btnW, btnH);        x += btnW;

    self.dividerRight.frame = CGRectMake(x + 4.0, floor((h - 24.0) * 0.5), 1.0, 24.0);
    x += 9.0;

    CGFloat doneW = MAX(52.0, w - x - 8.0);
    self.doneButton.frame = CGRectMake(x, btnY, doneW, btnH);

    [self positionActiveToolIndicator];
    [self layoutPickerTray];
}

- (void)layoutPickerTray {
    CGFloat w = floor(CGRectGetWidth(self.bounds));
    if (self.trayMode == K93InkPickerTrayModeColor) {
        CGFloat trayW = 240.0;
        CGFloat trayH = 48.0;
        CGFloat trayX = floor(MAX(0.0, MIN(w - trayW, CGRectGetMidX(self.colorButton.frame) - trayW * 0.5)));
        self.pickerTrayView.frame = CGRectMake(trayX, -trayH - 8.0, trayW, trayH);
        self.pickerTrayBgView.frame = self.pickerTrayView.bounds;

        for (NSUInteger i = 0; i < self.colorSwatchButtons.count; i++) {
            UIButton *b = self.colorSwatchButtons[i];
            b.hidden = NO;
            b.frame = CGRectMake(10.0 + (CGFloat)i * 44.0, 2.0, 44.0, 44.0);
            self.colorSwatchDots[i].frame = CGRectMake(11.0, 11.0, 22.0, 22.0);
        }
        for (UIButton *wb in self.widthOptionButtons) {
            wb.hidden = YES;
        }
    } else if (self.trayMode == K93InkPickerTrayModeWidth) {
        CGFloat trayW = 228.0;
        CGFloat trayH = 48.0;
        CGFloat trayX = floor(MAX(0.0, MIN(w - trayW, CGRectGetMidX(self.widthButton.frame) - trayW * 0.5)));
        self.pickerTrayView.frame = CGRectMake(trayX, -trayH - 8.0, trayW, trayH);
        self.pickerTrayBgView.frame = self.pickerTrayView.bounds;

        for (UIButton *cb in self.colorSwatchButtons) {
            cb.hidden = YES;
        }
        CGFloat itemW = 68.0;
        for (NSUInteger i = 0; i < self.widthOptionButtons.count; i++) {
            UIButton *wb = self.widthOptionButtons[i];
            wb.hidden = NO;
            wb.frame = CGRectMake(8.0 + (CGFloat)i * (itemW + 4.0), 4.0, itemW, 40.0);
        }
    }
}

- (void)setTrayMode:(K93InkPickerTrayMode)mode animated:(BOOL)animated {
    _trayMode = mode;
    BOOL show = (mode != K93InkPickerTrayModeNone);
    if (show) {
        self.pickerTrayView.hidden = NO;
        [self layoutPickerTray];
    }
    void (^changes)(void) = ^{
        self.pickerTrayView.alpha = show ? 1.0 : 0.0;
    };
    void (^done)(BOOL) = ^(BOOL finished) {
        (void)finished;
        if (self.trayMode == K93InkPickerTrayModeNone) {
            self.pickerTrayView.hidden = YES;
        }
    };
    if (animated) {
        [UIView animateWithDuration:0.15 animations:changes completion:done];
    } else {
        changes();
        done(YES);
    }
}

- (void)dismissPickerTray {
    if (self.trayMode != K93InkPickerTrayModeNone) {
        [self setTrayMode:K93InkPickerTrayModeNone animated:YES];
    }
}

#pragma mark - Actions

- (void)handlePenTapped {
    [self dismissPickerTray];
    self.selectedTool = K93InkToolPen;
    if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectTool:)]) {
        [self.delegate inkToolbar:self didSelectTool:K93InkToolPen];
    }
    if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectWidthNorm:widthIndex:)]) {
        [self.delegate inkToolbar:self didSelectWidthNorm:self.selectedWidthNorm widthIndex:self.selectedWidthIndex];
    }
}

- (void)handleHighlighterTapped {
    [self dismissPickerTray];
    self.selectedTool = K93InkToolHighlighter;
    if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectTool:)]) {
        [self.delegate inkToolbar:self didSelectTool:K93InkToolHighlighter];
    }
    if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectWidthNorm:widthIndex:)]) {
        [self.delegate inkToolbar:self didSelectWidthNorm:self.selectedWidthNorm widthIndex:self.selectedWidthIndex];
    }
}

- (void)handleEraserTapped {
    [self dismissPickerTray];
    self.selectedTool = K93InkToolEraser;
    if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectTool:)]) {
        [self.delegate inkToolbar:self didSelectTool:K93InkToolEraser];
    }
}

- (void)handleColorButtonTapped {
    K93InkPickerTrayMode next = (self.trayMode == K93InkPickerTrayModeColor)
        ? K93InkPickerTrayModeNone : K93InkPickerTrayModeColor;
    [self setTrayMode:next animated:YES];
}

- (void)handleWidthButtonTapped {
    K93InkPickerTrayMode next = (self.trayMode == K93InkPickerTrayModeWidth)
        ? K93InkPickerTrayModeNone : K93InkPickerTrayModeWidth;
    [self setTrayMode:next animated:YES];
}

- (void)handlePickColor:(UIButton *)sender {
    self.selectedColorIndex = sender.tag;
    if (self.selectedTool == K93InkToolEraser) {
        self.selectedTool = K93InkToolPen;
        if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectTool:)]) {
            [self.delegate inkToolbar:self didSelectTool:K93InkToolPen];
        }
    }
    if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectColorARGB:)]) {
        [self.delegate inkToolbar:self didSelectColorARGB:self.selectedColorARGB];
    }
    [self dismissPickerTray];
}

- (void)handlePickWidth:(UIButton *)sender {
    self.selectedWidthIndex = sender.tag;
    if (self.selectedTool == K93InkToolEraser) {
        self.selectedTool = K93InkToolPen;
        if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectTool:)]) {
            [self.delegate inkToolbar:self didSelectTool:K93InkToolPen];
        }
    }
    if ([self.delegate respondsToSelector:@selector(inkToolbar:didSelectWidthNorm:widthIndex:)]) {
        [self.delegate inkToolbar:self didSelectWidthNorm:self.selectedWidthNorm widthIndex:self.selectedWidthIndex];
    }
    [self dismissPickerTray];
}

- (void)handleUndoTapped {
    [self dismissPickerTray];
    if ([self.delegate respondsToSelector:@selector(inkToolbarDidTapUndo:)]) {
        [self.delegate inkToolbarDidTapUndo:self];
    }
}

- (void)handleRedoTapped {
    [self dismissPickerTray];
    if ([self.delegate respondsToSelector:@selector(inkToolbarDidTapRedo:)]) {
        [self.delegate inkToolbarDidTapRedo:self];
    }
}

- (void)handleClearTapped {
    [self dismissPickerTray];
    if ([self.delegate respondsToSelector:@selector(inkToolbarDidTapClear:)]) {
        [self.delegate inkToolbarDidTapClear:self];
    }
}

- (void)handleDoneTapped {
    [self dismissPickerTray];
    if ([self.delegate respondsToSelector:@selector(inkToolbarDidTapDone:)]) {
        [self.delegate inkToolbarDidTapDone:self];
    }
}

@end

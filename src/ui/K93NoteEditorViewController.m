#import "K93NoteEditorViewController.h"
#import "K93ModalDismissHelper.h"

static CGFloat k93_noteEditorOnePixel(void) {
    CGFloat s = [UIScreen mainScreen].scale;
    return (s > 1.0) ? (1.0 / s) : 1.0;
}

static UIColor *k93_blendColors(UIColor *base, UIColor *tint, CGFloat tintWeight) {
    CGFloat r1 = 0.0, g1 = 0.0, b1 = 0.0, a1 = 1.0;
    CGFloat r2 = 0.0, g2 = 0.0, b2 = 0.0, a2 = 1.0;
    if (![base getRed:&r1 green:&g1 blue:&b1 alpha:&a1]) {
        CGFloat w = 0.5;
        [base getWhite:&w alpha:&a1];
        r1 = g1 = b1 = w;
    }
    if (![tint getRed:&r2 green:&g2 blue:&b2 alpha:&a2]) {
        CGFloat w = 0.5;
        [tint getWhite:&w alpha:&a2];
        r2 = g2 = b2 = w;
    }
    CGFloat w = MAX(0.0, MIN(1.0, tintWeight));
    return [UIColor colorWithRed:(r1 * (1.0 - w) + r2 * w)
                           green:(g1 * (1.0 - w) + g2 * w)
                            blue:(b1 * (1.0 - w) + b2 * w)
                           alpha:1.0];
}

@interface K93NoteEditorViewController () <UITextViewDelegate>
@property (nonatomic, copy) NSString *quoteText;
@property (nonatomic, copy) NSString *initialNoteText;
@property (nonatomic, assign) NSInteger selectedColorSlot;
@property (nonatomic, strong) K93Theme *theme;

@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIView *headerBar;
@property (nonatomic, strong) UIView *headerDivider;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) NSMutableArray<UIButton *> *swatchButtons;
@property (nonatomic, strong) NSMutableArray<UIView *> *swatchDots;

@property (nonatomic, strong) UIView *quoteContainer;
@property (nonatomic, strong) UIView *quoteStripe;
@property (nonatomic, strong) UILabel *quoteLabel;
@property (nonatomic, strong) UIView *quoteDivider;

@property (nonatomic, strong) UITextView *noteTextView;
@property (nonatomic, strong) UILabel *placeholderLabel;

@property (nonatomic, strong) UIView *footerBar;
@property (nonatomic, strong) UIView *footerDivider;
@property (nonatomic, strong) UIButton *cancelButton;
@property (nonatomic, strong) UIButton *removeNoteButton;
@property (nonatomic, strong) UIButton *deleteHighlightButton;
@property (nonatomic, strong) UIButton *saveButton;

@property (nonatomic, assign) CGFloat keyboardHeight;
@property (nonatomic, assign) BOOL didAutoFocus;
@end

@implementation K93NoteEditorViewController

- (instancetype)initWithQuote:(nullable NSString *)quote
                  initialNote:(nullable NSString *)initialNote
                    colorSlot:(NSInteger)colorSlot
                        theme:(K93Theme *)theme {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        NSString *cleanQuote = [quote stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        if (cleanQuote.length > 260) {
            cleanQuote = [[cleanQuote substringToIndex:260] stringByAppendingString:@"..."];
        }
        _quoteText = [cleanQuote copy];
        _initialNoteText = initialNote ? [initialNote copy] : @"";
        _theme = theme ?: [K93Theme currentGlobalTheme];
        NSInteger maxSlots = (NSInteger)MAX((NSUInteger)1, _theme.highlightColors.count);
        _selectedColorSlot = (colorSlot >= 0 && colorSlot < maxSlots) ? colorSlot : 0;
        _swatchButtons = [NSMutableArray array];
        _swatchDots = [NSMutableArray array];
        self.modalPresentationStyle = UIModalPresentationOverFullScreen;
        self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _noteTextView.delegate = nil;
}

- (void)presentOverViewController:(UIViewController *)presenter {
    if (!presenter) return;
    self.modalPresentationStyle = UIModalPresentationOverFullScreen;
    self.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    [presenter presentViewController:self animated:YES completion:nil];
}

- (UIColor *)activeHighlightColor {
    NSArray<UIColor *> *colors = self.theme.highlightColors;
    if (self.selectedColorSlot >= 0 && (NSUInteger)self.selectedColorSlot < colors.count) {
        return colors[(NSUInteger)self.selectedColorSlot];
    }
    return self.theme.highlightColor ?: [UIColor colorWithRed:0.96 green:0.88 blue:0.55 alpha:1.0];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.34];

    CGFloat px = k93_noteEditorOnePixel();

    self.cardView = [[UIView alloc] initWithFrame:CGRectZero];
    self.cardView.layer.cornerRadius = 8.0;
    self.cardView.layer.borderWidth = px;
    self.cardView.clipsToBounds = YES;
    [self.view addSubview:self.cardView];

    /* Header Bar */
    self.headerBar = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardView addSubview:self.headerBar];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:15.5];
    self.titleLabel.text = (self.initialNoteText.length > 0) ? @"Edit Note" : @"Note";
    [self.headerBar addSubview:self.titleLabel];

    NSUInteger slotCount = MIN((NSUInteger)4, self.theme.highlightColors.count);
    for (NSUInteger i = 0; i < slotCount; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = (NSInteger)i;
        btn.accessibilityLabel = [NSString stringWithFormat:@"Note color %lu", (unsigned long)(i + 1)];
        [btn addTarget:self action:@selector(handleSwatchTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(7.0, 11.0, 22.0, 22.0)];
        dot.layer.cornerRadius = 11.0;
        dot.layer.borderWidth = px;
        dot.userInteractionEnabled = NO;
        [btn addSubview:dot];

        [self.headerBar addSubview:btn];
        [self.swatchButtons addObject:btn];
        [self.swatchDots addObject:dot];
    }

    self.headerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardView addSubview:self.headerDivider];

    /* Quoted Passage Header */
    self.quoteContainer = [[UIView alloc] initWithFrame:CGRectZero];
    self.quoteContainer.hidden = (self.quoteText.length == 0);
    [self.cardView addSubview:self.quoteContainer];

    self.quoteStripe = [[UIView alloc] initWithFrame:CGRectZero];
    self.quoteStripe.layer.cornerRadius = 1.5;
    [self.quoteContainer addSubview:self.quoteStripe];

    self.quoteLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    UIFont *italicFont = [UIFont italicSystemFontOfSize:13.0] ?: [UIFont systemFontOfSize:13.0];
    self.quoteLabel.font = italicFont;
    self.quoteLabel.numberOfLines = 3;
    self.quoteLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.quoteLabel.text = self.quoteText;
    [self.quoteContainer addSubview:self.quoteLabel];

    self.quoteDivider = [[UIView alloc] initWithFrame:CGRectZero];
    self.quoteDivider.hidden = (self.quoteText.length == 0);
    [self.cardView addSubview:self.quoteDivider];

    /* Multi-Line Sticky Note UITextView */
    self.noteTextView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.noteTextView.backgroundColor = [UIColor clearColor];
    self.noteTextView.font = [UIFont systemFontOfSize:15.5];
    self.noteTextView.textContainerInset = UIEdgeInsetsMake(12.0, 14.0, 12.0, 14.0);
    self.noteTextView.alwaysBounceVertical = YES;
    self.noteTextView.keyboardAppearance = self.theme.isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceDefault;
    self.noteTextView.delegate = self;
    self.noteTextView.text = self.initialNoteText;
    [self.cardView addSubview:self.noteTextView];

    self.placeholderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.placeholderLabel.font = [UIFont systemFontOfSize:15.5];
    self.placeholderLabel.text = @"Write a note...";
    self.placeholderLabel.userInteractionEnabled = NO;
    self.placeholderLabel.hidden = (self.initialNoteText.length > 0);
    [self.noteTextView addSubview:self.placeholderLabel];

    /* Footer Action Bar */
    self.footerDivider = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardView addSubview:self.footerDivider];

    self.footerBar = [[UIView alloc] initWithFrame:CGRectZero];
    [self.cardView addSubview:self.footerBar];

    self.cancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.cancelButton setTitle:@"Cancel" forState:UIControlStateNormal];
    self.cancelButton.titleLabel.font = [UIFont systemFontOfSize:14.5];
    [self.cancelButton addTarget:self action:@selector(handleCancelTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.footerBar addSubview:self.cancelButton];

    self.removeNoteButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.removeNoteButton setTitle:@"Remove Note" forState:UIControlStateNormal];
    self.removeNoteButton.titleLabel.font = [UIFont systemFontOfSize:13.5];
    self.removeNoteButton.hidden = (self.initialNoteText.length == 0 || self.onRemoveNote == nil);
    [self.removeNoteButton addTarget:self action:@selector(handleRemoveNoteTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.footerBar addSubview:self.removeNoteButton];

    self.deleteHighlightButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.deleteHighlightButton setTitle:@"Delete Highlight" forState:UIControlStateNormal];
    self.deleteHighlightButton.titleLabel.font = [UIFont systemFontOfSize:13.5];
    self.deleteHighlightButton.hidden = (!self.allowDeleteHighlight || self.onDeleteHighlight == nil);
    [self.deleteHighlightButton addTarget:self action:@selector(handleDeleteHighlightTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.footerBar addSubview:self.deleteHighlightButton];

    self.saveButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.saveButton setTitle:@"Save" forState:UIControlStateNormal];
    self.saveButton.titleLabel.font = [UIFont boldSystemFontOfSize:15.0];
    [self.saveButton addTarget:self action:@selector(handleSaveTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.footerBar addSubview:self.saveButton];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleKeyboardWillChangeFrame:)
                                                 name:UIKeyboardWillChangeFrameNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleKeyboardWillHide:)
                                                 name:UIKeyboardWillHideNotification
                                               object:nil];

    [self applyPaletteForActiveColor];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self contentView:self.cardView];
    if (!self.didAutoFocus) {
        self.didAutoFocus = YES;
        [self.noteTextView becomeFirstResponder];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
    [self.view endEditing:YES];
}

- (void)applyPaletteForActiveColor {
    K93Theme *theme = self.theme;
    UIColor *hl = [self activeHighlightColor];
    CGFloat px = k93_noteEditorOnePixel();

    UIColor *cardBg = theme.isLightTheme
        ? k93_blendColors(theme.elevatedColor, hl, 0.30)
        : k93_blendColors(theme.elevatedColor, hl, 0.18);
    UIColor *headerBg = theme.isLightTheme
        ? k93_blendColors(theme.elevatedColor, hl, 0.44)
        : k93_blendColors(theme.elevatedColor, hl, 0.25);
    UIColor *borderCol = theme.isLightTheme
        ? k93_blendColors(theme.hairlineColor, hl, 0.40)
        : k93_blendColors(theme.hairlineColor, hl, 0.30);

    self.cardView.backgroundColor = cardBg;
    self.cardView.layer.borderColor = borderCol.CGColor;

    self.headerBar.backgroundColor = headerBg;
    self.headerDivider.backgroundColor = borderCol;
    self.titleLabel.textColor = theme.inkColor;

    NSArray<UIColor *> *colors = theme.highlightColors;
    for (NSUInteger i = 0; i < self.swatchDots.count; i++) {
        UIView *dot = self.swatchDots[i];
        dot.backgroundColor = (i < colors.count) ? colors[i] : hl;
        BOOL isSel = ((NSInteger)i == self.selectedColorSlot);
        dot.layer.borderWidth = isSel ? 2.0 : px;
        dot.layer.borderColor = isSel ? theme.inkColor.CGColor : theme.hairlineColor.CGColor;
    }

    self.quoteContainer.backgroundColor = [headerBg colorWithAlphaComponent:0.55];
    self.quoteStripe.backgroundColor = hl;
    self.quoteLabel.textColor = theme.mutedColor;
    self.quoteDivider.backgroundColor = borderCol;

    self.noteTextView.textColor = theme.inkColor;
    self.noteTextView.tintColor = theme.accentColor;
    self.placeholderLabel.textColor = [theme.mutedColor colorWithAlphaComponent:0.75];

    self.footerDivider.backgroundColor = borderCol;
    self.footerBar.backgroundColor = headerBg;

    [self.cancelButton setTitleColor:theme.mutedColor forState:UIControlStateNormal];
    [self.removeNoteButton setTitleColor:theme.mutedColor forState:UIControlStateNormal];
    UIColor *dangerCol = theme.isDark
        ? [UIColor colorWithRed:0.88 green:0.46 blue:0.46 alpha:1.0]
        : [UIColor colorWithRed:0.70 green:0.20 blue:0.20 alpha:1.0];
    [self.deleteHighlightButton setTitleColor:dangerCol forState:UIControlStateNormal];
    [self.saveButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutCardForCurrentBounds];
}

- (void)layoutCardForCurrentBounds {
    CGFloat vw = CGRectGetWidth(self.view.bounds);
    CGFloat vh = CGRectGetHeight(self.view.bounds);
    if (vw < 100.0 || vh < 100.0) return;

    CGFloat px = k93_noteEditorOnePixel();
    CGFloat topSafe = 28.0;
    CGFloat availH = MAX(220.0, vh - topSafe - self.keyboardHeight - 16.0);
    CGFloat cardW = MIN(460.0, MAX(280.0, vw - 40.0));
    CGFloat targetH = MIN(360.0, availH);
    CGFloat cardX = floor((vw - cardW) * 0.5);
    CGFloat cardY = floor(topSafe + MAX(0.0, (availH - targetH) * 0.42));

    self.cardView.frame = CGRectMake(cardX, cardY, cardW, targetH);

    /* Header (44pt) */
    CGFloat headerH = 44.0;
    self.headerBar.frame = CGRectMake(0.0, 0.0, cardW, headerH);
    CGFloat swatchW = 36.0;
    CGFloat swatchesTotalW = (CGFloat)self.swatchButtons.count * swatchW;
    CGFloat swatchStartX = cardW - 10.0 - swatchesTotalW;
    for (NSUInteger i = 0; i < self.swatchButtons.count; i++) {
        self.swatchButtons[i].frame = CGRectMake(swatchStartX + (CGFloat)i * swatchW, 0.0, swatchW, headerH);
        if (i < self.swatchDots.count) {
            self.swatchDots[i].frame = CGRectMake(floor((swatchW - 22.0) * 0.5), floor((headerH - 22.0) * 0.5), 22.0, 22.0);
        }
    }
    self.titleLabel.frame = CGRectMake(16.0, 0.0, MAX(80.0, swatchStartX - 24.0), headerH);
    self.headerDivider.frame = CGRectMake(0.0, headerH, cardW, px);

    CGFloat y = headerH + px;

    /* Quoted passage header */
    if (!self.quoteContainer.hidden) {
        CGFloat qTextW = MAX(100.0, cardW - 39.0);
        CGSize fit = [self.quoteLabel sizeThatFits:CGSizeMake(qTextW, 56.0)];
        CGFloat qH = MAX(32.0, MIN(62.0, ceil(fit.height) + 14.0));
        self.quoteContainer.frame = CGRectMake(0.0, y, cardW, qH);
        self.quoteStripe.frame = CGRectMake(14.0, 7.0, 3.0, qH - 14.0);
        self.quoteLabel.frame = CGRectMake(25.0, 6.0, qTextW, qH - 12.0);
        y += qH;
        self.quoteDivider.frame = CGRectMake(0.0, y, cardW, px);
        y += px;
    }

    /* Footer bar (46pt) */
    CGFloat footerH = 46.0;
    CGFloat footerY = targetH - footerH;
    self.footerDivider.frame = CGRectMake(0.0, footerY - px, cardW, px);
    self.footerBar.frame = CGRectMake(0.0, footerY, cardW, footerH);

    /* TextView occupies all space between header/quote and footer */
    CGFloat tvH = MAX(72.0, footerY - px - y);
    self.noteTextView.frame = CGRectMake(0.0, y, cardW, tvH);
    self.placeholderLabel.frame = CGRectMake(19.0, 12.0, MAX(100.0, cardW - 38.0), 22.0);

    /* Footer buttons (all >= 44pt height) */
    CGFloat cancelW = 72.0;
    CGFloat saveW = 72.0;
    self.cancelButton.frame = CGRectMake(8.0, 1.0, cancelW, 44.0);
    self.saveButton.frame = CGRectMake(cardW - saveW - 8.0, 1.0, saveW, 44.0);

    CGFloat midLeft = CGRectGetMaxX(self.cancelButton.frame) + 4.0;
    CGFloat midRight = CGRectGetMinX(self.saveButton.frame) - 4.0;
    CGFloat midAvail = MAX(0.0, midRight - midLeft);

    BOOL showRem = !self.removeNoteButton.hidden;
    BOOL showDel = !self.deleteHighlightButton.hidden;
    if (showRem && showDel) {
        CGFloat half = floor(midAvail * 0.5);
        self.removeNoteButton.frame = CGRectMake(midLeft, 1.0, half, 44.0);
        self.deleteHighlightButton.frame = CGRectMake(midLeft + half, 1.0, midAvail - half, 44.0);
    } else if (showRem) {
        self.removeNoteButton.frame = CGRectMake(midLeft, 1.0, midAvail, 44.0);
        self.deleteHighlightButton.frame = CGRectZero;
    } else if (showDel) {
        self.deleteHighlightButton.frame = CGRectMake(midLeft, 1.0, midAvail, 44.0);
        self.removeNoteButton.frame = CGRectZero;
    } else {
        self.removeNoteButton.frame = CGRectZero;
        self.deleteHighlightButton.frame = CGRectZero;
    }
}

#pragma mark - Keyboard Handling

- (void)handleKeyboardWillChangeFrame:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    CGRect endFrame = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect localEnd = [self.view convertRect:endFrame fromView:nil];
    CGFloat overlap = MAX(0.0, CGRectGetHeight(self.view.bounds) - CGRectGetMinY(localEnd));
    double dur = [info[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    self.keyboardHeight = overlap;
    [UIView animateWithDuration:MAX(0.12, dur) animations:^{
        [self layoutCardForCurrentBounds];
    }];
}

- (void)handleKeyboardWillHide:(NSNotification *)note {
    double dur = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    self.keyboardHeight = 0.0;
    [UIView animateWithDuration:MAX(0.12, dur) animations:^{
        [self layoutCardForCurrentBounds];
    }];
}

#pragma mark - UITextViewDelegate

- (void)textViewDidChange:(UITextView *)textView {
    self.placeholderLabel.hidden = (textView.text.length > 0);
}

#pragma mark - Actions

- (void)handleSwatchTapped:(UIButton *)sender {
    self.selectedColorSlot = sender.tag;
    [self applyPaletteForActiveColor];
}

- (void)handleSaveTapped {
    NSString *text = self.noteTextView.text ?: @"";
    NSInteger slot = self.selectedColorSlot;
    void (^cb)(NSString *, NSInteger) = [self.onSave copy];
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb(text, slot);
    }];
}

- (void)handleRemoveNoteTapped {
    void (^cb)(void) = [self.onRemoveNote copy];
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

- (void)handleDeleteHighlightTapped {
    void (^cb)(void) = [self.onDeleteHighlight copy];
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

- (void)handleCancelTapped {
    void (^cb)(void) = [self.onCancel copy];
    [self.view endEditing:YES];
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb();
    }];
}

@end

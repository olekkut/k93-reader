#import "K93CollectionsPopoverController.h"
#import "K93ModuleRegistry.h"
#import "K93GlassAssetFactory.h"
#import <math.h>

static NSString *k93_colPopMediaTitle(K93MediaScope scope) {
    switch (scope) {
        case K93MediaScopeAll:       return @"All Items";
        case K93MediaScopeBooks:     return @"Books";
        case K93MediaScopeDocuments: return @"PDF & DjVu";
        case K93MediaScopeComics:    return @"Comics";
        case K93MediaScopeAudio:     return @"Audiobooks";
    }
    return @"All Items";
}

static BOOL k93_colPopMediaEnabled(K93MediaScope scope, K93ModuleRegistry *reg) {
    switch (scope) {
        case K93MediaScopeAll:
            return YES;
        case K93MediaScopeBooks:
            return ([reg isModuleEnabled:K93ModuleIdEPUB] ||
                    [reg isModuleEnabled:K93ModuleIdFB2] ||
                    [reg isModuleEnabled:K93ModuleIdMOBI] ||
                    [reg isModuleEnabled:K93ModuleIdRTF] ||
                    [reg isModuleEnabled:K93ModuleIdHTML] ||
                    [reg isModuleEnabled:K93ModuleIdDOCX] ||
                    [reg isModuleEnabled:K93ModuleIdMarkdownTxt]);
        case K93MediaScopeDocuments:
            return ([reg isModuleEnabled:K93ModuleIdPDF] ||
                    [reg isModuleEnabled:K93ModuleIdDjVu]);
        case K93MediaScopeComics:
            return [reg isModuleEnabled:K93ModuleIdCBZ];
        case K93MediaScopeAudio:
            return [reg isModuleEnabled:K93ModuleIdAudiobook];
    }
    return YES;
}

static NSString *k93_colPopMediaIconName(K93MediaScope scope) {
    switch (scope) {
        case K93MediaScopeAll:       return @"grid";
        case K93MediaScopeBooks:     return @"book";
        case K93MediaScopeDocuments: return @"notes";
        case K93MediaScopeComics:    return @"density";
        case K93MediaScopeAudio:     return @"clock";
    }
    return @"grid";
}

@interface K93CollectionsRowCell : UITableViewCell
@property (nonatomic, strong) UIImageView *leadingIconView;
@end

@implementation K93CollectionsRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(nullable NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        self.selectedBackgroundView = [[UIView alloc] initWithFrame:CGRectZero];

        _leadingIconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _leadingIconView.contentMode = UIViewContentModeCenter;
        _leadingIconView.userInteractionEnabled = NO;
        [self.contentView addSubview:_leadingIconView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = floorf((float)CGRectGetWidth(self.contentView.bounds));
    CGFloat h = floorf((float)CGRectGetHeight(self.contentView.bounds));
    if (w < 40.0f || h < 16.0f) return;

    self.leadingIconView.frame = CGRectMake(14.0f, floorf((float)((h - 16.0f) * 0.5f)), 16.0f, 16.0f);
    CGFloat textX = 36.0f;
    CGFloat rightPad = (self.accessoryView != nil) ? 8.0f : 16.0f;
    CGFloat availW = MAX(40.0f, w - textX - rightPad);

    if (self.detailTextLabel.text.length > 0) {
        CGSize dsz = [self.detailTextLabel sizeThatFits:CGSizeMake(availW * 0.40f, 20.0f)];
        CGFloat detailW = ceilf((float)MIN(availW * 0.38f, dsz.width));
        CGFloat titleW = MAX(40.0f, availW - detailW - 8.0f);
        self.textLabel.frame = CGRectMake(textX, floorf((float)((h - 20.0f) * 0.5f)), titleW, 20.0f);
        self.detailTextLabel.frame = CGRectMake(w - rightPad - detailW, floorf((float)((h - 18.0f) * 0.5f)), detailW, 18.0f);
    } else {
        self.textLabel.frame = CGRectMake(textX, floorf((float)((h - 20.0f) * 0.5f)), availW, 20.0f);
        self.detailTextLabel.frame = CGRectZero;
    }
}

@end

@interface K93CollectionsPopoverController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) UILabel *headerTitleLabel;
@property (nonatomic, strong) UIButton *resetButton;
@property (nonatomic, strong) UIView *headerHairline;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, copy) NSArray<NSNumber *> *enabledMediaScopes;
@property (nonatomic, strong) UIImage *checkmarkImage;
@end

@implementation K93CollectionsPopoverController

- (instancetype)initWithTheme:(nullable K93Theme *)theme {
    self = [super initWithTheme:theme];
    if (self) {
        _selectedMediaScope = K93MediaScopeAll;
        _selectedBrowseMode = K93LibraryBrowseModeGrid;
        _selectedStatusFilter = K93LibraryStatusFilterAll;
        _groupSeriesEnabled = YES;
        _selectedCollectionId = 0;
        _collections = @[];
        self.usesFrostedBackdrop = YES;
        self.dismissesOnBackgroundTap = YES;
    }
    return self;
}

- (BOOL)usesPopoverGlassStyle {
    return YES;
}

- (BOOL)hasNonDefaultFilters {
    return (self.selectedMediaScope != K93MediaScopeAll ||
            self.selectedBrowseMode != K93LibraryBrowseModeGrid ||
            self.selectedStatusFilter != K93LibraryStatusFilterAll ||
            self.selectedCollectionId > 0);
}

- (void)rebuildMediaScopes {
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    NSArray<NSNumber *> *all = @[
        @(K93MediaScopeAll),
        @(K93MediaScopeBooks),
        @(K93MediaScopeDocuments),
        @(K93MediaScopeComics),
        @(K93MediaScopeAudio)
    ];
    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:all.count];
    for (NSNumber *n in all) {
        if (k93_colPopMediaEnabled((K93MediaScope)n.integerValue, reg)) {
            [out addObject:n];
        }
    }
    self.enabledMediaScopes = out;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self rebuildMediaScopes];

    self.headerView = [[UIView alloc] initWithFrame:CGRectZero];
    self.headerView.backgroundColor = [UIColor clearColor];
    [self.cardContainerView addSubview:self.headerView];

    self.headerTitleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.headerTitleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:16.0f] ?: [UIFont boldSystemFontOfSize:16.0f];
    self.headerTitleLabel.text = @"Collections";
    self.headerTitleLabel.backgroundColor = [UIColor clearColor];
    [self.headerView addSubview:self.headerTitleLabel];

    self.resetButton = [UIButton buttonWithType:UIButtonTypeCustom];
    [self.resetButton setTitle:@"Reset" forState:UIControlStateNormal];
    self.resetButton.titleLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
    self.resetButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    [self.resetButton addTarget:self action:@selector(handleResetTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.headerView addSubview:self.resetButton];

    self.headerHairline = [[UIView alloc] initWithFrame:CGRectZero];
    [self.headerView addSubview:self.headerHairline];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = 44.0f;
    self.tableView.separatorInset = UIEdgeInsetsMake(0.0f, 36.0f, 0.0f, 16.0f);
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, 1.0f, 8.0f)];
    self.tableView.showsVerticalScrollIndicator = YES;
    [self.cardContainerView addSubview:self.tableView];

    [self applyTheme:self.theme];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.tableView flashScrollIndicators];
}

- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap {
    (void)keyboardOverlap;
    CGFloat w = CGRectGetWidth(bounds);
    CGFloat h = CGRectGetHeight(bounds);
    BOOL isLandscape = (w > h);
    CGFloat x = isLandscape ? 24.0f : 16.0f;
    CGFloat y = 80.0f;
    CGFloat cardW = floorf((float)MIN(320.0f, MAX(240.0f, w - x * 2.0f)));
    CGFloat maxH = floorf((float)MIN(460.0f, MAX(220.0f, h - y - 24.0f)));
    return CGRectMake(x, y, cardW, maxH);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect cb = self.cardContainerView.bounds;
    CGFloat w = floorf((float)CGRectGetWidth(cb));
    CGFloat h = floorf((float)CGRectGetHeight(cb));
    if (w < 40.0f || h < 40.0f) return;

    CGFloat headerH = 48.0f;
    self.headerView.frame = CGRectMake(0.0f, 0.0f, w, headerH);
    self.resetButton.hidden = ![self hasNonDefaultFilters];
    CGFloat resetW = self.resetButton.hidden ? 0.0f : 72.0f;
    self.headerTitleLabel.frame = CGRectMake(16.0f, 0.0f, MAX(80.0f, w - 32.0f - resetW), headerH);
    self.resetButton.frame = CGRectMake(w - 16.0f - 72.0f, 2.0f, 72.0f, 44.0f);
    self.headerHairline.frame = CGRectMake(0.0f, headerH - 1.0f, w, 1.0f);

    self.tableView.frame = CGRectMake(0.0f, headerH, w, MAX(0.0f, h - headerH - 4.0f));
}

- (void)applyTheme:(K93Theme *)theme {
    [super applyTheme:theme];
    K93Theme *t = theme ?: [K93Theme currentGlobalTheme];
    self.headerTitleLabel.textColor = t.primaryOnGlassColor;
    [self.resetButton setTitleColor:t.accentOnGlassColor forState:UIControlStateNormal];
    self.headerHairline.backgroundColor = t.outerBorderColor;
    self.tableView.separatorColor = t.outerBorderColor;
    self.tableView.indicatorStyle = t.isDark ? UIScrollViewIndicatorStyleWhite : UIScrollViewIndicatorStyleDefault;
    self.checkmarkImage = [K93GlassAssetFactory vectorIconNamed:@"check" color:t.accentOnGlassColor];
    [self.tableView reloadData];
}

- (void)handleResetTapped {
    void (^cb)(void) = self.onResetAllFilters;
    [self dismissOverlayWithCompletion:^{
        if (cb) cb();
    }];
}

- (void)groupSeriesSwitchChanged:(UISwitch *)sender {
    self.groupSeriesEnabled = sender.isOn;
    if (self.onToggleGroupSeries) {
        self.onToggleGroupSeries(sender.isOn);
    }
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 4;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch (section) {
        case 0: return (NSInteger)self.enabledMediaScopes.count;
        case 1: return 6; /* Grid, Series, Group Series switch, Authors, Collections, Folders */
        case 2: return 4; /* All, Unread, Reading, Finished */
        case 3: return (NSInteger)self.collections.count + 1; /* User collections + "+ New Collection" */
        default: return 0;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return 28.0f;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    CGFloat w = floorf((float)CGRectGetWidth(tableView.bounds));
    UIView *hdr = [[UIView alloc] initWithFrame:CGRectMake(0.0f, 0.0f, w, 28.0f)];
    hdr.backgroundColor = [UIColor clearColor];

    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(16.0f, 6.0f, MAX(80.0f, w - 32.0f), 18.0f)];
    lbl.font = [UIFont fontWithName:@"HelveticaNeue-Bold" size:12.0f] ?: [UIFont boldSystemFontOfSize:12.0f];
    lbl.textColor = self.theme.secondaryOnGlassColor;
    lbl.backgroundColor = [UIColor clearColor];
    switch (section) {
        case 0: lbl.text = @"Media Scope"; break;
        case 1: lbl.text = @"Browse Mode"; break;
        case 2: lbl.text = @"Reading Status"; break;
        default: lbl.text = @"My Collections"; break;
    }
    [hdr addSubview:lbl];
    return hdr;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    K93Theme *t = self.theme ?: [K93Theme currentGlobalTheme];

    /* Special switch row: Section 1, Row 2 = Group Series */
    if (indexPath.section == 1 && indexPath.row == 2) {
        K93CollectionsRowCell *cell = (K93CollectionsRowCell *)[tableView dequeueReusableCellWithIdentifier:@"ColSwitchCell"];
        if (!cell) {
            cell = [[K93CollectionsRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ColSwitchCell"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
            [sw addTarget:self action:@selector(groupSeriesSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        }
        cell.leadingIconView.image = [K93GlassAssetFactory vectorIconNamed:@"density" size:16.0f color:t.secondaryOnGlassColor];
        cell.textLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:14.0f] ?: [UIFont systemFontOfSize:14.0f];
        cell.textLabel.textColor = t.secondaryOnGlassColor;
        cell.textLabel.text = @"Group Series in Grid";
        UISwitch *sw = (UISwitch *)cell.accessoryView;
        if ([sw isKindOfClass:[UISwitch class]]) {
            sw.onTintColor = t.accentOnGlassColor;
            sw.on = self.groupSeriesEnabled;
        }
        [cell setNeedsLayout];
        return cell;
    }

    K93CollectionsRowCell *cell = (K93CollectionsRowCell *)[tableView dequeueReusableCellWithIdentifier:@"ColRowCell"];
    if (!cell) {
        cell = [[K93CollectionsRowCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ColRowCell"];
    }
    cell.selectedBackgroundView.backgroundColor = t.activePillFillColor;
    cell.textLabel.font = [UIFont fontWithName:@"HelveticaNeue-Medium" size:15.0f] ?: [UIFont systemFontOfSize:15.0f];
    cell.textLabel.textColor = t.primaryOnGlassColor;
    cell.detailTextLabel.font = [UIFont fontWithName:@"HelveticaNeue" size:13.0f] ?: [UIFont systemFontOfSize:13.0f];
    cell.detailTextLabel.textColor = t.secondaryOnGlassColor;
    cell.detailTextLabel.text = @"";
    cell.accessoryView = nil;

    BOOL checked = NO;
    NSString *iconName = @"grid";
    BOOL accentIcon = NO;

    if (indexPath.section == 0) {
        K93MediaScope sc = (K93MediaScope)self.enabledMediaScopes[(NSUInteger)indexPath.row].integerValue;
        cell.textLabel.text = k93_colPopMediaTitle(sc);
        iconName = k93_colPopMediaIconName(sc);
        checked = (sc == self.selectedMediaScope && self.selectedCollectionId == 0);
    } else if (indexPath.section == 1) {
        K93LibraryBrowseMode mode = K93LibraryBrowseModeGrid;
        switch (indexPath.row) {
            case 0: cell.textLabel.text = @"Grid / Titles"; mode = K93LibraryBrowseModeGrid; iconName = @"grid"; break;
            case 1: cell.textLabel.text = @"Series";        mode = K93LibraryBrowseModeSeries; iconName = @"chapters"; break;
            case 3: cell.textLabel.text = @"Authors";       mode = K93LibraryBrowseModeAuthors; iconName = @"info"; break;
            case 4: cell.textLabel.text = @"Collections";   mode = K93LibraryBrowseModeCollections; iconName = @"book"; break;
            default: cell.textLabel.text = @"Folders";      mode = K93LibraryBrowseModeFolders; iconName = @"storage"; break;
        }
        checked = (mode == self.selectedBrowseMode && self.selectedCollectionId == 0);
    } else if (indexPath.section == 2) {
        K93LibraryStatusFilter sf = (K93LibraryStatusFilter)indexPath.row;
        switch (sf) {
            case K93LibraryStatusFilterAll:      cell.textLabel.text = @"All"; iconName = @"list"; break;
            case K93LibraryStatusFilterUnread:   cell.textLabel.text = @"Unread"; iconName = @"book"; break;
            case K93LibraryStatusFilterReading:  cell.textLabel.text = @"Reading"; iconName = @"lineguide"; break;
            case K93LibraryStatusFilterFinished: cell.textLabel.text = @"Finished"; iconName = @"check"; break;
        }
        checked = (sf == self.selectedStatusFilter);
    } else {
        if ((NSUInteger)indexPath.row < self.collections.count) {
            K93Collection *col = self.collections[(NSUInteger)indexPath.row];
            cell.textLabel.text = col.name;
            iconName = @"chapters";
            if (col.bookCount > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%ld", (long)col.bookCount];
            }
            checked = (self.selectedCollectionId > 0 && self.selectedCollectionId == col.collectionId);
        } else {
            cell.textLabel.text = @"New Collection";
            cell.textLabel.textColor = t.accentOnGlassColor;
            iconName = @"plus";
            accentIcon = YES;
            checked = NO;
        }
    }

    UIColor *iconColor = (checked || accentIcon) ? t.accentOnGlassColor : t.secondaryOnGlassColor;
    cell.leadingIconView.image = [K93GlassAssetFactory vectorIconNamed:iconName size:16.0f color:iconColor];

    if (checked && self.checkmarkImage) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:self.checkmarkImage];
        iv.frame = CGRectMake(0.0f, 0.0f, 16.0f, 16.0f);
        cell.accessoryView = iv;
    }

    [cell setNeedsLayout];
    return cell;
}

#pragma mark - UITableViewDelegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1 && indexPath.row == 2) {
        return;
    }

    if (indexPath.section == 0 && (NSUInteger)indexPath.row < self.enabledMediaScopes.count) {
        K93MediaScope sc = (K93MediaScope)self.enabledMediaScopes[(NSUInteger)indexPath.row].integerValue;
        void (^cb)(K93MediaScope) = self.onSelectMediaScope;
        [self dismissOverlayWithCompletion:^{
            if (cb) cb(sc);
        }];
        return;
    }

    if (indexPath.section == 1) {
        K93LibraryBrowseMode mode = K93LibraryBrowseModeGrid;
        switch (indexPath.row) {
            case 0: mode = K93LibraryBrowseModeGrid; break;
            case 1: mode = K93LibraryBrowseModeSeries; break;
            case 3: mode = K93LibraryBrowseModeAuthors; break;
            case 4: mode = K93LibraryBrowseModeCollections; break;
            default: mode = K93LibraryBrowseModeFolders; break;
        }
        void (^cb)(K93LibraryBrowseMode) = self.onSelectBrowseMode;
        [self dismissOverlayWithCompletion:^{
            if (cb) cb(mode);
        }];
        return;
    }

    if (indexPath.section == 2) {
        K93LibraryStatusFilter sf = (K93LibraryStatusFilter)indexPath.row;
        void (^cb)(K93LibraryStatusFilter) = self.onSelectStatusFilter;
        [self dismissOverlayWithCompletion:^{
            if (cb) cb(sf);
        }];
        return;
    }

    if (indexPath.section == 3) {
        if ((NSUInteger)indexPath.row < self.collections.count) {
            K93Collection *col = self.collections[(NSUInteger)indexPath.row];
            void (^cb)(K93Collection *) = self.onSelectCollection;
            [self dismissOverlayWithCompletion:^{
                if (cb) cb(col);
            }];
        } else {
            void (^cb)(void) = self.onRequestNewCollection;
            [self dismissOverlayWithCompletion:^{
                if (cb) cb();
            }];
        }
    }
}

@end

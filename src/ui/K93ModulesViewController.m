#import "K93ModulesViewController.h"
#import "K93ModuleRegistry.h"
#import "K93LibraryManager.h"
#import "K93ModalDismissHelper.h"

@interface K93ModulesViewController ()
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, copy) NSArray<K93ModuleDescriptor *> *formatModules;
@property (nonatomic, copy) NSArray<K93ModuleDescriptor *> *featureModules;
@end

@implementation K93ModulesViewController

- (instancetype)initWithTheme:(nullable K93Theme *)theme {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _theme = theme ?: [K93Theme currentGlobalTheme];
        _formatModules = @[];
        _featureModules = @[];
        self.title = @"Modules & Extensions";
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];

    if (self.navigationController && self.navigationController.viewControllers.firstObject == self) {
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(dismissSelf)];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleRegistryChanged:)
                                                 name:K93ModuleRegistryDidChangeNotification
                                               object:nil];

    [self applyThemeStyling];
    [self reloadModules];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
}

- (void)applyThemeStyling {
    UIColor *bg = self.theme.libraryBackgroundColor;
    self.view.backgroundColor = bg;
    self.tableView.backgroundColor = bg;
    self.tableView.separatorColor = self.theme.borderColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = self.theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = self.theme.libraryCardColor;
        bar.tintColor = self.theme.accentColor;
        bar.titleTextAttributes = @{ NSForegroundColorAttributeName: self.theme.textColor };
    }
}

- (void)reloadModules {
    K93ModuleRegistry *reg = [K93ModuleRegistry sharedRegistry];
    self.formatModules = [reg formatModules] ?: @[];
    self.featureModules = [reg featureModules] ?: @[];
    [self.tableView reloadData];
}

- (void)handleRegistryChanged:(NSNotification *)note {
    (void)note;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self reloadModules];
    });
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (nullable K93ModuleDescriptor *)descriptorForIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && (NSUInteger)indexPath.row < self.formatModules.count) {
        return self.formatModules[(NSUInteger)indexPath.row];
    }
    if (indexPath.section == 1 && (NSUInteger)indexPath.row < self.featureModules.count) {
        return self.featureModules[(NSUInteger)indexPath.row];
    }
    return nil;
}

- (void)moduleSwitchChanged:(UISwitch *)sender {
    NSInteger section = sender.tag / 1000;
    NSInteger row = sender.tag % 1000;
    NSIndexPath *ip = [NSIndexPath indexPathForRow:row inSection:section];
    K93ModuleDescriptor *desc = [self descriptorForIndexPath:ip];
    if (!desc) return;

    [[K93ModuleRegistry sharedRegistry] setModule:desc.moduleId enabled:sender.isOn];

    if (desc.category == K93ModuleCategoryFormat) {
        [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:nil];
    }
    if (self.onModulesChanged) {
        self.onModulesChanged();
    }
}

- (void)resetAllModulesAction {
    [[K93ModuleRegistry sharedRegistry] resetAllModulesToDefaults];
    [[K93LibraryManager sharedManager] scanLibraryAsyncWithCompletion:nil];
    [self reloadModules];
    if (self.onModulesChanged) {
        self.onModulesChanged();
    }
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return (NSInteger)self.formatModules.count;
    if (section == 1) return (NSInteger)self.featureModules.count;
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return @"Format Modules";
    if (section == 1) return @"Feature Modules";
    return @"Defaults";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) {
        return @"Disabling a format skips its files during library scanning, hides its filter chip, and keeps its engine uninitialized.";
    }
    if (section == 1) {
        return @"Disabling Control Center immediately stops the local web server. Changes take effect right away.";
    }
    return nil;
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        ((UITableViewHeaderFooterView *)view).textLabel.textColor = self.theme.secondaryTextColor;
    }
}

- (void)tableView:(UITableView *)tableView willDisplayFooterView:(UIView *)view forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        ((UITableViewHeaderFooterView *)view).textLabel.textColor = self.theme.secondaryTextColor;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    return (indexPath.section < 2) ? 58.0 : 46.0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section < 2) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ModuleToggleCell"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"ModuleToggleCell"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectZero];
            [sw addTarget:self action:@selector(moduleSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
        }
        cell.backgroundColor = self.theme.libraryCardColor;
        cell.textLabel.font = [UIFont systemFontOfSize:15.0];
        cell.textLabel.textColor = self.theme.textColor;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:12.0];
        cell.detailTextLabel.textColor = self.theme.secondaryTextColor;
        cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingTail;

        K93ModuleDescriptor *desc = [self descriptorForIndexPath:indexPath];
        cell.textLabel.text = desc.displayName ?: @"";

        if (desc.category == K93ModuleCategoryFormat && desc.fileExtensions.count > 0) {
            NSMutableArray<NSString *> *dotted = [NSMutableArray arrayWithCapacity:desc.fileExtensions.count];
            for (NSString *ext in desc.fileExtensions) {
                [dotted addObject:[NSString stringWithFormat:@".%@", ext]];
            }
            NSString *extList = [dotted componentsJoinedByString:@", "];
            if (desc.summary.length > 0) {
                cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ (%@)", desc.summary, extList];
            } else {
                cell.detailTextLabel.text = extList;
            }
        } else {
            cell.detailTextLabel.text = desc.summary ?: @"";
        }

        UISwitch *sw = (UISwitch *)cell.accessoryView;
        if ([sw isKindOfClass:[UISwitch class]]) {
            sw.onTintColor = self.theme.accentColor;
            sw.tag = indexPath.section * 1000 + indexPath.row;
            sw.on = desc.enabled;
        }
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ModuleResetCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:@"ModuleResetCell"];
    }
    cell.backgroundColor = self.theme.libraryCardColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15.5];
    cell.textLabel.textAlignment = NSTextAlignmentCenter;
    cell.textLabel.text = @"Reset All Modules to Defaults";
    cell.textLabel.textColor = self.theme.accentColor;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2 && indexPath.row == 0) {
        [self resetAllModulesAction];
    }
}

@end

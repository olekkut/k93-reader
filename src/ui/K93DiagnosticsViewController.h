#import <UIKit/UIKit.h>
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93DiagnosticsViewController : UITableViewController

@property (nonatomic, copy, nullable) void (^onCachesCleared)(void);
@property (nonatomic, copy, nullable) void (^onOpenModules)(void);

- (instancetype)initWithTheme:(nullable K93Theme *)theme;
- (void)refreshMetrics;

@end

NS_ASSUME_NONNULL_END

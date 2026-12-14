#import <UIKit/UIKit.h>
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93ModulesViewController : UITableViewController

@property (nonatomic, copy, nullable) void (^onModulesChanged)(void);

- (instancetype)initWithTheme:(nullable K93Theme *)theme;

@end

NS_ASSUME_NONNULL_END

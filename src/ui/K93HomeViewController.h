#import <UIKit/UIKit.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93HomeViewController : UIViewController

@property (nonatomic, assign) CGFloat bottomContentInset;
@property (nonatomic, copy, readonly) NSString *leftPillTitle;
@property (nonatomic, assign, readonly) NSInteger dailyGoalMinutes;
@property (nonatomic, assign, readonly) NSInteger yearlyBooksGoal;

@property (nonatomic, copy, nullable) void (^onOpenBook)(K93Book *book);
@property (nonatomic, copy, nullable) void (^onShowBookMenu)(K93Book *book, CGRect sourceRect, UIView *sourceView);
@property (nonatomic, copy, nullable) void (^onShellStateChanged)(void);

- (void)reloadHomeData;
- (void)presentGoalSettingsPrompt;
- (void)presentYearlyBookGoalPicker;
- (void)presentDailyGoalPicker;

@end

NS_ASSUME_NONNULL_END

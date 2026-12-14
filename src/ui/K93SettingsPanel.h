#import <UIKit/UIKit.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93SettingsPanelMode) {
    K93SettingsPanelModeText = 0,
    K93SettingsPanelModePDF  = 1,
    K93SettingsPanelModeCBZ  = 2
};

typedef void (^K93SettingsChangedBlock)(K93BookSettings *settings);

@interface K93SettingsPanel : UIViewController

@property (nonatomic, copy, nullable) K93SettingsChangedBlock onSettingsChanged;

/* Optional v0.3.0 callback & state for the slim reading progress bar toggle (Text/PDF/CBZ). */
@property (nonatomic, assign) BOOL showProgressBar;
@property (nonatomic, copy, nullable) void (^onProgressBarChanged)(BOOL showProgressBar);

- (instancetype)initWithSettings:(K93BookSettings *)settings mode:(K93SettingsPanelMode)mode;

/*
 * Present as an iPad-native compact floating frosted card anchored neatly below the top-right
 * Aa button (in presenter.view coordinates), keeping the live page visible behind it.
 * Tapping outside the card dismisses it smoothly.
 */
- (void)presentAsFloatingCardFromViewController:(UIViewController *)presenter
                                     anchorRect:(CGRect)anchorRect;

- (void)dismissFloatingCardAnimated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END

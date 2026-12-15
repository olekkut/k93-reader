#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93TapZoneConfig.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93SettingsPanelMode) {
    K93SettingsPanelModeText = 0,
    K93SettingsPanelModePDF  = 1,
    K93SettingsPanelModeCBZ  = 2
};

typedef void (^K93SettingsChangedBlock)(K93BookSettings *settings);

/*
 * Refined 320 x 396pt Aa Popover (UIPopoverPresentationController with theme-matched
 * arrow backgroundColor, calibrated elevated surface, 1px hairline divider, ZERO blur).
 * Tab 1 "Type": Brightness, 5 Theme swatches, Font picker (K93FontManager), A-/pt/A+, Line Height.
 * Tab 2 "Page": Margins (48/72/96pt), Columns (Auto/1/2), Alignment, Remember Per-Book, Footer.
 * All interactive controls enforce >= 44 x 44pt touch targets.
 */
@interface K93SettingsPanel : UIViewController <UIPopoverPresentationControllerDelegate>

@property (nonatomic, copy, nullable) K93SettingsChangedBlock onSettingsChanged;

/* Reading progress bar toggle state & callback (Text/PDF/CBZ). */
@property (nonatomic, assign) BOOL showProgressBar;
@property (nonatomic, copy, nullable) void (^onProgressBarChanged)(BOOL showProgressBar);

/* v0.5.0 Remember Per-Book toggle state & callback (synchronized with settings.rememberPerBook). */
@property (nonatomic, assign) BOOL rememberPerBook;
@property (nonatomic, copy, nullable) void (^onRememberPerBookChanged)(BOOL rememberPerBook);

/* v0.6.0 PDF/DjVu manual crop editor & study settings reset callbacks. */
@property (nonatomic, copy, nullable) void (^onRequestManualCrop)(void);
@property (nonatomic, copy, nullable) void (^onResetStudySettings)(void);

/* v0.7.0 Tap-Zone profile state & callback (persisted globally in NSUserDefaults). */
@property (nonatomic, assign) K93TapProfile tapProfile;
@property (nonatomic, copy, nullable) void (^onTapProfileChanged)(K93TapProfile profile);

/* v0.8.0 Optional Right Screen-Edge Gesture preference (Off default / Font Size / Page Scrub). */
@property (nonatomic, assign) K93RightEdgeGesture rightEdgeGesture;
@property (nonatomic, copy, nullable) void (^onRightEdgeGestureChanged)(K93RightEdgeGesture mode);

- (instancetype)initWithSettings:(K93BookSettings *)settings mode:(K93SettingsPanelMode)mode;

/*
 * Present as a 320 x 396pt iOS 8 UIPopoverPresentationController anchored to sourceRect in
 * sourceView, with popoverPresentationController.backgroundColor matched to active theme.
 */
- (void)presentAsPopoverFromViewController:(UIViewController *)presenter
                                sourceView:(UIView *)sourceView
                                sourceRect:(CGRect)sourceRect;

/* Backwards-compatible convenience wrapper presenting the 320 x 396pt popover from presenter.view. */
- (void)presentAsFloatingCardFromViewController:(UIViewController *)presenter
                                     anchorRect:(CGRect)anchorRect;

- (void)dismissFloatingCardAnimated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END

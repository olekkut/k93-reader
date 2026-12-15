#import <UIKit/UIKit.h>
#import "K93OverlayViewController.h"
#import "K93BookModel.h"
#import "K93TapZoneConfig.h"
#import "K93PageStageMath.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93SettingsPanelMode) {
    K93SettingsPanelModeText = 0,
    K93SettingsPanelModePDF  = 1,
    K93SettingsPanelModeCBZ  = 2
};

typedef void (^K93SettingsChangedBlock)(K93BookSettings *settings);

/*
 * Secondary Power Sheet: Customize (Blueprint Section 2.4 & 3.1).
 * 542 x 520 px max centered floating glass card over one-shot K93FrostedBackdrop.
 * Sticky 48 px header (< Back, Customize, Done) over 4 clean grouped cards:
 *   1) Typography (2-row wrapping font chip grid, Text Size, Bold/Override, Line Spacing,
 *      Margins, Paragraph Spacing, First-Line Indent, Alignment, Remember Per-Book)
 *   2) Layout & Motion (Turn Mode: Instant | Slide | Scroll, Landscape 2-Col Reflow,
 *      CoreText Hyphenation, or PDF/CBZ direction & spread)
 *   3) Navigation & Chrome (Tap Zones, Right-Edge Gesture, Reading Footer, Chapter Progress Track)
 *   4) Document Tools (PDF/DjVu: Fit/Auto Crop, Manual Crop, Article Flow, vImage Scan Enhance,
 *      Dark-Mode Scan Invert, Reset Scan Enhancements)
 */
@interface K93CustomizeSheetViewController : K93OverlayViewController

@property (nonatomic, copy, nullable) K93SettingsChangedBlock onSettingsChanged;
@property (nonatomic, assign) K93PageTurnMode pageTurnMode;
@property (nonatomic, copy, nullable) void (^onPageTurnModeChanged)(K93PageTurnMode mode);

@property (nonatomic, assign) BOOL showProgressBar;
@property (nonatomic, copy, nullable) void (^onProgressBarChanged)(BOOL showProgressBar);

@property (nonatomic, assign) BOOL rememberPerBook;
@property (nonatomic, copy, nullable) void (^onRememberPerBookChanged)(BOOL rememberPerBook);

@property (nonatomic, assign) K93TapProfile tapProfile;
@property (nonatomic, copy, nullable) void (^onTapProfileChanged)(K93TapProfile profile);

@property (nonatomic, assign) K93RightEdgeGesture rightEdgeGesture;
@property (nonatomic, copy, nullable) void (^onRightEdgeGestureChanged)(K93RightEdgeGesture mode);

@property (nonatomic, copy, nullable) void (^onRequestManualCrop)(void);
@property (nonatomic, copy, nullable) void (^onResetStudySettings)(void);
@property (nonatomic, copy, nullable) void (^onBackToThemesAndSettings)(K93BookSettings *latestSettings);

/* Optional: scroll directly to Document Tools section when launched from Reader More menu. */
@property (nonatomic, assign) BOOL scrollToDocumentToolsOnAppear;

- (instancetype)initWithSettings:(K93BookSettings *)settings
                            mode:(K93SettingsPanelMode)mode;

@end

NS_ASSUME_NONNULL_END

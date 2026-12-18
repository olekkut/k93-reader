#import <UIKit/UIKit.h>
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * K93OverlayViewController
 * Custom themed modal base controller for K93Reader v1.0.0 (zero system white alerts,
 * zero live blur views, zero full-screen background blur, zero CoreAnimation drop shadows).
 *
 * Presents with UIModalPresentationOverFullScreen + animated:NO and drives a 180 ms
 * ease-out alpha/scale card transition over a sharp, unblurred screen with a light
 * translucent dismiss scrim (alpha = 0.14, or 0.0 when clearScrim == YES).
 * Any one-shot K93FrostedBackdrop is cropped strictly to cardContainerView.frame and
 * displayed ONLY inside cardContainerView (automatically freed on dismiss and rotation).
 */
@interface K93OverlayViewController : UIViewController

@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, weak, nullable) UIView *backdropSourceView;
@property (nonatomic, assign) BOOL usesFrostedBackdrop;
@property (nonatomic, assign) BOOL clearScrim; /* YES => alpha 0.0 clear scrim (live unblurred page preview) */
@property (nonatomic, assign) BOOL dismissesOnBackgroundTap;
@property (nonatomic, copy, nullable) void (^onDismiss)(void);

@property (nonatomic, assign, readonly) CGFloat activeScrimAlpha;
@property (nonatomic, strong, readonly) UIImageView *frostedBackdropImageView;
@property (nonatomic, strong, readonly) UIControl *scrimControl;
@property (nonatomic, strong, readonly) UIView *cardContainerView;
@property (nonatomic, strong, readonly) UIImageView *cardBackgroundImageView;

- (instancetype)initWithTheme:(nullable K93Theme *)theme;

- (void)presentFromViewController:(UIViewController *)presenter;
- (void)presentFromViewController:(UIViewController *)presenter
                       completion:(nullable void (^)(void))completion;
- (void)dismissOverlayWithCompletion:(nullable void (^)(void))completion;

/* Clipped card-only frosted backdrop capture/release (also usable in headless preview rendering). */
- (void)captureBackdropFromView:(nullable UIView *)sourceView;
- (void)releaseFrostedBackdrop;

/* Subclass customization hooks */
- (BOOL)usesPopoverGlassStyle;
- (CGRect)targetCardFrameForContainerBounds:(CGRect)bounds keyboardOverlap:(CGFloat)keyboardOverlap;
- (void)layoutCardContents;
- (void)applyTheme:(K93Theme *)theme;

@end

#pragma mark - K93ThemedMenuController

typedef NS_ENUM(NSInteger, K93MenuActionStyle) {
    K93MenuActionStyleDefault     = 0,
    K93MenuActionStyleDestructive = 1,
    K93MenuActionStyleCancel      = 2
};

@interface K93MenuAction : NSObject

@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) NSString *subtitle;
@property (nonatomic, copy, nullable) NSString *detailText;
@property (nonatomic, copy, nullable) NSString *iconName;
@property (nonatomic, assign) K93MenuActionStyle style;
@property (nonatomic, assign) BOOL checked;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign, getter=isSectionHeader) BOOL sectionHeader;
@property (nonatomic, copy, nullable) void (^handler)(void);

+ (instancetype)actionWithTitle:(NSString *)title
                          style:(K93MenuActionStyle)style
                        handler:(nullable void (^)(void))handler;

+ (instancetype)actionWithTitle:(NSString *)title
                       iconName:(nullable NSString *)iconName
                          style:(K93MenuActionStyle)style
                        handler:(nullable void (^)(void))handler;

+ (instancetype)actionWithTitle:(NSString *)title
                       subtitle:(nullable NSString *)subtitle
                          style:(K93MenuActionStyle)style
                        checked:(BOOL)checked
                        handler:(nullable void (^)(void))handler;

+ (instancetype)actionWithTitle:(NSString *)title
                       subtitle:(nullable NSString *)subtitle
                     detailText:(nullable NSString *)detailText
                          style:(K93MenuActionStyle)style
                        checked:(BOOL)checked
                        handler:(nullable void (^)(void))handler;

+ (instancetype)actionWithTitle:(NSString *)title
                       subtitle:(nullable NSString *)subtitle
                     detailText:(nullable NSString *)detailText
                       iconName:(nullable NSString *)iconName
                          style:(K93MenuActionStyle)style
                        checked:(BOOL)checked
                        handler:(nullable void (^)(void))handler;

+ (instancetype)cancelActionWithTitle:(nullable NSString *)title
                              handler:(nullable void (^)(void))handler;

+ (instancetype)sectionHeaderWithTitle:(NSString *)title;

@end

@compatibility_alias K93OverlayAction K93MenuAction;

@interface K93ThemedMenuController : K93OverlayViewController

@property (nonatomic, copy, nullable) NSString *menuTitle;
@property (nonatomic, copy, nullable) NSString *menuMessage;
@property (nonatomic, copy, readonly) NSArray<K93MenuAction *> *actions;
@property (nonatomic, assign) CGFloat preferredWidth; /* default 320.0 */
@property (nonatomic, assign) CGFloat maxHeight;      /* default 640.0 (fits up to 9 rows cleanly) */
@property (nonatomic, strong, readonly) UITableView *tableView;

- (instancetype)initWithTitle:(nullable NSString *)title
                      message:(nullable NSString *)message
                        theme:(nullable K93Theme *)theme;

- (void)addAction:(K93MenuAction *)action;
- (void)setAnchorView:(nullable UIView *)sourceView rect:(CGRect)sourceRect;
- (void)setAnchorBarButtonItem:(nullable UIBarButtonItem *)barButtonItem;

+ (instancetype)presentMenuFrom:(UIViewController *)presenter
                          title:(nullable NSString *)title
                        message:(nullable NSString *)message
                        actions:(NSArray<K93MenuAction *> *)actions
                     sourceView:(nullable UIView *)sourceView
                     sourceRect:(CGRect)sourceRect
                          theme:(nullable K93Theme *)theme;

+ (instancetype)presentMenuFrom:(UIViewController *)presenter
                          title:(nullable NSString *)title
                        message:(nullable NSString *)message
                        actions:(NSArray<K93MenuAction *> *)actions
                  barButtonItem:(nullable UIBarButtonItem *)barButtonItem
                          theme:(nullable K93Theme *)theme;

@end

#pragma mark - K93ThemedAlertController

typedef NS_ENUM(NSInteger, K93AlertButtonStyle) {
    K93AlertButtonStyleDefault     = 0,
    K93AlertButtonStylePrimary     = 1,
    K93AlertButtonStyleDestructive = 2,
    K93AlertButtonStyleCancel      = 3
};

@interface K93AlertButton : NSObject

@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) K93AlertButtonStyle style;
@property (nonatomic, copy, nullable) void (^handler)(void);

+ (instancetype)buttonWithTitle:(NSString *)title
                          style:(K93AlertButtonStyle)style
                        handler:(nullable void (^)(void))handler;

@end

@interface K93ThemedAlertController : K93OverlayViewController

@property (nonatomic, copy, nullable) NSString *alertTitle;
@property (nonatomic, copy, nullable) NSString *alertMessage;
@property (nonatomic, copy, readonly) NSArray<K93AlertButton *> *buttons;
@property (nonatomic, assign) CGFloat preferredWidth; /* default 360.0 */

- (instancetype)initWithTitle:(nullable NSString *)title
                      message:(nullable NSString *)message
                        theme:(nullable K93Theme *)theme;

- (void)addButton:(K93AlertButton *)button;

+ (instancetype)presentAlertFrom:(UIViewController *)presenter
                           title:(nullable NSString *)title
                         message:(nullable NSString *)message
                         buttons:(NSArray<K93AlertButton *> *)buttons
                           theme:(nullable K93Theme *)theme;

+ (instancetype)presentNoticeFrom:(UIViewController *)presenter
                            title:(nullable NSString *)title
                          message:(nullable NSString *)message
                          okTitle:(nullable NSString *)okTitle
                            theme:(nullable K93Theme *)theme
                       completion:(nullable void (^)(void))completion;

+ (instancetype)presentConfirmFrom:(UIViewController *)presenter
                             title:(nullable NSString *)title
                           message:(nullable NSString *)message
                      confirmTitle:(NSString *)confirmTitle
                       destructive:(BOOL)destructive
                       cancelTitle:(nullable NSString *)cancelTitle
                             theme:(nullable K93Theme *)theme
                         onConfirm:(nullable void (^)(void))onConfirm;

@end

#pragma mark - K93ThemedPromptController

@interface K93PromptFieldConfig : NSObject

@property (nonatomic, copy, nullable) NSString *label;
@property (nonatomic, copy, nullable) NSString *placeholder;
@property (nonatomic, copy, nullable) NSString *initialText;
@property (nonatomic, assign) UIKeyboardType keyboardType;
@property (nonatomic, assign) UITextAutocapitalizationType autocapitalizationType;
@property (nonatomic, assign) UITextAutocorrectionType autocorrectionType;
@property (nonatomic, assign) BOOL secureTextEntry;
@property (nonatomic, assign) UITextFieldViewMode clearButtonMode;

+ (instancetype)fieldWithPlaceholder:(nullable NSString *)placeholder
                         initialText:(nullable NSString *)initialText
                        keyboardType:(UIKeyboardType)keyboardType;

@end

@interface K93ThemedPromptController : K93OverlayViewController

@property (nonatomic, copy, nullable) NSString *promptTitle;
@property (nonatomic, copy, nullable) NSString *promptMessage;
@property (nonatomic, copy) NSString *confirmTitle;
@property (nonatomic, copy) NSString *cancelTitle;
@property (nonatomic, assign) BOOL destructiveConfirm;
@property (nonatomic, assign) CGFloat preferredWidth; /* default 380.0 */
@property (nonatomic, copy, readonly) NSArray<UITextField *> *textFields;
@property (nonatomic, copy, nullable) void (^onSubmit)(NSArray<NSString *> *values);
@property (nonatomic, copy, nullable) void (^onCancel)(void);

- (instancetype)initWithTitle:(nullable NSString *)title
                      message:(nullable NSString *)message
                       fields:(NSArray<K93PromptFieldConfig *> *)fields
                 confirmTitle:(nullable NSString *)confirmTitle
                  cancelTitle:(nullable NSString *)cancelTitle
                        theme:(nullable K93Theme *)theme;

+ (instancetype)presentPromptFrom:(UIViewController *)presenter
                            title:(nullable NSString *)title
                          message:(nullable NSString *)message
                      placeholder:(nullable NSString *)placeholder
                      initialText:(nullable NSString *)initialText
                     keyboardType:(UIKeyboardType)keyboardType
                     confirmTitle:(nullable NSString *)confirmTitle
                            theme:(nullable K93Theme *)theme
                         onSubmit:(void (^)(NSString *value))onSubmit;

+ (instancetype)presentTwoFieldPromptFrom:(UIViewController *)presenter
                                    title:(nullable NSString *)title
                                  message:(nullable NSString *)message
                               firstField:(K93PromptFieldConfig *)firstField
                              secondField:(K93PromptFieldConfig *)secondField
                             confirmTitle:(nullable NSString *)confirmTitle
                                    theme:(nullable K93Theme *)theme
                                 onSubmit:(void (^)(NSString *firstValue, NSString *secondValue))onSubmit;

@end

#pragma mark - K93WheelRollerView

@class K93WheelRollerView;

@protocol K93WheelRollerViewDataSource <NSObject>
- (NSInteger)numberOfRowsInWheelRollerView:(K93WheelRollerView *)wheelView;
- (NSString *)wheelRollerView:(K93WheelRollerView *)wheelView titleForRow:(NSInteger)row;
@end

@protocol K93WheelRollerViewDelegate <NSObject>
@optional
- (void)wheelRollerView:(K93WheelRollerView *)wheelView didSelectRow:(NSInteger)row;
@end

@interface K93WheelRollerView : UIView

@property (nonatomic, weak, nullable) id<K93WheelRollerViewDataSource> dataSource;
@property (nonatomic, weak, nullable) id<K93WheelRollerViewDelegate> delegate;
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, strong, readonly) UITableView *tableView;
@property (nonatomic, strong, readonly) UIView *pickerSelectionHighlightView;
@property (nonatomic, assign, readonly) NSInteger selectedRow;
@property (nonatomic, assign, readonly) CGFloat rowHeight;
@property (nonatomic, assign) BOOL soundFeedbackEnabled;

- (instancetype)initWithFrame:(CGRect)frame theme:(nullable K93Theme *)theme;
- (void)applyTheme:(K93Theme *)theme;
- (void)reloadData;
- (void)selectRow:(NSInteger)row animated:(BOOL)animated;

/* Compatible helper API */
- (NSInteger)numberOfComponents;
- (NSInteger)numberOfRowsInComponent:(NSInteger)component;
- (NSInteger)selectedRowInComponent:(NSInteger)component;
- (void)reloadAllComponents;
- (void)selectRow:(NSInteger)row inComponent:(NSInteger)component animated:(BOOL)animated;

@end

#pragma mark - K93ThemedNumberPickerController

@interface K93ThemedNumberPickerController : K93OverlayViewController

@property (nonatomic, copy, nullable) NSString *pickerTitle;
@property (nonatomic, copy, nullable) NSString *pickerMessage;
@property (nonatomic, copy, nullable) NSString *unitLabel;
@property (nonatomic, copy, nullable) NSString *singularUnitLabel;
@property (nonatomic, assign) NSInteger minimumValue;
@property (nonatomic, assign) NSInteger maximumValue;
@property (nonatomic, assign) NSInteger stepperStep;
@property (nonatomic, assign) NSInteger wheelStep;
@property (nonatomic, assign) NSInteger currentValue;
@property (nonatomic, copy) NSString *confirmTitle;
@property (nonatomic, copy) NSString *cancelTitle;
@property (nonatomic, assign) CGFloat preferredWidth; /* default 360.0 */

@property (nonatomic, assign, readonly) BOOL isKeyboardMode;
@property (nonatomic, strong, readonly) K93WheelRollerView *pickerView;
@property (nonatomic, strong, readonly) UIButton *decrementButton;
@property (nonatomic, strong, readonly) UIButton *incrementButton;
@property (nonatomic, strong, readonly) UIButton *keyboardToggleButton;
@property (nonatomic, strong, readonly) UITextField *numericTextField;
@property (nonatomic, strong, readonly) UILabel *valueReadoutLabel;

@property (nonatomic, copy, nullable) void (^onConfirm)(NSInteger value);
@property (nonatomic, copy, nullable) void (^onCancel)(void);

- (instancetype)initWithTitle:(nullable NSString *)title
                      message:(nullable NSString *)message
                 minimumValue:(NSInteger)minimumValue
                 maximumValue:(NSInteger)maximumValue
                 initialValue:(NSInteger)initialValue
                  stepperStep:(NSInteger)stepperStep
                    unitLabel:(nullable NSString *)unitLabel
                 confirmTitle:(nullable NSString *)confirmTitle
                        theme:(nullable K93Theme *)theme;

- (void)incrementValue;
- (void)decrementValue;
- (void)setKeyboardModeEnabled:(BOOL)enabled animated:(BOOL)animated;

+ (instancetype)presentNumberPickerFrom:(UIViewController *)presenter
                                  title:(nullable NSString *)title
                                message:(nullable NSString *)message
                           minimumValue:(NSInteger)minimumValue
                           maximumValue:(NSInteger)maximumValue
                           initialValue:(NSInteger)initialValue
                            stepperStep:(NSInteger)stepperStep
                              unitLabel:(nullable NSString *)unitLabel
                           confirmTitle:(nullable NSString *)confirmTitle
                                  theme:(nullable K93Theme *)theme
                              onConfirm:(void (^)(NSInteger value))onConfirm;

@end

#pragma mark - K93ApplianceKit v2.0.0 Overlay Bridge Subclasses & Toast

@interface K93MenuSheetController : K93ThemedMenuController
@end

@interface K93AlertSheetController : K93ThemedAlertController
@end

@interface K93ToastView : UIView

@property (nonatomic, copy, readonly) NSString *message;
@property (nonatomic, copy, readonly, nullable) NSString *iconName;

+ (K93ToastView *)showInView:(UIView *)parentView
                     message:(NSString *)message
                       theme:(nullable K93Theme *)theme;

+ (K93ToastView *)showInView:(UIView *)parentView
                     message:(NSString *)message
                    iconName:(nullable NSString *)iconName
                       theme:(nullable K93Theme *)theme
                    duration:(NSTimeInterval)duration;

- (void)dismissAnimated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END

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

- (instancetype)initWithSettings:(K93BookSettings *)settings mode:(K93SettingsPanelMode)mode;

@end

NS_ASSUME_NONNULL_END

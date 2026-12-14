#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93CoreTextPaginator.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93Theme : NSObject

@property (nonatomic, assign, readonly) K93ThemeMode mode;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, strong, readonly) UIColor *backgroundColor;
@property (nonatomic, strong, readonly) UIColor *surfaceColor;
@property (nonatomic, strong, readonly) UIColor *textColor;
@property (nonatomic, strong, readonly) UIColor *secondaryTextColor;
@property (nonatomic, strong, readonly) UIColor *accentColor;
@property (nonatomic, strong, readonly) UIColor *borderColor;
@property (nonatomic, strong, readonly) UIColor *chromeBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *codeBackgroundColor;
@property (nonatomic, strong, readonly) UIColor *highlightColor;
@property (nonatomic, assign, readonly) UIStatusBarStyle statusBarStyle;
@property (nonatomic, assign, readonly) BOOL isDark;

+ (instancetype)themeForMode:(K93ThemeMode)mode;
+ (NSArray<K93Theme *> *)allThemes;

- (void)applyToTextLayoutConfig:(K93TextLayoutConfig *)config;

@end

NS_ASSUME_NONNULL_END

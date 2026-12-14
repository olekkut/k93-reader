#import <UIKit/UIKit.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93DictionaryViewController : UIViewController

@property (nonatomic, assign) K93ThemeMode themeMode;

- (instancetype)initWithInitialWord:(nullable NSString *)word;
- (instancetype)initWithInitialWord:(nullable NSString *)word
                           language:(nullable NSString *)language
                          themeMode:(K93ThemeMode)themeMode;

/* Convenience helper to present inside a UINavigationController (formSheet on iPad). */
+ (void)presentFromViewController:(UIViewController *)presenter
                      initialWord:(nullable NSString *)word
                        themeMode:(K93ThemeMode)themeMode;

@end

NS_ASSUME_NONNULL_END

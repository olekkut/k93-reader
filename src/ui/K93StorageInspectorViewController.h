#import <UIKit/UIKit.h>
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * GNOME-style flat disk usage inspector for K93Reader storage categories
 * (Books, Audiobooks, Cover Cache, Dictionaries, Fonts, SQLite DB) and
 * sortable per-book storage breakdown with one-tap cache clear, stats reset,
 * and book deletion. Zero drop shadows, zero blur, < 50 KB RAM.
 */
@interface K93StorageInspectorViewController : UIViewController

@property (nonatomic, copy, nullable) void (^onStorageChanged)(void);

- (instancetype)initWithTheme:(nullable K93Theme *)theme;

@end

NS_ASSUME_NONNULL_END

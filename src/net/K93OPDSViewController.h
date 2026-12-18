#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93OPDSClient.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93OPDSViewController : UIViewController

@property (nonatomic, assign) K93ThemeMode themeMode;
@property (nonatomic, assign) BOOL embeddedInShell;
@property (nonatomic, assign) CGFloat bottomContentInset;

/* Optional callback invoked when user taps "Open Book" after downloading in the Book Detail Sheet.
 * When nil, automatically falls back to opening via the enclosing K93RootShellViewController. */
@property (nonatomic, copy, nullable) void (^onOpenBook)(K93Book *book);

/* Inspectable Storefront state (for UI & self-test verification). */
@property (nonatomic, assign, readonly) K93DiscoverCategory activeCategory;
@property (nonatomic, assign, readonly) BOOL isGridMode;
@property (nonatomic, strong, readonly, nullable) K93OPDSCatalog *activeCatalog;
@property (nonatomic, strong, readonly, nullable) K93OPDSFeed *activeFeed;
@property (nonatomic, strong, readonly) UICollectionView *coverGridCollectionView;
@property (nonatomic, strong, readonly) UITableView *listTableView;
@property (nonatomic, strong, readonly) UITextField *inlineSearchField;

/* Shell helpers for floating top-left Catalogs pill. */
- (void)promptAddCustomCatalog;
- (void)presentCatalogsMenuFromSourceView:(nullable UIView *)sourceView rect:(CGRect)rect;

/* Storefront navigation & preview/testing helpers. */
- (void)selectCategory:(K93DiscoverCategory)category;
- (void)setGridModeEnabled:(BOOL)gridMode;
- (void)openCatalog:(K93OPDSCatalog *)catalog;
- (void)displayFeed:(K93OPDSFeed *)feed forSourceTitle:(nullable NSString *)title;
- (void)seedOfflinePreviewCatalog;

/* Initialize showing integrated Discover Storefront. */
- (instancetype)initWithCatalogList;
- (instancetype)initWithCatalogListForThemeMode:(K93ThemeMode)themeMode;

/* Initialize drilling into a specific feed URL (also works cleanly inside storefront). */
- (instancetype)initWithFeedURL:(NSString *)urlString title:(NSString *)title;
- (instancetype)initWithFeedURL:(NSString *)urlString
                          title:(NSString *)title
                      themeMode:(K93ThemeMode)themeMode;
- (instancetype)initWithFeedURL:(NSString *)urlString
                          title:(NSString *)title
                       username:(nullable NSString *)username
                       password:(nullable NSString *)password
                      themeMode:(K93ThemeMode)themeMode;

@end

NS_ASSUME_NONNULL_END

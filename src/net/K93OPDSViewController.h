#import <UIKit/UIKit.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface K93OPDSViewController : UITableViewController

@property (nonatomic, assign) K93ThemeMode themeMode;
@property (nonatomic, assign) BOOL embeddedInShell;
@property (nonatomic, assign) CGFloat bottomContentInset;

/* Shell helpers for floating top-left Catalogs pill */
- (void)promptAddCustomCatalog;
- (void)presentCatalogsMenuFromSourceView:(nullable UIView *)sourceView rect:(CGRect)rect;

/* Initialize showing saved root OPDS catalogs. */
- (instancetype)initWithCatalogList;
- (instancetype)initWithCatalogListForThemeMode:(K93ThemeMode)themeMode;

/* Initialize drilling into a specific OPDS Atom feed URL. */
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

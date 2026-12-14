#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface K93OPDSViewController : UITableViewController

/* Initialize showing saved root OPDS catalogs. */
- (instancetype)initWithCatalogList;

/* Initialize drilling into a specific OPDS Atom feed URL. */
- (instancetype)initWithFeedURL:(NSString *)urlString title:(NSString *)title;

@end

NS_ASSUME_NONNULL_END

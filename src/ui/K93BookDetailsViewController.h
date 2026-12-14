#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

@class K93BookDetailsViewController;

@protocol K93BookDetailsViewControllerDelegate <NSObject>
@optional
- (void)bookDetails:(K93BookDetailsViewController *)vc didRequestOpenBook:(K93Book *)book;
- (void)bookDetails:(K93BookDetailsViewController *)vc didRequestRenameBook:(K93Book *)book;
- (void)bookDetails:(K93BookDetailsViewController *)vc didRequestResetProgressForBook:(K93Book *)book;
- (void)bookDetails:(K93BookDetailsViewController *)vc didRequestDeleteBook:(K93Book *)book;
@end

@interface K93BookDetailsViewController : UITableViewController

@property (nonatomic, strong, readonly) K93Book *book;
@property (nonatomic, weak, nullable) id<K93BookDetailsViewControllerDelegate> delegate;

- (instancetype)initWithBook:(K93Book *)book
                  coverImage:(nullable UIImage *)coverImage
                       theme:(K93Theme *)theme;

- (void)refreshWithBook:(K93Book *)updatedBook;

@end

NS_ASSUME_NONNULL_END

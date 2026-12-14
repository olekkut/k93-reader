#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93DjVuDocument.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * Hardware-accelerated CATiledLayer view for crisp 1.0x -> 8.0x DjVu zoom.
 * Calls K93DjVuDocument::createTileImageForPage: on background tile threads
 * so only visible 512x512 tiles are decoded at zoomed resolution.
 */
@interface K93TiledDjVuView : UIView

- (void)configureWithDocument:(nullable K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme;

/* Invalidates pending tile draws and detaches document reference safely. */
- (void)cancelAndClear;

@end

NS_ASSUME_NONNULL_END

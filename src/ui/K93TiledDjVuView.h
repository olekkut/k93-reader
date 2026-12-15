#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import "K93BookModel.h"
#import "K93DjVuDocument.h"

NS_ASSUME_NONNULL_BEGIN

/*
 * Hardware-accelerated K93FastTiledLayer view for crisp 1.0x -> 8.0x DjVu zoom.
 * Calls K93DjVuDocument::createTileImageForPage: on background tile threads
 * so only visible 256x256 tiles are decoded at zoomed resolution with fadeDuration = 0.0,
 * generation cancellation, and safe tiledLayer.delegate = nil teardown.
 */
@interface K93TiledDjVuView : UIView

@property (nonatomic, readonly, strong, nullable) K93DjVuDocument *djvuDocument;
@property (nonatomic, readonly, assign) NSInteger pageIndex;
@property (nonatomic, readonly, assign) CGRect cropRect;
@property (nonatomic, readonly, assign) K93ThemeMode themeMode;
@property (nonatomic, readonly, assign) K93ScanEnhanceConfig enhanceConfig;

- (instancetype)initWithFrame:(CGRect)frame
                     document:(K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme;

- (instancetype)initWithFrame:(CGRect)frame
                     document:(K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig;

- (void)configureWithDocument:(nullable K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                        theme:(K93ThemeMode)theme;

- (void)configureWithDocument:(nullable K93DjVuDocument *)document
                    pageIndex:(NSInteger)pageIndex
                     cropRect:(CGRect)cropRect
                enhanceConfig:(K93ScanEnhanceConfig)enhanceConfig;

/* Invalidates pending tile draws and detaches document reference safely. */
- (void)cancelAndClear;

/* Cancels in-flight CATiledLayer draws and detaches layer delegate safely prior to removal/dealloc. */
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END

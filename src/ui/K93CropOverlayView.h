#import <UIKit/UIKit.h>
#import "K93BookModel.h"
#import "K93Theme.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93CropApplyTarget) {
    K93CropApplyTargetOdd  = 0,
    K93CropApplyTargetEven = 1,
    K93CropApplyTargetBoth = 2
};

/*
 * Flat 1px interactive manual crop overlay (zero drop shadows, zero blur) for PDF & DjVu:
 * - 4 edge-midpoint handles with >= 44x44pt touch hit areas
 * - Center drag inside the crop frame to translate while clamping within [0.0, 1.0]
 * - Faint Article Flow slice preview lines matching active K93ArticleFlowMode
 * - Apply: Odd | Even | Both + Reset + Cancel actions
 */
@interface K93CropOverlayView : UIView

@property (nonatomic, assign) CGRect normalizedCropRect; /* top-left origin in [0.0, 1.0] */
@property (nonatomic, assign) K93ArticleFlowMode articleFlowMode;
@property (nonatomic, assign) K93ReadingDirection readingDirection;
@property (nonatomic, assign) NSInteger pageNumberOneBased;

@property (nonatomic, copy, nullable) void (^onApplyCrop)(CGRect normalizedCropRect, K93CropApplyTarget target);
@property (nonatomic, copy, nullable) void (^onResetCrop)(void);
@property (nonatomic, copy, nullable) void (^onCancel)(void);

- (instancetype)initWithFrame:(CGRect)frame
                    pageImage:(nullable UIImage *)pageImage
           initialNormalizedCrop:(CGRect)initialCrop
                  articleFlow:(K93ArticleFlowMode)articleFlow
             readingDirection:(K93ReadingDirection)direction
                        theme:(K93Theme *)theme;

- (void)applyTheme:(K93Theme *)theme;

@end

NS_ASSUME_NONNULL_END

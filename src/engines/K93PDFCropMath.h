#ifndef K93_PDF_CROP_MATH_H
#define K93_PDF_CROP_MATH_H

#include "K93ArticleFlow.h"
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Pure-C crop mode constants matching K93PDFCropMode in K93BookModel.h */
enum {
    K93_CROP_MODE_NONE              = 0,
    K93_CROP_MODE_FIT_WIDTH         = 1,
    K93_CROP_MODE_FIT_PAGE          = 2,
    K93_CROP_MODE_AUTO_CROP         = 3,
    K93_CROP_MODE_AUTO_CROP_ODDEVEN = 4,
    K93_CROP_MODE_MANUAL            = 5,
    K93_CROP_MODE_MANUAL_ODDEVEN    = 6
};

/* Pure-C apply target constants matching K93CropApplyTarget in K93CropOverlayView.h */
enum {
    K93_CROP_TARGET_ODD  = 0,
    K93_CROP_TARGET_EVEN = 1,
    K93_CROP_TARGET_BOTH = 2
};

typedef struct {
    double x;
    double y;
    double w;
    double h;
} K93CropRectD;

/* Returns true when two normalized crop rects match within 1e-4 tolerance (treating empty/zero rects as equal). */
bool k93_crop_norm_rect_equal(K93NormRect a, K93NormRect b);

/* Returns true when a normalized rect represents a non-empty custom crop region. */
bool k93_crop_norm_rect_is_valid(K93NormRect r);

/*
 * Applies a manual crop selection (Odd / Even / Both) to cropMode, oddNorm, and evenNorm:
 * - Both: sets cropMode = MANUAL, sets both oddNorm & evenNorm to clamped pickedNorm.
 * - Odd:  sets cropMode = MANUAL_ODDEVEN, updates oddNorm to clamped pickedNorm (preserves evenNorm).
 * - Even: sets cropMode = MANUAL_ODDEVEN, updates evenNorm to clamped pickedNorm (preserves oddNorm).
 */
void k93_crop_apply_target(int target,
                           K93NormRect pickedNorm,
                           int *ioCropMode,
                           K93NormRect *ioOddNorm,
                           K93NormRect *ioEvenNorm);

/*
 * Resolves the effective page-space crop rectangle for manual crop modes.
 * - pageIndexZeroBased: 0,2,4... are 1-based Odd pages (p.1, p.3, p.5); 1,3,5... are Even pages (p.2, p.4, p.6).
 * - topLeftOrigin == 0: PDF bottom-left upright coordinates (y = (1 - (ny + nh)) * fullH).
 * - topLeftOrigin != 0: DjVu top-left pixel coordinates (y = ny * fullH).
 * Returns fullPageBox when cropMode is not manual or the selected parity rect is empty.
 */
K93CropRectD k93_crop_resolve_manual_rect(int pageIndexZeroBased,
                                          int cropMode,
                                          K93NormRect oddNorm,
                                          K93NormRect evenNorm,
                                          K93CropRectD fullPageBox,
                                          int topLeftOrigin);

/*
 * Computes aspect-fitted viewport target size for a crop rectangle inside viewport (FitPage / Manual / FitWidth).
 */
void k93_crop_compute_target_size(K93CropRectD cropRect,
                                  double viewportW,
                                  double viewportH,
                                  int cropMode,
                                  double *outTargetW,
                                  double *outTargetH);

/*
 * Computes explicit X/Y drawing scale factors mapping cropRect into targetW x targetH
 * (scales BOTH down and UP cleanly, unlike CoreGraphics CGPDFPageGetDrawingTransform which caps at 1.0x).
 */
void k93_crop_compute_draw_scale(K93CropRectD cropRect,
                                 double targetW,
                                 double targetH,
                                 double *outScaleX,
                                 double *outScaleY);

#ifdef __cplusplus
}
#endif

#endif /* K93_PDF_CROP_MATH_H */

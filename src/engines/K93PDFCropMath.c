#include "K93PDFCropMath.h"
#include <math.h>
#include <stddef.h>

bool k93_crop_norm_rect_is_valid(K93NormRect r) {
    if (!isfinite(r.x) || !isfinite(r.y) || !isfinite(r.w) || !isfinite(r.h)) {
        return false;
    }
    return (r.w > 0.01 && r.h > 0.01);
}

bool k93_crop_norm_rect_equal(K93NormRect a, K93NormRect b) {
    bool aValid = k93_crop_norm_rect_is_valid(a);
    bool bValid = k93_crop_norm_rect_is_valid(b);
    if (!aValid && !bValid) {
        return true;
    }
    if (aValid != bValid) {
        return false;
    }
    const double eps = 1e-4;
    return (fabs(a.x - b.x) <= eps &&
            fabs(a.y - b.y) <= eps &&
            fabs(a.w - b.w) <= eps &&
            fabs(a.h - b.h) <= eps);
}

void k93_crop_apply_target(int target,
                           K93NormRect pickedNorm,
                           int *ioCropMode,
                           K93NormRect *ioOddNorm,
                           K93NormRect *ioEvenNorm) {
    K93NormRect clamped = k93_norm_rect_clamp(pickedNorm);
    if (target == K93_CROP_TARGET_BOTH) {
        if (ioCropMode != NULL) *ioCropMode = K93_CROP_MODE_MANUAL;
        if (ioOddNorm != NULL) *ioOddNorm = clamped;
        if (ioEvenNorm != NULL) *ioEvenNorm = clamped;
    } else if (target == K93_CROP_TARGET_ODD) {
        if (ioCropMode != NULL) *ioCropMode = K93_CROP_MODE_MANUAL_ODDEVEN;
        if (ioOddNorm != NULL) *ioOddNorm = clamped;
    } else {
        if (ioCropMode != NULL) *ioCropMode = K93_CROP_MODE_MANUAL_ODDEVEN;
        if (ioEvenNorm != NULL) *ioEvenNorm = clamped;
    }
}

K93CropRectD k93_crop_resolve_manual_rect(int pageIndexZeroBased,
                                          int cropMode,
                                          K93NormRect oddNorm,
                                          K93NormRect evenNorm,
                                          K93CropRectD fullPageBox,
                                          int topLeftOrigin) {
    if (!isfinite(fullPageBox.w) || !isfinite(fullPageBox.h) ||
        fullPageBox.w <= 0.5 || fullPageBox.h <= 0.5) {
        K93CropRectD empty = { 0.0, 0.0, 0.0, 0.0 };
        return empty;
    }

    if (cropMode != K93_CROP_MODE_MANUAL && cropMode != K93_CROP_MODE_MANUAL_ODDEVEN) {
        return fullPageBox;
    }

    K93NormRect selected = { 0.0, 0.0, 0.0, 0.0 };
    if (cropMode == K93_CROP_MODE_MANUAL) {
        selected = k93_crop_norm_rect_is_valid(oddNorm) ? oddNorm : evenNorm;
    } else {
        /* 1-based page parity: 0,2,4... -> Odd (1,3,5...); 1,3,5... -> Even (2,4,6...) */
        bool isOddPage = ((pageIndexZeroBased % 2) == 0);
        selected = isOddPage ? oddNorm : evenNorm;
    }

    if (!k93_crop_norm_rect_is_valid(selected)) {
        return fullPageBox;
    }

    K93NormRect c = k93_norm_rect_clamp(selected);
    double rx = fullPageBox.x + c.x * fullPageBox.w;
    double ry = (topLeftOrigin != 0)
        ? (fullPageBox.y + c.y * fullPageBox.h)
        : (fullPageBox.y + (1.0 - (c.y + c.h)) * fullPageBox.h);
    double rw = c.w * fullPageBox.w;
    double rh = c.h * fullPageBox.h;

    /* Intersect with fullPageBox cleanly */
    double minX = fmax(fullPageBox.x, rx);
    double minY = fmax(fullPageBox.y, ry);
    double maxX = fmin(fullPageBox.x + fullPageBox.w, rx + rw);
    double maxY = fmin(fullPageBox.y + fullPageBox.h, ry + rh);
    if (maxX - minX <= 0.5 || maxY - minY <= 0.5) {
        return fullPageBox;
    }

    K93CropRectD out = { minX, minY, maxX - minX, maxY - minY };
    return out;
}

void k93_crop_compute_target_size(K93CropRectD cropRect,
                                  double viewportW,
                                  double viewportH,
                                  int cropMode,
                                  double *outTargetW,
                                  double *outTargetH) {
    if (outTargetW != NULL) *outTargetW = 0.0;
    if (outTargetH != NULL) *outTargetH = 0.0;
    if (!isfinite(viewportW) || !isfinite(viewportH) || viewportW < 1.0 || viewportH < 1.0) {
        return;
    }

    double aspect = (isfinite(cropRect.w) && isfinite(cropRect.h) &&
                     cropRect.w > 0.5 && cropRect.h > 0.5)
        ? (cropRect.w / cropRect.h)
        : 0.75;
    if (aspect < 0.1) aspect = 0.1;

    double tw = 0.0;
    double th = 0.0;
    if (cropMode == K93_CROP_MODE_FIT_WIDTH) {
        tw = viewportW;
        th = viewportW / aspect;
    } else if ((viewportW / viewportH) > aspect) {
        tw = viewportH * aspect;
        th = viewportH;
    } else {
        tw = viewportW;
        th = viewportW / aspect;
    }

    if (outTargetW != NULL) *outTargetW = tw;
    if (outTargetH != NULL) *outTargetH = th;
}

void k93_crop_compute_draw_scale(K93CropRectD cropRect,
                                 double targetW,
                                 double targetH,
                                 double *outScaleX,
                                 double *outScaleY) {
    double sx = 1.0;
    double sy = 1.0;
    if (isfinite(cropRect.w) && cropRect.w > 0.5 && isfinite(targetW) && targetW > 0.5) {
        sx = targetW / cropRect.w;
    }
    if (isfinite(cropRect.h) && cropRect.h > 0.5 && isfinite(targetH) && targetH > 0.5) {
        sy = targetH / cropRect.h;
    }
    if (outScaleX != NULL) *outScaleX = sx;
    if (outScaleY != NULL) *outScaleY = sy;
}

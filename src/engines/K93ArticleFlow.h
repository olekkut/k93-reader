#ifndef K93_ARTICLE_FLOW_H
#define K93_ARTICLE_FLOW_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Pure C99 deterministic Article Flow viewport decomposition for academic PDF & DjVu pages.
 * All coordinates are normalized in [0.0, 1.0] with top-left origin (top-down reading order).
 */

typedef enum {
    K93ArticleFlowOff       = 0,
    K93ArticleFlowTwoColumn = 1,
    K93ArticleFlowQuadrant  = 2
} K93ArticleFlowKind;

typedef enum {
    K93ArticleFlowLTR = 0,
    K93ArticleFlowRTL = 1
} K93ArticleFlowDirection;

typedef struct {
    double x; /* left edge in [0.0, 1.0] */
    double y; /* top edge in [0.0, 1.0] */
    double w; /* width in (0.0, 1.0] */
    double h; /* height in (0.0, 1.0] */
} K93NormRect;

#define K93_ARTICLE_FLOW_MAX_RECTS        16
#define K93_ARTICLE_FLOW_VERTICAL_OVERLAP 0.12
#define K93_NORM_RECT_MIN_DIM             0.05

typedef struct {
    K93NormRect rects[K93_ARTICLE_FLOW_MAX_RECTS];
    size_t count;
} K93ArticleFlowPlan;

/*
 * Clamps a normalized crop rectangle strictly into [0.0, 1.0] x [0.0, 1.0] with
 * minimum dimension K93_NORM_RECT_MIN_DIM. Non-finite or empty (w<=0 or h<=0)
 * inputs safely fall back to the full page {0.0, 0.0, 1.0, 1.0}.
 */
K93NormRect k93_norm_rect_clamp(K93NormRect rect);

/*
 * Computes ordered viewport rects R_0 .. R_{k-1} within clamped cropRect:
 * - K93ArticleFlowOff: 1 rect equal to clamped cropRect.
 * - K93ArticleFlowTwoColumn: 2 non-overlapping columns (left/right for LTR, right/left for RTL),
 *   column-major reading order, vertically sliced with exact 12% vertical overlap.
 *   When pageAspect > 0 and viewportAspect > 0, adapts vertical slice count (2..8) to viewport;
 *   otherwise defaults to 2 vertical slices per column (4 rects).
 * - K93ArticleFlowQuadrant: 2x2 quadrant decomposition (4 rects, row-major Z-order in LTR /
 *   mirrored Z-order in RTL) with non-overlapping column halves and exact 12% vertical overlap.
 * Returns number of rects written to outPlan (0 on invalid outPlan).
 */
size_t k93_article_flow_compute(K93NormRect cropRect,
                                K93ArticleFlowKind mode,
                                K93ArticleFlowDirection direction,
                                double pageAspect,
                                double viewportAspect,
                                K93ArticleFlowPlan *outPlan);

/* Convenience wrapper using default 2-slice vertical split (pageAspect=0, viewportAspect=0). */
size_t k93_article_flow_compute_default(K93NormRect cropRect,
                                        K93ArticleFlowKind mode,
                                        K93ArticleFlowDirection direction,
                                        K93ArticleFlowPlan *outPlan);

/*
 * Serializes/parses normalized crop rects as "x,y,w,h" (locale-independent ASCII decimals).
 * k93_norm_rect_parse returns true if a valid non-empty normalized rect was parsed.
 */
bool k93_norm_rect_parse(const char *str, K93NormRect *outRect);
size_t k93_norm_rect_format(K93NormRect rect, char *outBuf, size_t outCap);

#ifdef __cplusplus
}
#endif

#endif /* K93_ARTICLE_FLOW_H */

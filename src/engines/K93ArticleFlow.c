#include "K93ArticleFlow.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static double k93_clamp01(double v) {
    if (!isfinite(v)) return 0.0;
    if (v < 0.0) return 0.0;
    if (v > 1.0) return 1.0;
    return v;
}

K93NormRect k93_norm_rect_clamp(K93NormRect rect) {
    K93NormRect full = { 0.0, 0.0, 1.0, 1.0 };
    if (!isfinite(rect.x) || !isfinite(rect.y) ||
        !isfinite(rect.w) || !isfinite(rect.h)) {
        return full;
    }
    if (rect.w <= 0.0 || rect.h <= 0.0) {
        return full;
    }

    double x0 = k93_clamp01(rect.x);
    double y0 = k93_clamp01(rect.y);
    double x1 = k93_clamp01(rect.x + rect.w);
    double y1 = k93_clamp01(rect.y + rect.h);

    double w = x1 - x0;
    double h = y1 - y0;

    if (w < K93_NORM_RECT_MIN_DIM) {
        w = K93_NORM_RECT_MIN_DIM;
        if (x0 + w > 1.0) {
            x0 = 1.0 - w;
        }
    }
    if (h < K93_NORM_RECT_MIN_DIM) {
        h = K93_NORM_RECT_MIN_DIM;
        if (y0 + h > 1.0) {
            y0 = 1.0 - h;
        }
    }

    if (x0 < 0.0) x0 = 0.0;
    if (y0 < 0.0) y0 = 0.0;
    if (x0 + w > 1.0) w = 1.0 - x0;
    if (y0 + h > 1.0) h = 1.0 - y0;

    K93NormRect out = { x0, y0, w, h };
    return out;
}

static size_t k93_compute_vertical_slices(double cropH,
                                          double colW,
                                          double pageAspect,
                                          double viewportAspect) {
    if (!isfinite(pageAspect) || !isfinite(viewportAspect) ||
        pageAspect <= 0.05 || viewportAspect <= 0.05 || colW <= 0.0) {
        return 2;
    }

    double visH = (colW * pageAspect) / viewportAspect;
    if (!isfinite(visH) || visH <= 1e-4) {
        return 2;
    }

    const double stepFactor = 1.0 - K93_ARTICLE_FLOW_VERTICAL_OVERLAP;
    const size_t maxRows = K93_ARTICLE_FLOW_MAX_RECTS / 2;

    for (size_t rows = 2; rows <= maxRows; rows++) {
        double sliceH = cropH / (1.0 + (double)(rows - 1) * stepFactor);
        if (sliceH <= visH * 1.12) {
            return rows;
        }
    }
    return maxRows;
}

size_t k93_article_flow_compute(K93NormRect cropRect,
                                K93ArticleFlowKind mode,
                                K93ArticleFlowDirection direction,
                                double pageAspect,
                                double viewportAspect,
                                K93ArticleFlowPlan *outPlan) {
    if (outPlan == NULL) {
        return 0;
    }
    outPlan->count = 0;

    K93NormRect c = k93_norm_rect_clamp(cropRect);

    if (mode == K93ArticleFlowOff) {
        outPlan->rects[0] = c;
        outPlan->count = 1;
        return 1;
    }

    double colW = c.w * 0.5;
    double leftX = c.x;
    double rightX = c.x + colW;
    double colX[2];
    if (direction == K93ArticleFlowRTL) {
        colX[0] = rightX;
        colX[1] = leftX;
    } else {
        colX[0] = leftX;
        colX[1] = rightX;
    }

    const double ov = K93_ARTICLE_FLOW_VERTICAL_OVERLAP;
    const double stepFactor = 1.0 - ov;

    if (mode == K93ArticleFlowQuadrant) {
        /* 2x2 Quadrant decomposition: 2 rows x 2 columns with exact 12% vertical overlap. */
        double sliceH = c.h / (1.0 + stepFactor);
        double rowY[2];
        rowY[0] = c.y;
        rowY[1] = c.y + c.h - sliceH;

        size_t idx = 0;
        for (size_t r = 0; r < 2; r++) {
            for (size_t col = 0; col < 2; col++) {
                K93NormRect rr;
                rr.x = colX[col];
                rr.y = rowY[r];
                rr.w = colW;
                rr.h = sliceH;
                outPlan->rects[idx++] = rr;
            }
        }
        outPlan->count = idx;
        return idx;
    }

    /* K93ArticleFlowTwoColumn: column-major order with exact 12% vertical overlap. */
    size_t rows = k93_compute_vertical_slices(c.h, colW, pageAspect, viewportAspect);
    if (rows < 2) rows = 2;
    if (rows * 2 > K93_ARTICLE_FLOW_MAX_RECTS) {
        rows = K93_ARTICLE_FLOW_MAX_RECTS / 2;
    }

    double sliceH = c.h / (1.0 + (double)(rows - 1) * stepFactor);
    double stepY = sliceH * stepFactor;

    size_t idx = 0;
    for (size_t col = 0; col < 2; col++) {
        for (size_t r = 0; r < rows; r++) {
            K93NormRect rr;
            rr.x = colX[col];
            rr.y = (r == rows - 1) ? (c.y + c.h - sliceH) : (c.y + (double)r * stepY);
            rr.w = colW;
            rr.h = sliceH;
            outPlan->rects[idx++] = rr;
        }
    }

    outPlan->count = idx;
    return idx;
}

size_t k93_article_flow_compute_default(K93NormRect cropRect,
                                        K93ArticleFlowKind mode,
                                        K93ArticleFlowDirection direction,
                                        K93ArticleFlowPlan *outPlan) {
    return k93_article_flow_compute(cropRect, mode, direction, 0.0, 0.0, outPlan);
}

static bool k93_parse_ascii_double(const char **p, double *outVal) {
    if (p == NULL || *p == NULL || outVal == NULL) return false;
    const char *s = *p;
    while (*s == ' ' || *s == '\t') s++;
    char *endp = NULL;
    double v = strtod(s, &endp);
    if (endp == s || !isfinite(v)) return false;
    *outVal = v;
    *p = endp;
    return true;
}

bool k93_norm_rect_parse(const char *str, K93NormRect *outRect) {
    if (str == NULL || str[0] == '\0' || outRect == NULL) {
        return false;
    }
    const char *p = str;
    double vals[4];
    for (int i = 0; i < 4; i++) {
        if (!k93_parse_ascii_double(&p, &vals[i])) {
            return false;
        }
        while (*p == ' ' || *p == '\t') p++;
        if (i < 3) {
            if (*p != ',') return false;
            p++;
        }
    }
    if (vals[2] <= 0.0 || vals[3] <= 0.0) {
        return false;
    }
    K93NormRect raw = { vals[0], vals[1], vals[2], vals[3] };
    *outRect = k93_norm_rect_clamp(raw);
    return true;
}

size_t k93_norm_rect_format(K93NormRect rect, char *outBuf, size_t outCap) {
    if (outBuf == NULL || outCap == 0) {
        return 0;
    }
    K93NormRect c = k93_norm_rect_clamp(rect);
    int n = snprintf(outBuf, outCap, "%.4f,%.4f,%.4f,%.4f", c.x, c.y, c.w, c.h);
    if (n < 0) {
        outBuf[0] = '\0';
        return 0;
    }
    if ((size_t)n >= outCap) {
        outBuf[outCap - 1] = '\0';
        return outCap - 1;
    }
    return (size_t)n;
}

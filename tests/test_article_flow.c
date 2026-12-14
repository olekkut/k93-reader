#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93ArticleFlow.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

#define NEAR(a, b) (fabs((a) - (b)) < 1e-6)

static void check_rect_within_crop(K93NormRect r, K93NormRect crop, const char *label) {
    CHECK(r.x >= crop.x - 1e-9 && r.y >= crop.y - 1e-9, label);
    CHECK(r.x + r.w <= crop.x + crop.w + 1e-9, label);
    CHECK(r.y + r.h <= crop.y + crop.h + 1e-9, label);
    CHECK(r.w > 0.0 && r.h > 0.0, label);
}

static void test_crop_clamping(void) {
    /* Out-of-bounds negative origin */
    K93NormRect r1 = k93_norm_rect_clamp((K93NormRect){ -0.25, -0.10, 0.85, 0.90 });
    CHECK(NEAR(r1.x, 0.0) && NEAR(r1.y, 0.0), "negative origin must clamp to 0");
    CHECK(NEAR(r1.w, 0.60) && NEAR(r1.h, 0.80), "negative origin width/height clamp mismatch");

    /* Overflow past right/bottom edge */
    K93NormRect r2 = k93_norm_rect_clamp((K93NormRect){ 0.40, 0.50, 0.90, 0.80 });
    CHECK(NEAR(r2.x, 0.40) && NEAR(r2.y, 0.50), "overflow origin mismatch");
    CHECK(NEAR(r2.x + r2.w, 1.0) && NEAR(r2.y + r2.h, 1.0), "overflow right/bottom must clamp to 1.0");

    /* Tiny sub-minimum dimensions near corner */
    K93NormRect r3 = k93_norm_rect_clamp((K93NormRect){ 0.99, 0.99, 0.01, 0.01 });
    CHECK(r3.w >= K93_NORM_RECT_MIN_DIM - 1e-9 && r3.h >= K93_NORM_RECT_MIN_DIM - 1e-9,
          "min dim enforcement failed");
    CHECK(r3.x >= 0.0 && r3.y >= 0.0 && r3.x + r3.w <= 1.0 + 1e-9 && r3.y + r3.h <= 1.0 + 1e-9,
          "min dim rect escaped [0,1]");

    /* Empty / zero / negative dims fall back to full page */
    K93NormRect r4 = k93_norm_rect_clamp((K93NormRect){ 0.1, 0.1, 0.0, 0.5 });
    CHECK(NEAR(r4.x, 0.0) && NEAR(r4.y, 0.0) && NEAR(r4.w, 1.0) && NEAR(r4.h, 1.0),
          "zero-width rect must fall back to full page");

    K93NormRect r5 = k93_norm_rect_clamp((K93NormRect){ 0.1, 0.1, 0.5, -0.2 });
    CHECK(NEAR(r5.x, 0.0) && NEAR(r5.y, 0.0) && NEAR(r5.w, 1.0) && NEAR(r5.h, 1.0),
          "negative-height rect must fall back to full page");

    /* Non-finite NaN / Inf fall back to full page */
    K93NormRect r6 = k93_norm_rect_clamp((K93NormRect){ NAN, 0.1, 0.5, 0.5 });
    CHECK(NEAR(r6.x, 0.0) && NEAR(r6.y, 0.0) && NEAR(r6.w, 1.0) && NEAR(r6.h, 1.0),
          "NaN rect must fall back to full page");

    K93NormRect r7 = k93_norm_rect_clamp((K93NormRect){ 0.1, 0.1, INFINITY, 0.5 });
    CHECK(NEAR(r7.x, 0.0) && NEAR(r7.y, 0.0) && NEAR(r7.w, 1.0) && NEAR(r7.h, 1.0),
          "Inf rect must fall back to full page");
}

static void test_two_column_mode(K93ArticleFlowDirection dir, double pageAspect, double vpAspect) {
    K93NormRect crop = { 0.08, 0.06, 0.84, 0.88 };
    K93ArticleFlowPlan plan;
    size_t n = k93_article_flow_compute(crop, K93ArticleFlowTwoColumn, dir, pageAspect, vpAspect, &plan);
    CHECK(n == plan.count && n >= 4 && (n % 2 == 0) && n <= K93_ARTICLE_FLOW_MAX_RECTS,
          "2-column rect count invalid");

    size_t rows = n / 2;
    double halfW = crop.w * 0.5;
    double col0ExpectedX = (dir == K93ArticleFlowRTL) ? (crop.x + halfW) : crop.x;
    double col1ExpectedX = (dir == K93ArticleFlowRTL) ? crop.x : (crop.x + halfW);

    for (size_t col = 0; col < 2; col++) {
        double expectedX = (col == 0) ? col0ExpectedX : col1ExpectedX;
        size_t base = col * rows;

        /* Top of column starts at crop.y; bottom ends at crop.y + crop.h */
        CHECK(NEAR(plan.rects[base].y, crop.y), "column top must align with crop.y");
        K93NormRect last = plan.rects[base + rows - 1];
        CHECK(NEAR(last.y + last.h, crop.y + crop.h), "column bottom must align with crop bottom");

        for (size_t r = 0; r < rows; r++) {
            K93NormRect cur = plan.rects[base + r];
            check_rect_within_crop(cur, crop, "2-column rect out of crop bounds");
            CHECK(NEAR(cur.x, expectedX), "2-column X position mismatch");
            CHECK(NEAR(cur.w, halfW), "2-column width must be exact half of crop.w");

            if (r + 1 < rows) {
                K93NormRect nxt = plan.rects[base + r + 1];
                double overlap = (cur.y + cur.h) - nxt.y;
                double overlapRatio = overlap / cur.h;
                CHECK(NEAR(overlapRatio, K93_ARTICLE_FLOW_VERTICAL_OVERLAP),
                      "2-column vertical overlap must be exact 12%");
                CHECK(nxt.y > cur.y, "vertical slices must advance downward");
            }
        }
    }

    /* Non-overlapping column boundary invariant */
    K93NormRect c0 = plan.rects[0];
    K93NormRect c1 = plan.rects[rows];
    if (dir == K93ArticleFlowLTR) {
        CHECK(NEAR(c0.x + c0.w, c1.x), "LTR columns must meet cleanly with zero overlap");
    } else {
        CHECK(NEAR(c1.x + c1.w, c0.x), "RTL columns must meet cleanly with zero overlap");
    }
}

static void test_quadrant_mode(K93ArticleFlowDirection dir) {
    K93NormRect crop = { 0.05, 0.10, 0.90, 0.80 };
    K93ArticleFlowPlan plan;
    size_t n = k93_article_flow_compute_default(crop, K93ArticleFlowQuadrant, dir, &plan);
    CHECK(n == 4 && plan.count == 4, "quadrant mode must emit exactly 4 rects");

    for (size_t i = 0; i < 4; i++) {
        check_rect_within_crop(plan.rects[i], crop, "quadrant rect out of crop bounds");
    }

    double halfW = crop.w * 0.5;
    double leftX = crop.x;
    double rightX = crop.x + halfW;

    /* Row-major Z-order (LTR: TL, TR, BL, BR; RTL: TR, TL, BR, BL) */
    if (dir == K93ArticleFlowLTR) {
        CHECK(NEAR(plan.rects[0].x, leftX) && NEAR(plan.rects[1].x, rightX), "quadrant LTR top row order");
        CHECK(NEAR(plan.rects[2].x, leftX) && NEAR(plan.rects[3].x, rightX), "quadrant LTR bottom row order");
        CHECK(NEAR(plan.rects[0].x + plan.rects[0].w, plan.rects[1].x), "quadrant LTR non-overlapping columns");
    } else {
        CHECK(NEAR(plan.rects[0].x, rightX) && NEAR(plan.rects[1].x, leftX), "quadrant RTL top row order");
        CHECK(NEAR(plan.rects[2].x, rightX) && NEAR(plan.rects[3].x, leftX), "quadrant RTL bottom row order");
        CHECK(NEAR(plan.rects[1].x + plan.rects[1].w, plan.rects[0].x), "quadrant RTL non-overlapping columns");
    }

    /* Exact 12% vertical overlap between top row and bottom row */
    CHECK(NEAR(plan.rects[0].y, crop.y) && NEAR(plan.rects[1].y, crop.y), "quadrant top row Y");
    CHECK(NEAR(plan.rects[2].y, plan.rects[3].y), "quadrant bottom row Y aligned");
    CHECK(NEAR(plan.rects[2].y + plan.rects[2].h, crop.y + crop.h), "quadrant bottom edge aligned");

    double overlap = (plan.rects[0].y + plan.rects[0].h) - plan.rects[2].y;
    CHECK(NEAR(overlap / plan.rects[0].h, K93_ARTICLE_FLOW_VERTICAL_OVERLAP),
          "quadrant vertical overlap must be exact 12%");
}

static void test_off_and_serialization(void) {
    K93NormRect crop = { 0.125, 0.075, 0.75, 0.85 };
    K93ArticleFlowPlan plan;
    CHECK(k93_article_flow_compute_default(crop, K93ArticleFlowOff, K93ArticleFlowLTR, NULL) == 0,
          "NULL outPlan must return 0");

    size_t n = k93_article_flow_compute_default(crop, K93ArticleFlowOff, K93ArticleFlowLTR, &plan);
    CHECK(n == 1 && plan.count == 1, "Off mode must emit 1 rect");
    CHECK(NEAR(plan.rects[0].x, crop.x) && NEAR(plan.rects[0].y, crop.y) &&
          NEAR(plan.rects[0].w, crop.w) && NEAR(plan.rects[0].h, crop.h),
          "Off mode rect must match clamped crop");

    char buf[64];
    size_t len = k93_norm_rect_format(crop, buf, sizeof(buf));
    CHECK(len > 0 && strcmp(buf, "0.1250,0.0750,0.7500,0.8500") == 0, "norm rect format mismatch");

    K93NormRect parsed;
    CHECK(k93_norm_rect_parse(buf, &parsed), "norm rect parse failed");
    CHECK(NEAR(parsed.x, crop.x) && NEAR(parsed.y, crop.y) &&
          NEAR(parsed.w, crop.w) && NEAR(parsed.h, crop.h),
          "norm rect round-trip mismatch");

    CHECK(!k93_norm_rect_parse(NULL, &parsed), "NULL parse must fail");
    CHECK(!k93_norm_rect_parse("", &parsed), "empty parse must fail");
    CHECK(!k93_norm_rect_parse("0.1,0.2,0.0,0.5", &parsed), "zero-width parse must fail");
    CHECK(!k93_norm_rect_parse("bad,data", &parsed), "malformed parse must fail");
}

int main(void) {
    test_crop_clamping();
    test_two_column_mode(K93ArticleFlowLTR, 0.0, 0.0);
    test_two_column_mode(K93ArticleFlowRTL, 0.0, 0.0);
    test_two_column_mode(K93ArticleFlowLTR, 0.707, 1.45);
    test_two_column_mode(K93ArticleFlowRTL, 0.707, 1.45);
    test_quadrant_mode(K93ArticleFlowLTR);
    test_quadrant_mode(K93ArticleFlowRTL);
    test_off_and_serialization();

    printf("PASS: test_article_flow (2-Col LTR/RTL + Adaptive + 2x2 Quadrant + 12%% overlap + non-overlapping cols + crop clamping)\n");
    return 0;
}

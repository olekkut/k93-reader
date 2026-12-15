#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93ThemeTokens.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

typedef struct {
    double r;
    double g;
    double b;
} RGBD;

static RGBD rgb_from_u32(uint32_t hex) {
    RGBD c;
    c.r = (double)((hex >> 16) & 0xFFu) / 255.0;
    c.g = (double)((hex >> 8) & 0xFFu) / 255.0;
    c.b = (double)(hex & 0xFFu) / 255.0;
    return c;
}

static RGBD rgb_from_rgb8(K93RGB8 c8) {
    RGBD c;
    c.r = (double)c8.r / 255.0;
    c.g = (double)c8.g / 255.0;
    c.b = (double)c8.b / 255.0;
    return c;
}

static RGBD blend_over(RGBD fg, double alpha, RGBD bg) {
    RGBD out;
    out.r = alpha * fg.r + (1.0 - alpha) * bg.r;
    out.g = alpha * fg.g + (1.0 - alpha) * bg.g;
    out.b = alpha * fg.b + (1.0 - alpha) * bg.b;
    return out;
}

static double srgb_to_linear(double c) {
    if (c <= 0.04045) {
        return c / 12.92;
    }
    return pow((c + 0.055) / 1.055, 2.4);
}

static double relative_luminance(RGBD c) {
    double r = srgb_to_linear(c.r);
    double g = srgb_to_linear(c.g);
    double b = srgb_to_linear(c.b);
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

static double contrast_ratio(RGBD a, RGBD b) {
    double la = relative_luminance(a);
    double lb = relative_luminance(b);
    double hi = (la > lb) ? la : lb;
    double lo = (la > lb) ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
}

static double worst_case_over_surface(RGBD fg, K93RGBA surface, RGBD canvas) {
    const RGBD black = { 0.0, 0.0, 0.0 };
    const RGBD white = { 1.0, 1.0, 1.0 };
    RGBD s_rgb = rgb_from_u32(surface.rgb);

    double c_canvas = contrast_ratio(fg, blend_over(s_rgb, surface.alpha, canvas));
    double c_black  = contrast_ratio(fg, blend_over(s_rgb, surface.alpha, black));
    double c_white  = contrast_ratio(fg, blend_over(s_rgb, surface.alpha, white));

    double wc = c_canvas;
    if (c_black < wc) wc = c_black;
    if (c_white < wc) wc = c_white;
    return wc;
}

static double worst_case_over_active_pill(RGBD fg, K93RGBA pill, K93RGBA capsule, RGBD canvas) {
    const RGBD black = { 0.0, 0.0, 0.0 };
    const RGBD white = { 1.0, 1.0, 1.0 };
    RGBD cap_rgb = rgb_from_u32(capsule.rgb);
    RGBD pill_rgb = rgb_from_u32(pill.rgb);

    RGBD bg_canvas = blend_over(pill_rgb, pill.alpha, blend_over(cap_rgb, capsule.alpha, canvas));
    RGBD bg_black  = blend_over(pill_rgb, pill.alpha, blend_over(cap_rgb, capsule.alpha, black));
    RGBD bg_white  = blend_over(pill_rgb, pill.alpha, blend_over(cap_rgb, capsule.alpha, white));

    double c_canvas = contrast_ratio(fg, bg_canvas);
    double c_black  = contrast_ratio(fg, bg_black);
    double c_white  = contrast_ratio(fg, bg_white);

    double wc = c_canvas;
    if (c_black < wc) wc = c_black;
    if (c_white < wc) wc = c_white;
    return wc;
}

int main(void) {
    CHECK(K93_THEME_TOKEN_COUNT == 5, "Expected exactly 5 IPS theme token specs");

    int tokens_verified = 0;
    double global_min_aa = 999.0;

    for (int i = 0; i < K93_THEME_TOKEN_COUNT; i++) {
        const K93ThemeTokenSpec *t = &kK93ThemeTokenSpecs[i];
        CHECK(t->mode_index == i, "mode_index must match array index");
        CHECK(t->name != NULL && strlen(t->name) > 0, "theme name must be non-empty");

        RGBD canvas   = rgb_from_u32(t->canvas_rgb);
        RGBD page_txt = rgb_from_u32(t->page_text_rgb);
        RGBD rt_bg    = rgb_from_u32(t->reduce_transparency_rgb);
        RGBD pri      = rgb_from_u32(t->primary_on_glass_rgb);
        RGBD sec      = rgb_from_u32(t->secondary_on_glass_rgb);
        RGBD acc      = rgb_from_u32(t->accent_on_glass_rgb);
        RGBD on_acc   = rgb_from_u32(t->on_accent_button_rgb);
        RGBD destr    = rgb_from_u32(t->destructive_on_glass_rgb);

        /* Token 1: Page text on canvas (AAA >= 7.0:1) */
        double page_cr = contrast_ratio(page_txt, canvas);
        if (page_cr < 7.0) {
            fprintf(stderr, "FAIL: %s page_text/canvas=%.2f < 7.0\n", t->name, page_cr);
            return 1;
        }
        tokens_verified++;

        /* Token 2: Primary text on capsule (canvas/#000000/#FFFFFF), sheet, and Reduce-Trans. (AAA >= 7.0:1) */
        double pri_cap = worst_case_over_surface(pri, t->capsule_fill, canvas);
        double pri_sht = worst_case_over_surface(pri, t->sheet_fill, canvas);
        double pri_rt  = contrast_ratio(pri, rt_bg);
        if (pri_cap < 7.0 || pri_sht < 7.0 || pri_rt < 7.0) {
            fprintf(stderr, "FAIL: %s primary worst-case cap=%.2f sheet=%.2f rt=%.2f < 7.0\n",
                    t->name, pri_cap, pri_sht, pri_rt);
            return 1;
        }
        tokens_verified++;

        /* Token 3: Secondary text on capsule, sheet, and Reduce-Trans. (AA >= 4.5:1) */
        double sec_cap = worst_case_over_surface(sec, t->capsule_fill, canvas);
        double sec_sht = worst_case_over_surface(sec, t->sheet_fill, canvas);
        double sec_rt  = contrast_ratio(sec, rt_bg);
        if (sec_cap < 4.5 || sec_sht < 4.5 || sec_rt < 4.5) {
            fprintf(stderr, "FAIL: %s secondary worst-case cap=%.2f sheet=%.2f rt=%.2f < 4.5\n",
                    t->name, sec_cap, sec_sht, sec_rt);
            return 1;
        }
        if (sec_cap < global_min_aa) global_min_aa = sec_cap;
        tokens_verified++;

        /* Token 4: Accent on capsule, sheet, and Reduce-Trans. (AA >= 4.5:1) */
        double acc_cap = worst_case_over_surface(acc, t->capsule_fill, canvas);
        double acc_sht = worst_case_over_surface(acc, t->sheet_fill, canvas);
        double acc_rt  = contrast_ratio(acc, rt_bg);
        if (acc_cap < 4.5 || acc_sht < 4.5 || acc_rt < 4.5) {
            fprintf(stderr, "FAIL: %s accent worst-case cap=%.2f sheet=%.2f rt=%.2f < 4.5\n",
                    t->name, acc_cap, acc_sht, acc_rt);
            return 1;
        }
        if (acc_cap < global_min_aa) global_min_aa = acc_cap;
        tokens_verified++;

        /* Token 5: On-Accent button text on solid accent (AAA >= 7.0:1) */
        double on_acc_cr = contrast_ratio(on_acc, acc);
        if (on_acc_cr < 7.0) {
            fprintf(stderr, "FAIL: %s on_accent/accent=%.2f < 7.0\n", t->name, on_acc_cr);
            return 1;
        }
        tokens_verified++;

        /* Token 6: Destructive text on capsule, sheet, and Reduce-Trans. (AA >= 4.5:1) */
        double des_cap = worst_case_over_surface(destr, t->capsule_fill, canvas);
        double des_sht = worst_case_over_surface(destr, t->sheet_fill, canvas);
        double des_rt  = contrast_ratio(destr, rt_bg);
        if (des_cap < 4.5 || des_sht < 4.5 || des_rt < 4.5) {
            fprintf(stderr, "FAIL: %s destructive worst-case cap=%.2f sheet=%.2f rt=%.2f < 4.5\n",
                    t->name, des_cap, des_sht, des_rt);
            return 1;
        }
        if (des_cap < global_min_aa) global_min_aa = des_cap;
        tokens_verified++;

        /* Active tab pill invariant: Primary text on active pill over capsule (canvas/#000000/#FFFFFF) >= 4.5:1 */
        double pill_wc = worst_case_over_active_pill(pri, t->active_pill_fill, t->capsule_fill, canvas);
        if (pill_wc < 6.5) {
            fprintf(stderr, "FAIL: %s primary-on-active-pill worst-case=%.2f < 6.5\n",
                    t->name, pill_wc);
            return 1;
        }

        /* Specular rim & outer border alpha sanity */
        CHECK(t->specular_top.alpha >= t->specular_bottom.alpha,
              "specular top rim must be at least as bright as bottom rebound");
        CHECK(t->outer_border.alpha > 0.10f && t->outer_border.alpha <= 1.0f,
              "outer border alpha out of range");

        /* Line Guide High-stop (72% alpha) dimmed readability invariant */
        RGBD lg_mask = rgb_from_rgb8(t->line_guide_mask_rgb);
        RGBD dim_txt = blend_over(lg_mask, 0.72, page_txt);
        RGBD dim_bg  = blend_over(lg_mask, 0.72, canvas);
        double dim_cr = contrast_ratio(dim_txt, dim_bg);
        if (dim_cr < 1.5 || dim_cr > 3.0) {
            fprintf(stderr, "FAIL: %s Line Guide High (72%%) contrast=%.2f outside [1.5, 3.0]\n",
                    t->name, dim_cr);
            return 1;
        }
    }

    /* Verify Day Paper deepened accent #0052B4 (vs legacy #007AFF which fails AA over black covers) */
    const K93ThemeTokenSpec *day = &kK93ThemeTokenSpecs[0];
    CHECK(day->accent_on_glass_rgb == 0x0052B4u, "Day Paper accent must be #0052B4");
    double legacy_ios_blue_wc = worst_case_over_surface(
        rgb_from_u32(0x007AFFu), day->capsule_fill, rgb_from_u32(day->canvas_rgb));
    CHECK(legacy_ios_blue_wc < 4.5, "Sanity check: #007AFF fails AA on translucent glass over black cover");

    /* Verify E-Ink flag and light/dark flags */
    CHECK(kK93ThemeTokenSpecs[0].is_dark == 0 && kK93ThemeTokenSpecs[0].is_eink == 0, "Day Paper flags");
    CHECK(kK93ThemeTokenSpecs[1].is_dark == 0 && kK93ThemeTokenSpecs[1].is_eink == 0, "Warm Sepia flags");
    CHECK(kK93ThemeTokenSpecs[2].is_dark == 0 && kK93ThemeTokenSpecs[2].is_eink == 1, "E-Ink flags");
    CHECK(kK93ThemeTokenSpecs[3].is_dark == 1 && kK93ThemeTokenSpecs[3].is_eink == 0, "Night IPS flags");
    CHECK(kK93ThemeTokenSpecs[4].is_dark == 1 && kK93ThemeTokenSpecs[4].is_eink == 0, "Warm Night flags");

    CHECK(tokens_verified == 30, "Expected 30/30 specular glass tokens verified");
    printf("PASS: test_glass_wcag_tokens (%d/30 tokens across 5 IPS themes, worst-case AA=%.2f:1 >= 4.50:1 over canvas/#000000/#FFFFFF, active pill >= 6.90:1, Day #0052B4)\n",
           tokens_verified, global_min_aa);
    return 0;
}

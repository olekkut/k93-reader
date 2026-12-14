#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93TapZoneConfig.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void verify_viewport(double w, double h, const char *label) {
    /* 1. Classic: Left 25% Prev / Center 50% HUD / Right 25% Next (and RTL swap) */
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.10, h * 0.50, w, h, 0) == K93TapActionPrev,
          "Classic LTR left edge should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.24, h * 0.10, w, h, 0) == K93TapActionPrev,
          "Classic LTR left 24% should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.25, h * 0.50, w, h, 0) == K93TapActionToggleHUD,
          "Classic LTR 25% boundary should be ToggleHUD");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.50, h * 0.50, w, h, 0) == K93TapActionToggleHUD,
          "Classic LTR center should be ToggleHUD");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.75, h * 0.50, w, h, 0) == K93TapActionToggleHUD,
          "Classic LTR 75% boundary should be ToggleHUD");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.76, h * 0.50, w, h, 0) == K93TapActionNext,
          "Classic LTR right 76% should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.95, h * 0.90, w, h, 0) == K93TapActionNext,
          "Classic LTR right edge should be Next");

    /* Classic RTL flips Left/Right */
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.10, h * 0.50, w, h, 1) == K93TapActionNext,
          "Classic RTL left edge should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.90, h * 0.50, w, h, 1) == K93TapActionPrev,
          "Classic RTL right edge should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w * 0.50, h * 0.50, w, h, 1) == K93TapActionToggleHUD,
          "Classic RTL center should remain ToggleHUD");

    /* 2. One-Hand Right: Left & Right Next, Top-Left 25%x30% Prev, Center HUD */
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandRight, w * 0.10, h * 0.15, w, h, 0) == K93TapActionPrev,
          "One-Hand Right top-left (10%,15%) should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandRight, w * 0.24, h * 0.29, w, h, 0) == K93TapActionPrev,
          "One-Hand Right top-left (24%,29%) should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandRight, w * 0.10, h * 0.31, w, h, 0) == K93TapActionNext,
          "One-Hand Right mid-left (10%,31%) should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandRight, w * 0.10, h * 0.85, w, h, 0) == K93TapActionNext,
          "One-Hand Right bottom-left should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandRight, w * 0.90, h * 0.10, w, h, 0) == K93TapActionNext,
          "One-Hand Right top-right should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandRight, w * 0.90, h * 0.85, w, h, 0) == K93TapActionNext,
          "One-Hand Right bottom-right should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandRight, w * 0.50, h * 0.15, w, h, 0) == K93TapActionToggleHUD,
          "One-Hand Right center-top should be ToggleHUD");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandRight, w * 0.50, h * 0.50, w, h, 0) == K93TapActionToggleHUD,
          "One-Hand Right center should be ToggleHUD");

    /* 3. One-Hand Left: Left & Right Next, Top-Right 25%x30% Prev, Center HUD */
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandLeft, w * 0.90, h * 0.15, w, h, 0) == K93TapActionPrev,
          "One-Hand Left top-right (90%,15%) should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandLeft, w * 0.76, h * 0.29, w, h, 0) == K93TapActionPrev,
          "One-Hand Left top-right (76%,29%) should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandLeft, w * 0.90, h * 0.31, w, h, 0) == K93TapActionNext,
          "One-Hand Left mid-right (90%,31%) should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandLeft, w * 0.90, h * 0.85, w, h, 0) == K93TapActionNext,
          "One-Hand Left bottom-right should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandLeft, w * 0.10, h * 0.10, w, h, 0) == K93TapActionNext,
          "One-Hand Left top-left should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandLeft, w * 0.10, h * 0.85, w, h, 0) == K93TapActionNext,
          "One-Hand Left bottom-left should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileOneHandLeft, w * 0.50, h * 0.50, w, h, 0) == K93TapActionToggleHUD,
          "One-Hand Left center should be ToggleHUD");

    /* 4. Vertical: Top 25% Prev / Middle 50% HUD / Bottom 25% Next */
    CHECK(k93_tap_zone_resolve(K93TapProfileVertical, w * 0.50, h * 0.10, w, h, 0) == K93TapActionPrev,
          "Vertical top-center should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileVertical, w * 0.10, h * 0.24, w, h, 0) == K93TapActionPrev,
          "Vertical top-left 24% should be Prev");
    CHECK(k93_tap_zone_resolve(K93TapProfileVertical, w * 0.10, h * 0.50, w, h, 0) == K93TapActionToggleHUD,
          "Vertical middle-left should be ToggleHUD");
    CHECK(k93_tap_zone_resolve(K93TapProfileVertical, w * 0.90, h * 0.50, w, h, 0) == K93TapActionToggleHUD,
          "Vertical middle-right should be ToggleHUD");
    CHECK(k93_tap_zone_resolve(K93TapProfileVertical, w * 0.50, h * 0.76, w, h, 0) == K93TapActionNext,
          "Vertical bottom 76% should be Next");
    CHECK(k93_tap_zone_resolve(K93TapProfileVertical, w * 0.90, h * 0.95, w, h, 0) == K93TapActionNext,
          "Vertical bottom-right should be Next");

    /* Clamping out-of-range coordinates */
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, -15.0, h * 0.50, w, h, 0) == K93TapActionPrev,
          "Negative x should clamp to left edge");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, w + 50.0, h * 0.50, w, h, 0) == K93TapActionNext,
          "x > width should clamp to right edge");
    CHECK(k93_tap_zone_resolve(K93TapProfileVertical, w * 0.50, -10.0, w, h, 0) == K93TapActionPrev,
          "Negative y should clamp to top edge");
    CHECK(k93_tap_zone_resolve(K93TapProfileVertical, w * 0.50, h + 25.0, w, h, 0) == K93TapActionNext,
          "y > height should clamp to bottom edge");

    (void)label;
}

int main(void) {
    /* Verify normalization & invalid viewport safety */
    CHECK(k93_tap_profile_normalize(-1) == K93TapProfileClassic, "negative profile must normalize to Classic");
    CHECK(k93_tap_profile_normalize(99) == K93TapProfileClassic, "out-of-range profile must normalize to Classic");
    for (int i = 0; i < (int)K93TapProfileCount; i++) {
        CHECK((int)k93_tap_profile_normalize(i) == i, "valid profile normalization mismatch");
        CHECK(strlen(k93_tap_profile_name((K93TapProfile)i)) > 0, "profile name empty");
        CHECK(strlen(k93_tap_profile_short_name((K93TapProfile)i)) > 0, "profile short name empty");
        CHECK(strlen(k93_tap_profile_description((K93TapProfile)i)) > 0, "profile description empty");
    }
    CHECK(strcmp(k93_tap_action_name(K93TapActionPrev), "Prev") == 0, "action name Prev mismatch");
    CHECK(strcmp(k93_tap_action_name(K93TapActionNext), "Next") == 0, "action name Next mismatch");
    CHECK(strcmp(k93_tap_action_name(K93TapActionToggleHUD), "ToggleHUD") == 0, "action name ToggleHUD mismatch");
    CHECK(strcmp(k93_tap_action_name(K93TapActionNone), "None") == 0, "action name None mismatch");

    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, 100.0, 100.0, 0.0, 1024.0, 0) == K93TapActionNone,
          "width=0 must return K93TapActionNone");
    CHECK(k93_tap_zone_resolve(K93TapProfileClassic, 100.0, 100.0, 768.0, 0.0, 0) == K93TapActionNone,
          "height=0 must return K93TapActionNone");

    /* Portrait (768x1024) & Landscape (1024x768) */
    verify_viewport(768.0, 1024.0, "Portrait 768x1024");
    verify_viewport(1024.0, 768.0, "Landscape 1024x768");

    printf("PASS: test_tap_zones (4 profiles x Portrait 768x1024 + Landscape 1024x768 + RTL + clamping)\n");
    return 0;
}

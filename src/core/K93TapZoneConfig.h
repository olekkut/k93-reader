#ifndef K93_TAP_ZONE_CONFIG_H
#define K93_TAP_ZONE_CONFIG_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_TAP_PROFILE_DEFAULTS_KEY "K93PrefTapZoneProfile"

typedef enum {
    K93TapProfileClassic      = 0, /* Left 25% Prev / Center 50% HUD / Right 25% Next */
    K93TapProfileOneHandRight = 1, /* Left & Right Next, Top-Left 25%x30% Prev, Center HUD */
    K93TapProfileOneHandLeft  = 2, /* Left & Right Next, Top-Right 25%x30% Prev, Center HUD */
    K93TapProfileVertical     = 3, /* Top 25% Prev / Middle 50% HUD / Bottom 25% Next */
    K93TapProfileCount        = 4
} K93TapProfile;

typedef enum {
    K93TapActionNone      = 0,
    K93TapActionPrev      = 1,
    K93TapActionNext      = 2,
    K93TapActionToggleHUD = 3
} K93TapAction;

/* Clamp/validate any persisted integer to a valid K93TapProfile (defaults to Classic). */
K93TapProfile k93_tap_profile_normalize(int raw_profile);

/*
 * Resolve a tap point (x, y) inside a viewport of (width, height) into a K93TapAction.
 * Works identically for Portrait (768x1024) and Landscape (1024x768) dimensions.
 * If right_to_left != 0, Classic profile swaps Left/Right for RTL reading direction.
 * Returns K93TapActionNone if width <= 0 or height <= 0.
 */
K93TapAction k93_tap_zone_resolve(K93TapProfile profile,
                                  double x,
                                  double y,
                                  double width,
                                  double height,
                                  int right_to_left);

/* Plain ASCII display names and descriptions for Settings UI and diagnostics. */
const char *k93_tap_profile_name(K93TapProfile profile);
const char *k93_tap_profile_short_name(K93TapProfile profile);
const char *k93_tap_profile_description(K93TapProfile profile);
const char *k93_tap_action_name(K93TapAction action);

#define K93_RIGHT_EDGE_GESTURE_DEFAULTS_KEY "K93PrefRightEdgeGesture"

typedef enum {
    K93RightEdgeGestureOff       = 0, /* Disabled (default) */
    K93RightEdgeGestureFontSize  = 1, /* Vertical drag on right edge adjusts text size */
    K93RightEdgeGesturePageScrub = 2, /* Vertical drag on right edge scrubs pages */
    K93RightEdgeGestureCount     = 3
} K93RightEdgeGesture;

K93RightEdgeGesture k93_right_edge_gesture_normalize(int raw_mode);
const char *k93_right_edge_gesture_name(K93RightEdgeGesture mode);
const char *k93_right_edge_gesture_description(K93RightEdgeGesture mode);

#ifdef __cplusplus
}
#endif

#endif /* K93_TAP_ZONE_CONFIG_H */

#include "K93TapZoneConfig.h"

K93TapProfile k93_tap_profile_normalize(int raw_profile) {
    if (raw_profile >= (int)K93TapProfileClassic && raw_profile < (int)K93TapProfileCount) {
        return (K93TapProfile)raw_profile;
    }
    return K93TapProfileClassic;
}

K93TapAction k93_tap_zone_resolve(K93TapProfile profile,
                                  double x,
                                  double y,
                                  double width,
                                  double height,
                                  int right_to_left) {
    if (!(width > 0.0) || !(height > 0.0) || x != x || y != y) {
        return K93TapActionNone;
    }

    double fx = x / width;
    double fy = y / height;
    if (fx < 0.0) fx = 0.0;
    if (fx > 1.0) fx = 1.0;
    if (fy < 0.0) fy = 0.0;
    if (fy > 1.0) fy = 1.0;

    K93TapProfile p = k93_tap_profile_normalize((int)profile);
    switch (p) {
        case K93TapProfileOneHandRight:
            if (fx < 0.25) {
                return (fy < 0.30) ? K93TapActionPrev : K93TapActionNext;
            }
            if (fx > 0.75) {
                return K93TapActionNext;
            }
            return K93TapActionToggleHUD;

        case K93TapProfileOneHandLeft:
            if (fx > 0.75) {
                return (fy < 0.30) ? K93TapActionPrev : K93TapActionNext;
            }
            if (fx < 0.25) {
                return K93TapActionNext;
            }
            return K93TapActionToggleHUD;

        case K93TapProfileVertical:
            if (fy < 0.25) {
                return K93TapActionPrev;
            }
            if (fy > 0.75) {
                return K93TapActionNext;
            }
            return K93TapActionToggleHUD;

        case K93TapProfileClassic:
        default:
            if (fx < 0.25) {
                return right_to_left ? K93TapActionNext : K93TapActionPrev;
            }
            if (fx > 0.75) {
                return right_to_left ? K93TapActionPrev : K93TapActionNext;
            }
            return K93TapActionToggleHUD;
    }
}

const char *k93_tap_profile_name(K93TapProfile profile) {
    switch (k93_tap_profile_normalize((int)profile)) {
        case K93TapProfileOneHandRight: return "One-Hand Right";
        case K93TapProfileOneHandLeft:  return "One-Hand Left";
        case K93TapProfileVertical:     return "Vertical";
        case K93TapProfileClassic:
        default:                        return "Classic";
    }
}

const char *k93_tap_profile_short_name(K93TapProfile profile) {
    switch (k93_tap_profile_normalize((int)profile)) {
        case K93TapProfileOneHandRight: return "1H Right";
        case K93TapProfileOneHandLeft:  return "1H Left";
        case K93TapProfileVertical:     return "Vertical";
        case K93TapProfileClassic:
        default:                        return "Classic";
    }
}

const char *k93_tap_profile_description(K93TapProfile profile) {
    switch (k93_tap_profile_normalize((int)profile)) {
        case K93TapProfileOneHandRight:
            return "Left & Right edges Next, Top-Left Prev, Center HUD";
        case K93TapProfileOneHandLeft:
            return "Left & Right edges Next, Top-Right Prev, Center HUD";
        case K93TapProfileVertical:
            return "Top 25% Prev, Middle 50% HUD, Bottom 25% Next";
        case K93TapProfileClassic:
        default:
            return "Left 25% Prev, Center 50% HUD, Right 25% Next";
    }
}

const char *k93_tap_action_name(K93TapAction action) {
    switch (action) {
        case K93TapActionPrev:      return "Prev";
        case K93TapActionNext:      return "Next";
        case K93TapActionToggleHUD: return "ToggleHUD";
        case K93TapActionNone:
        default:                    return "None";
    }
}

K93RightEdgeGesture k93_right_edge_gesture_normalize(int raw_mode) {
    if (raw_mode >= (int)K93RightEdgeGestureOff && raw_mode < (int)K93RightEdgeGestureCount) {
        return (K93RightEdgeGesture)raw_mode;
    }
    return K93RightEdgeGestureOff;
}

const char *k93_right_edge_gesture_name(K93RightEdgeGesture mode) {
    switch (k93_right_edge_gesture_normalize((int)mode)) {
        case K93RightEdgeGestureFontSize:  return "Font Size";
        case K93RightEdgeGesturePageScrub: return "Page Scrub";
        case K93RightEdgeGestureOff:
        default:                           return "Off";
    }
}

const char *k93_right_edge_gesture_description(K93RightEdgeGesture mode) {
    switch (k93_right_edge_gesture_normalize((int)mode)) {
        case K93RightEdgeGestureFontSize:
            return "Drag vertically on right edge to adjust text size";
        case K93RightEdgeGesturePageScrub:
            return "Drag vertically on right edge to scrub pages";
        case K93RightEdgeGestureOff:
        default:
            return "Right screen edge vertical drag disabled";
    }
}

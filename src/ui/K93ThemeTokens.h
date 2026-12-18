#ifndef K93_THEME_TOKENS_H
#define K93_THEME_TOKENS_H

#include <stdint.h>

/*
 * Pure C99 WCAG 2.1 AA/AAA specular glass token table for K93Reader v0.9.0.
 * Shared directly by src/ui/K93Theme.m and host C99 WCAG unit tests
 * (tests/test_glass_wcag_tokens.c) so production constants and tests never drift.
 *
 * All 5 IPS LCD themes:
 *   0: Day Paper
 *   1: Warm Sepia
 *   2: E-Ink
 *   3: Night IPS
 *   4: Warm Night
 */

typedef struct {
    uint32_t rgb;   /* 0xRRGGBB */
    float    alpha; /* 0.0f .. 1.0f */
} K93RGBA;

typedef struct {
    uint8_t r;
    uint8_t g;
    uint8_t b;
} K93RGB8;

typedef struct {
    int          mode_index;
    const char  *name;
    int          is_dark;                 /* 0 = light, 1 = dark */
    int          is_eink;                 /* 1 = E-Ink (disables glass translucency & frost) */

    uint32_t     canvas_rgb;
    uint32_t     elevated_rgb;
    uint32_t     hairline_rgb;
    uint32_t     page_text_rgb;

    K93RGBA      capsule_fill;
    K93RGBA      sheet_fill;
    uint32_t     reduce_transparency_rgb; /* opaque @ 1.0f */

    K93RGBA      specular_top;
    K93RGBA      specular_bottom;
    K93RGBA      outer_border;

    uint32_t     primary_on_glass_rgb;
    uint32_t     secondary_on_glass_rgb;
    uint32_t     accent_on_glass_rgb;
    uint32_t     on_accent_button_rgb;
    uint32_t     destructive_on_glass_rgb;
    K93RGBA      active_pill_fill;

    K93RGB8      line_guide_mask_rgb;

    /* Universal K93ApplianceKit v2.0.0 semantic tokens (ABI-matched struct layout) */
    uint32_t     successRGB;
    uint32_t     warningRGB;
    uint32_t     dangerRGB;
    uint32_t     infoRGB;
    uint32_t     codeBgRGB;
    uint32_t     codeTextRGB;
    uint32_t     gridLineRGB;
    uint32_t     chartLine1RGB;
    uint32_t     chartLine2RGB;
} K93ThemeTokenSpec;

#define K93_THEME_TOKEN_COUNT   5
#define K93_THEME_ID_DAY        0
#define K93_THEME_ID_SEPIA      1
#define K93_THEME_ID_EINK       2
#define K93_THEME_ID_NIGHT      3
#define K93_THEME_ID_WARM_NIGHT 4

static const K93ThemeTokenSpec kK93ThemeTokenSpecs[K93_THEME_TOKEN_COUNT] = {
    /* 0: Day Paper */
    {
        0, "Day Paper", 0, 0,
        0xF7F5F0u, 0xFCFBF8u, 0xDDD9D0u, 0x1B1B1Du,
        { 0xFFFFFFu, 0.88f }, { 0xFCFBF8u, 0.94f }, 0xF2F0EAu,
        { 0xFFFFFFu, 0.96f }, { 0xFFFFFFu, 0.45f }, { 0x1B1B1Du, 0.16f },
        0x141416u, 0x4A4A50u, 0x0052B4u, 0xFFFFFFu, 0xB81D24u,
        { 0x141416u, 0.09f },
        { 20, 20, 24 },
        0x116633u, 0x8A4700u, 0xB81D24u, 0x0052B4u,
        0xEFECE4u, 0x1B1B1Du, 0xDDD9D0u, 0x0052B4u, 0x8F3A09u
    },
    /* 1: Warm Sepia */
    {
        1, "Warm Sepia", 0, 0,
        0xF3E9D2u, 0xFAF2DFu, 0xD7C9B0u, 0x3B2D1Fu,
        { 0xFCF6E8u, 0.90f }, { 0xFAF2DFu, 0.95f }, 0xEFE3C8u,
        { 0xFFFDF7u, 0.94f }, { 0xFFFDF7u, 0.40f }, { 0x4A3724u, 0.22f },
        0x2D2014u, 0x5A4632u, 0x8F3A09u, 0xFFFDF7u, 0xA8201Au,
        { 0x3B2D1Fu, 0.10f },
        { 42, 30, 18 },
        0x1A6030u, 0x7E4600u, 0xA8201Au, 0x184F8Cu,
        0xE6DAC2u, 0x2D2014u, 0xD7C9B0u, 0x8F3A09u, 0x184F8Cu
    },
    /* 2: E-Ink */
    {
        2, "E-Ink", 0, 1,
        0xFFFFFFu, 0xF5F5F5u, 0xCCCCCCu, 0x000000u,
        { 0xFFFFFFu, 0.96f }, { 0xFFFFFFu, 0.98f }, 0xFFFFFFu,
        { 0xFFFFFFu, 1.00f }, { 0xE5E5E5u, 0.60f }, { 0x000000u, 0.48f },
        0x000000u, 0x333333u, 0x000000u, 0xFFFFFFu, 0x990000u,
        { 0x000000u, 0.12f },
        { 0, 0, 0 },
        0x0E5A2Au, 0x7A3E00u, 0x990000u, 0x003D8Fu,
        0xEAEAEAu, 0x000000u, 0xCCCCCCu, 0x000000u, 0x4A4A4Au
    },
    /* 3: Night IPS */
    {
        3, "Night IPS", 1, 0,
        0x111418u, 0x191E25u, 0x2B313Bu, 0xE4E8EEu,
        { 0x1D222Au, 0.90f }, { 0x191E25u, 0.95f }, 0x1C2128u,
        { 0xFFFFFFu, 0.24f }, { 0xFFFFFFu, 0.08f }, { 0x000000u, 0.72f },
        0xEEF2F7u, 0xA6B1BFu, 0x6EAEFFu, 0x09101Au, 0xFF7575u,
        { 0xFFFFFFu, 0.13f },
        { 5, 7, 10 },
        0x4FD685u, 0xF2B84Bu, 0xFF7575u, 0x6EAEFFu,
        0x222730u, 0xEEF2F7u, 0x2B313Bu, 0x6EAEFFu, 0x4FD685u
    },
    /* 4: Warm Night */
    {
        4, "Warm Night", 1, 0,
        0x16120Eu, 0x201A15u, 0x332B23u, 0xE6D8C5u,
        { 0x251E18u, 0.90f }, { 0x201A15u, 0.95f }, 0x241D17u,
        { 0xFFE8CCu, 0.22f }, { 0xFFE8CCu, 0.07f }, { 0x080604u, 0.75f },
        0xF2E6D6u, 0xB8A690u, 0xEE9850u, 0x1A1109u, 0xF57C73u,
        { 0xFFE4C4u, 0.13f },
        { 8, 6, 4 },
        0x76D48Au, 0xF0BA5Cu, 0xF57C73u, 0x82B8F2u,
        0x27201Au, 0xF2E6D6u, 0x332B23u, 0xEE9850u, 0x76D48Au
    }
};

#endif /* K93_THEME_TOKENS_H */

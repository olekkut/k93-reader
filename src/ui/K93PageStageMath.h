#ifndef K93_PAGE_STAGE_MATH_H
#define K93_PAGE_STAGE_MATH_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_PAGE_STAGE_MAX_SLOTS          3
#define K93_PAGE_STAGE_SCROLL_PREFETCH_PX 160.0f
#define K93_PAGE_STAGE_DEFAULT_GAP_PX     16.0f

typedef enum {
    K93PageTurnModeInstant = 0,
    K93PageTurnModeSlide   = 1,
    K93PageTurnModeScroll  = 2
} K93PageTurnMode;

typedef struct {
    int32_t slot_index; /* 0..2 */
    int32_t page_index; /* -1 when unbound */
    int32_t bound;      /* 0 or 1 */
    float origin_x;
    float origin_y;
    float width;
    float height;
} K93PageSlot;

typedef struct {
    K93PageTurnMode mode;
    int32_t total_pages;
    int32_t current_page;
    int32_t rtl; /* 0 = LTR, 1 = RTL */
    float viewport_width;
    float viewport_height;
    float page_gap;
    float prefetch_margin;
    K93PageSlot slots[K93_PAGE_STAGE_MAX_SLOTS];
    int32_t resident_count;
    int32_t peak_resident_count;
    int32_t bind_count;
    int32_t evict_count;
} K93PageStageState;

typedef struct {
    int32_t evicted_slots[K93_PAGE_STAGE_MAX_SLOTS];
    int32_t evicted_pages[K93_PAGE_STAGE_MAX_SLOTS];
    int32_t evicted_count;
    int32_t bound_slots[K93_PAGE_STAGE_MAX_SLOTS];
    int32_t bound_pages[K93_PAGE_STAGE_MAX_SLOTS];
    int32_t bound_count;
} K93PageSlotDelta;

/* Normalize a persisted integer to a valid K93PageTurnMode. */
K93PageTurnMode k93_page_turn_mode_normalize(int32_t raw_mode);

/* Initialize stage state with zero resident slots. */
void k93_page_stage_init(K93PageStageState *st,
                         K93PageTurnMode mode,
                         int32_t total_pages,
                         float viewport_w,
                         float viewport_h);

/* Update viewport geometry and vertical scroll inter-page gap. */
void k93_page_stage_set_viewport(K93PageStageState *st,
                                 float viewport_w,
                                 float viewport_h,
                                 float page_gap);

/* Update RTL flag (applies to Slide mode horizontal ordering). */
void k93_page_stage_set_rtl(K93PageStageState *st, int32_t rtl);

/* Update total page count, clamping current_page and evicting out-of-range slots. */
void k93_page_stage_set_total_pages(K93PageStageState *st,
                                    int32_t total_pages,
                                    K93PageSlotDelta *out_delta);

/* Switch turn mode while preserving current_page and strictly enforcing <= 3 slots. */
void k93_page_stage_set_mode(K93PageStageState *st,
                             K93PageTurnMode mode,
                             K93PageSlotDelta *out_delta);

/* Jump directly to page_index (Instant, Slide, or Scroll), computing slot evictions & binds. */
void k93_page_stage_go_to_page(K93PageStageState *st,
                               int32_t page_index,
                               K93PageSlotDelta *out_delta);

/*
 * Continuous Vertical Scroll update for content_offset_y.
 * Only the <= 3 pages intersecting [visibleTop - prefetch_margin, visibleBottom + prefetch_margin]
 * remain bound; exiting slots are evicted BEFORE new slots are bound.
 * Returns the new active center page index.
 */
int32_t k93_page_stage_update_scroll(K93PageStageState *st,
                                     float content_offset_y,
                                     K93PageSlotDelta *out_delta);

/* Memory warning helper: evict all resident slots except current_page. */
void k93_page_stage_evict_non_current(K93PageStageState *st,
                                      K93PageSlotDelta *out_delta);

/* Evict and detach all resident slots (e.g., on teardown or reload). */
void k93_page_stage_evict_all(K93PageStageState *st,
                              K93PageSlotDelta *out_delta);

/* Return slot index [0..2] currently holding page_index, or -1 if not resident. */
int32_t k93_page_stage_find_slot_for_page(const K93PageStageState *st,
                                          int32_t page_index);

/* Slide mode paging scroll view metrics (width = 1..3 * viewport_width). */
float k93_page_stage_slide_content_width(const K93PageStageState *st);
float k93_page_stage_slide_rest_offset_x(const K93PageStageState *st);
int32_t k93_page_stage_slide_page_for_offset_x(const K93PageStageState *st,
                                               float offset_x);

/* Continuous vertical scroll metrics. */
float k93_page_stage_scroll_content_height(const K93PageStageState *st);
float k93_page_stage_scroll_offset_y_for_page(const K93PageStageState *st,
                                              int32_t page_index);

#ifdef __cplusplus
}
#endif

#endif /* K93_PAGE_STAGE_MATH_H */

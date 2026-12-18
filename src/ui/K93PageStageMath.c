#include "K93PageStageMath.h"
#include <math.h>
#include <string.h>

static void k93_delta_reset(K93PageSlotDelta *delta) {
    if (!delta) return;
    memset(delta, 0, sizeof(*delta));
    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        delta->evicted_slots[i] = -1;
        delta->evicted_pages[i] = -1;
        delta->bound_slots[i] = -1;
        delta->bound_pages[i] = -1;
    }
}

static int32_t k93_clamp_page(int32_t page, int32_t total_pages) {
    if (total_pages <= 0) return 0;
    if (page < 0) return 0;
    if (page >= total_pages) return total_pages - 1;
    return page;
}

static int32_t k93_contains_page(const int32_t *pages, int32_t count, int32_t page) {
    for (int32_t i = 0; i < count; i++) {
        if (pages[i] == page) return 1;
    }
    return 0;
}

static void k93_update_slot_frames(K93PageStageState *st) {
    if (!st) return;
    const float vw = (st->viewport_width > 1.0f) ? st->viewport_width : 1.0f;
    const float vh = (st->viewport_height > 1.0f) ? st->viewport_height : 1.0f;
    const float pitch = vh + st->page_gap;

    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        K93PageSlot *slot = &st->slots[i];
        slot->width = vw;
        slot->height = vh;
        if (!slot->bound || slot->page_index < 0) {
            slot->origin_x = 0.0f;
            slot->origin_y = 0.0f;
            continue;
        }
        if (st->mode == K93PageTurnModeInstant) {
            slot->origin_x = 0.0f;
            slot->origin_y = 0.0f;
        } else if (st->mode == K93PageTurnModeSlide) {
            int32_t cur = st->current_page;
            int32_t has_prev = (cur > 0) ? 1 : 0;
            int32_t has_next = (cur + 1 < st->total_pages) ? 1 : 0;
            int32_t visual_pos = 0;
            if (!st->rtl) {
                /* LTR: [prev?], current, [next?] */
                if (slot->page_index < cur) {
                    visual_pos = 0;
                } else if (slot->page_index == cur) {
                    visual_pos = has_prev ? 1 : 0;
                } else {
                    visual_pos = has_prev ? 2 : 1;
                }
            } else {
                /* RTL: [next?], current, [prev?] */
                if (slot->page_index > cur) {
                    visual_pos = 0;
                } else if (slot->page_index == cur) {
                    visual_pos = has_next ? 1 : 0;
                } else {
                    visual_pos = has_next ? 2 : 1;
                }
            }
            slot->origin_x = (float)visual_pos * vw;
            slot->origin_y = 0.0f;
        } else {
            slot->origin_x = 0.0f;
            slot->origin_y = floorf((float)slot->page_index * pitch);
        }
    }
}

static void k93_reconcile_desired_pages(K93PageStageState *st,
                                        const int32_t *desired_pages,
                                        int32_t desired_count,
                                        K93PageSlotDelta *out_delta) {
    k93_delta_reset(out_delta);
    if (!st) return;

    if (desired_count > K93_PAGE_STAGE_MAX_SLOTS) {
        desired_count = K93_PAGE_STAGE_MAX_SLOTS;
    }
    if (desired_count < 0) {
        desired_count = 0;
    }

    /* Phase 1: Evict any bound slot NOT in desired_pages (strictly evict-before-bind). */
    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        K93PageSlot *slot = &st->slots[i];
        if (slot->bound && !k93_contains_page(desired_pages, desired_count, slot->page_index)) {
            if (out_delta && out_delta->evicted_count < K93_PAGE_STAGE_MAX_SLOTS) {
                out_delta->evicted_slots[out_delta->evicted_count] = i;
                out_delta->evicted_pages[out_delta->evicted_count] = slot->page_index;
                out_delta->evicted_count++;
            }
            slot->bound = 0;
            slot->page_index = -1;
            slot->origin_x = 0.0f;
            slot->origin_y = 0.0f;
            if (st->resident_count > 0) {
                st->resident_count--;
            }
            st->evict_count++;
        }
    }

    /* Phase 2: Bind any desired page not already resident into a free slot. */
    for (int32_t d = 0; d < desired_count; d++) {
        int32_t p = desired_pages[d];
        if (p < 0 || p >= st->total_pages) continue;
        if (k93_page_stage_find_slot_for_page(st, p) >= 0) continue;

        int free_idx = -1;
        for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
            if (!st->slots[i].bound) {
                free_idx = i;
                break;
            }
        }
        if (free_idx < 0) break; /* Hard cap: never exceed 3 slots. */

        K93PageSlot *slot = &st->slots[free_idx];
        slot->bound = 1;
        slot->page_index = p;
        st->resident_count++;
        if (st->resident_count > st->peak_resident_count) {
            st->peak_resident_count = st->resident_count;
        }
        st->bind_count++;
        if (out_delta && out_delta->bound_count < K93_PAGE_STAGE_MAX_SLOTS) {
            out_delta->bound_slots[out_delta->bound_count] = free_idx;
            out_delta->bound_pages[out_delta->bound_count] = p;
            out_delta->bound_count++;
        }
    }

    k93_update_slot_frames(st);
}

K93PageTurnMode k93_page_turn_mode_normalize(int32_t raw_mode) {
    if (raw_mode == (int32_t)K93PageTurnModeSlide) return K93PageTurnModeSlide;
    if (raw_mode == (int32_t)K93PageTurnModeScroll) return K93PageTurnModeScroll;
    return K93PageTurnModeInstant;
}

void k93_page_stage_init(K93PageStageState *st,
                         K93PageTurnMode mode,
                         int32_t total_pages,
                         float viewport_w,
                         float viewport_h) {
    if (!st) return;
    memset(st, 0, sizeof(*st));
    st->mode = k93_page_turn_mode_normalize((int32_t)mode);
    st->total_pages = (total_pages > 0) ? total_pages : 0;
    st->current_page = 0;
    st->rtl = 0;
    st->viewport_width = (viewport_w > 1.0f) ? floorf(viewport_w) : 768.0f;
    st->viewport_height = (viewport_h > 1.0f) ? floorf(viewport_h) : 1024.0f;
    st->page_gap = K93_PAGE_STAGE_DEFAULT_GAP_PX;
    st->prefetch_margin = K93_PAGE_STAGE_SCROLL_PREFETCH_PX;
    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        st->slots[i].slot_index = i;
        st->slots[i].page_index = -1;
        st->slots[i].bound = 0;
        st->slots[i].width = st->viewport_width;
        st->slots[i].height = st->viewport_height;
    }
}

void k93_page_stage_set_viewport(K93PageStageState *st,
                                 float viewport_w,
                                 float viewport_h,
                                 float page_gap) {
    if (!st) return;
    if (isfinite(viewport_w) && viewport_w > 1.0f) st->viewport_width = floorf(viewport_w);
    if (isfinite(viewport_h) && viewport_h > 1.0f) st->viewport_height = floorf(viewport_h);
    if (isfinite(page_gap) && page_gap >= 0.0f) st->page_gap = floorf(page_gap);
    k93_update_slot_frames(st);
}

void k93_page_stage_set_rtl(K93PageStageState *st, int32_t rtl) {
    if (!st) return;
    st->rtl = rtl ? 1 : 0;
    k93_update_slot_frames(st);
}

void k93_page_stage_set_total_pages(K93PageStageState *st,
                                    int32_t total_pages,
                                    K93PageSlotDelta *out_delta) {
    if (!st) {
        k93_delta_reset(out_delta);
        return;
    }
    st->total_pages = (total_pages > 0) ? total_pages : 0;
    st->current_page = k93_clamp_page(st->current_page, st->total_pages);
    if (st->total_pages <= 0) {
        k93_page_stage_evict_all(st, out_delta);
        return;
    }
    k93_page_stage_go_to_page(st, st->current_page, out_delta);
}

void k93_page_stage_set_mode(K93PageStageState *st,
                             K93PageTurnMode mode,
                             K93PageSlotDelta *out_delta) {
    if (!st) {
        k93_delta_reset(out_delta);
        return;
    }
    st->mode = k93_page_turn_mode_normalize((int32_t)mode);
    k93_page_stage_go_to_page(st, st->current_page, out_delta);
}

void k93_page_stage_go_to_page(K93PageStageState *st,
                               int32_t page_index,
                               K93PageSlotDelta *out_delta) {
    if (!st) {
        k93_delta_reset(out_delta);
        return;
    }
    if (st->total_pages <= 0) {
        st->current_page = 0;
        k93_page_stage_evict_all(st, out_delta);
        return;
    }

    int32_t cur = k93_clamp_page(page_index, st->total_pages);
    st->current_page = cur;

    if (st->mode == K93PageTurnModeScroll) {
        float offset_y = k93_page_stage_scroll_offset_y_for_page(st, cur);
        k93_page_stage_update_scroll(st, offset_y, out_delta);
        return;
    }

    int32_t desired[K93_PAGE_STAGE_MAX_SLOTS];
    int32_t count = 0;

    if (st->mode == K93PageTurnModeInstant) {
        desired[count++] = cur;
    } else {
        /* Slide mode: current + optional prev + optional next (<= 3 slots). */
        desired[count++] = cur;
        if (cur > 0) {
            desired[count++] = cur - 1;
        }
        if (cur + 1 < st->total_pages) {
            desired[count++] = cur + 1;
        }
    }

    k93_reconcile_desired_pages(st, desired, count, out_delta);
}

int32_t k93_page_stage_update_scroll(K93PageStageState *st,
                                     float content_offset_y,
                                     K93PageSlotDelta *out_delta) {
    if (!st || st->total_pages <= 0) {
        k93_delta_reset(out_delta);
        return 0;
    }

    const float vh = (st->viewport_height > 1.0f) ? st->viewport_height : 1.0f;
    const float pitch = vh + st->page_gap;
    float max_offset = k93_page_stage_scroll_content_height(st) - vh;
    if (!isfinite(max_offset) || max_offset < 0.0f) max_offset = 0.0f;
    float clamped_y = isfinite(content_offset_y) ? content_offset_y : 0.0f;
    if (clamped_y < 0.0f) clamped_y = 0.0f;
    if (clamped_y > max_offset) clamped_y = max_offset;

    const float center_y = clamped_y + vh * 0.5f;
    float raw_page = floorf(center_y / pitch);
    int32_t center_page = 0;
    if (isfinite(raw_page)) {
        if (raw_page >= (float)(st->total_pages - 1)) {
            center_page = st->total_pages - 1;
        } else if (raw_page > 0.0f) {
            center_page = (int32_t)raw_page;
        }
    }
    center_page = k93_clamp_page(center_page, st->total_pages);
    st->current_page = center_page;

    const float band_top = clamped_y - st->prefetch_margin;
    const float band_bottom = clamped_y + vh + st->prefetch_margin;

    /* Candidate pages prioritized around center_page: center, center+1, center-1 */
    int32_t candidates[3] = { center_page, center_page + 1, center_page - 1 };
    int32_t desired[K93_PAGE_STAGE_MAX_SLOTS];
    int32_t count = 0;

    for (int i = 0; i < 3 && count < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        int32_t p = candidates[i];
        if (p < 0 || p >= st->total_pages) continue;
        float p_top = (float)p * pitch;
        float p_bottom = p_top + vh;
        if (p == center_page || (p_bottom >= band_top && p_top <= band_bottom)) {
            if (!k93_contains_page(desired, count, p)) {
                desired[count++] = p;
            }
        }
    }

    k93_reconcile_desired_pages(st, desired, count, out_delta);
    return center_page;
}

void k93_page_stage_evict_non_current(K93PageStageState *st,
                                      K93PageSlotDelta *out_delta) {
    if (!st || st->total_pages <= 0) {
        k93_delta_reset(out_delta);
        return;
    }
    int32_t desired[1] = { k93_clamp_page(st->current_page, st->total_pages) };
    k93_reconcile_desired_pages(st, desired, 1, out_delta);
}

void k93_page_stage_evict_all(K93PageStageState *st,
                              K93PageSlotDelta *out_delta) {
    k93_reconcile_desired_pages(st, NULL, 0, out_delta);
}

int32_t k93_page_stage_find_slot_for_page(const K93PageStageState *st,
                                          int32_t page_index) {
    if (!st || page_index < 0) return -1;
    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        if (st->slots[i].bound && st->slots[i].page_index == page_index) {
            return i;
        }
    }
    return -1;
}

float k93_page_stage_slide_content_width(const K93PageStageState *st) {
    if (!st || st->total_pages <= 0) return 0.0f;
    const float vw = (st->viewport_width > 1.0f) ? st->viewport_width : 1.0f;
    int32_t count = 1;
    if (st->current_page > 0) count++;
    if (st->current_page + 1 < st->total_pages) count++;
    return (float)count * vw;
}

float k93_page_stage_slide_rest_offset_x(const K93PageStageState *st) {
    if (!st || st->total_pages <= 1) return 0.0f;
    const float vw = (st->viewport_width > 1.0f) ? st->viewport_width : 1.0f;
    if (!st->rtl) {
        return (st->current_page > 0) ? vw : 0.0f;
    } else {
        return (st->current_page + 1 < st->total_pages) ? vw : 0.0f;
    }
}

int32_t k93_page_stage_slide_page_for_offset_x(const K93PageStageState *st,
                                               float offset_x) {
    if (!st || st->total_pages <= 1) return 0;
    if (!isfinite(offset_x)) return st->current_page;
    const float vw = (st->viewport_width > 1.0f) ? st->viewport_width : 1.0f;
    float rest_x = k93_page_stage_slide_rest_offset_x(st);
    float delta = offset_x - rest_x;
    if (!isfinite(delta) || fabsf(delta) < vw * 0.45f) {
        return st->current_page;
    }
    int32_t step = (delta > 0.0f) ? 1 : -1;
    if (st->rtl) {
        step = -step;
    }
    return k93_clamp_page(st->current_page + step, st->total_pages);
}

float k93_page_stage_scroll_content_height(const K93PageStageState *st) {
    if (!st || st->total_pages <= 0) return 0.0f;
    const float vh = (st->viewport_height > 1.0f) ? st->viewport_height : 1.0f;
    return floorf((float)st->total_pages * vh + (float)(st->total_pages - 1) * st->page_gap);
}

float k93_page_stage_scroll_offset_y_for_page(const K93PageStageState *st,
                                              int32_t page_index) {
    if (!st || st->total_pages <= 0) return 0.0f;
    int32_t p = k93_clamp_page(page_index, st->total_pages);
    const float vh = (st->viewport_height > 1.0f) ? st->viewport_height : 1.0f;
    return floorf((float)p * (vh + st->page_gap));
}

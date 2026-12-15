#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93PageStageMath.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void verify_invariants(const K93PageStageState *st, const char *ctx) {
    CHECK(st != NULL, "state non-null");
    CHECK(st->resident_count >= 0 && st->resident_count <= K93_PAGE_STAGE_MAX_SLOTS,
          "resident_count must stay in [0, 3]");
    CHECK(st->peak_resident_count >= 0 && st->peak_resident_count <= K93_PAGE_STAGE_MAX_SLOTS,
          "peak_resident_count must NEVER exceed 3");

    int actual_bound = 0;
    for (int i = 0; i < K93_PAGE_STAGE_MAX_SLOTS; i++) {
        CHECK(st->slots[i].slot_index == i, "slot_index invariant");
        if (st->slots[i].bound) {
            actual_bound++;
            CHECK(st->slots[i].page_index >= 0 && st->slots[i].page_index < st->total_pages,
                  "bound slot page_index out of range");
            /* Verify uniqueness across resident slots */
            for (int j = i + 1; j < K93_PAGE_STAGE_MAX_SLOTS; j++) {
                if (st->slots[j].bound) {
                    if (st->slots[i].page_index == st->slots[j].page_index) {
                        fprintf(stderr, "FAIL [%s]: duplicate page %d in slots %d and %d\n",
                                ctx, st->slots[i].page_index, i, j);
                        exit(1);
                    }
                }
            }
        } else {
            CHECK(st->slots[i].page_index == -1, "unbound slot must have page_index == -1");
        }
    }
    if (actual_bound != st->resident_count) {
        fprintf(stderr, "FAIL [%s]: actual_bound=%d != resident_count=%d\n",
                ctx, actual_bound, st->resident_count);
        exit(1);
    }
    if (st->total_pages > 0 && st->resident_count > 0) {
        CHECK(k93_page_stage_find_slot_for_page(st, st->current_page) >= 0,
              "current_page must be resident when stage is populated");
    }
}

int main(void) {
    CHECK(K93_PAGE_STAGE_MAX_SLOTS == 3, "Hard 3-slot invariant constant");

    /* 1. Mode normalization */
    CHECK(k93_page_turn_mode_normalize(-5) == K93PageTurnModeInstant, "negative normalizes to Instant");
    CHECK(k93_page_turn_mode_normalize(0) == K93PageTurnModeInstant, "0 == Instant");
    CHECK(k93_page_turn_mode_normalize(1) == K93PageTurnModeSlide, "1 == Slide");
    CHECK(k93_page_turn_mode_normalize(2) == K93PageTurnModeScroll, "2 == Scroll");
    CHECK(k93_page_turn_mode_normalize(99) == K93PageTurnModeInstant, "out-of-range normalizes to Instant");

    K93PageStageState st;
    K93PageSlotDelta delta;

    /* 2. 200-page Continuous Vertical Scroll forward + backward sweep */
    k93_page_stage_init(&st, K93PageTurnModeScroll, 200, 768.0f, 1024.0f);
    verify_invariants(&st, "init_scroll");
    k93_page_stage_go_to_page(&st, 0, &delta);
    verify_invariants(&st, "scroll_go_0");
    CHECK(st.current_page == 0 && st.resident_count >= 1 && st.resident_count <= 3,
          "scroll initial bind at page 0");

    float total_h = k93_page_stage_scroll_content_height(&st);
    float expected_h = 200.0f * 1024.0f + 199.0f * K93_PAGE_STAGE_DEFAULT_GAP_PX;
    CHECK(fabsf(total_h - expected_h) < 1.0f, "200-page scroll content height mismatch");

    /* Forward fine-grained continuous scroll from page 0 to page 199 (step = 64 px) */
    int32_t max_page_seen = 0;
    int32_t scroll_steps = 0;
    for (float y = 0.0f; y <= total_h - 1024.0f + 1.0f; y += 64.0f) {
        int32_t active = k93_page_stage_update_scroll(&st, y, &delta);
        verify_invariants(&st, "scroll_forward");
        CHECK(active == st.current_page, "update_scroll return matches current_page");
        CHECK(active >= 0 && active < 200, "active page in [0, 199]");
        if (active > max_page_seen) max_page_seen = active;
        scroll_steps++;
    }
    /* Ensure reaching the exact bottom hits page 199 */
    int32_t bottom_page = k93_page_stage_update_scroll(&st, total_h - 1024.0f, &delta);
    verify_invariants(&st, "scroll_bottom");
    CHECK(bottom_page == 199 && max_page_seen >= 198, "forward scroll must reach page 199");
    CHECK(st.evict_count > 190 && st.bind_count > 190, "200-page scroll must recycle slots continuously");

    /* Backward jumps (199 -> 140 -> 73 -> 12 -> 0) */
    const int32_t jumps[] = { 140, 73, 12, 0, 199, 50 };
    for (size_t i = 0; i < sizeof(jumps) / sizeof(jumps[0]); i++) {
        k93_page_stage_go_to_page(&st, jumps[i], &delta);
        verify_invariants(&st, "scroll_jump");
        CHECK(st.current_page == jumps[i], "jump updates current_page");
        float oy = k93_page_stage_scroll_offset_y_for_page(&st, jumps[i]);
        int32_t check_p = k93_page_stage_update_scroll(&st, oy, &delta);
        verify_invariants(&st, "scroll_jump_sync");
        CHECK(check_p == jumps[i], "scroll offset for jumped page maps back to same page");
    }

    /* Reverse continuous scroll from page 50 back to page 0 */
    float start_back_y = k93_page_stage_scroll_offset_y_for_page(&st, 50);
    for (float y = start_back_y; y >= 0.0f; y -= 80.0f) {
        k93_page_stage_update_scroll(&st, y, &delta);
        verify_invariants(&st, "scroll_reverse");
    }
    k93_page_stage_update_scroll(&st, 0.0f, &delta);
    verify_invariants(&st, "scroll_back_top");
    CHECK(st.current_page == 0, "reverse scroll returns to page 0");

    /* 3. Mode switches mid-document (Scroll -> Instant -> Slide -> Scroll) */
    k93_page_stage_go_to_page(&st, 73, &delta);
    verify_invariants(&st, "before_mode_switch");

    k93_page_stage_set_mode(&st, K93PageTurnModeInstant, &delta);
    verify_invariants(&st, "switch_instant");
    CHECK(st.mode == K93PageTurnModeInstant && st.current_page == 73 && st.resident_count == 1,
          "Instant mode keeps strictly 1 resident slot");

    k93_page_stage_set_mode(&st, K93PageTurnModeSlide, &delta);
    verify_invariants(&st, "switch_slide_mid");
    CHECK(st.mode == K93PageTurnModeSlide && st.current_page == 73 && st.resident_count == 3,
          "Slide mode at middle page keeps prev/curr/next (3 slots)");
    CHECK(k93_page_stage_find_slot_for_page(&st, 72) >= 0 &&
          k93_page_stage_find_slot_for_page(&st, 73) >= 0 &&
          k93_page_stage_find_slot_for_page(&st, 74) >= 0,
          "Slide mode binds 72, 73, 74");
    CHECK(fabsf(k93_page_stage_slide_content_width(&st) - 3.0f * 768.0f) < 0.5f,
          "Slide middle content width == 3 * viewport_w");
    CHECK(fabsf(k93_page_stage_slide_rest_offset_x(&st) - 768.0f) < 0.5f,
          "Slide middle rest offset == viewport_w");
    CHECK(k93_page_stage_slide_page_for_offset_x(&st, 0.0f) == 72, "Slide LTR offset 0 -> prev");
    CHECK(k93_page_stage_slide_page_for_offset_x(&st, 768.0f) == 73, "Slide LTR offset 1w -> curr");
    CHECK(k93_page_stage_slide_page_for_offset_x(&st, 1536.0f) == 74, "Slide LTR offset 2w -> next");

    /* Slide RTL flips prev/next horizontal mapping */
    k93_page_stage_set_rtl(&st, 1);
    k93_page_stage_go_to_page(&st, 73, &delta);
    verify_invariants(&st, "slide_rtl_mid");
    CHECK(k93_page_stage_slide_page_for_offset_x(&st, 0.0f) == 74, "Slide RTL offset 0 -> next");
    CHECK(k93_page_stage_slide_page_for_offset_x(&st, 768.0f) == 73, "Slide RTL offset 1w -> curr");
    CHECK(k93_page_stage_slide_page_for_offset_x(&st, 1536.0f) == 72, "Slide RTL offset 2w -> prev");
    k93_page_stage_set_rtl(&st, 0);

    /* Slide boundary pages (page 0 and page 199 -> strictly 2 resident slots) */
    k93_page_stage_go_to_page(&st, 0, &delta);
    verify_invariants(&st, "slide_p0");
    CHECK(st.resident_count == 2 &&
          fabsf(k93_page_stage_slide_content_width(&st) - 2.0f * 768.0f) < 0.5f &&
          fabsf(k93_page_stage_slide_rest_offset_x(&st) - 0.0f) < 0.5f,
          "Slide page 0 has 2 slots and rest offset 0");

    k93_page_stage_go_to_page(&st, 199, &delta);
    verify_invariants(&st, "slide_p199");
    CHECK(st.resident_count == 2 &&
          fabsf(k93_page_stage_slide_content_width(&st) - 2.0f * 768.0f) < 0.5f &&
          fabsf(k93_page_stage_slide_rest_offset_x(&st) - 768.0f) < 0.5f,
          "Slide last page has 2 slots and rest offset 1w");

    /* Switch back to Scroll + rotate to Landscape 1024x768 */
    k93_page_stage_set_mode(&st, K93PageTurnModeScroll, &delta);
    k93_page_stage_set_viewport(&st, 1024.0f, 768.0f, 16.0f);
    k93_page_stage_go_to_page(&st, 100, &delta);
    verify_invariants(&st, "landscape_scroll");
    CHECK(st.current_page == 100 && st.resident_count <= 3, "landscape scroll preserves page 100");

    /* 4. Memory warning eviction & shrink/empty document handling */
    k93_page_stage_evict_non_current(&st, &delta);
    verify_invariants(&st, "evict_non_current");
    CHECK(st.resident_count == 1 && k93_page_stage_find_slot_for_page(&st, 100) >= 0,
          "evict_non_current retains only current page");

    k93_page_stage_set_total_pages(&st, 25, &delta);
    verify_invariants(&st, "shrink_25");
    CHECK(st.current_page == 24 && st.resident_count <= 3, "shrinking total_pages clamps current_page");

    k93_page_stage_set_total_pages(&st, 1, &delta);
    k93_page_stage_set_mode(&st, K93PageTurnModeSlide, &delta);
    verify_invariants(&st, "single_page_slide");
    CHECK(st.resident_count == 1 &&
          fabsf(k93_page_stage_slide_content_width(&st) - 1024.0f) < 0.5f,
          "single-page Slide has 1 slot and 1w width");

    k93_page_stage_evict_all(&st, &delta);
    verify_invariants(&st, "evict_all");
    CHECK(st.resident_count == 0, "evict_all leaves 0 resident slots");

    k93_page_stage_set_total_pages(&st, 0, &delta);
    verify_invariants(&st, "zero_pages");
    CHECK(st.resident_count == 0 && st.peak_resident_count <= 3,
          "global peak_resident_count strictly <= 3 across all transitions");

    printf("PASS: test_page_stage_slots (200-page scroll %d steps, jumps, Instant/Slide/Scroll/RTL switches, peak_slots=%d <= 3, binds=%d, evicts=%d)\n",
           scroll_steps, st.peak_resident_count, st.bind_count, st.evict_count);
    return 0;
}

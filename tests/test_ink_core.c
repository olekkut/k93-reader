#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93InkCore.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static float polyline_max_error(const K93InkPoint *raw, size_t raw_n,
                                const K93InkPoint *simp, size_t simp_n) {
    float max_err = 0.0f;
    for (size_t i = 0; i < raw_n; i++) {
        float best_d2 = 1e9f;
        if (simp_n == 1) {
            float dx = raw[i].x - simp[0].x;
            float dy = raw[i].y - simp[0].y;
            best_d2 = dx * dx + dy * dy;
        } else {
            for (size_t j = 0; j + 1 < simp_n; j++) {
                float d2 = k93_ink_dist_sq_point_to_segment(raw[i], simp[j], simp[j + 1]);
                if (d2 < best_d2) best_d2 = d2;
            }
        }
        float d = sqrtf(best_d2);
        if (d > max_err) max_err = d;
    }
    return max_err;
}

static void test_quantization_and_blob_codec(void) {
    CHECK(k93_ink_quantize_coord(0.0f) == 0U, "quantize 0.0");
    CHECK(k93_ink_quantize_coord(1.0f) == 65535U, "quantize 1.0");
    CHECK(k93_ink_quantize_coord(-0.25f) == 0U, "quantize negative clamp");
    CHECK(k93_ink_quantize_coord(1.75f) == 65535U, "quantize >1 clamp");
    CHECK(k93_ink_quantize_coord(NAN) == 0U, "quantize NaN clamp");
    CHECK(fabsf(k93_ink_dequantize_coord(k93_ink_quantize_coord(0.5f)) - 0.5f) < 0.00002f, "quantize 0.5 roundtrip");

    K93InkPoint pts[64];
    for (size_t i = 0; i < 64; i++) {
        pts[i].x = (float)i / 63.0f;
        pts[i].y = 0.5f + 0.4f * sinf((float)i * 0.2f);
    }

    size_t expected_sz = k93_ink_blob_size_for_points(64);
    CHECK(expected_sz == 12U + 64U * 4U, "blob size calculation mismatch");
    CHECK(k93_ink_blob_size_for_points(0) == 0U, "0 points blob size must be 0");
    CHECK(k93_ink_blob_size_for_points(K93_INK_MAX_POINTS + 1U) == 0U, "oversized blob size must be 0");

    uint8_t blob[512];
    size_t written = k93_ink_encode_blob(pts, 64, blob, sizeof(blob));
    CHECK(written == expected_sz, "encode blob returned wrong byte count");
    CHECK(memcmp(blob, "K93INK01", 8) == 0, "blob magic mismatch");
    /* Verify little-endian uint32 count == 64 */
    CHECK(blob[8] == 64U && blob[9] == 0U && blob[10] == 0U && blob[11] == 0U, "LE count mismatch");

    size_t parsed_cnt = 0;
    CHECK(k93_ink_blob_point_count(blob, written, &parsed_cnt) == 0, "valid blob point count failed");
    CHECK(parsed_cnt == 64U, "parsed point count mismatch");

    K93InkPoint decoded[64];
    size_t dec_n = k93_ink_decode_blob(blob, written, decoded, 64);
    CHECK(dec_n == 64U, "decode blob count mismatch");
    for (size_t i = 0; i < 64; i++) {
        CHECK(fabsf(decoded[i].x - pts[i].x) < 0.00002f, "decoded x accuracy");
        CHECK(fabsf(decoded[i].y - pts[i].y) < 0.00002f, "decoded y accuracy");
    }

    /* Strict bounds & corruption rejection */
    CHECK(k93_ink_encode_blob(pts, 64, blob, expected_sz - 1U) == 0U, "must fail if out_cap too small");
    CHECK(k93_ink_decode_blob(blob, written - 1U, decoded, 64) == 0U, "must reject truncated blob");
    CHECK(k93_ink_decode_blob(blob, written + 1U, decoded, 64) == 0U, "must reject trailing garbage");
    CHECK(k93_ink_decode_blob(blob, written, decoded, 63) == 0U, "must reject insufficient out_cap");

    uint8_t bad_magic[16];
    memcpy(bad_magic, blob, 16);
    bad_magic[7] = '2';
    CHECK(k93_ink_blob_point_count(bad_magic, 16, &parsed_cnt) < 0, "must reject bad magic");

    /* Overflow attack: point count = 0x40000001 */
    uint8_t evil_blob[16] = { 'K','9','3','I','N','K','0','1', 0x01, 0x00, 0x00, 0x40, 0, 0, 0, 0 };
    CHECK(k93_ink_blob_point_count(evil_blob, sizeof(evil_blob), &parsed_cnt) < 0, "must reject huge count");

    /* Zero point count */
    uint8_t zero_blob[12] = { 'K','9','3','I','N','K','0','1', 0, 0, 0, 0 };
    CHECK(k93_ink_blob_point_count(zero_blob, sizeof(zero_blob), &parsed_cnt) < 0, "must reject zero point count");

    /* Hex round-trip */
    char hex[1024];
    size_t hlen = k93_ink_blob_to_hex(blob, written, hex, sizeof(hex));
    CHECK(hlen == written * 2U, "hex length mismatch");
    uint8_t unhex[512];
    size_t ulen = k93_ink_hex_to_blob(hex, unhex, sizeof(unhex));
    CHECK(ulen == written && memcmp(unhex, blob, written) == 0, "hex roundtrip mismatch");
    CHECK(k93_ink_hex_to_blob("zz", unhex, sizeof(unhex)) == 0U, "invalid hex must fail");
    CHECK(k93_ink_hex_to_blob("abc", unhex, sizeof(unhex)) == 0U, "odd hex length must fail");
}

static void test_rdp_simplification(void) {
    /* Adaptive epsilon check */
    float eps1x = k93_ink_adaptive_epsilon(768.0f, 1.0f);
    float eps8x = k93_ink_adaptive_epsilon(768.0f, 8.0f);
    CHECK(eps1x > 0.0005f && eps1x < 0.0015f, "1x adaptive epsilon out of range");
    CHECK(eps8x >= 0.0001f && eps8x < eps1x, "8x adaptive epsilon must be finer than 1x");

    /* 1. Smooth realistic touch stream (240 samples along handwriting sine wave) */
    K93InkPoint raw[240];
    for (size_t i = 0; i < 240; i++) {
        float t = (float)i / 239.0f;
        raw[i].x = 0.08f + 0.84f * t;
        raw[i].y = 0.50f + 0.16f * sinf(t * 2.0f * 3.14159265f) + 0.03f * cosf(t * 6.0f * 3.14159265f);
    }

    K93InkPoint simp[240];
    size_t sn = k93_ink_rdp_simplify(raw, 240, eps1x, simp, 240);
    float reduction = 1.0f - ((float)sn / 240.0f);
    float max_err = polyline_max_error(raw, 240, simp, sn);
    CHECK(sn >= 4U && sn < 240U, "RDP must simplify smooth wave");
    CHECK(reduction >= 0.60f && reduction <= 0.92f, "RDP reduction expected >= 60% on smooth touch stream");
    CHECK(max_err < 0.0015f, "RDP curve error must stay < 0.0015 normalized");
    CHECK(fabsf(simp[0].x - raw[0].x) < 1e-6f && fabsf(simp[0].y - raw[0].y) < 1e-6f, "start endpoint preserved");
    CHECK(fabsf(simp[sn - 1].x - raw[239].x) < 1e-6f && fabsf(simp[sn - 1].y - raw[239].y) < 1e-6f, "end endpoint preserved");

    /* 2. Straight collinear 200-point stroke -> exactly 2 endpoints */
    K93InkPoint line[200];
    for (size_t i = 0; i < 200; i++) {
        float t = (float)i / 199.0f;
        line[i].x = 0.1f + 0.8f * t;
        line[i].y = 0.2f + 0.6f * t;
    }
    size_t lsn = k93_ink_rdp_simplify(line, 200, eps1x, simp, 240);
    CHECK(lsn == 2U, "collinear points must simplify to 2 endpoints");

    /* 3. Closed loop circle (first == last): MUST NOT collapse to 2 points! */
    K93InkPoint circle[180];
    for (size_t i = 0; i < 180; i++) {
        float ang = ((float)i / 179.0f) * 2.0f * 3.14159265f;
        circle[i].x = 0.5f + 0.2f * cosf(ang);
        circle[i].y = 0.5f + 0.2f * sinf(ang);
    }
    circle[179] = circle[0]; /* exact closed loop */
    size_t csn = k93_ink_rdp_simplify(circle, 180, eps1x, simp, 240);
    float c_err = polyline_max_error(circle, 180, simp, csn);
    float c_red = 1.0f - ((float)csn / 180.0f);
    CHECK(csn >= 12U, "closed loop must not collapse");
    CHECK(c_red >= 0.60f, "closed loop reduction must be >= 60%");
    CHECK(c_err < 0.0015f, "closed loop fidelity must be < 0.0015");

    /* 4. Edge cases */
    K93InkPoint one = { 0.42f, 0.73f };
    CHECK(k93_ink_rdp_simplify(&one, 1, eps1x, simp, 10) == 1U, "single point RDP");
    CHECK(k93_ink_rdp_simplify(NULL, 10, eps1x, simp, 10) == 0U, "NULL input RDP");
}

static void test_bbox_and_eraser_hit_test(void) {
    K93InkPoint stroke[3] = {
        { 0.20f, 0.30f },
        { 0.50f, 0.30f },
        { 0.50f, 0.70f }
    };
    K93InkBBox bbox;
    CHECK(k93_ink_compute_bbox(stroke, 3, &bbox) == 1, "compute bbox failed");
    CHECK(fabsf(bbox.min_x - 0.20f) < 1e-6f && fabsf(bbox.max_x - 0.50f) < 1e-6f, "bbox x bounds");
    CHECK(fabsf(bbox.min_y - 0.30f) < 1e-6f && fabsf(bbox.max_y - 0.70f) < 1e-6f, "bbox y bounds");

    /* Direct crossing diagonal eraser swipe across horizontal segment (endpoints far from stroke) */
    K93InkPoint ea = { 0.35f, 0.10f };
    K93InkPoint eb = { 0.35f, 0.50f };
    CHECK(k93_ink_hit_test_segment(stroke, 3, &bbox, ea, eb, 0.005f) == 1,
          "crossing eraser segment must hit stroke");

    /* Near hit within radius */
    K93InkPoint near_a = { 0.30f, 0.312f };
    K93InkPoint near_b = { 0.40f, 0.312f };
    CHECK(k93_ink_hit_test_segment(stroke, 3, &bbox, near_a, near_b, 0.015f) == 1,
          "within hit radius must hit");
    CHECK(k93_ink_hit_test_segment(stroke, 3, &bbox, near_a, near_b, 0.005f) == 0,
          "outside hit radius must miss");

    /* Fast AABB cull miss */
    K93InkPoint far_a = { 0.80f, 0.80f };
    K93InkPoint far_b = { 0.95f, 0.95f };
    CHECK(k93_ink_hit_test_segment(stroke, 3, &bbox, far_a, far_b, 0.02f) == 0,
          "distant eraser segment must be AABB-culled");

    /* Point hit test */
    K93InkPoint pt_hit = { 0.505f, 0.50f };
    K93InkPoint pt_miss = { 0.30f, 0.60f };
    CHECK(k93_ink_hit_test_point(stroke, 3, &bbox, pt_hit, 0.01f) == 1, "point near vertical segment hits");
    CHECK(k93_ink_hit_test_point(stroke, 3, &bbox, pt_miss, 0.01f) == 0, "point inside L interior misses");

    /* Single-point dot stroke */
    K93InkPoint dot = { 0.60f, 0.40f };
    K93InkBBox dot_box;
    CHECK(k93_ink_compute_bbox(&dot, 1, &dot_box) == 1, "dot bbox");
    CHECK(k93_ink_hit_test_segment(&dot, 1, &dot_box, (K93InkPoint){0.55f, 0.40f}, (K93InkPoint){0.65f, 0.40f}, 0.01f) == 1,
          "segment crossing dot must hit");
    CHECK(k93_ink_hit_test_segment(&dot, 1, &dot_box, (K93InkPoint){0.55f, 0.45f}, (K93InkPoint){0.65f, 0.45f}, 0.01f) == 0,
          "segment away from dot must miss");
}

static K93InkStrokeData make_test_stroke(int64_t id, int32_t page, uint8_t *blob_buf, size_t blob_cap) {
    K93InkPoint pts[2] = { { 0.1f, 0.2f }, { 0.8f, 0.7f } };
    size_t blen = k93_ink_encode_blob(pts, 2, blob_buf, blob_cap);
    K93InkStrokeData s;
    memset(&s, 0, sizeof(s));
    s.id = id;
    s.book_id = 42;
    s.page_index = page;
    s.tool = K93InkToolPen;
    s.color_argb = 0xFFC62828U;
    s.width_norm = 0.0042f;
    k93_ink_compute_bbox(pts, 2, &s.bbox);
    s.blob = blob_buf;
    s.blob_len = blen;
    s.created_at = 1780000000.0 + (double)id;
    s.updated_at = s.created_at;
    return s;
}

static void test_undo_redo_stack(void) {
    K93InkUndoStack st;
    k93_ink_undo_init(&st);
    CHECK(!k93_ink_undo_can_undo(&st) && !k93_ink_undo_can_redo(&st), "initial undo stack empty");

    uint8_t blob_buf[64];
    K93InkStrokeData s1 = make_test_stroke(1, 0, blob_buf, sizeof(blob_buf));
    K93InkStrokeData s2 = make_test_stroke(2, 0, blob_buf, sizeof(blob_buf));
    K93InkStrokeData s3 = make_test_stroke(3, 0, blob_buf, sizeof(blob_buf));

    CHECK(k93_ink_undo_push_add(&st, &s1) == 1, "push add s1");
    CHECK(k93_ink_undo_push_add(&st, &s2) == 1, "push add s2");
    CHECK(k93_ink_undo_push_delete(&st, &s1) == 1, "push delete s1");
    CHECK(k93_ink_undo_count(&st) == 3U && k93_ink_undo_cursor(&st) == 3U, "count/cursor == 3");

    K93InkUndoCommand *cmd = k93_ink_undo_step_undo(&st);
    CHECK(cmd != NULL && cmd->type == K93InkUndoCmdDeleteStroke && cmd->strokes[0].id == 1, "undo delete s1");
    CHECK(k93_ink_undo_can_redo(&st) == 1, "can redo after undo");

    cmd = k93_ink_undo_step_redo(&st);
    CHECK(cmd != NULL && cmd->type == K93InkUndoCmdDeleteStroke && cmd->strokes[0].id == 1, "redo delete s1");
    CHECK(!k93_ink_undo_can_redo(&st), "no redo at head");

    /* Undo once, then push ClearPage -> redo tail must be discarded */
    cmd = k93_ink_undo_step_undo(&st);
    CHECK(cmd != NULL && cmd->type == K93InkUndoCmdDeleteStroke, "undo again");

    K93InkStrokeData page_batch[2] = { s2, s3 };
    CHECK(k93_ink_undo_push_clear_page(&st, 42, 0, page_batch, 0) == 0, "empty clear page rejected");
    CHECK(k93_ink_undo_push_clear_page(&st, 42, 0, page_batch, 2) == 1, "push clear page");
    CHECK(k93_ink_undo_count(&st) == 3U && k93_ink_undo_cursor(&st) == 3U, "redo tail replaced by clear page");
    CHECK(!k93_ink_undo_can_redo(&st), "cannot redo right after push");

    cmd = k93_ink_undo_step_undo(&st);
    CHECK(cmd != NULL && cmd->type == K93InkUndoCmdClearPage && cmd->stroke_count == 2U, "undo clear page");
    CHECK(cmd->strokes[0].id == 2 && cmd->strokes[1].id == 3, "clear page preserved both strokes");

    /* Bounded 25-step eviction test: push 35 strokes */
    k93_ink_undo_clear(&st);
    for (int64_t id = 1; id <= 35; id++) {
        K93InkStrokeData sx = make_test_stroke(id, 0, blob_buf, sizeof(blob_buf));
        CHECK(k93_ink_undo_push_add(&st, &sx) == 1, "push in 35-step loop");
    }
    CHECK(k93_ink_undo_count(&st) == K93_INK_UNDO_CAPACITY, "stack strictly capped at 25");
    CHECK(k93_ink_undo_cursor(&st) == K93_INK_UNDO_CAPACITY, "cursor at 25");

    int64_t expected_id = 35;
    size_t undone = 0;
    while ((cmd = k93_ink_undo_step_undo(&st)) != NULL) {
        CHECK(cmd->strokes[0].id == expected_id, "LIFO undo order after 25-step eviction");
        expected_id--;
        undone++;
    }
    CHECK(undone == K93_INK_UNDO_CAPACITY && expected_id == 10, "oldest 10 commands evicted cleanly");

    k93_ink_undo_free(&st);
    CHECK(k93_ink_undo_count(&st) == 0U && k93_ink_undo_cursor(&st) == 0U, "undo free resets state");
}

static void test_color_and_json_helpers(void) {
    char hex[10];
    k93_ink_argb_to_hex(0xFF1565C0U, hex);
    CHECK(strcmp(hex, "#1565C0") == 0, "opaque argb -> #RRGGBB");
    k93_ink_argb_to_hex(0x52E08A00U, hex);
    CHECK(strcmp(hex, "#52E08A00") == 0, "translucent argb -> #AARRGGBB");

    uint32_t parsed = 0;
    CHECK(k93_ink_hex_to_argb("#1565c0", &parsed) == 1 && parsed == 0xFF1565C0U, "parse #RRGGBB");
    CHECK(k93_ink_hex_to_argb("52E08A00", &parsed) == 1 && parsed == 0x52E08A00U, "parse AARRGGBB");
    CHECK(k93_ink_hex_to_argb("#XYZ", &parsed) == 0, "reject invalid hex");

    uint8_t blob_buf[64];
    K93InkStrokeData s = make_test_stroke(77, 3, blob_buf, sizeof(blob_buf));
    char jbuf[1024];
    size_t jlen = k93_ink_stroke_to_json(&s, jbuf, sizeof(jbuf));
    CHECK(jlen > 40U, "stroke to json length");
    CHECK(strstr(jbuf, "\"id\":77") != NULL, "json contains id");
    CHECK(strstr(jbuf, "\"page_index\":3") != NULL, "json contains page_index");
    CHECK(strstr(jbuf, "\"color_hex\":\"#C62828\"") != NULL, "json contains color_hex");
    CHECK(strstr(jbuf, "\"points\":[[") != NULL, "json contains points array");

    size_t alen = 0;
    char *alloc_json = k93_ink_stroke_to_json_alloc(&s, &alen);
    CHECK(alloc_json != NULL && alen == jlen && strcmp(alloc_json, jbuf) == 0, "alloc json matches fixed buf");
    free(alloc_json);
}

int main(void) {
    test_quantization_and_blob_codec();
    test_rdp_simplification();
    test_bbox_and_eraser_hit_test();
    test_undo_redo_stack();
    test_color_and_json_helpers();

    printf("PASS: test_ink_core (K93INK01 BLOB codec + bounds, adaptive RDP >=60%% & <0.0015 err, AABB segment eraser, 25-step undo/redo, JSON)\n");
    return 0;
}

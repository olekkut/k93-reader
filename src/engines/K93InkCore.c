#include "K93InkCore.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* =========================================================================
 * Internal Helpers
 * ========================================================================= */

static float k93_ink_clamp01(float v) {
    /* !(v >= 0.0f) safely catches both NaN and negative values */
    if (!(v >= 0.0f)) {
        return 0.0f;
    }
    if (v > 1.0f) {
        return 1.0f;
    }
    return v;
}

static K93InkPoint k93_ink_clamp_point(K93InkPoint p) {
    K93InkPoint out;
    out.x = k93_ink_clamp01(p.x);
    out.y = k93_ink_clamp01(p.y);
    return out;
}

static void k93_write_u16_le(uint8_t *dst, uint16_t v) {
    dst[0] = (uint8_t)(v & 0xFFU);
    dst[1] = (uint8_t)((v >> 8) & 0xFFU);
}

static uint16_t k93_read_u16_le(const uint8_t *src) {
    return (uint16_t)((uint16_t)src[0] | ((uint16_t)src[1] << 8));
}

static void k93_write_u32_le(uint8_t *dst, uint32_t v) {
    dst[0] = (uint8_t)(v & 0xFFU);
    dst[1] = (uint8_t)((v >> 8) & 0xFFU);
    dst[2] = (uint8_t)((v >> 16) & 0xFFU);
    dst[3] = (uint8_t)((v >> 24) & 0xFFU);
}

static uint32_t k93_read_u32_le(const uint8_t *src) {
    return ((uint32_t)src[0]) |
           ((uint32_t)src[1] << 8) |
           ((uint32_t)src[2] << 16) |
           ((uint32_t)src[3] << 24);
}

static int k93_hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    return -1;
}

/* =========================================================================
 * Compact Binary BLOB Codec (K93INK01)
 * ========================================================================= */

uint16_t k93_ink_quantize_coord(float norm_val) {
    float c = k93_ink_clamp01(norm_val);
    float scaled = c * 65535.0f + 0.5f;
    if (scaled <= 0.0f) return 0U;
    if (scaled >= 65535.0f) return 65535U;
    return (uint16_t)scaled;
}

float k93_ink_dequantize_coord(uint16_t quantized) {
    return (float)quantized / 65535.0f;
}

size_t k93_ink_blob_size_for_points(size_t point_count) {
    if (point_count == 0U || point_count > K93_INK_MAX_POINTS) {
        return 0U;
    }
    return K93_INK_BLOB_HEADER_SIZE + point_count * 4U;
}

size_t k93_ink_encode_blob(const K93InkPoint *points,
                           size_t count,
                           uint8_t *out_buf,
                           size_t out_cap) {
    if (points == NULL || out_buf == NULL) {
        return 0U;
    }
    size_t needed = k93_ink_blob_size_for_points(count);
    if (needed == 0U || out_cap < needed) {
        return 0U;
    }

    memcpy(out_buf, K93_INK_BLOB_MAGIC, K93_INK_BLOB_MAGIC_LEN);
    k93_write_u32_le(out_buf + K93_INK_BLOB_MAGIC_LEN, (uint32_t)count);

    uint8_t *p = out_buf + K93_INK_BLOB_HEADER_SIZE;
    for (size_t i = 0U; i < count; i++) {
        uint16_t qx = k93_ink_quantize_coord(points[i].x);
        uint16_t qy = k93_ink_quantize_coord(points[i].y);
        k93_write_u16_le(p, qx);
        k93_write_u16_le(p + 2U, qy);
        p += 4U;
    }
    return needed;
}

int k93_ink_blob_point_count(const uint8_t *blob,
                             size_t blob_len,
                             size_t *out_count) {
    if (out_count != NULL) {
        *out_count = 0U;
    }
    if (blob == NULL || out_count == NULL) {
        return -1;
    }
    if (blob_len < K93_INK_BLOB_HEADER_SIZE) {
        return -2;
    }
    if (memcmp(blob, K93_INK_BLOB_MAGIC, K93_INK_BLOB_MAGIC_LEN) != 0) {
        return -3;
    }
    uint32_t count = k93_read_u32_le(blob + K93_INK_BLOB_MAGIC_LEN);
    if (count == 0U || count > K93_INK_MAX_POINTS) {
        return -4;
    }
    size_t expected_len = K93_INK_BLOB_HEADER_SIZE + (size_t)count * 4U;
    if (blob_len != expected_len) {
        return -5;
    }
    *out_count = (size_t)count;
    return 0;
}

size_t k93_ink_decode_blob(const uint8_t *blob,
                           size_t blob_len,
                           K93InkPoint *out_points,
                           size_t out_cap) {
    if (out_points == NULL) {
        return 0U;
    }
    size_t count = 0U;
    if (k93_ink_blob_point_count(blob, blob_len, &count) != 0) {
        return 0U;
    }
    if (out_cap < count) {
        return 0U;
    }

    const uint8_t *p = blob + K93_INK_BLOB_HEADER_SIZE;
    for (size_t i = 0U; i < count; i++) {
        uint16_t qx = k93_read_u16_le(p);
        uint16_t qy = k93_read_u16_le(p + 2U);
        out_points[i].x = k93_ink_dequantize_coord(qx);
        out_points[i].y = k93_ink_dequantize_coord(qy);
        p += 4U;
    }
    return count;
}

size_t k93_ink_blob_to_hex(const uint8_t *blob,
                           size_t blob_len,
                           char *out_hex,
                           size_t out_cap) {
    static const char kHexDigits[] = "0123456789abcdef";
    if (out_hex == NULL || out_cap == 0U) {
        return 0U;
    }
    out_hex[0] = '\0';
    if (blob == NULL || blob_len == 0U) {
        return 0U;
    }
    if (blob_len > (SIZE_MAX - 1U) / 2U) {
        return 0U;
    }
    size_t needed = blob_len * 2U;
    if (out_cap <= needed) {
        return 0U;
    }
    for (size_t i = 0U; i < blob_len; i++) {
        uint8_t b = blob[i];
        out_hex[i * 2U] = kHexDigits[(b >> 4) & 0x0FU];
        out_hex[i * 2U + 1U] = kHexDigits[b & 0x0FU];
    }
    out_hex[needed] = '\0';
    return needed;
}

size_t k93_ink_hex_to_blob(const char *hex,
                           uint8_t *out_blob,
                           size_t out_cap) {
    if (hex == NULL || out_blob == NULL) {
        return 0U;
    }
    size_t hex_len = strlen(hex);
    if (hex_len == 0U || (hex_len & 1U) != 0U) {
        return 0U;
    }
    size_t byte_len = hex_len / 2U;
    if (out_cap < byte_len) {
        return 0U;
    }
    for (size_t i = 0U; i < byte_len; i++) {
        int hi = k93_hex_nibble(hex[i * 2U]);
        int lo = k93_hex_nibble(hex[i * 2U + 1U]);
        if (hi < 0 || lo < 0) {
            return 0U;
        }
        out_blob[i] = (uint8_t)((hi << 4) | lo);
    }
    return byte_len;
}

/* =========================================================================
 * Geometry, Adaptive RDP Simplification & Segment Eraser Hit-Testing
 * ========================================================================= */

float k93_ink_adaptive_epsilon(float page_base_width, float zoom_scale) {
    float bw = (page_base_width >= 16.0f && page_base_width <= 65536.0f) ? page_base_width : 768.0f;
    float zs = (zoom_scale >= 0.25f && zoom_scale <= 32.0f) ? zoom_scale : 1.0f;
    float eps = 0.65f / (bw * zs);
    if (eps < 0.0001f) {
        eps = 0.0001f;
    } else if (eps > 0.0014f) {
        eps = 0.0014f;
    }
    return eps;
}

float k93_ink_dist_sq_point_to_segment(K93InkPoint p, K93InkPoint a, K93InkPoint b) {
    float dx = b.x - a.x;
    float dy = b.y - a.y;
    float len2 = dx * dx + dy * dy;
    float t = 0.0f;
    if (len2 > 1e-12f) {
        t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2;
        if (t < 0.0f) {
            t = 0.0f;
        } else if (t > 1.0f) {
            t = 1.0f;
        }
    }
    float cx = a.x + t * dx - p.x;
    float cy = a.y + t * dy - p.y;
    return cx * cx + cy * cy;
}

static double k93_orient2d(K93InkPoint a, K93InkPoint b, K93InkPoint c) {
    return ((double)b.x - (double)a.x) * ((double)c.y - (double)a.y) -
           ((double)b.y - (double)a.y) * ((double)c.x - (double)a.x);
}

static int k93_point_on_segment_collinear(K93InkPoint p, K93InkPoint a, K93InkPoint b) {
    double min_x = (a.x < b.x) ? (double)a.x : (double)b.x;
    double max_x = (a.x > b.x) ? (double)a.x : (double)b.x;
    double min_y = (a.y < b.y) ? (double)a.y : (double)b.y;
    double max_y = (a.y > b.y) ? (double)a.y : (double)b.y;
    const double tol = 1e-9;
    return ((double)p.x >= min_x - tol && (double)p.x <= max_x + tol &&
            (double)p.y >= min_y - tol && (double)p.y <= max_y + tol) ? 1 : 0;
}

static int k93_segments_intersect(K93InkPoint a0, K93InkPoint a1,
                                  K93InkPoint b0, K93InkPoint b1) {
    double o1 = k93_orient2d(a0, a1, b0);
    double o2 = k93_orient2d(a0, a1, b1);
    double o3 = k93_orient2d(b0, b1, a0);
    double o4 = k93_orient2d(b0, b1, a1);
    const double eps = 1e-12;

    if (((o1 > eps && o2 < -eps) || (o1 < -eps && o2 > eps)) &&
        ((o3 > eps && o4 < -eps) || (o3 < -eps && o4 > eps))) {
        return 1;
    }
    if (fabs(o1) <= eps && k93_point_on_segment_collinear(b0, a0, a1)) return 1;
    if (fabs(o2) <= eps && k93_point_on_segment_collinear(b1, a0, a1)) return 1;
    if (fabs(o3) <= eps && k93_point_on_segment_collinear(a0, b0, b1)) return 1;
    if (fabs(o4) <= eps && k93_point_on_segment_collinear(a1, b0, b1)) return 1;
    return 0;
}

float k93_ink_dist_sq_segment_to_segment(K93InkPoint a0,
                                         K93InkPoint a1,
                                         K93InkPoint b0,
                                         K93InkPoint b1) {
    if (k93_segments_intersect(a0, a1, b0, b1)) {
        return 0.0f;
    }
    float d0 = k93_ink_dist_sq_point_to_segment(a0, b0, b1);
    float d1 = k93_ink_dist_sq_point_to_segment(a1, b0, b1);
    float d2 = k93_ink_dist_sq_point_to_segment(b0, a0, a1);
    float d3 = k93_ink_dist_sq_point_to_segment(b1, a0, a1);
    float m01 = (d0 < d1) ? d0 : d1;
    float m23 = (d2 < d3) ? d2 : d3;
    return (m01 < m23) ? m01 : m23;
}

size_t k93_ink_rdp_simplify(const K93InkPoint *in_points,
                            size_t in_count,
                            float epsilon,
                            K93InkPoint *out_points,
                            size_t out_cap) {
    if (in_points == NULL || out_points == NULL || in_count == 0U || out_cap == 0U) {
        return 0U;
    }
    size_t n = (in_count > K93_INK_MAX_POINTS) ? K93_INK_MAX_POINTS : in_count;
    if (n == 1U) {
        out_points[0] = k93_ink_clamp_point(in_points[0]);
        return 1U;
    }
    if (n == 2U) {
        if (out_cap < 2U) {
            return 0U;
        }
        out_points[0] = k93_ink_clamp_point(in_points[0]);
        out_points[1] = k93_ink_clamp_point(in_points[1]);
        return 2U;
    }

    float safe_eps = (epsilon >= 0.0f) ? epsilon : 0.0f;
    float eps2 = safe_eps * safe_eps;

    uint8_t *keep = (uint8_t *)calloc(n, sizeof(uint8_t));
    size_t stack_cap = n * 2U;
    size_t *stack = (size_t *)malloc(stack_cap * sizeof(size_t));
    if (keep == NULL || stack == NULL) {
        free(keep);
        free(stack);
        /* Allocation fallback: preserve endpoints safely */
        if (out_cap >= 2U) {
            out_points[0] = k93_ink_clamp_point(in_points[0]);
            out_points[1] = k93_ink_clamp_point(in_points[n - 1U]);
            return 2U;
        }
        return 0U;
    }

    keep[0] = 1U;
    keep[n - 1U] = 1U;

    size_t top = 0U;
    stack[top++] = 0U;
    stack[top++] = n - 1U;

    while (top >= 2U) {
        size_t end = stack[--top];
        size_t start = stack[--top];
        if (end <= start + 1U) {
            continue;
        }

        K93InkPoint a = k93_ink_clamp_point(in_points[start]);
        K93InkPoint b = k93_ink_clamp_point(in_points[end]);
        float max_d2 = -1.0f;
        size_t best_idx = start;

        for (size_t i = start + 1U; i < end; i++) {
            K93InkPoint p = k93_ink_clamp_point(in_points[i]);
            float d2 = k93_ink_dist_sq_point_to_segment(p, a, b);
            if (d2 > max_d2) {
                max_d2 = d2;
                best_idx = i;
            }
        }

        if (max_d2 > eps2 && best_idx > start && best_idx < end) {
            keep[best_idx] = 1U;
            if (top + 4U <= stack_cap) {
                stack[top++] = best_idx;
                stack[top++] = end;
                stack[top++] = start;
                stack[top++] = best_idx;
            }
        }
    }

    size_t written = 0U;
    for (size_t i = 0U; i < n; i++) {
        if (keep[i]) {
            if (written < out_cap) {
                out_points[written++] = k93_ink_clamp_point(in_points[i]);
            } else if (out_cap >= 2U) {
                /* Always preserve the final endpoint if capacity saturated */
                out_points[out_cap - 1U] = k93_ink_clamp_point(in_points[n - 1U]);
                break;
            } else {
                break;
            }
        }
    }

    free(keep);
    free(stack);
    return written;
}

int k93_ink_compute_bbox(const K93InkPoint *points,
                         size_t count,
                         K93InkBBox *out_bbox) {
    if (out_bbox == NULL) {
        return 0;
    }
    memset(out_bbox, 0, sizeof(*out_bbox));
    if (points == NULL || count == 0U) {
        return 0;
    }

    K93InkPoint p0 = k93_ink_clamp_point(points[0]);
    float min_x = p0.x, max_x = p0.x;
    float min_y = p0.y, max_y = p0.y;

    for (size_t i = 1U; i < count; i++) {
        K93InkPoint p = k93_ink_clamp_point(points[i]);
        if (p.x < min_x) min_x = p.x;
        if (p.x > max_x) max_x = p.x;
        if (p.y < min_y) min_y = p.y;
        if (p.y > max_y) max_y = p.y;
    }

    out_bbox->min_x = min_x;
    out_bbox->min_y = min_y;
    out_bbox->max_x = max_x;
    out_bbox->max_y = max_y;
    return 1;
}

int k93_ink_bbox_intersects(K93InkBBox a, K93InkBBox b, float pad) {
    float p = (pad >= 0.0f) ? pad : 0.0f;
    if (a.max_x + p < b.min_x) return 0;
    if (b.max_x + p < a.min_x) return 0;
    if (a.max_y + p < b.min_y) return 0;
    if (b.max_y + p < a.min_y) return 0;
    return 1;
}

int k93_ink_hit_test_segment(const K93InkPoint *stroke_points,
                             size_t stroke_count,
                             const K93InkBBox *stroke_bbox,
                             K93InkPoint eraser_a,
                             K93InkPoint eraser_b,
                             float hit_radius_norm) {
    if (stroke_points == NULL || stroke_count == 0U) {
        return 0;
    }
    float r = (hit_radius_norm >= 0.0f) ? hit_radius_norm : 0.0f;
    float r2 = r * r;

    K93InkBBox eraser_box;
    eraser_box.min_x = (eraser_a.x < eraser_b.x) ? eraser_a.x : eraser_b.x;
    eraser_box.max_x = (eraser_a.x > eraser_b.x) ? eraser_a.x : eraser_b.x;
    eraser_box.min_y = (eraser_a.y < eraser_b.y) ? eraser_a.y : eraser_b.y;
    eraser_box.max_y = (eraser_a.y > eraser_b.y) ? eraser_a.y : eraser_b.y;

    if (stroke_bbox != NULL) {
        if (!k93_ink_bbox_intersects(*stroke_bbox, eraser_box, r)) {
            return 0;
        }
    }

    if (stroke_count == 1U) {
        float d2 = k93_ink_dist_sq_point_to_segment(stroke_points[0], eraser_a, eraser_b);
        return (d2 <= r2) ? 1 : 0;
    }

    for (size_t i = 0U; i + 1U < stroke_count; i++) {
        K93InkPoint s0 = stroke_points[i];
        K93InkPoint s1 = stroke_points[i + 1U];
        K93InkBBox seg_box;
        seg_box.min_x = (s0.x < s1.x) ? s0.x : s1.x;
        seg_box.max_x = (s0.x > s1.x) ? s0.x : s1.x;
        seg_box.min_y = (s0.y < s1.y) ? s0.y : s1.y;
        seg_box.max_y = (s0.y > s1.y) ? s0.y : s1.y;
        if (!k93_ink_bbox_intersects(seg_box, eraser_box, r)) {
            continue;
        }
        float d2 = k93_ink_dist_sq_segment_to_segment(s0, s1, eraser_a, eraser_b);
        if (d2 <= r2) {
            return 1;
        }
    }
    return 0;
}

int k93_ink_hit_test_point(const K93InkPoint *stroke_points,
                           size_t stroke_count,
                           const K93InkBBox *stroke_bbox,
                           K93InkPoint pt,
                           float hit_radius_norm) {
    return k93_ink_hit_test_segment(stroke_points, stroke_count, stroke_bbox, pt, pt, hit_radius_norm);
}

/* =========================================================================
 * Bounded 25-Step Undo/Redo Command Stack
 * ========================================================================= */

void k93_ink_stroke_free_members(K93InkStrokeData *stroke) {
    if (stroke == NULL) {
        return;
    }
    free(stroke->blob);
    stroke->blob = NULL;
    stroke->blob_len = 0U;
}

static int k93_ink_stroke_deep_copy(const K93InkStrokeData *src, K93InkStrokeData *dst) {
    if (src == NULL || dst == NULL) {
        return 0;
    }
    *dst = *src;
    dst->blob = NULL;
    dst->blob_len = 0U;
    if (src->blob != NULL && src->blob_len > 0U) {
        dst->blob = (uint8_t *)malloc(src->blob_len);
        if (dst->blob == NULL) {
            return 0;
        }
        memcpy(dst->blob, src->blob, src->blob_len);
        dst->blob_len = src->blob_len;
    }
    return 1;
}

static void k93_ink_undo_command_free(K93InkUndoCommand *cmd) {
    if (cmd == NULL) {
        return;
    }
    if (cmd->strokes != NULL) {
        for (size_t i = 0U; i < cmd->stroke_count; i++) {
            k93_ink_stroke_free_members(&cmd->strokes[i]);
        }
        free(cmd->strokes);
        cmd->strokes = NULL;
    }
    cmd->stroke_count = 0U;
}

void k93_ink_undo_init(K93InkUndoStack *stack) {
    if (stack == NULL) {
        return;
    }
    memset(stack, 0, sizeof(*stack));
}

void k93_ink_undo_free(K93InkUndoStack *stack) {
    k93_ink_undo_clear(stack);
}

void k93_ink_undo_clear(K93InkUndoStack *stack) {
    if (stack == NULL) {
        return;
    }
    for (size_t i = 0U; i < stack->count && i < K93_INK_UNDO_CAPACITY; i++) {
        k93_ink_undo_command_free(&stack->commands[i]);
    }
    stack->count = 0U;
    stack->cursor = 0U;
}

int k93_ink_undo_can_undo(const K93InkUndoStack *stack) {
    return (stack != NULL && stack->cursor > 0U) ? 1 : 0;
}

int k93_ink_undo_can_redo(const K93InkUndoStack *stack) {
    return (stack != NULL && stack->cursor < stack->count) ? 1 : 0;
}

size_t k93_ink_undo_count(const K93InkUndoStack *stack) {
    return (stack != NULL) ? stack->count : 0U;
}

size_t k93_ink_undo_cursor(const K93InkUndoStack *stack) {
    return (stack != NULL) ? stack->cursor : 0U;
}

static int k93_ink_undo_push_internal(K93InkUndoStack *stack,
                                      K93InkUndoCmdType type,
                                      int64_t book_id,
                                      int32_t page_index,
                                      const K93InkStrokeData *strokes,
                                      size_t stroke_count) {
    if (stack == NULL || strokes == NULL || stroke_count == 0U) {
        return 0;
    }

    K93InkUndoCommand cmd;
    memset(&cmd, 0, sizeof(cmd));
    cmd.type = type;
    cmd.book_id = book_id;
    cmd.page_index = page_index;
    cmd.strokes = (K93InkStrokeData *)calloc(stroke_count, sizeof(K93InkStrokeData));
    if (cmd.strokes == NULL) {
        return 0;
    }
    cmd.stroke_count = stroke_count;

    for (size_t i = 0U; i < stroke_count; i++) {
        if (!k93_ink_stroke_deep_copy(&strokes[i], &cmd.strokes[i])) {
            k93_ink_undo_command_free(&cmd);
            return 0;
        }
    }

    /* Discard any redo tail beyond cursor before pushing the new command. */
    for (size_t i = stack->cursor; i < stack->count && i < K93_INK_UNDO_CAPACITY; i++) {
        k93_ink_undo_command_free(&stack->commands[i]);
    }
    stack->count = stack->cursor;

    /* Bounded 25-step capacity: evict oldest command if full. */
    if (stack->count >= K93_INK_UNDO_CAPACITY) {
        k93_ink_undo_command_free(&stack->commands[0]);
        memmove(&stack->commands[0],
                &stack->commands[1],
                (K93_INK_UNDO_CAPACITY - 1U) * sizeof(K93InkUndoCommand));
        memset(&stack->commands[K93_INK_UNDO_CAPACITY - 1U], 0, sizeof(K93InkUndoCommand));
        stack->count = K93_INK_UNDO_CAPACITY - 1U;
        stack->cursor = stack->count;
    }

    stack->commands[stack->count] = cmd;
    stack->count++;
    stack->cursor = stack->count;
    return 1;
}

int k93_ink_undo_push_add(K93InkUndoStack *stack, const K93InkStrokeData *stroke) {
    if (stroke == NULL) return 0;
    return k93_ink_undo_push_internal(stack,
                                      K93InkUndoCmdAddStroke,
                                      stroke->book_id,
                                      stroke->page_index,
                                      stroke,
                                      1U);
}

int k93_ink_undo_push_delete(K93InkUndoStack *stack, const K93InkStrokeData *stroke) {
    if (stroke == NULL) return 0;
    return k93_ink_undo_push_internal(stack,
                                      K93InkUndoCmdDeleteStroke,
                                      stroke->book_id,
                                      stroke->page_index,
                                      stroke,
                                      1U);
}

int k93_ink_undo_push_clear_page(K93InkUndoStack *stack,
                                 int64_t book_id,
                                 int32_t page_index,
                                 const K93InkStrokeData *strokes,
                                 size_t stroke_count) {
    return k93_ink_undo_push_internal(stack,
                                      K93InkUndoCmdClearPage,
                                      book_id,
                                      page_index,
                                      strokes,
                                      stroke_count);
}

K93InkUndoCommand *k93_ink_undo_step_undo(K93InkUndoStack *stack) {
    if (stack == NULL || stack->cursor == 0U) {
        return NULL;
    }
    stack->cursor--;
    return &stack->commands[stack->cursor];
}

K93InkUndoCommand *k93_ink_undo_step_redo(K93InkUndoStack *stack) {
    if (stack == NULL || stack->cursor >= stack->count) {
        return NULL;
    }
    K93InkUndoCommand *cmd = &stack->commands[stack->cursor];
    stack->cursor++;
    return cmd;
}

/* =========================================================================
 * Portable Color & JSON Serialization Helpers
 * ========================================================================= */

void k93_ink_argb_to_hex(uint32_t color_argb, char out_hex[10]) {
    if (out_hex == NULL) {
        return;
    }
    uint8_t a = (uint8_t)((color_argb >> 24) & 0xFFU);
    uint8_t r = (uint8_t)((color_argb >> 16) & 0xFFU);
    uint8_t g = (uint8_t)((color_argb >> 8) & 0xFFU);
    uint8_t b = (uint8_t)(color_argb & 0xFFU);
    if (a == 0xFFU) {
        snprintf(out_hex, 10U, "#%02X%02X%02X", (unsigned)r, (unsigned)g, (unsigned)b);
    } else {
        snprintf(out_hex, 10U, "#%02X%02X%02X%02X", (unsigned)a, (unsigned)r, (unsigned)g, (unsigned)b);
    }
}

int k93_ink_hex_to_argb(const char *hex, uint32_t *out_argb) {
    if (hex == NULL || out_argb == NULL) {
        return 0;
    }
    const char *p = hex;
    if (*p == '#') {
        p++;
    }
    size_t len = strlen(p);
    if (len != 6U && len != 8U) {
        return 0;
    }
    uint32_t val = 0U;
    for (size_t i = 0U; i < len; i++) {
        int nib = k93_hex_nibble(p[i]);
        if (nib < 0) {
            return 0;
        }
        val = (val << 4) | (uint32_t)nib;
    }
    if (len == 6U) {
        val |= 0xFF000000U;
    }
    *out_argb = val;
    return 1;
}

static double k93_ink_safe_json_num(double v) {
    if (!(v == v) || (v - v) != 0.0 || v < -1e15 || v > 1e15) {
        return 0.0;
    }
    return v;
}

static size_t k93_ink_format_stroke_json_buf(const K93InkStrokeData *stroke,
                                             const K93InkPoint *pts,
                                             size_t pt_count,
                                             char *out_buf,
                                             size_t out_cap) {
    if (out_buf == NULL || out_cap == 0U || stroke == NULL) {
        return 0U;
    }
    char hex[10];
    k93_ink_argb_to_hex(stroke->color_argb, hex);

    int n = snprintf(out_buf, out_cap,
                     "{\"id\":%lld,\"book_id\":%lld,\"page_index\":%d,\"tool\":%d,"
                     "\"color_argb\":%u,\"color_hex\":\"%s\",\"width_norm\":%.6f,"
                     "\"bbox\":{\"min_x\":%.5f,\"min_y\":%.5f,\"max_x\":%.5f,\"max_y\":%.5f},"
                     "\"created_at\":%.3f,\"updated_at\":%.3f,\"points\":[",
                     (long long)stroke->id,
                     (long long)stroke->book_id,
                     (int)stroke->page_index,
                     (int)stroke->tool,
                     (unsigned)stroke->color_argb,
                     hex,
                     k93_ink_safe_json_num((double)stroke->width_norm),
                     k93_ink_safe_json_num((double)stroke->bbox.min_x),
                     k93_ink_safe_json_num((double)stroke->bbox.min_y),
                     k93_ink_safe_json_num((double)stroke->bbox.max_x),
                     k93_ink_safe_json_num((double)stroke->bbox.max_y),
                     k93_ink_safe_json_num(stroke->created_at),
                     k93_ink_safe_json_num(stroke->updated_at));
    if (n < 0 || (size_t)n >= out_cap) {
        out_buf[0] = '\0';
        return 0U;
    }
    size_t pos = (size_t)n;

    for (size_t i = 0U; i < pt_count; i++) {
        int pn = snprintf(out_buf + pos, out_cap - pos,
                          "%s[%.5f,%.5f]",
                          (i > 0U ? "," : ""),
                          k93_ink_safe_json_num((double)pts[i].x),
                          k93_ink_safe_json_num((double)pts[i].y));
        if (pn < 0 || pos + (size_t)pn >= out_cap) {
            out_buf[0] = '\0';
            return 0U;
        }
        pos += (size_t)pn;
    }

    if (pos + 2U >= out_cap) {
        out_buf[0] = '\0';
        return 0U;
    }
    out_buf[pos++] = ']';
    out_buf[pos++] = '}';
    out_buf[pos] = '\0';
    return pos;
}

size_t k93_ink_stroke_to_json(const K93InkStrokeData *stroke,
                              char *out_buf,
                              size_t out_cap) {
    if (stroke == NULL || out_buf == NULL || out_cap == 0U) {
        return 0U;
    }
    out_buf[0] = '\0';

    size_t pt_count = 0U;
    K93InkPoint *pts = NULL;
    if (stroke->blob != NULL && stroke->blob_len > 0U) {
        if (k93_ink_blob_point_count(stroke->blob, stroke->blob_len, &pt_count) != 0) {
            return 0U;
        }
        pts = (K93InkPoint *)malloc(pt_count * sizeof(K93InkPoint));
        if (pts == NULL) {
            return 0U;
        }
        if (k93_ink_decode_blob(stroke->blob, stroke->blob_len, pts, pt_count) != pt_count) {
            free(pts);
            return 0U;
        }
    }

    size_t len = k93_ink_format_stroke_json_buf(stroke, pts, pt_count, out_buf, out_cap);
    free(pts);
    return len;
}

char *k93_ink_stroke_to_json_alloc(const K93InkStrokeData *stroke, size_t *out_len) {
    if (out_len != NULL) {
        *out_len = 0U;
    }
    if (stroke == NULL) {
        return NULL;
    }
    size_t pt_count = 0U;
    K93InkPoint *pts = NULL;
    if (stroke->blob != NULL && stroke->blob_len > 0U) {
        if (k93_ink_blob_point_count(stroke->blob, stroke->blob_len, &pt_count) != 0) {
            return NULL;
        }
        pts = (K93InkPoint *)malloc(pt_count * sizeof(K93InkPoint));
        if (pts == NULL) {
            return NULL;
        }
        if (k93_ink_decode_blob(stroke->blob, stroke->blob_len, pts, pt_count) != pt_count) {
            free(pts);
            return NULL;
        }
    }

    /* Worst-case per sanitized point "[-1000000000000000.00000,...]," + 512 bytes header headroom */
    if (pt_count > (SIZE_MAX - 512U) / 52U) {
        free(pts);
        return NULL;
    }
    size_t cap = 512U + pt_count * 52U;
    char *buf = (char *)malloc(cap);
    if (buf == NULL) {
        free(pts);
        return NULL;
    }
    size_t len = k93_ink_format_stroke_json_buf(stroke, pts, pt_count, buf, cap);
    free(pts);
    if (len == 0U) {
        free(buf);
        return NULL;
    }
    if (out_len != NULL) {
        *out_len = len;
    }
    return buf;
}

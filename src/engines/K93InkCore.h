#ifndef K93_INK_CORE_H
#define K93_INK_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* =========================================================================
 * K93InkCore: Portable Pure C99 Vector Ink Engine (Zero Apple/UIKit Deps)
 * ========================================================================= */

#define K93_INK_BLOB_MAGIC           "K93INK01"
#define K93_INK_BLOB_MAGIC_LEN       8U
#define K93_INK_BLOB_HEADER_SIZE     12U
#define K93_INK_MAX_POINTS           16384U
#define K93_INK_UNDO_CAPACITY        25U
#define K93_INK_HIGHLIGHTER_OPACITY  0.32f

typedef enum {
    K93InkToolPen         = 0,
    K93InkToolHighlighter = 1,
    K93InkToolEraser      = 2
} K93InkToolType;

typedef struct K93InkPoint {
    float x; /* Normalized page coordinate in [0.0, 1.0] */
    float y; /* Normalized page coordinate in [0.0, 1.0] */
} K93InkPoint;

typedef struct K93InkBBox {
    float min_x;
    float min_y;
    float max_x;
    float max_y;
} K93InkBBox;

typedef struct K93InkStrokeData {
    int64_t id;
    int64_t book_id;
    int32_t page_index;
    int32_t tool;        /* K93InkToolPen (0) or K93InkToolHighlighter (1) */
    uint32_t color_argb; /* Packed 0xAARRGGBB */
    float width_norm;    /* Stroke width / full page width */
    K93InkBBox bbox;
    uint8_t *blob;       /* K93INK01 compact binary BLOB (heap-owned in undo stack) */
    size_t blob_len;
    double created_at;
    double updated_at;
} K93InkStrokeData;

typedef enum {
    K93InkUndoCmdAddStroke    = 0,
    K93InkUndoCmdDeleteStroke = 1,
    K93InkUndoCmdClearPage    = 2
} K93InkUndoCmdType;

typedef struct K93InkUndoCommand {
    K93InkUndoCmdType type;
    int64_t book_id;
    int32_t page_index;
    K93InkStrokeData *strokes; /* Heap-owned array: 1 for Add/Delete, N for ClearPage */
    size_t stroke_count;
} K93InkUndoCommand;

typedef struct K93InkUndoStack {
    K93InkUndoCommand commands[K93_INK_UNDO_CAPACITY];
    size_t count;  /* Valid commands in commands[0..count-1] */
    size_t cursor; /* Applied command count (0..count) */
} K93InkUndoStack;

/* -------------------------------------------------------------------------
 * Compact Binary BLOB Codec (K93INK01, Little-Endian, uint16_t [0..65535])
 * Layout:
 *   [0..7]   ASCII magic "K93INK01"
 *   [8..11]  uint32_t point_count (little-endian, 1..K93_INK_MAX_POINTS)
 *   [12..]   point_count * (uint16_t qx, uint16_t qy) (little-endian)
 * ------------------------------------------------------------------------- */

uint16_t k93_ink_quantize_coord(float norm_val);
float k93_ink_dequantize_coord(uint16_t quantized);

/* Returns exact BLOB byte length for point_count, or 0 if out of range. */
size_t k93_ink_blob_size_for_points(size_t point_count);

/* Encodes points[0..count-1] into out_buf[0..out_cap-1].
 * Returns exact bytes written, or 0 on invalid args or insufficient capacity. */
size_t k93_ink_encode_blob(const K93InkPoint *points,
                           size_t count,
                           uint8_t *out_buf,
                           size_t out_cap);

/* Validates BLOB magic, point count bounds, and exact byte length.
 * Writes point count to *out_count and returns 0 on success, negative error otherwise. */
int k93_ink_blob_point_count(const uint8_t *blob,
                             size_t blob_len,
                             size_t *out_count);

/* Decodes a validated K93INK01 BLOB into out_points[0..out_cap-1].
 * Returns number of decoded points, or 0 on validation/capacity failure. */
size_t k93_ink_decode_blob(const uint8_t *blob,
                           size_t blob_len,
                           K93InkPoint *out_points,
                           size_t out_cap);

/* Hex encoding/decoding helpers for portable text/JSON backup transport. */
size_t k93_ink_blob_to_hex(const uint8_t *blob,
                           size_t blob_len,
                           char *out_hex,
                           size_t out_cap);
size_t k93_ink_hex_to_blob(const char *hex,
                           uint8_t *out_blob,
                           size_t out_cap);

/* -------------------------------------------------------------------------
 * Adaptive Ramer-Douglas-Peucker Simplification & Geometry
 * ------------------------------------------------------------------------- */

/* Computes zoom-adaptive normalized RDP tolerance:
 *   eps = clamp(0.65 / (page_base_width * zoom_scale), 0.0001, 0.0014) */
float k93_ink_adaptive_epsilon(float page_base_width, float zoom_scale);

/* Iterative (non-recursive) RDP polyline simplification keeping error <= epsilon.
 * Returns simplified point count written into out_points[0..out_cap-1], or 0 on error. */
size_t k93_ink_rdp_simplify(const K93InkPoint *in_points,
                            size_t in_count,
                            float epsilon,
                            K93InkPoint *out_points,
                            size_t out_cap);

/* Computes normalized axis-aligned bounding box for points[0..count-1].
 * Returns 1 on success, 0 if points is NULL or count == 0. */
int k93_ink_compute_bbox(const K93InkPoint *points,
                         size_t count,
                         K93InkBBox *out_bbox);

/* Returns 1 if AABB a and b overlap (expanded by pad >= 0.0f), else 0. */
int k93_ink_bbox_intersects(K93InkBBox a, K93InkBBox b, float pad);

/* Squared distance from point p to segment (a, b). */
float k93_ink_dist_sq_point_to_segment(K93InkPoint p, K93InkPoint a, K93InkPoint b);

/* Squared minimum distance between segment (a0, a1) and segment (b0, b1). */
float k93_ink_dist_sq_segment_to_segment(K93InkPoint a0,
                                         K93InkPoint a1,
                                         K93InkPoint b0,
                                         K93InkPoint b1);

/* Fast AABB-culled segment eraser hit-testing against a stroke polyline.
 * Pass stroke_bbox (optional; NULL skips pre-cull). Returns 1 if hit, 0 otherwise. */
int k93_ink_hit_test_segment(const K93InkPoint *stroke_points,
                             size_t stroke_count,
                             const K93InkBBox *stroke_bbox,
                             K93InkPoint eraser_a,
                             K93InkPoint eraser_b,
                             float hit_radius_norm);

/* Convenience point hit-test delegating to k93_ink_hit_test_segment. */
int k93_ink_hit_test_point(const K93InkPoint *stroke_points,
                           size_t stroke_count,
                           const K93InkBBox *stroke_bbox,
                           K93InkPoint pt,
                           float hit_radius_norm);

/* -------------------------------------------------------------------------
 * Bounded 25-Step Undo/Redo Command Stack (AddStroke, DeleteStroke, ClearPage)
 * ------------------------------------------------------------------------- */

void k93_ink_stroke_free_members(K93InkStrokeData *stroke);

void k93_ink_undo_init(K93InkUndoStack *stack);
void k93_ink_undo_free(K93InkUndoStack *stack);
void k93_ink_undo_clear(K93InkUndoStack *stack);

int k93_ink_undo_can_undo(const K93InkUndoStack *stack);
int k93_ink_undo_can_redo(const K93InkUndoStack *stack);
size_t k93_ink_undo_count(const K93InkUndoStack *stack);
size_t k93_ink_undo_cursor(const K93InkUndoStack *stack);

/* Deep-copies stroke(s) and pushes onto stack, discarding any redo tail and
 * evicting the oldest entry if already at K93_INK_UNDO_CAPACITY (25).
 * Returns 1 on success, 0 on invalid arguments or allocation failure. */
int k93_ink_undo_push_add(K93InkUndoStack *stack, const K93InkStrokeData *stroke);
int k93_ink_undo_push_delete(K93InkUndoStack *stack, const K93InkStrokeData *stroke);
int k93_ink_undo_push_clear_page(K93InkUndoStack *stack,
                                 int64_t book_id,
                                 int32_t page_index,
                                 const K93InkStrokeData *strokes,
                                 size_t stroke_count);

/* Steps cursor backward/forward and returns mutable pointer to command for
 * DB/UI application (caller may update stroke->id in-place after DB re-insert).
 * Returns NULL if no undo/redo step is available. */
K93InkUndoCommand *k93_ink_undo_step_undo(K93InkUndoStack *stack);
K93InkUndoCommand *k93_ink_undo_step_redo(K93InkUndoStack *stack);

/* -------------------------------------------------------------------------
 * Portable Color & JSON Serialization Helpers (for Backups / ExportFormatter)
 * ------------------------------------------------------------------------- */

/* Formats ARGB as "#RRGGBB" (when A == 0xFF) or "#AARRGGBB". */
void k93_ink_argb_to_hex(uint32_t color_argb, char out_hex[10]);

/* Parses "#RRGGBB", "RRGGBB", "#AARRGGBB", or "AARRGGBB" into *out_argb.
 * Returns 1 on success, 0 on invalid input. */
int k93_ink_hex_to_argb(const char *hex, uint32_t *out_argb);

/* Serializes a single stroke (with decoded normalized points array) into JSON.
 * Writes NUL-terminated JSON into out_buf[0..out_cap-1] and returns bytes written
 * (excluding NUL), or 0 on error / insufficient capacity. */
size_t k93_ink_stroke_to_json(const K93InkStrokeData *stroke,
                              char *out_buf,
                              size_t out_cap);

/* Heap-allocating variant for arbitrary stroke lengths (caller must free()). */
char *k93_ink_stroke_to_json_alloc(const K93InkStrokeData *stroke,
                                   size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* K93_INK_CORE_H */

#ifndef K93_EXPORT_FORMATTER_H
#define K93_EXPORT_FORMATTER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    const char *book_title;
    const char *book_author;
    const char *book_format;   /* e.g. "EPUB", "PDF", "M4B" (optional) */
    const char *quote;         /* highlight text or audio excerpt */
    const char *note;          /* user note text (optional) */
    const char *location;      /* e.g. "Page 42" or "01:12:34" */
    const char *color;         /* e.g. "#F5E18C" or "Audio" (optional) */
    const char *url;           /* optional source URL */
    double created_at;         /* Unix epoch seconds (UTC), <= 0 if unknown */
    bool is_audio_note;        /* true for audiobook timestamp notes */
} k93_export_entry_t;

/*
 * Vector ink stroke record matching SQLite schema v7 `page_drawings` table,
 * used to include PDF/DjVu freehand sketches inside JSON/backup exports.
 */
typedef struct {
    int64_t id;
    int64_t book_id;
    const char *book_title;     /* optional display title */
    const char *book_file_name; /* optional book filename for portable restore */
    int32_t page_index;
    int32_t tool;               /* 0=pen, 1=highlighter */
    uint32_t color_argb;        /* 0xAARRGGBB */
    double width_norm;          /* normalized page stroke width */
    double bbox_min_x;
    double bbox_min_y;
    double bbox_max_x;
    double bbox_max_y;
    const uint8_t *points_blob; /* K93INK01 binary blob bytes (base64-encoded in JSON) */
    size_t points_blob_len;
    double created_at;          /* Unix epoch seconds (UTC) */
    double updated_at;          /* Unix epoch seconds (UTC) */
} k93_export_drawing_t;

/* Formats Unix epoch seconds (UTC) as ISO "YYYY-MM-DD".
 * Writes "" and returns 0 when epoch_sec <= 0.
 */
size_t k93_export_format_iso_date(double epoch_sec, char out_date[16]);

/* Formats Unix epoch seconds (UTC) as ISO "YYYY-MM-DDTHH:MM:SSZ".
 * Writes "" and returns 0 when epoch_sec <= 0.
 */
size_t k93_export_format_iso_timestamp(double epoch_sec, char out_ts[24]);

/* Pure C99 base64 encode/decode helpers for vector ink points_blob JSON backup round-trip. */
size_t k93_export_base64_encode(const uint8_t *src, size_t src_len, char *dst, size_t dst_cap);
bool k93_export_base64_decode(const char *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len);

/* Sanitizes a book title into a safe ZIP entry filename "<safe_name>.md".
 * Returns length written (excluding NUL), or 0 on invalid arguments.
 */
size_t k93_export_obsidian_filename(const char *book_title,
                                    char *out_buf,
                                    size_t out_cap);

/* Formats a single book's highlights and/or audio timestamp notes into Obsidian Markdown:
 *   - YAML frontmatter strictly on line 1 ("---\n")
 *   - Space-indented YAML (no tabs), properly quoted strings with colons/special chars
 *   - ISO YYYY-MM-DD dates, NO '#' in YAML tags:
 *   - Per-entry "> quote", "- Location:", "- Color:", "- Note:", "- Date:"
 * Caller must free() the returned heap-allocated string.
 */
char *k93_export_format_obsidian_md(const char *book_title,
                                    const char *book_author,
                                    const char *book_format,
                                    double exported_at_epoch,
                                    const k93_export_entry_t *entries,
                                    size_t entry_count,
                                    size_t *out_len);

/* Formats all entries into exact RFC 4180 Readwise CSV:
 *   Header: Highlight,Title,Author,URL,Note,Location,Date\r\n
 *   Proper RFC 4180 quoting/doubled-quote escaping and ISO YYYY-MM-DD dates.
 * Caller must free() the returned heap-allocated string.
 */
char *k93_export_format_readwise_csv(const k93_export_entry_t *entries,
                                     size_t entry_count,
                                     size_t *out_len);

/* Formats page_drawings vector ink records into standalone UTF-8 JSON with base64 points_blob.
 * Caller must free() the returned heap-allocated string.
 */
char *k93_export_format_drawings_json(const k93_export_drawing_t *drawings,
                                      size_t drawing_count,
                                      double exported_at_epoch,
                                      size_t *out_len);

/* Formats an atomic study/backup JSON payload combining highlights/audio notes (`items`)
 * AND vector ink sketches (`page_drawings`, with lossless base64-encoded `points_blob_b64`).
 * Caller must free() the returned heap-allocated string.
 */
char *k93_export_format_study_backup_json(double exported_at_epoch,
                                          const k93_export_entry_t *entries,
                                          size_t entry_count,
                                          const k93_export_drawing_t *drawings,
                                          size_t drawing_count,
                                          size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* K93_EXPORT_FORMATTER_H */

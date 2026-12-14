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

/* Formats Unix epoch seconds (UTC) as ISO "YYYY-MM-DD".
 * Writes "" and returns 0 when epoch_sec <= 0.
 */
size_t k93_export_format_iso_date(double epoch_sec, char out_date[16]);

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

#ifdef __cplusplus
}
#endif

#endif /* K93_EXPORT_FORMATTER_H */

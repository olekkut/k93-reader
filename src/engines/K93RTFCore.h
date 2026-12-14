#ifndef K93_RTF_CORE_H
#define K93_RTF_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_RTF_CHUNK_SIZE      65536
#define K93_RTF_STYLE_NONE      0u
#define K93_RTF_STYLE_BOLD      (1u << 0)
#define K93_RTF_STYLE_ITALIC    (1u << 1)
#define K93_RTF_STYLE_UNDERLINE (1u << 3)

typedef struct {
    uint32_t utf16_location;
    uint32_t utf16_length;
    uint8_t  style_mask;
} k93_rtf_span_t;

typedef struct {
    const char           *utf8_text;
    size_t                utf8_len;
    uint32_t              utf16_len;
    int                   heading_level; /* 0 = paragraph, 1 = H1, 2 = H2, 3 = H3 */
    const k93_rtf_span_t *spans;
    size_t                span_count;
} k93_rtf_paragraph_t;

typedef struct {
    char   title[512];
    char   author[512];
    int    codepage;
    size_t bytes_read;
    size_t paragraphs_emitted;
    size_t skipped_picts;
} k93_rtf_metadata_t;

typedef void (*k93_rtf_paragraph_cb)(const k93_rtf_paragraph_t *para, void *user_data);

typedef struct k93_rtf_parser k93_rtf_parser_t;

k93_rtf_parser_t *k93_rtf_parser_create(k93_rtf_paragraph_cb on_paragraph,
                                        void *user_data,
                                        int metadata_only);

void k93_rtf_parser_destroy(k93_rtf_parser_t *parser);

/* Feeds an arbitrary chunk of RTF bytes. Returns 0 on OK, 1 if stopped early (metadata_only), -1 on error. */
int  k93_rtf_parser_feed(k93_rtf_parser_t *parser, const uint8_t *data, size_t len);

/* Flushes any pending paragraph at EOF. Returns 0 on success. */
int  k93_rtf_parser_finish(k93_rtf_parser_t *parser);

void k93_rtf_parser_get_metadata(const k93_rtf_parser_t *parser, k93_rtf_metadata_t *out_meta);

/* Requests early termination of an active parser (safe to call from on_paragraph callback). */
void k93_rtf_parser_stop(k93_rtf_parser_t *parser);

/* Streams an RTF file strictly in 64 KB fread() chunks. Returns 0 on success, -1 on error. */
int  k93_rtf_parse_file(const char *path,
                        k93_rtf_paragraph_cb on_paragraph,
                        void *user_data,
                        int metadata_only,
                        k93_rtf_metadata_t *out_meta);

/*
 * Streams an RTF file in 64 KB chunks with an optional stop/cancel predicate checked
 * after each paragraph/chunk (if should_stop(user_data) != 0, stops early and returns 0).
 */
int  k93_rtf_parse_file_ex(const char *path,
                           k93_rtf_paragraph_cb on_paragraph,
                           void *user_data,
                           int metadata_only,
                           int (*should_stop)(void *user_data),
                           k93_rtf_metadata_t *out_meta);

/* Decodes a single 8-bit byte under codepage (1251, 1250, 1252, 20866) to a Unicode code point. */
uint32_t k93_rtf_decode_byte(uint8_t byte, int codepage);

#ifdef __cplusplus
}
#endif

#endif /* K93_RTF_CORE_H */

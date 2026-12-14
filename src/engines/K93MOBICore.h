#ifndef K93_MOBI_CORE_H
#define K93_MOBI_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Compression types in PalmDOC header */
#define K93_MOBI_COMP_NONE     1U
#define K93_MOBI_COMP_PALMDOC  2U
#define K93_MOBI_COMP_HUFFCDIC 17480U

/* Text encoding codes in MOBI header */
#define K93_MOBI_ENC_CP1252    1252U
#define K93_MOBI_ENC_UTF8      65001U

/* Error codes returned by k93_mobi_* functions */
typedef enum {
    K93_MOBI_OK              = 0,
    K93_MOBI_ERR_IO          = -1,
    K93_MOBI_ERR_INVALID_PDB = -2,
    K93_MOBI_ERR_DRM         = -3,
    K93_MOBI_ERR_UNSUPPORTED = -4,
    K93_MOBI_ERR_CORRUPT     = -5,
    K93_MOBI_ERR_OOM         = -6
} k93_mobi_error_t;

typedef struct {
    uint32_t offset;
    uint32_t length;
} k93_pdb_record_t;

typedef struct {
    /* PDB header */
    char pdb_name[33];
    char pdb_type[5];
    char pdb_creator[5];
    uint16_t num_records;
    k93_pdb_record_t *records; /* array of num_records entries */

    /* PalmDOC header */
    uint16_t compression;
    uint32_t text_length;
    uint16_t text_record_count;
    uint16_t record_size;
    uint16_t encryption_type;

    /* MOBI header (valid when has_mobi_header != 0) */
    int has_mobi_header;
    uint32_t mobi_header_len;
    uint32_t mobi_type;
    uint32_t text_encoding;
    uint32_t mobi_version;
    uint32_t locale;
    uint32_t first_image_index; /* 0xFFFFFFFF if none */
    uint32_t huff_record_offset;
    uint32_t huff_record_count;
    uint32_t exth_flags;
    uint16_t extra_data_flags;

    /* Parsed metadata strings (heap-allocated raw bytes in file encoding or UTF-8) */
    char *full_name;
    size_t full_name_len;

    /* EXTH metadata */
    int has_exth;
    char *exth_title;       /* EXTH 503 updated title */
    size_t exth_title_len;
    char *exth_author;      /* EXTH 100 author(s) */
    size_t exth_author_len;
    char *exth_language;    /* EXTH 524 language */
    size_t exth_language_len;
    uint32_t cover_offset;  /* EXTH 201, 0xFFFFFFFF if absent */
    uint32_t thumb_offset;  /* EXTH 202, 0xFFFFFFFF if absent */
    int has_cover_offset;
    int has_thumb_offset;
} k93_mobi_info_t;

/*
 * Parse PDB, PalmDOC, MOBI, and EXTH headers from raw file bytes in memory.
 * On success returns K93_MOBI_OK and populates *out_info (caller frees with k93_mobi_info_free).
 * Returns K93_MOBI_ERR_DRM if encryption_type != 0 (out_info still populated with encryption_type).
 */
k93_mobi_error_t k93_mobi_parse_headers(const uint8_t *file_data,
                                        size_t file_len,
                                        k93_mobi_info_t *out_info);

/* Free heap allocations inside k93_mobi_info_t (safe on zero-initialized struct). */
void k93_mobi_info_free(k93_mobi_info_t *info);

/*
 * Strip trailing extra data entries from a compressed text record according to extra_data_flags.
 * Returns the trimmed length (<= rec_len).
 */
size_t k93_mobi_strip_trailing_data(const uint8_t *rec_data,
                                    size_t rec_len,
                                    uint16_t extra_data_flags);

/*
 * Decompress a single PalmDOC LZ77 record into a newly allocated buffer.
 * Caller frees *out_buf with free().
 */
k93_mobi_error_t k93_mobi_decompress_palmdoc(const uint8_t *src,
                                             size_t src_len,
                                             size_t max_out_len,
                                             uint8_t **out_buf,
                                             size_t *out_len);

/*
 * Decompress all text records (1 .. text_record_count) of a parsed MOBI/PRC/AZW file.
 * Supports compression=1 (none), 2 (PalmDOC LZ77), and 17480 (HuffCDIC),
 * automatically stripping trailing extra_data_flags bytes from each record.
 * Caller frees *out_text with free(). Output is NUL-terminated.
 */
k93_mobi_error_t k93_mobi_decompress_text(const uint8_t *file_data,
                                          size_t file_len,
                                          const k93_mobi_info_t *info,
                                          uint8_t **out_text,
                                          size_t *out_len);

/*
 * Decompresses at most max_records text records (0 = all records) for fast cold/warm Chapter 0 open.
 * Caller frees *out_text with free(). Output is NUL-terminated.
 */
k93_mobi_error_t k93_mobi_decompress_text_prefix(const uint8_t *file_data,
                                                 size_t file_len,
                                                 const k93_mobi_info_t *info,
                                                 uint32_t max_records,
                                                 uint8_t **out_text,
                                                 size_t *out_len);

/*
 * Retrieve pointer and length of PDB image record for a 0-based image offset
 * (i.e. record index = first_image_index + image_offset).
 * Note: HTML `recindex="00001"` is 1-based, so pass image_offset = recindex - 1.
 * Returns 1 if valid image record found, 0 otherwise.
 */
int k93_mobi_get_image_record(const uint8_t *file_data,
                              size_t file_len,
                              const k93_mobi_info_t *info,
                              uint32_t image_offset,
                              const uint8_t **out_ptr,
                              size_t *out_len);

/*
 * Retrieve cover image record (prefers EXTH 201 cover_offset, falls back to EXTH 202 thumb_offset,
 * then first valid image record at first_image_index).
 * Returns 1 if a valid image (JPEG/PNG/GIF/BMP) is found, 0 otherwise.
 */
int k93_mobi_get_cover_image(const uint8_t *file_data,
                             size_t file_len,
                             const k93_mobi_info_t *info,
                             const uint8_t **out_ptr,
                             size_t *out_len);

/*
 * Map MOBI locale primary language byte to ISO 639-1 code (e.g. 0x19 -> "ru", 0x09 -> "en").
 * Returns "" if unknown.
 */
const char *k93_mobi_locale_language(uint32_t locale);

/*
 * Heuristic check: returns 1 if raw bytes declared as CP1252 look strongly like
 * Windows-1251 Cyrillic (e.g. Russian MOBI files tagged with codepage 1252).
 */
int k93_mobi_looks_like_win1251(const uint8_t *data, size_t len);

/* Human-readable error message for k93_mobi_error_t. */
const char *k93_mobi_error_string(k93_mobi_error_t err);

#ifdef __cplusplus
}
#endif

#endif /* K93_MOBI_CORE_H */

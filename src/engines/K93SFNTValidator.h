#ifndef K93_SFNT_VALIDATOR_H
#define K93_SFNT_VALIDATOR_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_SFNT_MAX_FAMILY_LEN     128
#define K93_SFNT_MAX_STYLE_LEN       64
#define K93_SFNT_MAX_POSTSCRIPT_LEN 128

#define K93_SFNT_VERSION_TRUETYPE   0x00010000u
#define K93_SFNT_VERSION_OTTO       0x4F54544Fu /* 'OTTO' */
#define K93_SFNT_VERSION_TRUE       0x74727565u /* 'true' */

typedef enum {
    K93_SFNT_OK = 0,
    K93_SFNT_ERR_INVALID_ARG   = -1,
    K93_SFNT_ERR_IO            = -2,
    K93_SFNT_ERR_TRUNCATED     = -3,
    K93_SFNT_ERR_UNSUPPORTED   = -4,
    K93_SFNT_ERR_WOFF          = -5,
    K93_SFNT_ERR_WOFF2         = -6,
    K93_SFNT_ERR_VARIABLE_FONT = -7,
    K93_SFNT_ERR_CORRUPT       = -8,
    K93_SFNT_ERR_MISSING_NAME  = -9
} k93_sfnt_status_t;

typedef struct {
    uint32_t sfnt_version;
    uint16_t num_tables;
    bool     is_opentype_cff;
    bool     has_fvar;
    bool     has_name_table;
    uint64_t file_size;
    char     family_name[K93_SFNT_MAX_FAMILY_LEN];
    char     style_name[K93_SFNT_MAX_STYLE_LEN];
    char     postscript_name[K93_SFNT_MAX_POSTSCRIPT_LEN];
} k93_sfnt_info_t;

/*
 * Validates a static SFNT font (.ttf / .otf) in memory.
 * Uses strictly < 4 KB stack RAM and 0 heap allocations.
 * Rejects WOFF/WOFF2, variable fonts ('fvar'), truncated/corrupt files,
 * and fonts without a readable 'name' table.
 * On error, writes a clear diagnostic string to err_buf when non-NULL.
 */
k93_sfnt_status_t k93_sfnt_validate_memory(const uint8_t *data,
                                           size_t len,
                                           k93_sfnt_info_t *out_info,
                                           char *err_buf,
                                           size_t err_buf_size);

/*
 * Validates a static SFNT font (.ttf / .otf) file on disk via bounded fseek/fread.
 * Uses strictly < 4 KB stack RAM and 0 heap allocations regardless of font file size.
 */
k93_sfnt_status_t k93_sfnt_validate_file(const char *file_path,
                                         k93_sfnt_info_t *out_info,
                                         char *err_buf,
                                         size_t err_buf_size);

/* Returns a static human-readable description for a k93_sfnt_status_t code. */
const char *k93_sfnt_status_string(k93_sfnt_status_t status);

#ifdef __cplusplus
}
#endif

#endif /* K93_SFNT_VALIDATOR_H */

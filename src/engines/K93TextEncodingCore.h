#ifndef K93_TEXT_ENCODING_CORE_H
#define K93_TEXT_ENCODING_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    K93CodepageUnknown     = 0,
    K93CodepageUTF16LE     = 1200,
    K93CodepageUTF16BE     = 1201,
    K93CodepageWindows1250 = 1250,   /* Central/Eastern European (Polish, Czech, Hungarian) */
    K93CodepageWindows1251 = 1251,   /* Cyrillic (Russian, Ukrainian, Bulgarian, Serbian) */
    K93CodepageWindows1252 = 1252,   /* Western European */
    K93CodepageKOI8R       = 20866,  /* Russian KOI8-R */
    K93CodepageISO8859_1   = 28591,  /* ISO-8859-1 Latin-1 */
    K93CodepageISO8859_2   = 28592,  /* ISO-8859-2 Latin-2 */
    K93CodepageUTF8        = 65001   /* UTF-8 */
} K93Codepage;

/*
 * Maps a charset name (e.g. "utf-8", "windows-1251", "cp1251", "koi8-r",
 * "windows-1250", "iso-8859-2", "latin1") to a K93Codepage constant.
 * Case-insensitive; ignores leading/trailing whitespace and dashes/underscores.
 * Returns K93CodepageUnknown (0) if unrecognized.
 */
int k93_codepage_from_charset_name(const char *charset_name);

/*
 * Scans the leading bytes of an XML or HTML document (up to 4096 bytes) for:
 *   - XML declaration: <?xml ... encoding="..."?>
 *   - HTML5 meta:      <meta charset="...">
 *   - HTML4 meta:      <meta http-equiv="Content-Type" content="...; charset=...">
 * Returns 1 and writes the extracted charset name into out_name if found; 0 otherwise.
 */
int k93_extract_declared_charset(const uint8_t *data, size_t len, char *out_name, size_t out_cap);

/*
 * Detects the best K93Codepage for raw byte data using:
 *   1. UTF-8 / UTF-16LE / UTF-16BE BOM
 *   2. UTF-16LE / UTF-16BE NUL-pattern heuristic
 *   3. XML <?xml encoding="..."?> / HTML <meta charset=...> declaration
 *   4. Strict UTF-8 validation (pure ASCII or valid multi-byte UTF-8)
 *   5. Frequency + bigram heuristic distinguishing Windows-1251 vs KOI8-R vs
 *      Windows-1250 (Polish) vs Windows-1252 / ISO-8859-1.
 */
int k93_detect_codepage(const uint8_t *data, size_t len);

/*
 * Returns 1 if an 8-bit buffer (e.g. mislabeled as 1252) strongly looks like
 * Windows-1251 Cyrillic text rather than Western European text.
 */
int k93_looks_like_win1251(const uint8_t *data, size_t len);

/*
 * Decodes raw bytes using the specified codepage into a newly allocated NUL-terminated
 * UTF-8 string. Strips a matching leading BOM (UTF-8 / UTF-16LE / UTF-16BE).
 * Supported codepages: 65001, 1200, 1201, 1250, 1251, 1252, 20866, 28591, 28592.
 * For invalid UTF-8 sequences when codepage == 65001, replaces bad bytes with U+FFFD.
 * Caller frees the returned buffer with free().
 */
char *k93_decode_bytes_to_utf8(const uint8_t *bytes, size_t len, int codepage, size_t *out_len);

/*
 * Convenience: auto-detects encoding (honoring optional declared_charset if valid)
 * and decodes to a newly allocated NUL-terminated UTF-8 string.
 * Caller frees the returned buffer with free().
 */
char *k93_decode_data_to_utf8(const uint8_t *data, size_t len, const char *declared_charset, size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* K93_TEXT_ENCODING_CORE_H */

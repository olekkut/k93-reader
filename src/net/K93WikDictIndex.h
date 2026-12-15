#ifndef K93_WIKDICT_INDEX_H
#define K93_WIKDICT_INDEX_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * K93WikDictIndex: Pure C99 streaming HTML autoindex parser, 32-byte packed entry
 * store (<= 16 KB total RAM), binary cache with 24h TTL, static 27-entry ISO-639-1
 * English + native language table, and UTF-8 case-insensitive filter for
 * https://download.wikdict.com/dictionaries/stardict/
 */

#define K93_WIKDICT_INDEX_URL         "https://download.wikdict.com/dictionaries/stardict/"
#define K93_WIKDICT_MAX_ENTRIES       500u
#define K93_WIKDICT_CACHE_TTL_SECONDS 86400
#define K93_WIKDICT_BIN_MAGIC         0x4B395744u /* "K9WD" */
#define K93_WIKDICT_BIN_VERSION       1u
#define K93_WIKDICT_LANG_COUNT        27u

/* Return codes for cache load/save */
#define K93_WIKDICT_OK          0
#define K93_WIKDICT_STALE       1
#define K93_WIKDICT_ERR_ARG    -1
#define K93_WIKDICT_ERR_IO     -2
#define K93_WIKDICT_ERR_FORMAT -3

/* Packed 32-byte entry: 452 * 32 B = 14,464 B (14.1 KB), 500 * 32 B = 16,000 B. */
typedef struct __attribute__((packed)) {
    char     src[2];       /* ISO-639-1 2-char lowercase source code (not NUL-terminated) */
    char     dst[2];       /* ISO-639-1 2-char lowercase target code (not NUL-terminated) */
    char     date[12];     /* NUL-terminated date string, e.g. "26-Nov-2026" */
    char     size_str[12]; /* NUL-terminated size string, e.g. "4M", "347K" */
    uint32_t size_kb;      /* Approximate archive size in KiB (0 if unknown) */
} K93WikDictEntry;

/* Entire index struct fits strictly under 16 KB RAM (16 + 500*32 = 16,016 B <= 16,384 B). */
typedef struct {
    int64_t         fetched_at;
    uint32_t        count;
    uint32_t        reserved;
    K93WikDictEntry entries[K93_WIKDICT_MAX_ENTRIES];
} K93WikDictIndex;

typedef struct {
    const char *code;     /* ISO-639-1 lowercase 2-letter code */
    const char *english;  /* English language name */
    const char *native;   /* Native UTF-8 language name */
} K93WikDictLanguage;

/* Small stack-allocatable streaming parser state (~544 bytes). */
typedef struct {
    K93WikDictIndex *index;
    char             line_buf[512];
    size_t           line_len;
    int              line_overflow;
} K93WikDictStreamParser;

/* Initializes/clears an index struct. */
void k93_wikdict_index_init(K93WikDictIndex *index);

/* Streaming HTML autoindex parser (handles arbitrary chunk boundaries). */
void k93_wikdict_parser_init(K93WikDictStreamParser *parser, K93WikDictIndex *index);
void k93_wikdict_parser_feed(K93WikDictStreamParser *parser, const char *chunk, size_t len);
void k93_wikdict_parser_finish(K93WikDictStreamParser *parser);

/* Convenience one-shot HTML parser (streams internally through a small stack buffer). */
uint32_t k93_wikdict_parse_html(K93WikDictIndex *index, const char *html, size_t html_len);

/* Streams an HTML autoindex file on disk through a 4 KB stack buffer. Returns entry count or < 0 on I/O error. */
int k93_wikdict_parse_html_file(K93WikDictIndex *index, const char *path);

/* Binary cache persistence (`Library/Caches/wikdict_index.bin`) with 24-hour TTL validation. */
int k93_wikdict_cache_save(const K93WikDictIndex *index, const char *path);

/*
 * Loads binary cache from `path`.
 * Returns:
 *   K93_WIKDICT_OK (0)      - Valid cache loaded and fresh within ttl_seconds (or ttl_seconds <= 0).
 *   K93_WIKDICT_STALE (1)   - Valid cache loaded into `index`, but expired past ttl_seconds.
 *   < 0                     - Missing, corrupt, bad magic/version/checksum, or invalid args.
 */
int k93_wikdict_cache_load(K93WikDictIndex *index,
                           const char *path,
                           int64_t now_ts,
                           int64_t ttl_seconds);

/* Returns 1 if index has entries and (now_ts - fetched_at) <= ttl_seconds, else 0. */
int k93_wikdict_is_cache_fresh(const K93WikDictIndex *index,
                               int64_t now_ts,
                               int64_t ttl_seconds);

/* Static 27-entry ISO-639-1 English + native language table. */
const K93WikDictLanguage *k93_wikdict_languages(size_t *out_count);
const K93WikDictLanguage *k93_wikdict_find_language(const char code[2]);
const char *k93_wikdict_lang_english(const char code[2]);
const char *k93_wikdict_lang_native(const char code[2]);

/* Formatting helpers (always NUL-terminated). */
void k93_wikdict_format_pair(const K93WikDictEntry *entry, char *buf, size_t buf_size);
void k93_wikdict_format_title(const K93WikDictEntry *entry, char *buf, size_t buf_size);
void k93_wikdict_format_url(const K93WikDictEntry *entry, char *buf, size_t buf_size);

/* Finds entry index for a pair string like "en-pl" (case-insensitive), or -1 if absent. */
int k93_wikdict_find_pair(const K93WikDictIndex *index, const char *pair);

/* Case-insensitive, UTF-8-safe search matching across codes, English names, and native names. */
int k93_wikdict_entry_matches_query(const K93WikDictEntry *entry, const char *query);
uint32_t k93_wikdict_filter(const K93WikDictIndex *index,
                            const char *query,
                            uint16_t *out_indices,
                            uint32_t max_out);

#ifdef __cplusplus
}
#endif

#endif /* K93_WIKDICT_INDEX_H */

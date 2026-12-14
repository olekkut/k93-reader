#ifndef K93_STARDICT_CORE_H
#define K93_STARDICT_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_STARDICT_STRIDE              64U
#define K93_STARDICT_MAX_BOOKNAME        256U
#define K93_STARDICT_MAX_SEQ             32U
#define K93_STARDICT_MAX_WORD            512U
#define K93_STARDICT_MAX_TRANSIENT_BYTES (160U * 1024U)
#define K93_STARDICT_MAX_RESIDENT_BYTES  (40U * 1024U)

typedef enum {
    K93_SD_OK = 0,
    K93_SD_ERR_IO = -1,
    K93_SD_ERR_INVALID_IFO = -2,
    K93_SD_ERR_UNSUPPORTED_VERSION = -3,
    K93_SD_ERR_64BIT_UNSUPPORTED = -4,
    K93_SD_ERR_INVALID_IDX = -5,
    K93_SD_ERR_INVALID_DICTZIP = -6,
    K93_SD_ERR_DECOMPRESS = -7,
    K93_SD_ERR_NOT_FOUND = -8,
    K93_SD_ERR_OOM = -9,
    K93_SD_ERR_INVALID_ARG = -10
} k93_sd_error_t;

typedef enum {
    K93_SD_MATCH_NONE = 0,
    K93_SD_MATCH_EXACT = 1,
    K93_SD_MATCH_SYNONYM = 2,
    K93_SD_MATCH_LOWERCASE = 3,
    K93_SD_MATCH_STEM = 4,
    K93_SD_MATCH_PREFIX = 5
} k93_sd_match_kind_t;

typedef struct {
    char version[16];                           /* "2.4.2" or "3.0.0" */
    char bookname[K93_STARDICT_MAX_BOOKNAME];
    uint32_t wordcount;
    uint32_t idxfilesize;
    uint32_t synwordcount;
    char sametypesequence[K93_STARDICT_MAX_SEQ];
    uint32_t idxoffsetbits;                     /* 32 only; 64 rejected cleanly */
} k93_stardict_ifo_t;

typedef struct {
    char matched_word[K93_STARDICT_MAX_WORD];
    char phonetic[256];
    char *definition;                           /* heap-allocated UTF-8; free via k93_stardict_result_free */
    size_t definition_len;
    uint32_t data_offset;
    uint32_t data_size;
    k93_sd_match_kind_t match_kind;
} k93_stardict_result_t;

/* Opaque handle for an open StarDict dictionary (holds ONLY compact stride tables in RAM). */
typedef struct k93_stardict k93_stardict_t;

/*
 * StarDict canonical comparator:
 * ASCII case-insensitive primary comparison, exact strcmp tie-break.
 */
int k93_stardict_strcmp(const char *s1, const char *s2);

/*
 * Parse and validate a .ifo file from memory buffer or disk path.
 * Verifies "StarDict's dict ifo file", version 2.4.2 or 3.0.0,
 * required fields, and rejects idxoffsetbits=64 cleanly.
 */
k93_sd_error_t k93_stardict_parse_ifo_buffer(const char *buf,
                                             size_t len,
                                             k93_stardict_ifo_t *out_ifo);
k93_sd_error_t k93_stardict_parse_ifo(const char *ifo_path,
                                      k93_stardict_ifo_t *out_ifo);

/*
 * Stream-decompress a .idx.gz (gzip) file to a flat .idx file on disk via miniz
 * using a bounded <= 64 KB transient buffer (atomic temp file + rename).
 */
k93_sd_error_t k93_stardict_gunzip_file(const char *gz_path,
                                        const char *out_path);

/*
 * Build a Stride-64 .k93idx sidecar from a flat .idx file on disk.
 * Stores the uint32_t byte offset of every 64th word entry.
 */
k93_sd_error_t k93_stardict_build_idx_sidecar(const char *idx_path,
                                              const char *sidecar_path,
                                              uint32_t expected_wordcount);

/*
 * Build a Stride-64 .k93syn sidecar from a flat .syn file on disk.
 * Stores the uint32_t byte offset of every 64th synonym entry.
 */
k93_sd_error_t k93_stardict_build_syn_sidecar(const char *syn_path,
                                              const char *sidecar_path,
                                              uint32_t expected_synwordcount);

/*
 * Open a StarDict dictionary bundle given its .ifo path.
 * Automatically locates matching .idx / .idx.gz, .dict / .dict.dz, and optional .syn.
 * Unpacks .idx.gz once to flat .idx if needed, and builds missing/stale .k93idx / .k93syn
 * sidecars on disk. Keeps ONLY compact stride tables in RAM (< 40 KB even for 500k words).
 */
k93_sd_error_t k93_stardict_open(const char *ifo_path,
                                 k93_stardict_t **out_dict);

/* Close handle and free all resident memory. Safe on NULL. */
void k93_stardict_close(k93_stardict_t *dict);

/* Accessors on open handle. */
const k93_stardict_ifo_t *k93_stardict_get_ifo(const k93_stardict_t *dict);
int k93_stardict_is_dictzip(const k93_stardict_t *dict);
int k93_stardict_has_syn(const k93_stardict_t *dict);

/*
 * Exact resident RAM (in bytes) currently held by this open dictionary handle
 * (struct + stride tables + any cached DictZip chunk table). Proves < 40 KB RAM.
 */
size_t k93_stardict_resident_bytes(const k93_stardict_t *dict);

/*
 * Direct disk-backed lookup in .idx (exact or ASCII case-insensitive only, no fallback).
 * Populates out_offset, out_size, and optional out_matched_word (matched_word_cap bytes).
 */
k93_sd_error_t k93_stardict_find_exact(const k93_stardict_t *dict,
                                       const char *word,
                                       uint32_t *out_offset,
                                       uint32_t *out_size,
                                       char *out_matched_word,
                                       size_t matched_word_cap);

/*
 * Read raw entry bytes from .dict or .dict.dz (RFC 1952 DictZip random access via miniz).
 * Allocates *out_buf (caller frees with free()).
 */
k93_sd_error_t k93_stardict_read_data(const k93_stardict_t *dict,
                                      uint32_t offset,
                                      uint32_t size,
                                      uint8_t **out_buf,
                                      size_t *out_len);

/*
 * Full lookup pipeline:
 * 1. Exact / ASCII case-insensitive match in .idx
 * 2. Synonym lookup in .syn (if present)
 * 3. UTF-8 lowercase retry (Latin/Polish/Cyrillic)
 * 4. English suffix stem fallback (-ies->-y, -es, -s, -ied->-y, -ed, -ing)
 * 5. Nearest prefix neighbor in bracketed 64-entry block (Polish/Cyrillic inflections)
 * Reads entry from .dict/.dict.dz and strips HTML/XDXF/Pango markup to clean UTF-8.
 * Caller must free result with k93_stardict_result_free().
 */
k93_sd_error_t k93_stardict_lookup(const k93_stardict_t *dict,
                                   const char *word,
                                   k93_stardict_result_t *out_result);

void k93_stardict_result_free(k93_stardict_result_t *result);

/*
 * Strip lightweight HTML/XDXF/Pango markup (type_code: 'h', 'x', 'g', 'm', 't')
 * into clean, readable, NUL-terminated UTF-8 text. Returns length written (excluding NUL).
 */
size_t k93_stardict_strip_markup(char type_code,
                                 const char *raw,
                                 size_t raw_len,
                                 char *out_buf,
                                 size_t out_cap);

#ifdef __cplusplus
}
#endif

#endif /* K93_STARDICT_CORE_H */

#include "K93WikDictIndex.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* C99 compile-time size & memory budget assertions. */
typedef char k93_wikdict_entry_is_32b[(sizeof(K93WikDictEntry) == 32) ? 1 : -1] __attribute__((unused));
typedef char k93_wikdict_index_le_16kb[(sizeof(K93WikDictIndex) <= 16384) ? 1 : -1] __attribute__((unused));

/* Static 27-entry ISO-639-1 language table sorted by code (binary-searchable). */
static const K93WikDictLanguage kK93WikDictLanguages[K93_WIKDICT_LANG_COUNT] = {
    { "bg", "Bulgarian",  "\xD0\x91\xD1\x8A\xD0\xBB\xD0\xB3\xD0\xB0\xD1\x80\xD1\x81\xD0\xBA\xD0\xB8" }, /* Български */
    { "ca", "Catalan",    "Catal\xC3\xA0" },                                                             /* Català */
    { "cs", "Czech",      "\xC4\x8C" "e\xC5\xA1tina" },                                                  /* Čeština */
    { "da", "Danish",     "Dansk" },
    { "de", "German",     "Deutsch" },
    { "el", "Greek",      "\xCE\x95\xCE\xBB\xCE\xBB\xCE\xB7\xCE\xBD\xCE\xB9\xCE\xBA\xCE\xAC" },          /* Ελληνικά */
    { "en", "English",    "English" },
    { "es", "Spanish",    "Espa\xC3\xB1ol" },                                                            /* Español */
    { "et", "Estonian",   "Eesti" },
    { "fi", "Finnish",    "Suomi" },
    { "fr", "French",     "Fran\xC3\xA7" "ais" },                                                        /* Français */
    { "ga", "Irish",      "Gaeilge" },
    { "id", "Indonesian", "Bahasa Indonesia" },
    { "it", "Italian",    "Italiano" },
    { "ja", "Japanese",   "\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E" },                                      /* 日本語 */
    { "ku", "Kurdish",    "Kurd\xC3\xAE" },                                                              /* Kurdî */
    { "la", "Latin",      "Latina" },
    { "lt", "Lithuanian", "Lietuvi\xC5\xB3" },                                                           /* Lietuvių */
    { "mg", "Malagasy",   "Malagasy" },
    { "nl", "Dutch",      "Nederlands" },
    { "no", "Norwegian",  "Norsk" },
    { "pl", "Polish",     "Polski" },
    { "pt", "Portuguese", "Portugu\xC3\xAAs" },                                                          /* Português */
    { "ru", "Russian",    "\xD0\xA0\xD1\x83\xD1\x81\xD1\x81\xD0\xBA\xD0\xB8\xD0\xB9" },                  /* Русский */
    { "sv", "Swedish",    "Svenska" },
    { "tr", "Turkish",    "T\xC3\xBCrk\xC3\xA7" "e" },                                                   /* Türkçe */
    { "zh", "Chinese",    "\xE4\xB8\xAD\xE6\x96\x87" }                                                   /* 中文 */
};

#define K93_WIKDICT_BIN_HEADER_SIZE 24u

static void k93_wd_put_u32_le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static uint32_t k93_wd_get_u32_le(const uint8_t *p) {
    return ((uint32_t)p[0]) |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static void k93_wd_put_u64_le(uint8_t *p, uint64_t v) {
    for (int i = 0; i < 8; i++) {
        p[i] = (uint8_t)((v >> (i * 8)) & 0xFFu);
    }
}

static uint64_t k93_wd_get_u64_le(const uint8_t *p) {
    uint64_t v = 0;
    for (int i = 0; i < 8; i++) {
        v |= ((uint64_t)p[i]) << (i * 8);
    }
    return v;
}

static int k93_wd_is_ascii_lower_alpha(char c) {
    return (c >= 'a' && c <= 'z');
}

static char k93_wd_ascii_lower(char c) {
    if (c >= 'A' && c <= 'Z') {
        return (char)(c + ('a' - 'A'));
    }
    return c;
}

static int k93_wd_is_space(char c) {
    return (c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f' || c == '\v');
}

void k93_wikdict_index_init(K93WikDictIndex *index) {
    if (!index) return;
    memset(index, 0, sizeof(*index));
}

const K93WikDictLanguage *k93_wikdict_languages(size_t *out_count) {
    if (out_count) {
        *out_count = K93_WIKDICT_LANG_COUNT;
    }
    return kK93WikDictLanguages;
}

const K93WikDictLanguage *k93_wikdict_find_language(const char code[2]) {
    if (!code) return NULL;
    char c0 = k93_wd_ascii_lower(code[0]);
    char c1 = k93_wd_ascii_lower(code[1]);
    size_t lo = 0;
    size_t hi = K93_WIKDICT_LANG_COUNT;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2u;
        const char *mc = kK93WikDictLanguages[mid].code;
        int cmp = (int)(unsigned char)c0 - (int)(unsigned char)mc[0];
        if (cmp == 0) {
            cmp = (int)(unsigned char)c1 - (int)(unsigned char)mc[1];
        }
        if (cmp == 0) {
            return &kK93WikDictLanguages[mid];
        }
        if (cmp < 0) {
            hi = mid;
        } else {
            lo = mid + 1u;
        }
    }
    return NULL;
}

const char *k93_wikdict_lang_english(const char code[2]) {
    const K93WikDictLanguage *lang = k93_wikdict_find_language(code);
    return lang ? lang->english : "Unknown";
}

const char *k93_wikdict_lang_native(const char code[2]) {
    const K93WikDictLanguage *lang = k93_wikdict_find_language(code);
    return lang ? lang->native : "Unknown";
}

void k93_wikdict_format_pair(const K93WikDictEntry *entry, char *buf, size_t buf_size) {
    if (!buf || buf_size == 0) return;
    if (!entry) {
        buf[0] = '\0';
        return;
    }
    snprintf(buf, buf_size, "%c%c-%c%c",
             entry->src[0], entry->src[1], entry->dst[0], entry->dst[1]);
}

void k93_wikdict_format_title(const K93WikDictEntry *entry, char *buf, size_t buf_size) {
    if (!buf || buf_size == 0) return;
    if (!entry) {
        buf[0] = '\0';
        return;
    }
    const K93WikDictLanguage *srcLang = k93_wikdict_find_language(entry->src);
    const K93WikDictLanguage *dstLang = k93_wikdict_find_language(entry->dst);
    char srcFallback[3] = { entry->src[0], entry->src[1], '\0' };
    char dstFallback[3] = { entry->dst[0], entry->dst[1], '\0' };
    snprintf(buf, buf_size, "%s to %s",
             srcLang ? srcLang->english : srcFallback,
             dstLang ? dstLang->english : dstFallback);
}

void k93_wikdict_format_url(const K93WikDictEntry *entry, char *buf, size_t buf_size) {
    if (!buf || buf_size == 0) return;
    if (!entry) {
        buf[0] = '\0';
        return;
    }
    snprintf(buf, buf_size, "%swikdict-%c%c-%c%c.zip",
             K93_WIKDICT_INDEX_URL,
             entry->src[0], entry->src[1], entry->dst[0], entry->dst[1]);
}

int k93_wikdict_find_pair(const K93WikDictIndex *index, const char *pair) {
    if (!index || !pair) return -1;
    while (*pair && k93_wd_is_space(*pair)) pair++;
    if (strlen(pair) < 5) return -1;
    if (pair[2] != '-' && pair[2] != '_') return -1;
    char s0 = k93_wd_ascii_lower(pair[0]);
    char s1 = k93_wd_ascii_lower(pair[1]);
    char d0 = k93_wd_ascii_lower(pair[3]);
    char d1 = k93_wd_ascii_lower(pair[4]);
    /* Ensure trailing chars are only whitespace or end-of-string */
    for (const char *p = pair + 5; *p; p++) {
        if (!k93_wd_is_space(*p)) return -1;
    }
    uint32_t n = index->count;
    if (n > K93_WIKDICT_MAX_ENTRIES) n = K93_WIKDICT_MAX_ENTRIES;
    for (uint32_t i = 0; i < n; i++) {
        const K93WikDictEntry *e = &index->entries[i];
        if (e->src[0] == s0 && e->src[1] == s1 &&
            e->dst[0] == d0 && e->dst[1] == d1) {
            return (int)i;
        }
    }
    return -1;
}

/* Parse size token like "4M", "347K", "1.2M", "89K", or raw byte count "4194304". */
static void k93_wd_parse_size_token(const char *tok, char out_str[12], uint32_t *out_kb) {
    out_str[0] = '\0';
    *out_kb = 0;
    if (!tok || !tok[0]) return;

    size_t len = strlen(tok);
    if (len == 0 || len > 16) return;

    /* Check numeric prefix (optional single decimal point) */
    size_t i = 0;
    int saw_digit = 0;
    int saw_dot = 0;
    while (i < len) {
        char c = tok[i];
        if (c >= '0' && c <= '9') {
            saw_digit = 1;
            i++;
        } else if (c == '.' && !saw_dot) {
            saw_dot = 1;
            i++;
        } else {
            break;
        }
    }
    if (!saw_digit) return;

    char unit = (i < len) ? (char)toupper((unsigned char)tok[i]) : '\0';
    /* Allow optional trailing 'B' (e.g. "KB", "MB") */
    if (unit != '\0') {
        if (i + 1 < len && !(i + 2 == len && toupper((unsigned char)tok[i + 1]) == 'B')) {
            return;
        }
    }

    double val = strtod(tok, NULL);
    if (!(val == val) || (val - val) != 0.0 || val < 0.0) val = 0.0;

    if (unit == 'K') {
        double scaled = val + 0.5;
        *out_kb = (scaled >= 4294967295.0) ? 0xFFFFFFFFu : (uint32_t)scaled;
        snprintf(out_str, 12, "%.11s", tok);
    } else if (unit == 'M') {
        double scaled = val * 1024.0 + 0.5;
        *out_kb = (scaled >= 4294967295.0) ? 0xFFFFFFFFu : (uint32_t)scaled;
        snprintf(out_str, 12, "%.11s", tok);
    } else if (unit == 'G') {
        double scaled = val * 1024.0 * 1024.0 + 0.5;
        *out_kb = (scaled >= 4294967295.0) ? 0xFFFFFFFFu : (uint32_t)scaled;
        snprintf(out_str, 12, "%.11s", tok);
    } else if (unit == '\0' || unit == 'B') {
        /* Raw byte count from nginx/Apache autoindex */
        double max_bytes = 4294967295.0 * 1024.0;
        double clamped = (val > max_bytes) ? max_bytes : val;
        uint64_t bytes = (uint64_t)(clamped + 0.5);
        uint64_t kb = (bytes + 1023ULL) / 1024ULL;
        if (kb == 0 && bytes > 0) kb = 1ULL;
        *out_kb = (kb > 0xFFFFFFFFULL) ? 0xFFFFFFFFu : (uint32_t)kb;
        if (bytes >= 1024ULL * 1024ULL) {
            double mb = (double)bytes / (1024.0 * 1024.0);
            if (mb >= 9.95) {
                unsigned long mbu = (mb >= 999999999.0) ? 999999999UL : (unsigned long)(mb + 0.5);
                snprintf(out_str, 12, "%luM", mbu);
            } else {
                snprintf(out_str, 12, "%.1fM", mb);
            }
        } else if (bytes >= 1024ULL) {
            snprintf(out_str, 12, "%uK", (unsigned)kb);
        } else {
            snprintf(out_str, 12, "%uB", (unsigned)bytes);
        }
    }
}

/* Looks like DD-Mon-YYYY (e.g. 26-Nov-2026) or YYYY-MM-DD (e.g. 2026-11-26). */
static int k93_wd_looks_like_date(const char *tok) {
    size_t n = strlen(tok);
    if (n == 11 && tok[2] == '-' && tok[6] == '-' &&
        isdigit((unsigned char)tok[0]) && isdigit((unsigned char)tok[1]) &&
        isalpha((unsigned char)tok[3]) && isalpha((unsigned char)tok[4]) && isalpha((unsigned char)tok[5]) &&
        isdigit((unsigned char)tok[7]) && isdigit((unsigned char)tok[8]) &&
        isdigit((unsigned char)tok[9]) && isdigit((unsigned char)tok[10])) {
        return 1;
    }
    if (n == 10 && tok[4] == '-' && tok[7] == '-' &&
        isdigit((unsigned char)tok[0]) && isdigit((unsigned char)tok[1]) &&
        isdigit((unsigned char)tok[2]) && isdigit((unsigned char)tok[3]) &&
        isdigit((unsigned char)tok[5]) && isdigit((unsigned char)tok[6]) &&
        isdigit((unsigned char)tok[8]) && isdigit((unsigned char)tok[9])) {
        return 1;
    }
    return 0;
}

static int k93_wd_looks_like_time(const char *tok) {
    size_t n = strlen(tok);
    if ((n == 5 || n == 8) && tok[2] == ':' &&
        isdigit((unsigned char)tok[0]) && isdigit((unsigned char)tok[1]) &&
        isdigit((unsigned char)tok[3]) && isdigit((unsigned char)tok[4])) {
        return 1;
    }
    return 0;
}

/* Strip HTML tags from `src` into `dst`, replacing tags with spaces. */
static void k93_wd_strip_tags(const char *src, char *dst, size_t dst_size) {
    if (!dst || dst_size == 0) return;
    size_t out = 0;
    int in_tag = 0;
    for (const char *p = src; *p && out + 1 < dst_size; p++) {
        if (*p == '<') {
            in_tag = 1;
            if (out > 0 && dst[out - 1] != ' ') {
                dst[out++] = ' ';
            }
        } else if (*p == '>') {
            in_tag = 0;
        } else if (!in_tag) {
            dst[out++] = *p;
        }
    }
    dst[out] = '\0';
}

/* Find case-insensitive substring `needle` (must be lowercase) in `haystack`. */
static const char *k93_wd_find_ci(const char *haystack, const char *needle) {
    size_t nlen = strlen(needle);
    if (nlen == 0) return haystack;
    for (const char *p = haystack; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i] && k93_wd_ascii_lower(p[i]) == needle[i]) {
            i++;
        }
        if (i == nlen) return p;
    }
    return NULL;
}

static void k93_wd_process_line(K93WikDictStreamParser *parser) {
    if (!parser || !parser->index || parser->line_len == 0) return;
    K93WikDictIndex *idx = parser->index;
    if (idx->count >= K93_WIKDICT_MAX_ENTRIES) return;

    parser->line_buf[parser->line_len] = '\0';
    const char *line = parser->line_buf;

    /* Locate href="..." or href='...' */
    const char *href = k93_wd_find_ci(line, "href=");
    if (!href) return;
    const char *q = href + 5;
    while (*q && k93_wd_is_space(*q)) q++;
    char quote = 0;
    if (*q == '"' || *q == '\'') {
        quote = *q++;
    } else {
        return;
    }

    const char *url_start = q;
    const char *url_end = strchr(url_start, quote);
    if (!url_end || url_end <= url_start) return;

    /* Extract filename leaf after last '/' */
    const char *leaf = url_start;
    for (const char *p = url_start; p < url_end; p++) {
        if (*p == '/') leaf = p + 1;
    }
    size_t leaf_len = (size_t)(url_end - leaf);
    /* Strictly match "wikdict-[a-z][a-z]-[a-z][a-z].zip" (length 17) */
    if (leaf_len != 17) return;
    if (strncmp(leaf, "wikdict-", 8) != 0) return;
    if (leaf[10] != '-') return;
    if (strncmp(leaf + 13, ".zip", 4) != 0) return;

    char s0 = k93_wd_ascii_lower(leaf[8]);
    char s1 = k93_wd_ascii_lower(leaf[9]);
    char d0 = k93_wd_ascii_lower(leaf[11]);
    char d1 = k93_wd_ascii_lower(leaf[12]);
    if (!k93_wd_is_ascii_lower_alpha(s0) || !k93_wd_is_ascii_lower_alpha(s1) ||
        !k93_wd_is_ascii_lower_alpha(d0) || !k93_wd_is_ascii_lower_alpha(d1)) {
        return;
    }

    /* Deduplicate existing (src, dst) pair */
    for (uint32_t i = 0; i < idx->count; i++) {
        const K93WikDictEntry *e = &idx->entries[i];
        if (e->src[0] == s0 && e->src[1] == s1 &&
            e->dst[0] == d0 && e->dst[1] == d1) {
            return;
        }
    }

    K93WikDictEntry entry;
    memset(&entry, 0, sizeof(entry));
    entry.src[0] = s0;
    entry.src[1] = s1;
    entry.dst[0] = d0;
    entry.dst[1] = d1;

    /* Look after closing </a> tag for date and size metadata */
    const char *after_a = k93_wd_find_ci(url_end, "</a>");
    const char *meta_src = after_a ? (after_a + 4) : (url_end + 1);

    char clean[256];
    k93_wd_strip_tags(meta_src, clean, sizeof(clean));

    /* Tokenize whitespace-separated metadata tokens */
    const char *p = clean;
    char last_size_tok[24] = {0};
    while (*p) {
        while (*p && k93_wd_is_space(*p)) p++;
        if (!*p) break;
        const char *tstart = p;
        while (*p && !k93_wd_is_space(*p)) p++;
        size_t tlen = (size_t)(p - tstart);
        if (tlen == 0 || tlen >= sizeof(last_size_tok)) continue;

        char tok[24];
        memcpy(tok, tstart, tlen);
        tok[tlen] = '\0';

        if (entry.date[0] == '\0' && k93_wd_looks_like_date(tok)) {
            snprintf(entry.date, sizeof(entry.date), "%.11s", tok);
        } else if (!k93_wd_looks_like_time(tok)) {
            /* Candidate size token (e.g. "4M", "347K", "12M", "4194304") */
            if (isdigit((unsigned char)tok[0])) {
                memcpy(last_size_tok, tok, tlen + 1);
            }
        }
    }

    if (last_size_tok[0] != '\0') {
        uint32_t kb = 0;
        k93_wd_parse_size_token(last_size_tok, entry.size_str, &kb);
        entry.size_kb = kb;
    }

    idx->entries[idx->count++] = entry;
}

void k93_wikdict_parser_init(K93WikDictStreamParser *parser, K93WikDictIndex *index) {
    if (!parser) return;
    memset(parser, 0, sizeof(*parser));
    parser->index = index;
    if (index) {
        k93_wikdict_index_init(index);
    }
}

void k93_wikdict_parser_feed(K93WikDictStreamParser *parser, const char *chunk, size_t len) {
    if (!parser || !chunk || len == 0) return;
    for (size_t i = 0; i < len; i++) {
        char c = chunk[i];
        if (c == '\n') {
            if (!parser->line_overflow) {
                k93_wd_process_line(parser);
            }
            parser->line_len = 0;
            parser->line_overflow = 0;
        } else if (c != '\r') {
            if (parser->line_len + 1 < sizeof(parser->line_buf)) {
                parser->line_buf[parser->line_len++] = c;
            } else {
                /* Process partial line only if not already overflowed? No, skip overlong non-index lines */
                parser->line_overflow = 1;
            }
        }
    }
}

void k93_wikdict_parser_finish(K93WikDictStreamParser *parser) {
    if (!parser) return;
    if (parser->line_len > 0 && !parser->line_overflow) {
        k93_wd_process_line(parser);
    }
    parser->line_len = 0;
    parser->line_overflow = 0;
}

uint32_t k93_wikdict_parse_html(K93WikDictIndex *index, const char *html, size_t html_len) {
    if (!index) return 0;
    K93WikDictStreamParser parser;
    k93_wikdict_parser_init(&parser, index);
    if (html && html_len > 0) {
        /* Stream in 4 KB chunks to mirror live network chunk processing */
        size_t off = 0;
        while (off < html_len) {
            size_t n = html_len - off;
            if (n > 4096u) n = 4096u;
            k93_wikdict_parser_feed(&parser, html + off, n);
            off += n;
        }
    }
    k93_wikdict_parser_finish(&parser);
    return index->count;
}

int k93_wikdict_parse_html_file(K93WikDictIndex *index, const char *path) {
    if (!index || !path || !path[0]) return K93_WIKDICT_ERR_ARG;
    FILE *fp = fopen(path, "rb");
    if (!fp) return K93_WIKDICT_ERR_IO;

    K93WikDictStreamParser parser;
    k93_wikdict_parser_init(&parser, index);

    char stack_buf[4096];
    size_t nread = 0;
    while ((nread = fread(stack_buf, 1, sizeof(stack_buf), fp)) > 0) {
        k93_wikdict_parser_feed(&parser, stack_buf, nread);
    }
    int ferr = ferror(fp);
    fclose(fp);
    if (ferr) return K93_WIKDICT_ERR_IO;

    k93_wikdict_parser_finish(&parser);
    return (int)index->count;
}

int k93_wikdict_cache_save(const K93WikDictIndex *index, const char *path) {
    if (!index || !path || !path[0]) return K93_WIKDICT_ERR_ARG;
    if (index->count > K93_WIKDICT_MAX_ENTRIES) return K93_WIKDICT_ERR_ARG;

    char tmp_path[1024];
    int n = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", path);
    if (n <= 0 || (size_t)n >= sizeof(tmp_path)) {
        return K93_WIKDICT_ERR_ARG;
    }

    FILE *fp = fopen(tmp_path, "wb");
    if (!fp) return K93_WIKDICT_ERR_IO;

    /* Serialize entries into canonical little-endian representation */
    uint8_t header[K93_WIKDICT_BIN_HEADER_SIZE];
    uint8_t entry_buf[32];
    uint32_t checksum = 2166136261u;

    /* Write placeholder header first */
    memset(header, 0, sizeof(header));
    if (fwrite(header, 1, sizeof(header), fp) != sizeof(header)) {
        fclose(fp);
        remove(tmp_path);
        return K93_WIKDICT_ERR_IO;
    }

    for (uint32_t i = 0; i < index->count; i++) {
        const K93WikDictEntry *e = &index->entries[i];
        memset(entry_buf, 0, sizeof(entry_buf));
        entry_buf[0] = (uint8_t)e->src[0];
        entry_buf[1] = (uint8_t)e->src[1];
        entry_buf[2] = (uint8_t)e->dst[0];
        entry_buf[3] = (uint8_t)e->dst[1];
        memcpy(entry_buf + 4, e->date, 12);
        entry_buf[15] = 0;
        memcpy(entry_buf + 16, e->size_str, 12);
        entry_buf[27] = 0;
        k93_wd_put_u32_le(entry_buf + 28, e->size_kb);

        for (size_t b = 0; b < 32; b++) {
            checksum ^= entry_buf[b];
            checksum *= 16777619u;
        }
        if (fwrite(entry_buf, 1, 32, fp) != 32) {
            fclose(fp);
            remove(tmp_path);
            return K93_WIKDICT_ERR_IO;
        }
    }

    k93_wd_put_u32_le(header + 0, K93_WIKDICT_BIN_MAGIC);
    k93_wd_put_u32_le(header + 4, K93_WIKDICT_BIN_VERSION);
    k93_wd_put_u64_le(header + 8, (uint64_t)index->fetched_at);
    k93_wd_put_u32_le(header + 16, index->count);
    k93_wd_put_u32_le(header + 20, checksum);

    if (fseek(fp, 0, SEEK_SET) != 0 ||
        fwrite(header, 1, sizeof(header), fp) != sizeof(header) ||
        fflush(fp) != 0) {
        fclose(fp);
        remove(tmp_path);
        return K93_WIKDICT_ERR_IO;
    }
    fclose(fp);

    if (rename(tmp_path, path) != 0) {
        remove(tmp_path);
        return K93_WIKDICT_ERR_IO;
    }
    return K93_WIKDICT_OK;
}

int k93_wikdict_is_cache_fresh(const K93WikDictIndex *index,
                               int64_t now_ts,
                               int64_t ttl_seconds) {
    if (!index || index->count == 0) return 0;
    if (ttl_seconds <= 0) return 1;
    if (index->fetched_at <= 0) return 0;
    int64_t age = now_ts - index->fetched_at;
    /* Reject expired (> ttl) or implausibly far-future timestamps (> 1 hour clock skew) */
    if (age < -3600 || age > ttl_seconds) {
        return 0;
    }
    return 1;
}

int k93_wikdict_cache_load(K93WikDictIndex *index,
                           const char *path,
                           int64_t now_ts,
                           int64_t ttl_seconds) {
    if (!index || !path || !path[0]) return K93_WIKDICT_ERR_ARG;
    k93_wikdict_index_init(index);

    FILE *fp = fopen(path, "rb");
    if (!fp) return K93_WIKDICT_ERR_IO;

    uint8_t header[K93_WIKDICT_BIN_HEADER_SIZE];
    if (fread(header, 1, sizeof(header), fp) != sizeof(header)) {
        fclose(fp);
        return K93_WIKDICT_ERR_FORMAT;
    }

    uint32_t magic = k93_wd_get_u32_le(header + 0);
    uint32_t version = k93_wd_get_u32_le(header + 4);
    int64_t fetched_at = (int64_t)k93_wd_get_u64_le(header + 8);
    uint32_t count = k93_wd_get_u32_le(header + 16);
    uint32_t expected_checksum = k93_wd_get_u32_le(header + 20);

    if (magic != K93_WIKDICT_BIN_MAGIC ||
        version != K93_WIKDICT_BIN_VERSION ||
        count > K93_WIKDICT_MAX_ENTRIES) {
        fclose(fp);
        return K93_WIKDICT_ERR_FORMAT;
    }

    uint32_t checksum = 2166136261u;
    uint8_t entry_buf[32];
    for (uint32_t i = 0; i < count; i++) {
        if (fread(entry_buf, 1, 32, fp) != 32) {
            fclose(fp);
            k93_wikdict_index_init(index);
            return K93_WIKDICT_ERR_FORMAT;
        }
        for (size_t b = 0; b < 32; b++) {
            checksum ^= entry_buf[b];
            checksum *= 16777619u;
        }
        K93WikDictEntry *e = &index->entries[i];
        if (entry_buf[0] < 'a' || entry_buf[0] > 'z' ||
            entry_buf[1] < 'a' || entry_buf[1] > 'z' ||
            entry_buf[2] < 'a' || entry_buf[2] > 'z' ||
            entry_buf[3] < 'a' || entry_buf[3] > 'z') {
            fclose(fp);
            k93_wikdict_index_init(index);
            return K93_WIKDICT_ERR_FORMAT;
        }
        e->src[0] = (char)entry_buf[0];
        e->src[1] = (char)entry_buf[1];
        e->dst[0] = (char)entry_buf[2];
        e->dst[1] = (char)entry_buf[3];
        memcpy(e->date, entry_buf + 4, 12);
        e->date[11] = '\0';
        memcpy(e->size_str, entry_buf + 16, 12);
        e->size_str[11] = '\0';
        e->size_kb = k93_wd_get_u32_le(entry_buf + 28);
    }
    fclose(fp);

    if (checksum != expected_checksum) {
        k93_wikdict_index_init(index);
        return K93_WIKDICT_ERR_FORMAT;
    }

    index->fetched_at = fetched_at;
    index->count = count;

    if (ttl_seconds > 0 && !k93_wikdict_is_cache_fresh(index, now_ts, ttl_seconds)) {
        return K93_WIKDICT_STALE;
    }
    return K93_WIKDICT_OK;
}

/*
 * UTF-8 case-folding & Latin diacritic normalization for search queries and language names.
 * Handles ASCII, Latin-1/Extended-A (Polish, Czech, Spanish, French, German, Turkish,
 * Catalan, Kurdish, Lithuanian, Portuguese), Cyrillic (Russian, Bulgarian), Greek,
 * and preserves CJK (Japanese/Chinese) codepoints verbatim.
 */
static uint32_t k93_wd_utf8_decode(const uint8_t *s, size_t *out_adv) {
    uint8_t c0 = s[0];
    if (c0 < 0x80u) {
        *out_adv = 1;
        return (uint32_t)c0;
    }
    if ((c0 & 0xE0u) == 0xC0u && (s[1] & 0xC0u) == 0x80u) {
        *out_adv = 2;
        return ((uint32_t)(c0 & 0x1Fu) << 6) | (uint32_t)(s[1] & 0x3Fu);
    }
    if ((c0 & 0xF0u) == 0xE0u && (s[1] & 0xC0u) == 0x80u && (s[2] & 0xC0u) == 0x80u) {
        *out_adv = 3;
        return ((uint32_t)(c0 & 0x0Fu) << 12) |
               ((uint32_t)(s[1] & 0x3Fu) << 6) |
               (uint32_t)(s[2] & 0x3Fu);
    }
    if ((c0 & 0xF8u) == 0xF0u && (s[1] & 0xC0u) == 0x80u &&
        (s[2] & 0xC0u) == 0x80u && (s[3] & 0xC0u) == 0x80u) {
        *out_adv = 4;
        return ((uint32_t)(c0 & 0x07u) << 18) |
               ((uint32_t)(s[1] & 0x3Fu) << 12) |
               ((uint32_t)(s[2] & 0x3Fu) << 6) |
               (uint32_t)(s[3] & 0x3Fu);
    }
    *out_adv = 1;
    return (uint32_t)c0;
}

static size_t k93_wd_utf8_encode(uint32_t cp, uint8_t *out, size_t avail) {
    if (cp < 0x80u) {
        if (avail < 1) return 0;
        out[0] = (uint8_t)cp;
        return 1;
    }
    if (cp < 0x800u) {
        if (avail < 2) return 0;
        out[0] = (uint8_t)(0xC0u | (cp >> 6));
        out[1] = (uint8_t)(0x80u | (cp & 0x3Fu));
        return 2;
    }
    if (cp < 0x10000u) {
        if (avail < 3) return 0;
        out[0] = (uint8_t)(0xE0u | (cp >> 12));
        out[1] = (uint8_t)(0x80u | ((cp >> 6) & 0x3Fu));
        out[2] = (uint8_t)(0x80u | (cp & 0x3Fu));
        return 3;
    }
    if (avail < 4) return 0;
    out[0] = (uint8_t)(0xF0u | (cp >> 18));
    out[1] = (uint8_t)(0x80u | ((cp >> 12) & 0x3Fu));
    out[2] = (uint8_t)(0x80u | ((cp >> 6) & 0x3Fu));
    out[3] = (uint8_t)(0x80u | (cp & 0x3Fu));
    return 4;
}

static uint32_t k93_wd_fold_codepoint(uint32_t cp) {
    if (cp >= 'A' && cp <= 'Z') return cp + 32u;

    /* Cyrillic uppercase А-Я -> а-я, Ё -> ё */
    if (cp >= 0x0410u && cp <= 0x042Fu) return cp + 0x20u;
    if (cp == 0x0401u) return 0x0451u;

    /* Greek uppercase Α-Ω -> α-ω + accented Greek */
    if (cp >= 0x0391u && cp <= 0x03A9u) return cp + 0x20u;
    switch (cp) {
        case 0x0386u: case 0x03ACu: return 0x03B1u; /* Ά/ά -> α */
        case 0x0388u: case 0x03ADu: return 0x03B5u; /* Έ/έ -> ε */
        case 0x0389u: case 0x03AEu: return 0x03B7u; /* Ή/ή -> η */
        case 0x038Au: case 0x03AFu: return 0x03B9u; /* Ί/ί -> ι */
        case 0x038Cu: case 0x03CCu: return 0x03BFu; /* Ό/ό -> ο */
        case 0x038Eu: case 0x03CDu: return 0x03C5u; /* Ύ/ύ -> υ */
        case 0x038Fu: case 0x03CEu: return 0x03C9u; /* Ώ/ώ -> ω */
        default: break;
    }

    /* Latin-1 & Latin Extended-A diacritic folding for accent-insensitive search */
    switch (cp) {
        case 0x00C0u: case 0x00C1u: case 0x00C2u: case 0x00C3u: case 0x00C4u: case 0x00C5u:
        case 0x00E0u: case 0x00E1u: case 0x00E2u: case 0x00E3u: case 0x00E4u: case 0x00E5u:
        case 0x0104u: case 0x0105u: return 'a';
        case 0x00C7u: case 0x00E7u: case 0x0106u: case 0x0107u: case 0x010Cu: case 0x010Du: return 'c';
        case 0x00C8u: case 0x00C9u: case 0x00CAu: case 0x00CBu:
        case 0x00E8u: case 0x00E9u: case 0x00EAu: case 0x00EBu:
        case 0x0118u: case 0x0119u: return 'e';
        case 0x00CCu: case 0x00CDu: case 0x00CEu: case 0x00CFu:
        case 0x00ECu: case 0x00EDu: case 0x00EEu: case 0x00EFu:
        case 0x0130u: case 0x0131u: return 'i';
        case 0x0141u: case 0x0142u: return 'l';
        case 0x00D1u: case 0x00F1u: case 0x0143u: case 0x0144u: return 'n';
        case 0x00D2u: case 0x00D3u: case 0x00D4u: case 0x00D5u: case 0x00D6u:
        case 0x00F2u: case 0x00F3u: case 0x00F4u: case 0x00F5u: case 0x00F6u: return 'o';
        case 0x015Au: case 0x015Bu: case 0x0160u: case 0x0161u: case 0x015Eu: case 0x015Fu: return 's';
        case 0x00D9u: case 0x00DAu: case 0x00DBu: case 0x00DCu:
        case 0x00F9u: case 0x00FAu: case 0x00FBu: case 0x00FCu:
        case 0x0172u: case 0x0173u: return 'u';
        case 0x0179u: case 0x017Au: case 0x017Bu: case 0x017Cu: case 0x017Du: case 0x017Eu: return 'z';
        default: break;
    }
    return cp;
}

static size_t k93_wd_fold_utf8(const char *src, char *dst, size_t dst_size) {
    if (!dst || dst_size == 0) return 0;
    if (!src) {
        dst[0] = '\0';
        return 0;
    }
    const uint8_t *p = (const uint8_t *)src;
    size_t out = 0;
    while (*p && out + 1 < dst_size) {
        size_t adv = 1;
        uint32_t cp = k93_wd_utf8_decode(p, &adv);
        p += adv;
        cp = k93_wd_fold_codepoint(cp);
        size_t wrote = k93_wd_utf8_encode(cp, (uint8_t *)(dst + out), dst_size - 1u - out);
        if (wrote == 0) break;
        out += wrote;
    }
    dst[out] = '\0';
    return out;
}

int k93_wikdict_entry_matches_query(const K93WikDictEntry *entry, const char *query) {
    if (!entry) return 0;
    if (!query || !query[0]) return 1;

    char folded_query[256];
    k93_wd_fold_utf8(query, folded_query, sizeof(folded_query));

    /* Check if query is all whitespace */
    const char *q = folded_query;
    while (*q && k93_wd_is_space(*q)) q++;
    if (!*q) return 1;

    const K93WikDictLanguage *srcLang = k93_wikdict_find_language(entry->src);
    const K93WikDictLanguage *dstLang = k93_wikdict_find_language(entry->dst);

    char raw_haystack[256];
    snprintf(raw_haystack, sizeof(raw_haystack),
             "%c%c-%c%c %c%c %c%c %s %s to %s %s",
             entry->src[0], entry->src[1], entry->dst[0], entry->dst[1],
             entry->src[0], entry->src[1],
             entry->dst[0], entry->dst[1],
             srcLang ? srcLang->english : "",
             srcLang ? srcLang->native : "",
             dstLang ? dstLang->english : "",
             dstLang ? dstLang->native : "");

    char folded_haystack[256];
    k93_wd_fold_utf8(raw_haystack, folded_haystack, sizeof(folded_haystack));

    /* Every whitespace-separated query token must match somewhere in the folded haystack */
    while (*q) {
        while (*q && k93_wd_is_space(*q)) q++;
        if (!*q) break;
        const char *tok_start = q;
        while (*q && !k93_wd_is_space(*q)) q++;
        size_t tok_len = (size_t)(q - tok_start);
        if (tok_len == 0) continue;

        char tok[128];
        if (tok_len >= sizeof(tok)) tok_len = sizeof(tok) - 1u;
        memcpy(tok, tok_start, tok_len);
        tok[tok_len] = '\0';

        /* Allow arrow separator "->" cleanly */
        if (strcmp(tok, "->") == 0) continue;

        if (strstr(folded_haystack, tok) == NULL) {
            return 0;
        }
    }
    return 1;
}

uint32_t k93_wikdict_filter(const K93WikDictIndex *index,
                            const char *query,
                            uint16_t *out_indices,
                            uint32_t max_out) {
    if (!index) return 0;
    uint32_t n = index->count;
    if (n > K93_WIKDICT_MAX_ENTRIES) n = K93_WIKDICT_MAX_ENTRIES;
    uint32_t matched = 0;
    for (uint32_t i = 0; i < n; i++) {
        if (k93_wikdict_entry_matches_query(&index->entries[i], query)) {
            if (out_indices && matched < max_out) {
                out_indices[matched] = (uint16_t)i;
            }
            matched++;
        }
    }
    return matched;
}

#include "K93DiscoverCore.h"

#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int dc_is_finite(double x) {
    return (x == x) && ((x - x) == 0.0);
}

/* ============================================================================
 * Portable C99 String & Dynamic Buffer Utilities
 * ============================================================================ */

static int dc_tolower_ascii(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ? (int)(c + ('a' - 'A')) : (int)c;
}

static int dc_strcasecmp(const char *a, const char *b) {
    if (!a && !b) return 0;
    if (!a) return -1;
    if (!b) return 1;
    while (*a && *b) {
        int ca = dc_tolower_ascii((unsigned char)*a);
        int cb = dc_tolower_ascii((unsigned char)*b);
        if (ca != cb) return ca - cb;
        a++;
        b++;
    }
    return dc_tolower_ascii((unsigned char)*a) - dc_tolower_ascii((unsigned char)*b);
}

static int dc_strncasecmp(const char *a, const char *b, size_t n) {
    if (n == 0) return 0;
    if (!a && !b) return 0;
    if (!a) return -1;
    if (!b) return 1;
    for (size_t i = 0; i < n; i++) {
        int ca = dc_tolower_ascii((unsigned char)a[i]);
        int cb = dc_tolower_ascii((unsigned char)b[i]);
        if (ca != cb) return ca - cb;
        if (a[i] == '\0') return 0;
    }
    return 0;
}

static const char *dc_strcasestr(const char *haystack, const char *needle) {
    if (!haystack || !needle) return NULL;
    size_t nlen = strlen(needle);
    if (nlen == 0) return haystack;
    size_t hlen = strlen(haystack);
    if (nlen > hlen) return NULL;
    for (size_t i = 0; i + nlen <= hlen; i++) {
        if (dc_strncasecmp(haystack + i, needle, nlen) == 0) {
            return haystack + i;
        }
    }
    return NULL;
}

static char *dc_strndup(const char *s, size_t n) {
    if (!s) return NULL;
    char *copy = (char *)malloc(n + 1U);
    if (!copy) return NULL;
    if (n > 0) memcpy(copy, s, n);
    copy[n] = '\0';
    return copy;
}

static char *dc_strdup(const char *s) {
    if (!s) return NULL;
    return dc_strndup(s, strlen(s));
}

static void dc_set_str(char **dst, const char *src) {
    if (!dst) return;
    char *copy = src ? dc_strdup(src) : NULL;
    free(*dst);
    *dst = copy;
}

static void dc_set_str_nonempty(char **dst, const char *src) {
    if (!dst || !src || src[0] == '\0') return;
    dc_set_str(dst, src);
}

static int dc_has_suffix_ci(const char *s, const char *suffix) {
    if (!s || !suffix) return 0;
    size_t slen = strlen(s);
    size_t flen = strlen(suffix);
    if (flen > slen) return 0;
    return dc_strncasecmp(s + slen - flen, suffix, flen) == 0;
}

typedef struct {
    char *data;
    size_t len;
    size_t cap;
    int failed;
} DcBuf;

static void dc_buf_init(DcBuf *b) {
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
    b->failed = 0;
}

static void dc_buf_free(DcBuf *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
    b->failed = 0;
}

static int dc_buf_reserve(DcBuf *b, size_t extra) {
    if (b->failed) return 0;
    if (extra > SIZE_MAX - b->len - 1U) {
        b->failed = 1;
        return 0;
    }
    size_t need = b->len + extra + 1U;
    if (need <= b->cap) return 1;
    size_t next = b->cap ? b->cap : 64U;
    while (next < need) {
        if (next > SIZE_MAX / 2U) {
            next = need;
            break;
        }
        next *= 2U;
    }
    char *p = (char *)realloc(b->data, next);
    if (!p) {
        b->failed = 1;
        return 0;
    }
    b->data = p;
    b->cap = next;
    return 1;
}

static int dc_buf_append(DcBuf *b, const char *s, size_t n) {
    if (n == 0) {
        if (!b->data) {
            if (!dc_buf_reserve(b, 0)) return 0;
            b->data[0] = '\0';
        }
        return 1;
    }
    if (!dc_buf_reserve(b, n)) return 0;
    memcpy(b->data + b->len, s, n);
    b->len += n;
    b->data[b->len] = '\0';
    return 1;
}

static int dc_buf_append_str(DcBuf *b, const char *s) {
    if (!s) return 1;
    return dc_buf_append(b, s, strlen(s));
}

static int dc_buf_append_char(DcBuf *b, char c) {
    return dc_buf_append(b, &c, 1U);
}

static size_t dc_encode_utf8(uint32_t cp, char out[4]) {
    if (cp <= 0x7FU) {
        out[0] = (char)cp;
        return 1U;
    } else if (cp <= 0x7FFU) {
        out[0] = (char)(0xC0U | ((cp >> 6) & 0x1FU));
        out[1] = (char)(0x80U | (cp & 0x3FU));
        return 2U;
    } else if (cp <= 0xFFFFU) {
        if (cp >= 0xD800U && cp <= 0xDFFFU) cp = 0xFFFDU;
        out[0] = (char)(0xE0U | ((cp >> 12) & 0x0FU));
        out[1] = (char)(0x80U | ((cp >> 6) & 0x3FU));
        out[2] = (char)(0x80U | (cp & 0x3FU));
        return 3U;
    } else if (cp <= 0x10FFFFU) {
        out[0] = (char)(0xF0U | ((cp >> 18) & 0x07U));
        out[1] = (char)(0x80U | ((cp >> 12) & 0x3FU));
        out[2] = (char)(0x80U | ((cp >> 6) & 0x3FU));
        out[3] = (char)(0x80U | (cp & 0x3FU));
        return 4U;
    }
    out[0] = (char)0xEF;
    out[1] = (char)0xBF;
    out[2] = (char)0xBD;
    return 3U;
}

static int dc_decode_xml_entity(const char *name, size_t len, uint32_t *out_cp) {
    if (len == 0) return 0;
    if (name[0] == '#') {
        if (len < 2) return 0;
        uint32_t val = 0;
        if (name[1] == 'x' || name[1] == 'X') {
            if (len < 3) return 0;
            for (size_t i = 2; i < len; i++) {
                char c = name[i];
                uint32_t d;
                if (c >= '0' && c <= '9') d = (uint32_t)(c - '0');
                else if (c >= 'a' && c <= 'f') d = (uint32_t)(c - 'a' + 10);
                else if (c >= 'A' && c <= 'F') d = (uint32_t)(c - 'A' + 10);
                else return 0;
                if (val > 0x10FFFFU) return 0;
                val = (val << 4) | d;
            }
        } else {
            for (size_t i = 1; i < len; i++) {
                char c = name[i];
                if (c < '0' || c > '9') return 0;
                if (val > 0x10FFFFU) return 0;
                val = val * 10U + (uint32_t)(c - '0');
            }
        }
        if (val == 0 || val > 0x10FFFFU) return 0;
        *out_cp = val;
        return 1;
    }
    if (len == 3 && memcmp(name, "amp", 3) == 0)  { *out_cp = '&'; return 1; }
    if (len == 2 && memcmp(name, "lt", 2) == 0)   { *out_cp = '<'; return 1; }
    if (len == 2 && memcmp(name, "gt", 2) == 0)   { *out_cp = '>'; return 1; }
    if (len == 4 && memcmp(name, "quot", 4) == 0) { *out_cp = '"'; return 1; }
    if (len == 4 && memcmp(name, "apos", 4) == 0) { *out_cp = '\''; return 1; }
    if (len == 4 && memcmp(name, "nbsp", 4) == 0) { *out_cp = ' '; return 1; }
    return 0;
}

static char *dc_decode_xml_entities_alloc(const char *src, size_t len) {
    DcBuf b;
    dc_buf_init(&b);
    if (!dc_buf_reserve(&b, len)) return NULL;
    size_t i = 0;
    while (i < len) {
        if (src[i] == '&') {
            size_t semi = i + 1;
            size_t lim = (i + 16U < len) ? (i + 16U) : len;
            while (semi < lim && src[semi] != ';' && src[semi] != '&' && src[semi] != '<') {
                semi++;
            }
            if (semi < lim && src[semi] == ';') {
                uint32_t cp = 0;
                if (dc_decode_xml_entity(src + i + 1, semi - (i + 1), &cp)) {
                    char utf8[4];
                    size_t ulen = dc_encode_utf8(cp, utf8);
                    if (!dc_buf_append(&b, utf8, ulen)) {
                        dc_buf_free(&b);
                        return NULL;
                    }
                    i = semi + 1;
                    continue;
                }
            }
        }
        if (!dc_buf_append_char(&b, src[i++])) {
            dc_buf_free(&b);
            return NULL;
        }
    }
    if (!b.data) return dc_strdup("");
    return b.data;
}

/* Decodes XML entities, strips HTML tags, and collapses whitespace cleanly. */
static char *dc_clean_text_alloc(const char *src, size_t len, int strip_html) {
    if (!src || len == 0) return dc_strdup("");
    char *decoded = dc_decode_xml_entities_alloc(src, len);
    if (!decoded) return NULL;

    size_t dlen = strlen(decoded);
    DcBuf out;
    dc_buf_init(&out);
    if (!dc_buf_reserve(&out, dlen)) {
        free(decoded);
        return NULL;
    }

    int last_space = 1;
    size_t i = 0;
    while (i < dlen) {
        if (strip_html && decoded[i] == '<') {
            size_t j = i + 1;
            char quote = 0;
            while (j < dlen) {
                char c = decoded[j];
                if (quote) {
                    if (c == quote) quote = 0;
                } else if (c == '"' || c == '\'') {
                    quote = c;
                } else if (c == '>') {
                    break;
                }
                j++;
            }
            if (j < dlen && decoded[j] == '>') {
                if (!last_space) {
                    dc_buf_append_char(&out, ' ');
                    last_space = 1;
                }
                i = j + 1;
                continue;
            }
        }
        unsigned char c = (unsigned char)decoded[i++];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            if (!last_space) {
                dc_buf_append_char(&out, ' ');
                last_space = 1;
            }
        } else {
            dc_buf_append_char(&out, (char)c);
            last_space = 0;
        }
    }
    free(decoded);

    if (out.failed) {
        dc_buf_free(&out);
        return NULL;
    }
    while (out.len > 0 && out.data[out.len - 1] == ' ') {
        out.data[--out.len] = '\0';
    }
    if (!out.data) return dc_strdup("");
    return out.data;
}

static char *dc_escape_url_spaces(const char *url) {
    if (!url) return NULL;
    DcBuf b;
    dc_buf_init(&b);
    for (size_t i = 0; url[i] != '\0'; i++) {
        if (url[i] == ' ') {
            if (!dc_buf_append(&b, "%20", 3U)) { dc_buf_free(&b); return NULL; }
        } else {
            if (!dc_buf_append_char(&b, url[i])) { dc_buf_free(&b); return NULL; }
        }
    }
    return b.data ? b.data : dc_strdup("");
}

/* ============================================================================
 * Feed / Entry / Link Memory Management
 * ============================================================================ */

static void dc_link_free(K93DiscoverLink *lk) {
    if (!lk) return;
    free(lk->href);
    free(lk->rel);
    free(lk->mime_type);
    free(lk->format);
    free(lk->title);
    memset(lk, 0, sizeof(*lk));
}

static void dc_entry_free(K93DiscoverEntry *e) {
    if (!e) return;
    free(e->title);
    free(e->author);
    free(e->summary);
    free(e->cover_url);
    free(e->download_url);
    free(e->format);
    free(e->language);
    free(e->duration);
    free(e->identifier);
    free(e->navigation_url);
    for (size_t i = 0; i < e->link_count; i++) {
        dc_link_free(&e->links[i]);
    }
    free(e->links);
    memset(e, 0, sizeof(*e));
}

void k93_discover_feed_init(K93DiscoverFeed *feed) {
    if (!feed) return;
    memset(feed, 0, sizeof(*feed));
    feed->total_results = -1;
}

void k93_discover_feed_free(K93DiscoverFeed *feed) {
    if (!feed) return;
    free(feed->title);
    free(feed->base_url);
    free(feed->next_page_url);
    free(feed->search_template_url);
    for (size_t i = 0; i < feed->entry_count; i++) {
        dc_entry_free(&feed->entries[i]);
    }
    free(feed->entries);
    memset(feed, 0, sizeof(*feed));
    feed->total_results = -1;
}

static K93DiscoverEntry *dc_feed_push_entry(K93DiscoverFeed *feed) {
    if (feed->entry_count >= feed->entry_cap) {
        size_t next = feed->entry_cap ? (feed->entry_cap * 2U) : 16U;
        if (next > 8192U) return NULL;
        K93DiscoverEntry *arr = (K93DiscoverEntry *)realloc(feed->entries, next * sizeof(K93DiscoverEntry));
        if (!arr) return NULL;
        feed->entries = arr;
        feed->entry_cap = next;
    }
    K93DiscoverEntry *e = &feed->entries[feed->entry_count++];
    memset(e, 0, sizeof(*e));
    return e;
}

static K93DiscoverLink *dc_entry_push_link(K93DiscoverEntry *e) {
    if (e->link_count >= e->link_cap) {
        size_t next = e->link_cap ? (e->link_cap * 2U) : 4U;
        if (next > 128U) return NULL;
        K93DiscoverLink *arr = (K93DiscoverLink *)realloc(e->links, next * sizeof(K93DiscoverLink));
        if (!arr) return NULL;
        e->links = arr;
        e->link_cap = next;
    }
    K93DiscoverLink *lk = &e->links[e->link_count++];
    memset(lk, 0, sizeof(*lk));
    return lk;
}

static void dc_entry_append_author(K93DiscoverEntry *e, const char *name) {
    if (!e || !name || name[0] == '\0') return;
    if (!e->author || e->author[0] == '\0') {
        dc_set_str(&e->author, name);
        return;
    }
    size_t cur = strlen(e->author);
    size_t add = strlen(name);
    char *joined = (char *)malloc(cur + 2U + add + 1U);
    if (!joined) return;
    memcpy(joined, e->author, cur);
    joined[cur] = ',';
    joined[cur + 1] = ' ';
    memcpy(joined + cur + 2, name, add + 1U);
    free(e->author);
    e->author = joined;
}

/* ============================================================================
 * Format Inference & Acquisition Priority
 * ============================================================================ */

static const char *dc_infer_format(const char *mime, const char *href) {
    if (mime && mime[0] != '\0') {
        if (dc_strcasestr(mime, "epub"))           return "EPUB";
        if (dc_strcasestr(mime, "pdf"))            return "PDF";
        if (dc_strcasestr(mime, "djvu"))           return "DJVU";
        if (dc_strcasestr(mime, "comicbook+zip") || dc_strcasestr(mime, "cbz")) return "CBZ";
        if (dc_strcasestr(mime, "fictionbook") || dc_strcasestr(mime, "fb2"))   return "FB2";
        if (dc_strcasestr(mime, "mobipocket") || dc_strcasestr(mime, "kindle")) return "MOBI";
        if (dc_strcasestr(mime, "rtf"))            return "RTF";
        if (dc_strcasestr(mime, "wordprocessingml")) return "DOCX";
        if (dc_strcasestr(mime, "audio/mp4") || dc_strcasestr(mime, "m4b"))     return "M4B";
        if (dc_strcasestr(mime, "audio/mpeg") || dc_strcasestr(mime, "audio/mp3")) return "MP3";
        if (dc_strcasestr(mime, "markdown"))       return "MD";
        if (dc_strcasestr(mime, "text/plain"))     return "TXT";
        if (dc_strcasestr(mime, "text/html") || dc_strcasestr(mime, "xhtml"))   return "HTML";
        if (dc_strcasestr(mime, "application/zip")) return "ZIP";
        if (dc_strcasestr(mime, "x-zim") || dc_strcasestr(mime, "zim"))         return "ZIM";
    }
    if (href && href[0] != '\0') {
        /* Strip query and fragment to inspect path suffix */
        const char *q = strpbrk(href, "?#");
        size_t plen = q ? (size_t)(q - href) : strlen(href);
        char path_tail[32];
        size_t take = (plen < sizeof(path_tail) - 1U) ? plen : (sizeof(path_tail) - 1U);
        memcpy(path_tail, href + plen - take, take);
        path_tail[take] = '\0';

        if (dc_has_suffix_ci(path_tail, ".epub") || dc_strcasestr(href, ".epub")) return "EPUB";
        if (dc_has_suffix_ci(path_tail, ".pdf"))   return "PDF";
        if (dc_has_suffix_ci(path_tail, ".djvu") || dc_has_suffix_ci(path_tail, ".djv")) return "DJVU";
        if (dc_has_suffix_ci(path_tail, ".cbz"))   return "CBZ";
        if (dc_has_suffix_ci(path_tail, ".fb2") || dc_has_suffix_ci(path_tail, ".fb2.zip")) return "FB2";
        if (dc_has_suffix_ci(path_tail, ".mobi") || dc_has_suffix_ci(path_tail, ".azw") ||
            dc_has_suffix_ci(path_tail, ".azw3") || dc_has_suffix_ci(path_tail, ".prc")) return "MOBI";
        if (dc_has_suffix_ci(path_tail, ".m4b") || dc_has_suffix_ci(path_tail, ".m4a")) return "M4B";
        if (dc_has_suffix_ci(path_tail, ".mp3"))   return "MP3";
        if (dc_has_suffix_ci(path_tail, ".docx"))  return "DOCX";
        if (dc_has_suffix_ci(path_tail, ".rtf"))   return "RTF";
        if (dc_has_suffix_ci(path_tail, ".md"))    return "MD";
        if (dc_has_suffix_ci(path_tail, ".txt"))   return "TXT";
        if (dc_has_suffix_ci(path_tail, ".zip"))   return "ZIP";
        if (dc_has_suffix_ci(path_tail, ".zim"))   return "ZIM";
        if (dc_has_suffix_ci(path_tail, ".html") || dc_has_suffix_ci(path_tail, ".htm")) return "HTML";
    }
    return "";
}

static int dc_format_priority(const char *fmt, const char *mime, const char *href, const char *title) {
    if (!fmt || fmt[0] == '\0') return 0;
    if (dc_strcasecmp(fmt, "EPUB") == 0) {
        /* Prefer standard compatible EPUB over kepub / advanced / noimages */
        if ((mime && dc_strcasestr(mime, "kepub")) ||
            (href && dc_strcasestr(href, "kepub"))) return 85;
        if (href && dc_strcasestr(href, "_advanced.epub")) return 92;
        if (title && dc_strcasestr(title, "compatible")) return 105;
        return 100;
    }
    if (dc_strcasecmp(fmt, "PDF") == 0)  return 80;
    if (dc_strcasecmp(fmt, "DJVU") == 0) return 75;
    if (dc_strcasecmp(fmt, "FB2") == 0)  return 72;
    if (dc_strcasecmp(fmt, "CBZ") == 0)  return 70;
    if (dc_strcasecmp(fmt, "MOBI") == 0) return 65;
    if (dc_strcasecmp(fmt, "M4B") == 0)  return 62;
    if (dc_strcasecmp(fmt, "MP3") == 0)  return 60;
    if (dc_strcasecmp(fmt, "ZIP") == 0)  return 55;
    if (dc_strcasecmp(fmt, "DOCX") == 0) return 50;
    if (dc_strcasecmp(fmt, "RTF") == 0)  return 48;
    if (dc_strcasecmp(fmt, "MD") == 0)   return 42;
    if (dc_strcasecmp(fmt, "TXT") == 0)  return 40;
    if (dc_strcasecmp(fmt, "HTML") == 0) return 20;
    if (dc_strcasecmp(fmt, "ZIM") == 0)  return 10;
    return 5;
}

static void dc_entry_finalize_links(K93DiscoverEntry *e) {
    int best_prio = -1;
    const K93DiscoverLink *best_acq = NULL;
    const K93DiscoverLink *first_nav = NULL;

    for (size_t i = 0; i < e->link_count; i++) {
        const K93DiscoverLink *lk = &e->links[i];
        if (lk->is_acquisition && lk->href && lk->href[0] != '\0') {
            int p = dc_format_priority(lk->format, lk->mime_type, lk->href, lk->title);
            if (p > best_prio) {
                best_prio = p;
                best_acq = lk;
            }
        } else if (lk->is_navigation && !first_nav && lk->href && lk->href[0] != '\0') {
            first_nav = lk;
        }
    }

    if (best_acq) {
        if (!e->download_url || e->download_url[0] == '\0') {
            dc_set_str(&e->download_url, best_acq->href);
        }
        if (!e->format || e->format[0] == '\0') {
            dc_set_str(&e->format, (best_acq->format && best_acq->format[0]) ? best_acq->format : "EPUB");
        }
        e->is_navigation = 0;
    } else if (first_nav) {
        dc_set_str(&e->navigation_url, first_nav->href);
        e->is_navigation = 1;
    }
}

/* ============================================================================
 * URL Resolution, Percent-Encoding & Search Template Expansion
 * ============================================================================ */

static int dc_is_url_unreserved(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ||
           (c >= 'a' && c <= 'z') ||
           (c >= '0' && c <= '9') ||
           c == '-' || c == '_' || c == '.' || c == '~';
}

int k93_discover_url_encode(const char *src, char *dst, size_t dst_cap) {
    static const char hex[] = "0123456789ABCDEF";
    if (!src || !dst || dst_cap == 0) return -1;
    size_t out = 0;
    for (size_t i = 0; src[i] != '\0'; i++) {
        unsigned char c = (unsigned char)src[i];
        if (dc_is_url_unreserved(c)) {
            if (out + 1U >= dst_cap) return -1;
            dst[out++] = (char)c;
        } else {
            if (out + 3U >= dst_cap) return -1;
            dst[out++] = '%';
            dst[out++] = hex[(c >> 4) & 0x0FU];
            dst[out++] = hex[c & 0x0FU];
        }
    }
    dst[out] = '\0';
    return 0;
}

static int dc_has_scheme(const char *url) {
    if (!url || !isalpha((unsigned char)url[0])) return 0;
    const char *p = url + 1;
    while (*p && (isalnum((unsigned char)*p) || *p == '+' || *p == '-' || *p == '.')) {
        p++;
    }
    return (*p == ':');
}

static int dc_is_http_url(const char *url) {
    if (!url) return 0;
    return (dc_strncasecmp(url, "http://", 7U) == 0 ||
            dc_strncasecmp(url, "https://", 8U) == 0);
}

int k93_discover_resolve_url(const char *base_url,
                             const char *href,
                             char *out_url,
                             size_t out_cap) {
    if (!href || !out_url || out_cap == 0) return -1;
    out_url[0] = '\0';
    /* Trim leading/trailing whitespace */
    while (*href && isspace((unsigned char)*href)) href++;
    size_t hlen = strlen(href);
    while (hlen > 0 && isspace((unsigned char)href[hlen - 1])) hlen--;
    if (hlen == 0) {
        return -1;
    }

    char *trimmed = dc_strndup(href, hlen);
    if (!trimmed) return -1;

    if (dc_has_scheme(trimmed) || !base_url || base_url[0] == '\0') {
        int rc = (dc_is_http_url(trimmed) && strlen(trimmed) < out_cap) ? 0 : -1;
        if (rc == 0) strcpy(out_url, trimmed);
        free(trimmed);
        return rc;
    }

    if (!dc_is_http_url(base_url)) {
        free(trimmed);
        return -1;
    }

    const char *scheme_sep = strstr(base_url, "://");
    if (!scheme_sep) {
        free(trimmed);
        return -1;
    }

    size_t scheme_len = (size_t)(scheme_sep - base_url);
    const char *auth_start = scheme_sep + 3;
    const char *path_start = strpbrk(auth_start, "/?#");
    size_t origin_len = path_start ? (size_t)(path_start - base_url) : strlen(base_url);

    DcBuf res;
    dc_buf_init(&res);

    if (trimmed[0] == '/' && trimmed[1] == '/') {
        /* Protocol-relative */
        dc_buf_append(&res, base_url, scheme_len);
        dc_buf_append_char(&res, ':');
        dc_buf_append_str(&res, trimmed);
    } else if (trimmed[0] == '/') {
        /* Root-relative */
        dc_buf_append(&res, base_url, origin_len);
        dc_buf_append_str(&res, trimmed);
    } else if (trimmed[0] == '?') {
        /* Query-relative */
        const char *q = strpbrk(base_url, "?#");
        size_t prefix_len = q ? (size_t)(q - base_url) : strlen(base_url);
        dc_buf_append(&res, base_url, prefix_len);
        dc_buf_append_str(&res, trimmed);
    } else if (trimmed[0] == '#') {
        const char *h = strchr(base_url, '#');
        size_t prefix_len = h ? (size_t)(h - base_url) : strlen(base_url);
        dc_buf_append(&res, base_url, prefix_len);
        dc_buf_append_str(&res, trimmed);
    } else {
        /* Path-relative: merge with base directory and collapse . / .. */
        const char *base_path = (path_start && *path_start == '/') ? path_start : "/";
        const char *base_path_end = strpbrk(base_path, "?#");
        size_t bp_len = base_path_end ? (size_t)(base_path_end - base_path) : strlen(base_path);
        const char *last_slash = NULL;
        for (size_t i = 0; i < bp_len; i++) {
            if (base_path[i] == '/') last_slash = base_path + i;
        }
        size_t dir_len = last_slash ? (size_t)(last_slash - base_path) + 1U : 1U;

        const char *href_qf = strpbrk(trimmed, "?#");
        size_t href_path_len = href_qf ? (size_t)(href_qf - trimmed) : strlen(trimmed);

        DcBuf merged;
        dc_buf_init(&merged);
        if (last_slash) {
            dc_buf_append(&merged, base_path, dir_len);
        } else {
            dc_buf_append_char(&merged, '/');
        }
        dc_buf_append(&merged, trimmed, href_path_len);

        if (merged.failed) {
            dc_buf_free(&merged);
            dc_buf_free(&res);
            free(trimmed);
            return -1;
        }

        const char *segs[128];
        size_t seg_lens[128];
        size_t seg_count = 0;
        int trailing_slash = (merged.len > 0 && merged.data[merged.len - 1] == '/');

        const char *p = merged.data ? merged.data : "";
        while (*p) {
            while (*p == '/') p++;
            if (!*p) break;
            const char *s = p;
            while (*p && *p != '/') p++;
            size_t slen = (size_t)(p - s);
            if (slen == 1 && s[0] == '.') {
                continue;
            } else if (slen == 2 && s[0] == '.' && s[1] == '.') {
                if (seg_count > 0) seg_count--;
            } else if (seg_count < 128) {
                segs[seg_count] = s;
                seg_lens[seg_count] = slen;
                seg_count++;
            }
        }

        dc_buf_append(&res, base_url, origin_len);
        if (seg_count == 0) {
            dc_buf_append_char(&res, '/');
        } else {
            for (size_t i = 0; i < seg_count; i++) {
                dc_buf_append_char(&res, '/');
                dc_buf_append(&res, segs[i], seg_lens[i]);
            }
            if (trailing_slash) {
                dc_buf_append_char(&res, '/');
            }
        }
        if (href_qf) {
            dc_buf_append_str(&res, href_qf);
        }
        dc_buf_free(&merged);
    }

    free(trimmed);

    if (res.failed || !res.data || res.len >= out_cap || !dc_is_http_url(res.data)) {
        dc_buf_free(&res);
        return -1;
    }
    memcpy(out_url, res.data, res.len + 1U);
    dc_buf_free(&res);
    return 0;
}

int k93_discover_expand_search_url(const char *template_url,
                                   const char *query,
                                   char *out_url,
                                   size_t out_cap) {
    if (!template_url || template_url[0] == '\0' || !out_url || out_cap == 0) return -1;
    const char *q = query ? query : "";

    char encoded[1024];
    if (k93_discover_url_encode(q, encoded, sizeof(encoded)) != 0) return -1;

    DcBuf b;
    dc_buf_init(&b);
    int replaced = 0;

    const char *p = template_url;
    while (*p) {
        if (*p == '{') {
            const char *close = strchr(p + 1, '}');
            if (close) {
                size_t token_len = (size_t)(close - (p + 1));
                const char *tok = p + 1;
                if (token_len >= 1 && tok[0] == '?') {
                    /* RFC 6570 query template e.g. {?query,language,limit} */
                    const char *vstart = tok + 1;
                    const char *vend = vstart;
                    while (vend < close && *vend != ',' && *vend != '*') vend++;
                    size_t vlen = (size_t)(vend - vstart);
                    if (vlen > 0) {
                        int has_q = (b.data && strchr(b.data, '?') != NULL);
                        dc_buf_append_char(&b, has_q ? '&' : '?');
                        dc_buf_append(&b, vstart, vlen);
                        dc_buf_append_char(&b, '=');
                        dc_buf_append_str(&b, encoded);
                        replaced = 1;
                    }
                    p = close + 1;
                    continue;
                }
                if ((token_len == 11 && dc_strncasecmp(tok, "searchTerms", 11) == 0) ||
                    (token_len == 12 && dc_strncasecmp(tok, "searchTerms?", 12) == 0) ||
                    (token_len == 1 && (tok[0] == 'q' || tok[0] == 'Q')) ||
                    (token_len == 2 && dc_strncasecmp(tok, "q?", 2) == 0) ||
                    (token_len == 5 && dc_strncasecmp(tok, "query", 5) == 0) ||
                    (token_len == 6 && dc_strncasecmp(tok, "query?", 6) == 0)) {
                    dc_buf_append_str(&b, encoded);
                    replaced = 1;
                    p = close + 1;
                    continue;
                }
                /* Drop optional unknown OpenSearch params like {startPage?}, {count?} */
                if (token_len > 0 && tok[token_len - 1] == '?') {
                    p = close + 1;
                    continue;
                }
            }
        }
        dc_buf_append_char(&b, *p++);
    }

    if (!replaced) {
        int has_q = (b.data && strchr(b.data, '?') != NULL);
        dc_buf_append_str(&b, has_q ? "&q=" : "?q=");
        dc_buf_append_str(&b, encoded);
    }

    if (b.failed || !b.data || b.len >= out_cap) {
        dc_buf_free(&b);
        return -1;
    }
    memcpy(out_url, b.data, b.len + 1U);
    dc_buf_free(&b);
    return 0;
}

/* ============================================================================
 * Compact Pure-C99 JSON DOM Parser (Depth-Bounded & Bounds-Checked)
 * ============================================================================ */

#define DC_JSON_MAX_DEPTH 64

typedef enum {
    DC_JSON_NULL   = 0,
    DC_JSON_BOOL   = 1,
    DC_JSON_NUMBER = 2,
    DC_JSON_STRING = 3,
    DC_JSON_ARRAY  = 4,
    DC_JSON_OBJECT = 5
} DcJsonType;

typedef struct DcJsonVal DcJsonVal;

typedef struct {
    char *key;
    DcJsonVal *val;
} DcJsonPair;

struct DcJsonVal {
    DcJsonType type;
    union {
        int b;
        double num;
        char *str;
        struct {
            DcJsonVal **items;
            size_t count;
            size_t cap;
        } arr;
        struct {
            DcJsonPair *pairs;
            size_t count;
            size_t cap;
        } obj;
    } u;
};

typedef struct {
    const char *src;
    size_t len;
    size_t pos;
    int depth;
} DcJsonParser;

static void dc_json_free(DcJsonVal *v) {
    if (!v) return;
    switch (v->type) {
        case DC_JSON_STRING:
            free(v->u.str);
            break;
        case DC_JSON_ARRAY:
            for (size_t i = 0; i < v->u.arr.count; i++) {
                dc_json_free(v->u.arr.items[i]);
            }
            free(v->u.arr.items);
            break;
        case DC_JSON_OBJECT:
            for (size_t i = 0; i < v->u.obj.count; i++) {
                free(v->u.obj.pairs[i].key);
                dc_json_free(v->u.obj.pairs[i].val);
            }
            free(v->u.obj.pairs);
            break;
        default:
            break;
    }
    free(v);
}

static void dc_json_skip_ws(DcJsonParser *p) {
    while (p->pos < p->len) {
        unsigned char c = (unsigned char)p->src[p->pos];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            p->pos++;
        } else {
            break;
        }
    }
}

static int dc_hex_digit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static int dc_json_parse_hex4(DcJsonParser *p, uint32_t *out) {
    if (p->pos + 4U > p->len) return 0;
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) {
        int d = dc_hex_digit(p->src[p->pos++]);
        if (d < 0) return 0;
        v = (v << 4) | (uint32_t)d;
    }
    *out = v;
    return 1;
}

static char *dc_json_parse_string_raw(DcJsonParser *p) {
    if (p->pos >= p->len || p->src[p->pos] != '"') return NULL;
    p->pos++; /* skip '"' */

    DcBuf b;
    dc_buf_init(&b);
    while (p->pos < p->len) {
        char c = p->src[p->pos++];
        if (c == '"') {
            return b.data ? b.data : dc_strdup("");
        }
        if (c == '\\') {
            if (p->pos >= p->len) {
                dc_buf_free(&b);
                return NULL;
            }
            char esc = p->src[p->pos++];
            switch (esc) {
                case '"':  dc_buf_append_char(&b, '"');  break;
                case '\\': dc_buf_append_char(&b, '\\'); break;
                case '/':  dc_buf_append_char(&b, '/');  break;
                case 'b':  dc_buf_append_char(&b, '\b'); break;
                case 'f':  dc_buf_append_char(&b, '\f'); break;
                case 'n':  dc_buf_append_char(&b, '\n'); break;
                case 'r':  dc_buf_append_char(&b, '\r'); break;
                case 't':  dc_buf_append_char(&b, '\t'); break;
                case 'u': {
                    uint32_t cp = 0;
                    if (!dc_json_parse_hex4(p, &cp)) {
                        dc_buf_free(&b);
                        return NULL;
                    }
                    /* Handle UTF-16 surrogate pair */
                    if (cp >= 0xD800U && cp <= 0xDBFFU &&
                        p->pos + 6U <= p->len &&
                        p->src[p->pos] == '\\' && p->src[p->pos + 1] == 'u') {
                        size_t saved = p->pos;
                        p->pos += 2;
                        uint32_t low = 0;
                        if (dc_json_parse_hex4(p, &low) && low >= 0xDC00U && low <= 0xDFFFU) {
                            cp = 0x10000U + (((cp - 0xD800U) << 10) | (low - 0xDC00U));
                        } else {
                            p->pos = saved;
                        }
                    }
                    char utf8[4];
                    size_t ulen = dc_encode_utf8(cp, utf8);
                    dc_buf_append(&b, utf8, ulen);
                    break;
                }
                default:
                    dc_buf_append_char(&b, esc);
                    break;
            }
        } else {
            dc_buf_append_char(&b, c);
        }
        if (b.failed) {
            dc_buf_free(&b);
            return NULL;
        }
    }
    dc_buf_free(&b);
    return NULL;
}

static DcJsonVal *dc_json_parse_value(DcJsonParser *p);

static DcJsonVal *dc_json_parse_array(DcJsonParser *p) {
    if (p->depth >= DC_JSON_MAX_DEPTH) return NULL;
    p->depth++;
    p->pos++; /* skip '[' */

    DcJsonVal *v = (DcJsonVal *)calloc(1, sizeof(DcJsonVal));
    if (!v) { p->depth--; return NULL; }
    v->type = DC_JSON_ARRAY;

    dc_json_skip_ws(p);
    if (p->pos < p->len && p->src[p->pos] == ']') {
        p->pos++;
        p->depth--;
        return v;
    }

    while (p->pos < p->len) {
        dc_json_skip_ws(p);
        DcJsonVal *item = dc_json_parse_value(p);
        if (!item) {
            dc_json_free(v);
            p->depth--;
            return NULL;
        }
        if (v->u.arr.count >= v->u.arr.cap) {
            size_t next = v->u.arr.cap ? v->u.arr.cap * 2U : 8U;
            DcJsonVal **ni = (DcJsonVal **)realloc(v->u.arr.items, next * sizeof(DcJsonVal *));
            if (!ni) {
                dc_json_free(item);
                dc_json_free(v);
                p->depth--;
                return NULL;
            }
            v->u.arr.items = ni;
            v->u.arr.cap = next;
        }
        v->u.arr.items[v->u.arr.count++] = item;

        dc_json_skip_ws(p);
        if (p->pos < p->len && p->src[p->pos] == ',') {
            p->pos++;
            continue;
        }
        if (p->pos < p->len && p->src[p->pos] == ']') {
            p->pos++;
            p->depth--;
            return v;
        }
        break;
    }
    dc_json_free(v);
    p->depth--;
    return NULL;
}

static DcJsonVal *dc_json_parse_object(DcJsonParser *p) {
    if (p->depth >= DC_JSON_MAX_DEPTH) return NULL;
    p->depth++;
    p->pos++; /* skip '{' */

    DcJsonVal *v = (DcJsonVal *)calloc(1, sizeof(DcJsonVal));
    if (!v) { p->depth--; return NULL; }
    v->type = DC_JSON_OBJECT;

    dc_json_skip_ws(p);
    if (p->pos < p->len && p->src[p->pos] == '}') {
        p->pos++;
        p->depth--;
        return v;
    }

    while (p->pos < p->len) {
        dc_json_skip_ws(p);
        char *key = dc_json_parse_string_raw(p);
        if (!key) {
            dc_json_free(v);
            p->depth--;
            return NULL;
        }
        dc_json_skip_ws(p);
        if (p->pos >= p->len || p->src[p->pos] != ':') {
            free(key);
            dc_json_free(v);
            p->depth--;
            return NULL;
        }
        p->pos++; /* skip ':' */
        dc_json_skip_ws(p);
        DcJsonVal *val = dc_json_parse_value(p);
        if (!val) {
            free(key);
            dc_json_free(v);
            p->depth--;
            return NULL;
        }
        if (v->u.obj.count >= v->u.obj.cap) {
            size_t next = v->u.obj.cap ? v->u.obj.cap * 2U : 8U;
            DcJsonPair *np = (DcJsonPair *)realloc(v->u.obj.pairs, next * sizeof(DcJsonPair));
            if (!np) {
                free(key);
                dc_json_free(val);
                dc_json_free(v);
                p->depth--;
                return NULL;
            }
            v->u.obj.pairs = np;
            v->u.obj.cap = next;
        }
        v->u.obj.pairs[v->u.obj.count].key = key;
        v->u.obj.pairs[v->u.obj.count].val = val;
        v->u.obj.count++;

        dc_json_skip_ws(p);
        if (p->pos < p->len && p->src[p->pos] == ',') {
            p->pos++;
            continue;
        }
        if (p->pos < p->len && p->src[p->pos] == '}') {
            p->pos++;
            p->depth--;
            return v;
        }
        break;
    }
    dc_json_free(v);
    p->depth--;
    return NULL;
}

static DcJsonVal *dc_json_parse_value(DcJsonParser *p) {
    dc_json_skip_ws(p);
    if (p->pos >= p->len) return NULL;
    char c = p->src[p->pos];
    if (c == '{') return dc_json_parse_object(p);
    if (c == '[') return dc_json_parse_array(p);
    if (c == '"') {
        char *s = dc_json_parse_string_raw(p);
        if (!s) return NULL;
        DcJsonVal *v = (DcJsonVal *)calloc(1, sizeof(DcJsonVal));
        if (!v) { free(s); return NULL; }
        v->type = DC_JSON_STRING;
        v->u.str = s;
        return v;
    }
    if (p->pos + 4U <= p->len && memcmp(p->src + p->pos, "true", 4) == 0) {
        p->pos += 4U;
        DcJsonVal *v = (DcJsonVal *)calloc(1, sizeof(DcJsonVal));
        if (!v) return NULL;
        v->type = DC_JSON_BOOL;
        v->u.b = 1;
        return v;
    }
    if (p->pos + 5U <= p->len && memcmp(p->src + p->pos, "false", 5) == 0) {
        p->pos += 5U;
        DcJsonVal *v = (DcJsonVal *)calloc(1, sizeof(DcJsonVal));
        if (!v) return NULL;
        v->type = DC_JSON_BOOL;
        v->u.b = 0;
        return v;
    }
    if (p->pos + 4U <= p->len && memcmp(p->src + p->pos, "null", 4) == 0) {
        p->pos += 4U;
        DcJsonVal *v = (DcJsonVal *)calloc(1, sizeof(DcJsonVal));
        if (!v) return NULL;
        v->type = DC_JSON_NULL;
        return v;
    }
    if (c == '-' || (c >= '0' && c <= '9')) {
        size_t start = p->pos;
        if (p->src[p->pos] == '-') p->pos++;
        while (p->pos < p->len && isdigit((unsigned char)p->src[p->pos])) p->pos++;
        if (p->pos < p->len && p->src[p->pos] == '.') {
            p->pos++;
            while (p->pos < p->len && isdigit((unsigned char)p->src[p->pos])) p->pos++;
        }
        if (p->pos < p->len && (p->src[p->pos] == 'e' || p->src[p->pos] == 'E')) {
            p->pos++;
            if (p->pos < p->len && (p->src[p->pos] == '+' || p->src[p->pos] == '-')) p->pos++;
            while (p->pos < p->len && isdigit((unsigned char)p->src[p->pos])) p->pos++;
        }
        size_t nlen = p->pos - start;
        char nbuf[64];
        if (nlen == 0 || nlen >= sizeof(nbuf)) return NULL;
        memcpy(nbuf, p->src + start, nlen);
        nbuf[nlen] = '\0';
        /* Reject incomplete fractional/exponent tails like "1." or "1e" */
        if (!isdigit((unsigned char)nbuf[nlen - 1U])) return NULL;
        char *endp = NULL;
        errno = 0;
        double num = strtod(nbuf, &endp);
        if (endp != nbuf + nlen || errno == ERANGE || !dc_is_finite(num)) return NULL;
        DcJsonVal *v = (DcJsonVal *)calloc(1, sizeof(DcJsonVal));
        if (!v) return NULL;
        v->type = DC_JSON_NUMBER;
        v->u.num = num;
        return v;
    }
    return NULL;
}

static DcJsonVal *dc_json_parse(const char *data, size_t len) {
    if (!data || len == 0) return NULL;
    size_t start = 0;
    if (len >= 3U && (unsigned char)data[0] == 0xEF &&
        (unsigned char)data[1] == 0xBB && (unsigned char)data[2] == 0xBF) {
        start = 3U;
    }
    DcJsonParser p;
    p.src = data;
    p.len = len;
    p.pos = start;
    p.depth = 0;
    return dc_json_parse_value(&p);
}

static const DcJsonVal *dc_json_get(const DcJsonVal *obj, const char *key) {
    if (!obj || obj->type != DC_JSON_OBJECT || !key) return NULL;
    for (size_t i = 0; i < obj->u.obj.count; i++) {
        if (strcmp(obj->u.obj.pairs[i].key, key) == 0) {
            return obj->u.obj.pairs[i].val;
        }
    }
    return NULL;
}

static const char *dc_json_str(const DcJsonVal *v) {
    if (!v || v->type != DC_JSON_STRING) return NULL;
    return v->u.str;
}

static const char *dc_json_first_str(const DcJsonVal *v) {
    if (!v) return NULL;
    if (v->type == DC_JSON_STRING) return v->u.str;
    if (v->type == DC_JSON_ARRAY && v->u.arr.count > 0) {
        return dc_json_str(v->u.arr.items[0]);
    }
    return NULL;
}

static int dc_parse_int_safe(const char *s, int fallback) {
    if (!s || s[0] == '\0') return fallback;
    char *endp = NULL;
    errno = 0;
    long val = strtol(s, &endp, 10);
    if (endp == s || errno == ERANGE || val < (long)INT_MIN || val > (long)INT_MAX) {
        return fallback;
    }
    return (int)val;
}

static int dc_json_int(const DcJsonVal *v, int fallback) {
    if (!v) return fallback;
    if (v->type == DC_JSON_NUMBER) {
        if (!dc_is_finite(v->u.num) ||
            v->u.num < (double)INT_MIN ||
            v->u.num > (double)INT_MAX) {
            return fallback;
        }
        return (int)v->u.num;
    }
    if (v->type == DC_JSON_STRING && v->u.str) return dc_parse_int_safe(v->u.str, fallback);
    return fallback;
}

/* ============================================================================
 * Compact Pure-C99 XML Scanner (OPDS 1.2 / Atom / OpenSearch / RSS)
 * ============================================================================ */

static int dc_is_xml_name_char(unsigned char c) {
    return isalnum(c) || c == '-' || c == '_' || c == ':' || c == '.';
}

/* Extracts local name (lowercased, stripping namespace prefix) and flags. */
static void dc_xml_extract_tag(const char *tag, size_t tag_len,
                               char *out_local, size_t local_cap,
                               char *out_full, size_t full_cap,
                               int *is_closing, int *is_self_closing) {
    *is_closing = 0;
    *is_self_closing = 0;
    if (local_cap > 0) out_local[0] = '\0';
    if (full_cap > 0) out_full[0] = '\0';

    size_t i = 0;
    while (i < tag_len && isspace((unsigned char)tag[i])) i++;
    if (i < tag_len && tag[i] == '/') {
        *is_closing = 1;
        i++;
        while (i < tag_len && isspace((unsigned char)tag[i])) i++;
    }
    size_t start = i;
    while (i < tag_len && !isspace((unsigned char)tag[i]) && tag[i] != '/' && tag[i] != '>') {
        i++;
    }
    size_t end = i;

    size_t tail = tag_len;
    while (tail > 0 && isspace((unsigned char)tag[tail - 1])) tail--;
    if (tail > 0 && tag[tail - 1] == '/') {
        *is_self_closing = 1;
    }

    if (full_cap > 0) {
        size_t flen = end - start;
        if (flen >= full_cap) flen = full_cap - 1U;
        for (size_t k = 0; k < flen; k++) {
            out_full[k] = (char)dc_tolower_ascii((unsigned char)tag[start + k]);
        }
        out_full[flen] = '\0';
    }

    size_t colon = start;
    for (size_t k = start; k < end; k++) {
        if (tag[k] == ':') colon = k + 1;
    }
    if (local_cap > 0) {
        size_t llen = end - colon;
        if (llen >= local_cap) llen = local_cap - 1U;
        for (size_t k = 0; k < llen; k++) {
            out_local[k] = (char)dc_tolower_ascii((unsigned char)tag[colon + k]);
        }
        out_local[llen] = '\0';
    }
}

static char *dc_xml_find_attr(const char *tag, size_t tag_len, const char *attr_name) {
    size_t alen = strlen(attr_name);
    if (alen == 0 || tag_len < alen + 2U) return NULL;
    size_t i = 0;
    while (i < tag_len && isspace((unsigned char)tag[i])) i++;
    while (i < tag_len && !isspace((unsigned char)tag[i]) && tag[i] != '/' && tag[i] != '>') i++;

    while (i < tag_len) {
        while (i < tag_len && (isspace((unsigned char)tag[i]) || tag[i] == '/')) i++;
        if (i >= tag_len || tag[i] == '>') break;
        size_t nstart = i;
        while (i < tag_len && dc_is_xml_name_char((unsigned char)tag[i])) i++;
        size_t nlen = i - nstart;
        if (nlen == 0) { i++; continue; }

        while (i < tag_len && isspace((unsigned char)tag[i])) i++;
        if (i >= tag_len || tag[i] != '=') continue;
        i++;
        while (i < tag_len && isspace((unsigned char)tag[i])) i++;
        if (i >= tag_len) break;

        size_t vstart = 0, vlen = 0;
        if (tag[i] == '"' || tag[i] == '\'') {
            char q = tag[i++];
            vstart = i;
            while (i < tag_len && tag[i] != q) i++;
            vlen = i - vstart;
            if (i < tag_len) i++;
        } else {
            vstart = i;
            while (i < tag_len && !isspace((unsigned char)tag[i]) && tag[i] != '>') i++;
            vlen = i - vstart;
        }

        if (nlen == alen && dc_strncasecmp(tag + nstart, attr_name, alen) == 0) {
            return dc_decode_xml_entities_alloc(tag + vstart, vlen);
        }
    }
    return NULL;
}

typedef void (*DcXmlTagFn)(const char *local_name,
                           const char *full_name,
                           const char *raw_tag,
                           size_t raw_len,
                           int is_closing,
                           int is_self_closing,
                           void *ctx);
typedef void (*DcXmlTextFn)(const char *text, size_t len, void *ctx);

static void dc_scan_xml(const char *buf, size_t len, DcXmlTagFn on_tag, DcXmlTextFn on_text, void *ctx) {
    size_t i = 0;
    if (len >= 3U && (unsigned char)buf[0] == 0xEF &&
        (unsigned char)buf[1] == 0xBB && (unsigned char)buf[2] == 0xBF) {
        i = 3U;
    }
    while (i < len) {
        if (buf[i] == '<') {
            if (i + 4U <= len && memcmp(buf + i, "<!--", 4) == 0) {
                size_t j = i + 4U;
                while (j + 3U <= len && memcmp(buf + j, "-->", 3) != 0) j++;
                i = (j + 3U <= len) ? (j + 3U) : len;
                continue;
            }
            if (i + 9U <= len && memcmp(buf + i, "<![CDATA[", 9) == 0) {
                size_t start = i + 9U;
                size_t j = start;
                while (j + 3U <= len && memcmp(buf + j, "]]>", 3) != 0) j++;
                if (on_text && j > start) on_text(buf + start, j - start, ctx);
                i = (j + 3U <= len) ? (j + 3U) : len;
                continue;
            }
            if (i + 1U < len && (buf[i + 1] == '?' || buf[i + 1] == '!')) {
                size_t j = i + 2U;
                while (j < len && buf[j] != '>') j++;
                i = (j < len) ? (j + 1U) : len;
                continue;
            }
            size_t start = i + 1U;
            size_t j = start;
            char in_quote = 0;
            while (j < len) {
                char c = buf[j];
                if (in_quote) {
                    if (c == in_quote) in_quote = 0;
                } else {
                    if (c == '"' || c == '\'') in_quote = c;
                    else if (c == '>') break;
                }
                j++;
            }
            if (j < len && buf[j] == '>') {
                char local_name[64];
                char full_name[96];
                int is_closing = 0, is_self_closing = 0;
                dc_xml_extract_tag(buf + start, j - start,
                                   local_name, sizeof(local_name),
                                   full_name, sizeof(full_name),
                                   &is_closing, &is_self_closing);
                if (on_tag && local_name[0] != '\0') {
                    on_tag(local_name, full_name, buf + start, j - start, is_closing, is_self_closing, ctx);
                }
                i = j + 1U;
            } else {
                break;
            }
        } else {
            size_t start = i;
            while (i < len && buf[i] != '<') i++;
            if (on_text && i > start) on_text(buf + start, i - start, ctx);
        }
    }
}

/* ============================================================================
 * Format 1: OPDS 1.2 / Atom XML Parser
 * ============================================================================ */

typedef struct {
    K93DiscoverFeed *feed;
    const char *base_url;
    K93DiscoverEntry *cur_entry;
    int saw_root;
    int in_entry;
    int in_author;
    int depth;
    int entry_depth;
    int author_depth;
    int capture_depth;
    int search_prio; /* 0 = none, 1 = opensearch xml, 2 = direct template */
    DcBuf text;
} DcOpds1Ctx;

static int dc_opds1_is_cover_rel(const char *rel, const char *mime) {
    if (rel && (dc_strcasestr(rel, "opds-spec.org/image") ||
                dc_strcasestr(rel, "opds-spec.org/thumbnail") ||
                dc_strcasestr(rel, "stanza-cover-image") ||
                dc_strcasecmp(rel, "cover") == 0)) {
        return 1;
    }
    if (mime && dc_strncasecmp(mime, "image/", 6) == 0 &&
        (!rel || rel[0] == '\0' || dc_strcasestr(rel, "thumb") || dc_strcasestr(rel, "image"))) {
        return 1;
    }
    return 0;
}

static int dc_opds1_is_acquisition(const char *rel, const char *mime, const char *href) {
    if (rel && dc_strcasestr(rel, "acquisition")) {
        /* Skip pure web HTML page links when labeled only buy/sample? Still mark acquisition if ebook */
        return 1;
    }
    if (rel && dc_strcasecmp(rel, "enclosure") == 0) {
        const char *fmt = dc_infer_format(mime, href);
        if (fmt[0] != '\0' && dc_strcasecmp(fmt, "HTML") != 0) return 1;
    }
    if (mime && (dc_strcasestr(mime, "epub") ||
                 dc_strcasecmp(mime, "application/pdf") == 0 ||
                 dc_strcasestr(mime, "comicbook+zip") ||
                 dc_strcasestr(mime, "cbz") ||
                 dc_strcasestr(mime, "fictionbook") ||
                 dc_strcasestr(mime, "mobipocket") ||
                 dc_strcasestr(mime, "djvu") ||
                 dc_strcasestr(mime, "audio/mpeg") ||
                 dc_strcasestr(mime, "audio/mp4") ||
                 dc_strcasestr(mime, "audio/x-m4b"))) {
        return 1;
    }
    return 0;
}

static int dc_opds1_is_navigation(const char *rel, const char *mime) {
    if (rel && (dc_strcasecmp(rel, "self") == 0 ||
                dc_strcasecmp(rel, "start") == 0 ||
                dc_strcasecmp(rel, "search") == 0 ||
                dc_strcasecmp(rel, "next") == 0 ||
                dc_strcasecmp(rel, "previous") == 0 ||
                dc_strcasecmp(rel, "prev") == 0 ||
                dc_strcasecmp(rel, "up") == 0 ||
                dc_strcasecmp(rel, "alternate") == 0)) {
        return 0;
    }
    if (mime && (dc_strcasestr(mime, "application/atom+xml") ||
                 dc_strcasestr(mime, "application/opds+json"))) {
        return 1;
    }
    if (rel && (dc_strcasecmp(rel, "subsection") == 0 ||
                dc_strcasestr(rel, "opds-spec.org/sort") ||
                dc_strcasestr(rel, "opds-spec.org/crawlable") ||
                dc_strcasestr(rel, "opds-spec.org/featured") ||
                dc_strcasestr(rel, "opds-spec.org/shelf") ||
                dc_strcasecmp(rel, "collection") == 0)) {
        return 1;
    }
    return 0;
}

static void dc_opds1_on_tag(const char *local,
                            const char *full,
                            const char *raw,
                            size_t raw_len,
                            int is_closing,
                            int is_self_closing,
                            void *vctx) {
    DcOpds1Ctx *c = (DcOpds1Ctx *)vctx;
    (void)full;

    if (!is_closing) {
        int tag_depth = c->depth + 1;
        if (!is_self_closing) {
            c->depth++;
        }
        if (strcmp(local, "feed") == 0 || strcmp(local, "entry") == 0) {
            c->saw_root = 1;
        }

        if (strcmp(local, "entry") == 0) {
            if (!is_self_closing && !c->in_entry) {
                c->in_entry = 1;
                c->entry_depth = tag_depth;
                c->in_author = 0;
                c->author_depth = 0;
                c->capture_depth = 0;
                c->text.len = 0;
                if (c->text.data) c->text.data[0] = '\0';
                c->cur_entry = dc_feed_push_entry(c->feed);
                if (c->cur_entry) {
                    dc_set_str(&c->cur_entry->title, "Untitled");
                }
            }
            return;
        }
        if (strcmp(local, "author") == 0) {
            if (!is_self_closing && !c->in_author &&
                ((c->in_entry && tag_depth == c->entry_depth + 1) ||
                 (!c->in_entry && tag_depth <= 2))) {
                c->in_author = 1;
                c->author_depth = tag_depth;
            }
            return;
        }
        if (strcmp(local, "thumbnail") == 0 && c->in_entry && c->cur_entry &&
            tag_depth == c->entry_depth + 1) {
            /* <media:thumbnail url="..."/> */
            char *u = dc_xml_find_attr(raw, raw_len, "url");
            if (u && u[0] != '\0' && dc_strncasecmp(u, "data:", 5) != 0) {
                char resolved[2048];
                if (k93_discover_resolve_url(c->base_url, u, resolved, sizeof(resolved)) == 0) {
                    dc_set_str(&c->cur_entry->cover_url, resolved);
                }
            }
            free(u);
            return;
        }
        if (strcmp(local, "link") == 0) {
            if ((c->in_entry && tag_depth != c->entry_depth + 1) ||
                (!c->in_entry && tag_depth > 2)) {
                return;
            }
            char *raw_href = dc_xml_find_attr(raw, raw_len, "href");
            if (!raw_href || raw_href[0] == '\0' || dc_strncasecmp(raw_href, "data:", 5) == 0) {
                free(raw_href);
                return;
            }
            char resolved[2048];
            if (k93_discover_resolve_url(c->base_url, raw_href, resolved, sizeof(resolved)) != 0) {
                free(raw_href);
                return;
            }
            char *rel = dc_xml_find_attr(raw, raw_len, "rel");
            char *mime = dc_xml_find_attr(raw, raw_len, "type");
            char *title = dc_xml_find_attr(raw, raw_len, "title");

            if (c->in_entry && c->cur_entry) {
                if (dc_opds1_is_cover_rel(rel, mime)) {
                    int is_thumb = (rel && dc_strcasestr(rel, "thumbnail") != NULL);
                    if (!c->cur_entry->cover_url || is_thumb) {
                        dc_set_str(&c->cur_entry->cover_url, resolved);
                    }
                } else {
                    int is_acq = dc_opds1_is_acquisition(rel, mime, resolved);
                    int is_nav = is_acq ? 0 : dc_opds1_is_navigation(rel, mime);
                    if (is_acq || is_nav) {
                        K93DiscoverLink *lk = dc_entry_push_link(c->cur_entry);
                        if (lk) {
                            lk->href = dc_strdup(resolved);
                            lk->rel = dc_strdup(rel ? rel : "");
                            lk->mime_type = dc_strdup(mime ? mime : "");
                            lk->title = dc_strdup(title ? title : "");
                            lk->format = dc_strdup(is_acq ? dc_infer_format(mime, resolved) : "");
                            lk->is_acquisition = is_acq;
                            lk->is_navigation = is_nav;
                        }
                    }
                }
            } else {
                if (rel && dc_strcasecmp(rel, "next") == 0) {
                    dc_set_str(&c->feed->next_page_url, resolved);
                } else if (rel && dc_strcasecmp(rel, "search") == 0) {
                    int has_tmpl = (strstr(resolved, "{searchTerms}") != NULL ||
                                    strstr(resolved, "{q}") != NULL ||
                                    strstr(resolved, "{?query") != NULL);
                    int prio = has_tmpl ? 2 : 1;
                    if (prio > c->search_prio) {
                        dc_set_str(&c->feed->search_template_url, resolved);
                        c->search_prio = prio;
                    }
                }
            }

            free(raw_href);
            free(rel);
            free(mime);
            free(title);
            return;
        }
        /* Begin text capture only for expected direct-child text fields (not nested XHTML) */
        if (!is_self_closing && c->capture_depth == 0) {
            int want_capture = 0;
            if (c->in_entry && c->cur_entry) {
                if (tag_depth == c->entry_depth + 1 &&
                    (strcmp(local, "title") == 0 || strcmp(local, "creator") == 0 ||
                     strcmp(local, "summary") == 0 || strcmp(local, "content") == 0 ||
                     strcmp(local, "language") == 0 || strcmp(local, "id") == 0)) {
                    want_capture = 1;
                } else if (c->in_author && tag_depth == c->author_depth + 1 &&
                           strcmp(local, "name") == 0) {
                    want_capture = 1;
                }
            } else if (!c->in_entry && !c->in_author && tag_depth <= 2 &&
                       (strcmp(local, "title") == 0 || strcmp(local, "totalresults") == 0)) {
                want_capture = 1;
            }
            if (want_capture) {
                c->capture_depth = tag_depth;
                c->text.len = 0;
                c->text.failed = 0;
                if (c->text.data) c->text.data[0] = '\0';
            }
        } else if (c->capture_depth > 0 && c->text.len > 0) {
            /* Separate inline XHTML child elements inside <summary>/<content> */
            dc_buf_append_char(&c->text, ' ');
        }
        return;
    }

    /* Closing tag */
    int closing_depth = c->depth;
    if (c->depth > 0) c->depth--;

    if (c->in_entry && c->cur_entry) {
        if (strcmp(local, "entry") == 0 && closing_depth == c->entry_depth) {
            dc_entry_finalize_links(c->cur_entry);
            c->cur_entry = NULL;
            c->in_entry = 0;
            c->entry_depth = 0;
            c->in_author = 0;
            c->author_depth = 0;
            c->capture_depth = 0;
            c->text.len = 0;
            if (c->text.data) c->text.data[0] = '\0';
            return;
        }
        if (strcmp(local, "author") == 0 && c->in_author && closing_depth == c->author_depth) {
            c->in_author = 0;
            c->author_depth = 0;
            return;
        }
    } else if (strcmp(local, "author") == 0 && c->in_author && closing_depth == c->author_depth) {
        c->in_author = 0;
        c->author_depth = 0;
        return;
    }

    if (c->capture_depth == 0 || closing_depth != c->capture_depth) {
        return;
    }

    char *cleaned = (!c->text.failed)
        ? dc_clean_text_alloc(c->text.data ? c->text.data : "", c->text.len, 1)
        : NULL;
    if (c->in_entry && c->cur_entry) {
        if (closing_depth == c->entry_depth + 1) {
            if (strcmp(local, "title") == 0 && cleaned && cleaned[0] != '\0') {
                dc_set_str(&c->cur_entry->title, cleaned);
            } else if (strcmp(local, "creator") == 0 && cleaned && cleaned[0] != '\0' &&
                       (!c->cur_entry->author || c->cur_entry->author[0] == '\0')) {
                dc_entry_append_author(c->cur_entry, cleaned);
            } else if (strcmp(local, "summary") == 0 && cleaned && cleaned[0] != '\0') {
                dc_set_str(&c->cur_entry->summary, cleaned);
            } else if (strcmp(local, "content") == 0 && cleaned && cleaned[0] != '\0' &&
                       (!c->cur_entry->summary || c->cur_entry->summary[0] == '\0')) {
                dc_set_str(&c->cur_entry->summary, cleaned);
            } else if (strcmp(local, "language") == 0 && cleaned && cleaned[0] != '\0' &&
                       (!c->cur_entry->language || c->cur_entry->language[0] == '\0')) {
                dc_set_str(&c->cur_entry->language, cleaned);
            } else if (strcmp(local, "id") == 0 && cleaned && cleaned[0] != '\0' &&
                       (!c->cur_entry->identifier || c->cur_entry->identifier[0] == '\0')) {
                dc_set_str(&c->cur_entry->identifier, cleaned);
            }
        } else if (c->in_author && closing_depth == c->author_depth + 1 &&
                   strcmp(local, "name") == 0 && cleaned && cleaned[0] != '\0') {
            dc_entry_append_author(c->cur_entry, cleaned);
        }
    } else if (!c->in_entry && !c->in_author && closing_depth <= 2) {
        if (strcmp(local, "title") == 0 && cleaned && cleaned[0] != '\0' &&
            (!c->feed->title || c->feed->title[0] == '\0')) {
            dc_set_str(&c->feed->title, cleaned);
        } else if (strcmp(local, "totalresults") == 0 && cleaned && cleaned[0] != '\0') {
            c->feed->total_results = dc_parse_int_safe(cleaned, -1);
        }
    }
    free(cleaned);
    c->capture_depth = 0;
    c->text.len = 0;
    if (c->text.data) c->text.data[0] = '\0';
}

static void dc_opds1_on_text(const char *text, size_t len, void *vctx) {
    DcOpds1Ctx *c = (DcOpds1Ctx *)vctx;
    if (c->capture_depth > 0) {
        dc_buf_append(&c->text, text, len);
    }
}

int k93_discover_parse_opds1_xml(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed) {
    if (!data || len == 0 || !out_feed) return -1;
    k93_discover_feed_free(out_feed);
    k93_discover_feed_init(out_feed);
    out_feed->detected_format = K93_DISCOVER_FMT_OPDS1_XML;
    dc_set_str(&out_feed->base_url, base_url ? base_url : "");

    DcOpds1Ctx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.feed = out_feed;
    ctx.base_url = base_url ? base_url : "";
    dc_buf_init(&ctx.text);

    dc_scan_xml(data, len, dc_opds1_on_tag, dc_opds1_on_text, &ctx);
    if (ctx.cur_entry) {
        dc_entry_finalize_links(ctx.cur_entry);
    }
    dc_buf_free(&ctx.text);

    if (!ctx.saw_root && out_feed->entry_count == 0) {
        k93_discover_feed_free(out_feed);
        return -2;
    }
    if (!out_feed->title || out_feed->title[0] == '\0') {
        dc_set_str(&out_feed->title, "OPDS Catalog");
    }
    return 0;
}

/* ============================================================================
 * OpenSearch Description XML & RSS First Audio Extractor
 * ============================================================================ */

typedef struct {
    const char *base_url;
    char *best_template;
    int best_prio;
} DcOpenSearchCtx;

static void dc_os_on_tag(const char *local,
                         const char *full,
                         const char *raw,
                         size_t raw_len,
                         int is_closing,
                         int is_self_closing,
                         void *vctx) {
    (void)full;
    (void)is_self_closing;
    if (is_closing || strcmp(local, "url") != 0) return;
    DcOpenSearchCtx *c = (DcOpenSearchCtx *)vctx;
    char *tmpl = dc_xml_find_attr(raw, raw_len, "template");
    if (!tmpl || tmpl[0] == '\0') { free(tmpl); return; }
    char *type = dc_xml_find_attr(raw, raw_len, "type");
    int prio = 1;
    if (type && (dc_strcasestr(type, "opds") || dc_strcasestr(type, "atom+xml"))) {
        prio = 3;
    } else if (type && dc_strcasestr(type, "json")) {
        prio = 2;
    }
    if (prio > c->best_prio) {
        char resolved[2048];
        if (k93_discover_resolve_url(c->base_url, tmpl, resolved, sizeof(resolved)) == 0) {
            dc_set_str(&c->best_template, resolved);
            c->best_prio = prio;
        }
    }
    free(tmpl);
    free(type);
}

int k93_discover_parse_opensearch_xml(const char *xml,
                                      size_t len,
                                      const char *base_url,
                                      char *out_template,
                                      size_t out_cap) {
    if (!xml || len == 0 || !out_template || out_cap == 0) return -1;
    DcOpenSearchCtx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.base_url = base_url ? base_url : "";
    dc_scan_xml(xml, len, dc_os_on_tag, NULL, &ctx);
    if (!ctx.best_template || strlen(ctx.best_template) >= out_cap) {
        free(ctx.best_template);
        return -1;
    }
    strcpy(out_template, ctx.best_template);
    free(ctx.best_template);
    return 0;
}

typedef struct {
    char *audio_url;
} DcRssAudioCtx;

static void dc_rss_on_tag(const char *local,
                          const char *full,
                          const char *raw,
                          size_t raw_len,
                          int is_closing,
                          int is_self_closing,
                          void *vctx) {
    (void)full;
    (void)is_self_closing;
    DcRssAudioCtx *c = (DcRssAudioCtx *)vctx;
    if (is_closing || c->audio_url != NULL) return;
    if (strcmp(local, "enclosure") == 0 || strcmp(local, "content") == 0) {
        char *u = dc_xml_find_attr(raw, raw_len, "url");
        char *t = dc_xml_find_attr(raw, raw_len, "type");
        if (u && u[0] != '\0' && dc_is_http_url(u)) {
            int is_audio = (t && dc_strncasecmp(t, "audio/", 6) == 0) ||
                           dc_has_suffix_ci(u, ".mp3") || dc_has_suffix_ci(u, ".m4b") ||
                           dc_has_suffix_ci(u, ".m4a");
            if (is_audio) {
                c->audio_url = dc_escape_url_spaces(u);
            }
        }
        free(u);
        free(t);
    }
}

int k93_discover_parse_rss_first_audio(const char *xml,
                                       size_t len,
                                       char *out_url,
                                       size_t out_cap) {
    if (!xml || len == 0 || !out_url || out_cap == 0) return -1;
    DcRssAudioCtx ctx;
    ctx.audio_url = NULL;
    dc_scan_xml(xml, len, dc_rss_on_tag, NULL, &ctx);
    if (!ctx.audio_url || strlen(ctx.audio_url) >= out_cap) {
        free(ctx.audio_url);
        return -1;
    }
    strcpy(out_url, ctx.audio_url);
    free(ctx.audio_url);
    return 0;
}

/* ============================================================================
 * Format 2: OPDS 2.0 JSON Parser (Open Library, Readium WebPub)
 * ============================================================================ */

static int dc_json_rel_matches(const DcJsonVal *rel_val, const char *target) {
    if (!rel_val || !target) return 0;
    if (rel_val->type == DC_JSON_STRING) {
        return dc_strcasecmp(rel_val->u.str, target) == 0;
    }
    if (rel_val->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < rel_val->u.arr.count; i++) {
            const char *s = dc_json_str(rel_val->u.arr.items[i]);
            if (s && dc_strcasecmp(s, target) == 0) return 1;
        }
    }
    return 0;
}

static int dc_json_rel_contains(const DcJsonVal *rel_val, const char *substr) {
    if (!rel_val || !substr) return 0;
    if (rel_val->type == DC_JSON_STRING) {
        return dc_strcasestr(rel_val->u.str, substr) != NULL;
    }
    if (rel_val->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < rel_val->u.arr.count; i++) {
            const char *s = dc_json_str(rel_val->u.arr.items[i]);
            if (s && dc_strcasestr(s, substr) != NULL) return 1;
        }
    }
    return 0;
}

static void dc_opds2_parse_author(const DcJsonVal *author_val, K93DiscoverEntry *e) {
    if (!author_val) return;
    if (author_val->type == DC_JSON_STRING) {
        dc_entry_append_author(e, author_val->u.str);
    } else if (author_val->type == DC_JSON_OBJECT) {
        const char *name = dc_json_str(dc_json_get(author_val, "name"));
        if (name) dc_entry_append_author(e, name);
    } else if (author_val->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < author_val->u.arr.count; i++) {
            dc_opds2_parse_author(author_val->u.arr.items[i], e);
        }
    }
}

static void dc_opds2_parse_publication(const DcJsonVal *pub, const char *base_url, K93DiscoverFeed *feed) {
    if (!pub || pub->type != DC_JSON_OBJECT) return;
    const DcJsonVal *meta = dc_json_get(pub, "metadata");
    const char *title = meta ? dc_json_str(dc_json_get(meta, "title")) : NULL;
    if (!title || title[0] == '\0') return;

    K93DiscoverEntry *e = dc_feed_push_entry(feed);
    if (!e) return;
    dc_set_str(&e->title, title);

    if (meta) {
        dc_opds2_parse_author(dc_json_get(meta, "author"), e);
        const char *desc = dc_json_str(dc_json_get(meta, "description"));
        if (!desc) desc = dc_json_str(dc_json_get(meta, "subtitle"));
        if (desc) {
            char *clean = dc_clean_text_alloc(desc, strlen(desc), 1);
            dc_set_str(&e->summary, clean);
            free(clean);
        }
        const char *lang = dc_json_first_str(dc_json_get(meta, "language"));
        if (lang) dc_set_str(&e->language, lang);
        const char *ident = dc_json_str(dc_json_get(meta, "identifier"));
        if (ident) dc_set_str(&e->identifier, ident);
    }

    const DcJsonVal *images = dc_json_get(pub, "images");
    if (images && images->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < images->u.arr.count; i++) {
            const DcJsonVal *img = images->u.arr.items[i];
            const char *href = dc_json_str(dc_json_get(img, "href"));
            if (!href || href[0] == '\0') continue;
            char resolved[2048];
            if (k93_discover_resolve_url(base_url, href, resolved, sizeof(resolved)) == 0) {
                /* Prefer covers.openlibrary.org direct URL over archive zip-slice URL if available */
                if (!e->cover_url || dc_strcasestr(resolved, "covers.openlibrary.org")) {
                    dc_set_str(&e->cover_url, resolved);
                }
            }
        }
    }

    const DcJsonVal *links = dc_json_get(pub, "links");
    if (links && links->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < links->u.arr.count; i++) {
            const DcJsonVal *lobj = links->u.arr.items[i];
            if (!lobj || lobj->type != DC_JSON_OBJECT) continue;
            const char *href = dc_json_str(dc_json_get(lobj, "href"));
            const char *mime = dc_json_str(dc_json_get(lobj, "type"));
            const char *ltitle = dc_json_str(dc_json_get(lobj, "title"));
            const DcJsonVal *rel_v = dc_json_get(lobj, "rel");
            const char *rel_s = dc_json_first_str(rel_v);

            /* Check embedded edition cover fallback (Open Library OPDS 2.0) */
            if (!e->cover_url) {
                const DcJsonVal *props = dc_json_get(lobj, "properties");
                const DcJsonVal *ed = dc_json_get(props, "edition");
                const DcJsonVal *cov = dc_json_get(ed, "cover");
                const char *chref = dc_json_str(dc_json_get(cov, "href"));
                if (chref && chref[0] != '\0') {
                    char cres[2048];
                    if (k93_discover_resolve_url(base_url, chref, cres, sizeof(cres)) == 0) {
                        dc_set_str(&e->cover_url, cres);
                    }
                }
            }

            if (!href || href[0] == '\0') continue;
            char resolved[2048];
            if (k93_discover_resolve_url(base_url, href, resolved, sizeof(resolved)) != 0) continue;

            int is_acq = dc_json_rel_contains(rel_v, "acquisition") ||
                         (mime && (dc_strcasestr(mime, "epub") ||
                                   dc_strcasecmp(mime, "application/pdf") == 0 ||
                                   dc_strcasestr(mime, "audio/mpeg") ||
                                   dc_strcasestr(mime, "cbz")));
            int is_nav = (!is_acq && mime &&
                          (dc_strcasestr(mime, "opds+json") ||
                           dc_strcasestr(mime, "opds-publication+json")) &&
                          !dc_json_rel_matches(rel_v, "collection"));

            if (is_acq || is_nav) {
                K93DiscoverLink *lk = dc_entry_push_link(e);
                if (lk) {
                    lk->href = dc_strdup(resolved);
                    lk->rel = dc_strdup(rel_s ? rel_s : "");
                    lk->mime_type = dc_strdup(mime ? mime : "");
                    lk->title = dc_strdup(ltitle ? ltitle : "");
                    lk->format = dc_strdup(is_acq ? dc_infer_format(mime, resolved) : "");
                    lk->is_acquisition = is_acq;
                    lk->is_navigation = is_nav;
                }
            }
        }
    }

    dc_entry_finalize_links(e);
}

static void dc_opds2_parse_navigation_array(const DcJsonVal *nav_arr, const char *base_url, K93DiscoverFeed *feed) {
    if (!nav_arr || nav_arr->type != DC_JSON_ARRAY) return;
    for (size_t i = 0; i < nav_arr->u.arr.count; i++) {
        const DcJsonVal *item = nav_arr->u.arr.items[i];
        if (!item || item->type != DC_JSON_OBJECT) continue;
        const char *href = dc_json_str(dc_json_get(item, "href"));
        const char *title = dc_json_str(dc_json_get(item, "title"));
        const char *mime = dc_json_str(dc_json_get(item, "type"));
        if (!href || href[0] == '\0') continue;

        char resolved[2048];
        if (k93_discover_resolve_url(base_url, href, resolved, sizeof(resolved)) != 0) continue;

        K93DiscoverEntry *e = dc_feed_push_entry(feed);
        if (!e) return;
        dc_set_str(&e->title, (title && title[0]) ? title : resolved);
        dc_set_str(&e->navigation_url, resolved);
        e->is_navigation = 1;

        K93DiscoverLink *lk = dc_entry_push_link(e);
        if (lk) {
            lk->href = dc_strdup(resolved);
            lk->rel = dc_strdup("subsection");
            lk->mime_type = dc_strdup(mime ? mime : "application/opds+json");
            lk->title = dc_strdup(e->title);
            lk->format = dc_strdup("");
            lk->is_acquisition = 0;
            lk->is_navigation = 1;
        }
    }
}

int k93_discover_parse_opds2_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed) {
    if (!data || len == 0 || !out_feed) return -1;
    DcJsonVal *root = dc_json_parse(data, len);
    if (!root || root->type != DC_JSON_OBJECT) {
        dc_json_free(root);
        return -2;
    }

    k93_discover_feed_free(out_feed);
    k93_discover_feed_init(out_feed);
    out_feed->detected_format = K93_DISCOVER_FMT_OPDS2_JSON;
    dc_set_str(&out_feed->base_url, base_url ? base_url : "");

    const DcJsonVal *meta = dc_json_get(root, "metadata");
    if (meta && meta->type == DC_JSON_OBJECT) {
        const char *t = dc_json_str(dc_json_get(meta, "title"));
        dc_set_str_nonempty(&out_feed->title, t);
        out_feed->total_results = dc_json_int(dc_json_get(meta, "numberOfItems"), -1);
    }
    if (!out_feed->title || out_feed->title[0] == '\0') {
        dc_set_str(&out_feed->title, "OPDS 2.0 Catalog");
    }

    const DcJsonVal *links = dc_json_get(root, "links");
    if (links && links->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < links->u.arr.count; i++) {
            const DcJsonVal *lk = links->u.arr.items[i];
            const char *href = dc_json_str(dc_json_get(lk, "href"));
            const DcJsonVal *rel_v = dc_json_get(lk, "rel");
            if (!href || href[0] == '\0') continue;
            char resolved[2048];
            if (k93_discover_resolve_url(base_url, href, resolved, sizeof(resolved)) != 0) continue;
            if (dc_json_rel_matches(rel_v, "next")) {
                dc_set_str(&out_feed->next_page_url, resolved);
            } else if (dc_json_rel_matches(rel_v, "search")) {
                dc_set_str(&out_feed->search_template_url, resolved);
            }
        }
    }

    const DcJsonVal *pubs = dc_json_get(root, "publications");
    if (pubs && pubs->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < pubs->u.arr.count; i++) {
            dc_opds2_parse_publication(pubs->u.arr.items[i], base_url ? base_url : "", out_feed);
        }
    }

    dc_opds2_parse_navigation_array(dc_json_get(root, "navigation"), base_url ? base_url : "", out_feed);

    const DcJsonVal *groups = dc_json_get(root, "groups");
    if (groups && groups->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < groups->u.arr.count; i++) {
            const DcJsonVal *g = groups->u.arr.items[i];
            if (!g || g->type != DC_JSON_OBJECT) continue;
            const DcJsonVal *gp = dc_json_get(g, "publications");
            if (gp && gp->type == DC_JSON_ARRAY) {
                for (size_t j = 0; j < gp->u.arr.count; j++) {
                    dc_opds2_parse_publication(gp->u.arr.items[j], base_url ? base_url : "", out_feed);
                }
            }
            dc_opds2_parse_navigation_array(dc_json_get(g, "navigation"), base_url ? base_url : "", out_feed);
        }
    }

    dc_json_free(root);
    return 0;
}

/* ============================================================================
 * Format 3: Gutendex JSON Parser (Project Gutenberg API)
 * ============================================================================ */

int k93_discover_parse_gutendex_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed) {
    if (!data || len == 0 || !out_feed) return -1;
    DcJsonVal *root = dc_json_parse(data, len);
    if (!root || root->type != DC_JSON_OBJECT) {
        dc_json_free(root);
        return -2;
    }
    const DcJsonVal *results = dc_json_get(root, "results");
    if (!results || results->type != DC_JSON_ARRAY) {
        dc_json_free(root);
        return -3;
    }

    k93_discover_feed_free(out_feed);
    k93_discover_feed_init(out_feed);
    out_feed->detected_format = K93_DISCOVER_FMT_GUTENDEX_JSON;
    dc_set_str(&out_feed->title, "Project Gutenberg (Gutendex)");
    dc_set_str(&out_feed->base_url, base_url ? base_url : "https://gutendex.com/books/");
    dc_set_str(&out_feed->search_template_url, "https://gutendex.com/books/?search={searchTerms}");
    out_feed->total_results = dc_json_int(dc_json_get(root, "count"), -1);

    const char *next_url = dc_json_str(dc_json_get(root, "next"));
    if (next_url && next_url[0] != '\0') {
        char next_res[2048];
        if (k93_discover_resolve_url(out_feed->base_url, next_url, next_res, sizeof(next_res)) == 0) {
            dc_set_str(&out_feed->next_page_url, next_res);
        }
    }

    for (size_t i = 0; i < results->u.arr.count; i++) {
        const DcJsonVal *bk = results->u.arr.items[i];
        if (!bk || bk->type != DC_JSON_OBJECT) continue;
        const char *title = dc_json_str(dc_json_get(bk, "title"));
        if (!title || title[0] == '\0') continue;

        K93DiscoverEntry *e = dc_feed_push_entry(out_feed);
        if (!e) break;
        dc_set_str(&e->title, title);

        int bid = dc_json_int(dc_json_get(bk, "id"), -1);
        if (bid >= 0) {
            char idbuf[32];
            snprintf(idbuf, sizeof(idbuf), "%d", bid);
            dc_set_str(&e->identifier, idbuf);
        }

        const DcJsonVal *authors = dc_json_get(bk, "authors");
        if (authors && authors->type == DC_JSON_ARRAY) {
            for (size_t a = 0; a < authors->u.arr.count; a++) {
                const char *aname = dc_json_str(dc_json_get(authors->u.arr.items[a], "name"));
                if (aname && aname[0] != '\0') dc_entry_append_author(e, aname);
            }
        }

        const DcJsonVal *langs = dc_json_get(bk, "languages");
        const char *lang = dc_json_first_str(langs);
        if (lang) dc_set_str(&e->language, lang);

        const DcJsonVal *summaries = dc_json_get(bk, "summaries");
        const char *sum = dc_json_first_str(summaries);
        if (sum && sum[0] != '\0') {
            char *clean = dc_clean_text_alloc(sum, strlen(sum), 1);
            dc_set_str(&e->summary, clean);
            free(clean);
        } else {
            const DcJsonVal *subjects = dc_json_get(bk, "subjects");
            if (subjects && subjects->type == DC_JSON_ARRAY && subjects->u.arr.count > 0) {
                DcBuf sb;
                dc_buf_init(&sb);
                size_t lim = subjects->u.arr.count < 3U ? subjects->u.arr.count : 3U;
                for (size_t s = 0; s < lim; s++) {
                    const char *st = dc_json_str(subjects->u.arr.items[s]);
                    if (!st) continue;
                    if (sb.len > 0) dc_buf_append_str(&sb, "; ");
                    dc_buf_append_str(&sb, st);
                }
                if (sb.data) dc_set_str(&e->summary, sb.data);
                dc_buf_free(&sb);
            }
        }

        const DcJsonVal *formats = dc_json_get(bk, "formats");
        if (formats && formats->type == DC_JSON_OBJECT) {
            for (size_t f = 0; f < formats->u.obj.count; f++) {
                const char *mime = formats->u.obj.pairs[f].key;
                const char *href = dc_json_str(formats->u.obj.pairs[f].val);
                if (!mime || !href || href[0] == '\0') continue;
                char resolved[2048];
                if (k93_discover_resolve_url(out_feed->base_url, href, resolved, sizeof(resolved)) != 0) continue;

                if (dc_strncasecmp(mime, "image/", 6) == 0) {
                    if (!e->cover_url || dc_strcasestr(mime, "jpeg")) {
                        dc_set_str(&e->cover_url, resolved);
                    }
                    continue;
                }
                /* Skip RDF metadata and generic octet-stream zips */
                if (dc_strcasestr(mime, "rdf+xml") || dc_strcasestr(mime, "octet-stream")) {
                    continue;
                }
                const char *fmt = dc_infer_format(mime, resolved);
                if (fmt[0] == '\0') continue;

                K93DiscoverLink *lk = dc_entry_push_link(e);
                if (lk) {
                    lk->href = dc_strdup(resolved);
                    lk->rel = dc_strdup("http://opds-spec.org/acquisition");
                    lk->mime_type = dc_strdup(mime);
                    lk->format = dc_strdup(fmt);
                    lk->title = dc_strdup(fmt);
                    lk->is_acquisition = 1;
                    lk->is_navigation = 0;
                }
            }
        }
        dc_entry_finalize_links(e);
    }

    dc_json_free(root);
    return 0;
}

/* ============================================================================
 * Format 4: Internet Archive Search JSON & Metadata Files Parser
 * ============================================================================ */

int k93_discover_parse_archive_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed) {
    if (!data || len == 0 || !out_feed) return -1;
    DcJsonVal *root = dc_json_parse(data, len);
    if (!root || root->type != DC_JSON_OBJECT) {
        dc_json_free(root);
        return -2;
    }
    const DcJsonVal *resp = dc_json_get(root, "response");
    const DcJsonVal *docs = resp ? dc_json_get(resp, "docs") : NULL;
    if (!docs || docs->type != DC_JSON_ARRAY) {
        dc_json_free(root);
        return -3;
    }

    k93_discover_feed_free(out_feed);
    k93_discover_feed_init(out_feed);
    out_feed->detected_format = K93_DISCOVER_FMT_ARCHIVE_JSON;
    dc_set_str(&out_feed->title, "Internet Archive Texts");
    dc_set_str(&out_feed->base_url, base_url ? base_url : "https://archive.org/advancedsearch.php");
    dc_set_str(&out_feed->search_template_url,
               "https://archive.org/advancedsearch.php?q=({searchTerms})+AND+mediatype:texts+AND+(format:EPUB+OR+format:PDF)+AND+NOT+access-restricted-item:true&fl[]=identifier&fl[]=title&fl[]=creator&fl[]=description&fl[]=language&fl[]=format&rows=25&output=json");
    out_feed->total_results = dc_json_int(dc_json_get(resp, "numFound"), -1);

    for (size_t i = 0; i < docs->u.arr.count; i++) {
        const DcJsonVal *doc = docs->u.arr.items[i];
        if (!doc || doc->type != DC_JSON_OBJECT) continue;
        const char *ident = dc_json_str(dc_json_get(doc, "identifier"));
        if (!ident || ident[0] == '\0') continue;

        char enc_id[512];
        if (k93_discover_url_encode(ident, enc_id, sizeof(enc_id)) != 0) {
            continue;
        }

        const char *title = dc_json_first_str(dc_json_get(doc, "title"));
        const char *creator = dc_json_first_str(dc_json_get(doc, "creator"));
        const char *desc = dc_json_first_str(dc_json_get(doc, "description"));
        const char *lang = dc_json_first_str(dc_json_get(doc, "language"));

        K93DiscoverEntry *e = dc_feed_push_entry(out_feed);
        if (!e) break;
        dc_set_str(&e->identifier, ident);
        dc_set_str(&e->title, (title && title[0]) ? title : ident);
        if (creator) dc_set_str(&e->author, creator);
        if (lang) dc_set_str(&e->language, lang);
        if (desc) {
            char *clean = dc_clean_text_alloc(desc, strlen(desc), 1);
            dc_set_str(&e->summary, clean);
            free(clean);
        }
        char urlbuf[1280];
        snprintf(urlbuf, sizeof(urlbuf), "https://archive.org/services/img/%s", enc_id);
        dc_set_str(&e->cover_url, urlbuf);

        /* Detect available formats from doc.format array (fallback to EPUB + PDF) */
        int has_epub = 0, has_pdf = 0, has_djvu = 0;
        const DcJsonVal *fmts = dc_json_get(doc, "format");
        if (fmts && fmts->type == DC_JSON_ARRAY) {
            for (size_t f = 0; f < fmts->u.arr.count; f++) {
                const char *fs = dc_json_str(fmts->u.arr.items[f]);
                if (!fs) continue;
                if (dc_strcasestr(fs, "epub")) has_epub = 1;
                if (dc_strcasestr(fs, "pdf"))  has_pdf = 1;
                if (dc_strcasestr(fs, "djvu")) has_djvu = 1;
            }
        }
        if (!has_epub && !has_pdf && !has_djvu) {
            has_epub = 1;
            has_pdf = 1;
        }

        if (has_epub) {
            snprintf(urlbuf, sizeof(urlbuf), "https://archive.org/download/%s/%s.epub", enc_id, enc_id);
            K93DiscoverLink *lk = dc_entry_push_link(e);
            if (lk) {
                lk->href = dc_strdup(urlbuf);
                lk->rel = dc_strdup("http://opds-spec.org/acquisition");
                lk->mime_type = dc_strdup("application/epub+zip");
                lk->format = dc_strdup("EPUB");
                lk->title = dc_strdup("EPUB");
                lk->is_acquisition = 1;
            }
        }
        if (has_pdf) {
            snprintf(urlbuf, sizeof(urlbuf), "https://archive.org/download/%s/%s.pdf", enc_id, enc_id);
            K93DiscoverLink *lk = dc_entry_push_link(e);
            if (lk) {
                lk->href = dc_strdup(urlbuf);
                lk->rel = dc_strdup("http://opds-spec.org/acquisition");
                lk->mime_type = dc_strdup("application/pdf");
                lk->format = dc_strdup("PDF");
                lk->title = dc_strdup("PDF");
                lk->is_acquisition = 1;
            }
        }
        if (has_djvu) {
            snprintf(urlbuf, sizeof(urlbuf), "https://archive.org/download/%s/%s.djvu", enc_id, enc_id);
            K93DiscoverLink *lk = dc_entry_push_link(e);
            if (lk) {
                lk->href = dc_strdup(urlbuf);
                lk->rel = dc_strdup("http://opds-spec.org/acquisition");
                lk->mime_type = dc_strdup("image/vnd.djvu");
                lk->format = dc_strdup("DJVU");
                lk->title = dc_strdup("DJVU");
                lk->is_acquisition = 1;
            }
        }

        /* Add metadata/files helper link so client can resolve non-standard Archive filenames */
        snprintf(urlbuf, sizeof(urlbuf), "https://archive.org/metadata/%s/files", enc_id);
        K93DiscoverLink *mlk = dc_entry_push_link(e);
        if (mlk) {
            mlk->href = dc_strdup(urlbuf);
            mlk->rel = dc_strdup("alternate");
            mlk->mime_type = dc_strdup("application/json");
            mlk->format = dc_strdup("");
            mlk->title = dc_strdup("Archive Files Metadata");
            mlk->is_acquisition = 0;
            mlk->is_navigation = 0;
        }

        dc_entry_finalize_links(e);
    }

    dc_json_free(root);
    return 0;
}

int k93_discover_parse_archive_files_json(const char *json,
                                          size_t len,
                                          const char *identifier,
                                          char *out_url,
                                          size_t out_url_cap,
                                          char *out_format,
                                          size_t out_fmt_cap) {
    if (!json || len == 0 || !identifier || !identifier[0] || !out_url || out_url_cap == 0) {
        return -1;
    }
    DcJsonVal *root = dc_json_parse(json, len);
    if (!root || root->type != DC_JSON_OBJECT) {
        dc_json_free(root);
        return -2;
    }
    const DcJsonVal *files = dc_json_get(root, "result");
    if (!files || files->type != DC_JSON_ARRAY) {
        files = dc_json_get(root, "files");
    }
    if (!files || files->type != DC_JSON_ARRAY) {
        dc_json_free(root);
        return -3;
    }

    const char *best_name = NULL;
    const char *best_fmt = NULL;
    int best_prio = -1;

    for (size_t i = 0; i < files->u.arr.count; i++) {
        const DcJsonVal *f = files->u.arr.items[i];
        const char *name = dc_json_str(dc_json_get(f, "name"));
        const char *fmt_hint = dc_json_str(dc_json_get(f, "format"));
        if (!name || name[0] == '\0') continue;
        /* Skip encrypted or derivative metadata files */
        if (dc_strcasestr(name, "_encrypted") || dc_strcasestr(name, "_meta.") ||
            dc_strcasestr(name, "_files.")) {
            continue;
        }
        const char *fmt = dc_infer_format(NULL, name);
        if (fmt[0] == '\0' && fmt_hint) {
            fmt = dc_infer_format(fmt_hint, name);
        }
        if (fmt[0] == '\0') continue;
        if (dc_strcasecmp(fmt, "HTML") == 0 || dc_strcasecmp(fmt, "TXT") == 0 ||
            dc_strcasecmp(fmt, "ZIP") == 0) {
            continue;
        }
        int prio = dc_format_priority(fmt, NULL, name, NULL);
        if (prio > best_prio) {
            best_prio = prio;
            best_name = name;
            best_fmt = fmt;
        }
    }

    if (!best_name) {
        dc_json_free(root);
        return -4;
    }

    char enc_id[512];
    char enc_name[1024];
    if (k93_discover_url_encode(identifier, enc_id, sizeof(enc_id)) != 0 ||
        k93_discover_url_encode(best_name, enc_name, sizeof(enc_name)) != 0) {
        dc_json_free(root);
        return -5;
    }

    int written = snprintf(out_url, out_url_cap, "https://archive.org/download/%s/%s", enc_id, enc_name);
    if (written < 0 || (size_t)written >= out_url_cap) {
        dc_json_free(root);
        return -5;
    }
    if (out_format && out_fmt_cap > 0) {
        snprintf(out_format, out_fmt_cap, "%s", best_fmt ? best_fmt : "EPUB");
    }
    dc_json_free(root);
    return 0;
}

/* ============================================================================
 * Format 5: LibriVox Audiobooks JSON Parser
 * ============================================================================ */

static void dc_extract_ia_cover_from_zip_url(const char *zip_url, char *out_cover, size_t out_cap) {
    out_cover[0] = '\0';
    if (!zip_url) return;
    const char *p = dc_strcasestr(zip_url, "archive.org/compress/");
    if (p) {
        p += strlen("archive.org/compress/");
    } else {
        p = dc_strcasestr(zip_url, "archive.org/download/");
        if (!p) return;
        p += strlen("archive.org/download/");
    }
    const char *slash = strpbrk(p, "/?#");
    size_t idlen = slash ? (size_t)(slash - p) : strlen(p);
    if (idlen == 0 || idlen >= 256U) return;
    char idbuf[256];
    memcpy(idbuf, p, idlen);
    idbuf[idlen] = '\0';
    snprintf(out_cover, out_cap, "https://archive.org/services/img/%s", idbuf);
}

int k93_discover_parse_librivox_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed) {
    if (!data || len == 0 || !out_feed) return -1;
    DcJsonVal *root = dc_json_parse(data, len);
    if (!root || root->type != DC_JSON_OBJECT) {
        dc_json_free(root);
        return -2;
    }
    const DcJsonVal *books = dc_json_get(root, "books");
    if (!books || books->type != DC_JSON_ARRAY) {
        dc_json_free(root);
        return -3;
    }

    k93_discover_feed_free(out_feed);
    k93_discover_feed_init(out_feed);
    out_feed->detected_format = K93_DISCOVER_FMT_LIBRIVOX_JSON;
    dc_set_str(&out_feed->title, "LibriVox Audiobooks");
    dc_set_str(&out_feed->base_url, base_url ? base_url : "https://librivox.org/api/feed/audiobooks/?format=json&limit=25");
    dc_set_str(&out_feed->search_template_url, "https://librivox.org/api/feed/audiobooks/?title=^{searchTerms}&format=json&limit=25");

    for (size_t i = 0; i < books->u.arr.count; i++) {
        const DcJsonVal *bk = books->u.arr.items[i];
        if (!bk || bk->type != DC_JSON_OBJECT) continue;
        const char *title = dc_json_str(dc_json_get(bk, "title"));
        if (!title || title[0] == '\0') continue;

        K93DiscoverEntry *e = dc_feed_push_entry(out_feed);
        if (!e) break;
        dc_set_str(&e->title, title);

        const char *bid = dc_json_str(dc_json_get(bk, "id"));
        if (bid) dc_set_str(&e->identifier, bid);

        const DcJsonVal *authors = dc_json_get(bk, "authors");
        if (authors && authors->type == DC_JSON_ARRAY) {
            for (size_t a = 0; a < authors->u.arr.count; a++) {
                const DcJsonVal *au = authors->u.arr.items[a];
                const char *fn = dc_json_str(dc_json_get(au, "first_name"));
                const char *ln = dc_json_str(dc_json_get(au, "last_name"));
                char full_name[256];
                if (fn && fn[0] && ln && ln[0]) {
                    snprintf(full_name, sizeof(full_name), "%s %s", fn, ln);
                    dc_entry_append_author(e, full_name);
                } else if (ln && ln[0]) {
                    dc_entry_append_author(e, ln);
                } else if (fn && fn[0]) {
                    dc_entry_append_author(e, fn);
                }
            }
        }

        const char *lang = dc_json_str(dc_json_get(bk, "language"));
        if (lang) dc_set_str(&e->language, lang);

        const char *total_time = dc_json_str(dc_json_get(bk, "totaltime"));
        if (total_time && total_time[0] != '\0') {
            dc_set_str(&e->duration, total_time);
        }

        const char *desc = dc_json_str(dc_json_get(bk, "description"));
        if (desc && desc[0] != '\0') {
            char *clean = dc_clean_text_alloc(desc, strlen(desc), 1);
            dc_set_str(&e->summary, clean);
            free(clean);
        }

        const char *zip_url = dc_json_str(dc_json_get(bk, "url_zip_file"));
        const char *rss_url = dc_json_str(dc_json_get(bk, "url_rss"));
        if (zip_url && !dc_is_http_url(zip_url)) zip_url = NULL;
        if (rss_url && !dc_is_http_url(rss_url)) rss_url = NULL;

        if (zip_url && zip_url[0] != '\0') {
            char cover_buf[512];
            dc_extract_ia_cover_from_zip_url(zip_url, cover_buf, sizeof(cover_buf));
            if (cover_buf[0] != '\0') {
                dc_set_str(&e->cover_url, cover_buf);
            }
            char *escaped = dc_escape_url_spaces(zip_url);
            if (escaped) {
                K93DiscoverLink *lk = dc_entry_push_link(e);
                if (lk) {
                    lk->href = escaped;
                    lk->rel = dc_strdup("http://opds-spec.org/acquisition");
                    lk->mime_type = dc_strdup("application/zip");
                    lk->format = dc_strdup("ZIP");
                    lk->title = dc_strdup("MP3 Audiobook Archive (ZIP)");
                    lk->is_acquisition = 1;
                } else {
                    free(escaped);
                }
            }
        }

        if (rss_url && rss_url[0] != '\0') {
            K93DiscoverLink *lk = dc_entry_push_link(e);
            if (lk) {
                lk->href = dc_strdup(rss_url);
                lk->rel = dc_strdup("http://opds-spec.org/acquisition");
                lk->mime_type = dc_strdup("application/rss+xml");
                lk->format = dc_strdup("MP3");
                lk->title = dc_strdup("Audiobook Chapter Feed (MP3)");
                lk->is_acquisition = 1;
            }
        }

        if (zip_url && zip_url[0] != '\0') {
            char *escaped = dc_escape_url_spaces(zip_url);
            dc_set_str(&e->download_url, escaped);
            free(escaped);
            dc_set_str(&e->format, "MP3");
            e->is_navigation = 0;
        } else if (rss_url && rss_url[0] != '\0') {
            dc_set_str(&e->download_url, rss_url);
            dc_set_str(&e->format, "MP3");
            e->is_navigation = 0;
        }
    }

    dc_json_free(root);
    return 0;
}

/* ============================================================================
 * Format 6: OpenStax Textbooks JSON Parser (Wagtail CMS v2 API)
 * ============================================================================ */

static void dc_openstax_parse_item(const DcJsonVal *item, K93DiscoverFeed *feed) {
    if (!item || item->type != DC_JSON_OBJECT) return;
    const char *title = dc_json_str(dc_json_get(item, "title"));
    if (!title || title[0] == '\0') return;

    K93DiscoverEntry *e = dc_feed_push_entry(feed);
    if (!e) return;
    dc_set_str(&e->title, title);
    dc_set_str(&e->author, "OpenStax");

    int pid = dc_json_int(dc_json_get(item, "id"), -1);
    if (pid >= 0) {
        char idbuf[32];
        snprintf(idbuf, sizeof(idbuf), "%d", pid);
        dc_set_str(&e->identifier, idbuf);
    }

    const DcJsonVal *meta = dc_json_get(item, "meta");
    const char *locale = meta ? dc_json_str(dc_json_get(meta, "locale")) : NULL;
    dc_set_str(&e->language, (locale && locale[0]) ? locale : "en");

    const char *slug = dc_json_str(dc_json_get(item, "slug"));
    if (!slug && meta) slug = dc_json_str(dc_json_get(meta, "slug"));
    const char *detail_url = meta ? dc_json_str(dc_json_get(meta, "detail_url")) : NULL;
    const char *html_url = meta ? dc_json_str(dc_json_get(meta, "html_url")) : NULL;

    const char *desc = dc_json_str(dc_json_get(item, "description"));
    if (desc && desc[0] != '\0') {
        char *clean = dc_clean_text_alloc(desc, strlen(desc), 1);
        dc_set_str(&e->summary, clean);
        free(clean);
    } else if (slug && slug[0] != '\0') {
        char sbuf[256];
        snprintf(sbuf, sizeof(sbuf), "OpenStax peer-reviewed free textbook (%s).", slug);
        dc_set_str(&e->summary, sbuf);
    }

    const char *cover = dc_json_str(dc_json_get(item, "cover_url"));
    if (cover && cover[0] != '\0' && dc_is_http_url(cover)) {
        dc_set_str(&e->cover_url, cover);
    }

    const char *pdf_url = dc_json_str(dc_json_get(item, "high_resolution_pdf_url"));
    if (!pdf_url || pdf_url[0] == '\0') {
        pdf_url = dc_json_str(dc_json_get(item, "pdf_url"));
    }
    if (pdf_url && !dc_is_http_url(pdf_url)) pdf_url = NULL;
    if (detail_url && !dc_is_http_url(detail_url)) detail_url = NULL;
    if (html_url && !dc_is_http_url(html_url)) html_url = NULL;

    if (pdf_url && pdf_url[0] != '\0') {
        K93DiscoverLink *lk = dc_entry_push_link(e);
        if (lk) {
            lk->href = dc_strdup(pdf_url);
            lk->rel = dc_strdup("http://opds-spec.org/acquisition");
            lk->mime_type = dc_strdup("application/pdf");
            lk->format = dc_strdup("PDF");
            lk->title = dc_strdup("Textbook PDF");
            lk->is_acquisition = 1;
        }
        dc_set_str(&e->download_url, pdf_url);
        dc_set_str(&e->format, "PDF");
        e->is_navigation = 0;
    } else if (detail_url && detail_url[0] != '\0') {
        /* Detail API URL resolves directly to high_resolution_pdf_url */
        K93DiscoverLink *lk = dc_entry_push_link(e);
        if (lk) {
            lk->href = dc_strdup(detail_url);
            lk->rel = dc_strdup("alternate");
            lk->mime_type = dc_strdup("application/json");
            lk->format = dc_strdup("PDF");
            lk->title = dc_strdup("OpenStax Book Metadata");
            lk->is_acquisition = 1;
        }
        dc_set_str(&e->download_url, detail_url);
        dc_set_str(&e->format, "PDF");
        e->is_navigation = 0;
    } else if (html_url && html_url[0] != '\0') {
        dc_set_str(&e->download_url, html_url);
        dc_set_str(&e->format, "PDF");
        e->is_navigation = 0;
    }
}

int k93_discover_parse_openstax_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed) {
    if (!data || len == 0 || !out_feed) return -1;
    DcJsonVal *root = dc_json_parse(data, len);
    if (!root || root->type != DC_JSON_OBJECT) {
        dc_json_free(root);
        return -2;
    }

    const DcJsonVal *items = dc_json_get(root, "items");
    const DcJsonVal *single_title = dc_json_get(root, "title");
    if ((!items || items->type != DC_JSON_ARRAY) && !single_title) {
        dc_json_free(root);
        return -3;
    }

    k93_discover_feed_free(out_feed);
    k93_discover_feed_init(out_feed);
    out_feed->detected_format = K93_DISCOVER_FMT_OPENSTAX_JSON;
    dc_set_str(&out_feed->title, "OpenStax Free Textbooks");
    dc_set_str(&out_feed->base_url, base_url ? base_url :
               "https://openstax.org/apps/cms/api/v2/pages/?type=books.Book&fields=title,slug,cover_url,high_resolution_pdf_url,pdf_url,description&limit=30");
    dc_set_str(&out_feed->search_template_url,
               "https://openstax.org/apps/cms/api/v2/pages/?type=books.Book&fields=title,slug,cover_url,high_resolution_pdf_url,pdf_url,description&search={searchTerms}&limit=30");

    const DcJsonVal *meta = dc_json_get(root, "meta");
    if (meta && meta->type == DC_JSON_OBJECT) {
        out_feed->total_results = dc_json_int(dc_json_get(meta, "total_count"), -1);
    }

    if (items && items->type == DC_JSON_ARRAY) {
        for (size_t i = 0; i < items->u.arr.count; i++) {
            dc_openstax_parse_item(items->u.arr.items[i], out_feed);
        }
    } else if (single_title) {
        dc_openstax_parse_item(root, out_feed);
    }

    dc_json_free(root);
    return 0;
}

/* ============================================================================
 * Format 7: Wikisource OpenSearch JSON Parser
 * ============================================================================ */

static void dc_extract_wikisource_lang(const char *url, char out_lang[16]) {
    strcpy(out_lang, "en");
    if (!url) return;
    const char *ws = dc_strcasestr(url, ".wikisource.org");
    if (!ws) return;
    const char *start = ws;
    while (start > url && start[-1] != '/' && start[-1] != '.') start--;
    size_t n = (size_t)(ws - start);
    if (n >= 2U && n < 12U) {
        if (start[0] == '-' || start[n - 1U] == '-') return;
        for (size_t i = 0; i < n; i++) {
            unsigned char ch = (unsigned char)start[i];
            if (!((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '-')) {
                return;
            }
        }
        for (size_t i = 0; i < n; i++) {
            out_lang[i] = (char)dc_tolower_ascii((unsigned char)start[i]);
        }
        out_lang[n] = '\0';
    }
}

int k93_discover_parse_wikisource_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed) {
    if (!data || len == 0 || !out_feed) return -1;
    DcJsonVal *root = dc_json_parse(data, len);
    if (!root || root->type != DC_JSON_ARRAY || root->u.arr.count < 2U) {
        dc_json_free(root);
        return -2;
    }
    const DcJsonVal *titles = root->u.arr.items[1];
    if (!titles || titles->type != DC_JSON_ARRAY) {
        dc_json_free(root);
        return -3;
    }
    const DcJsonVal *descs = (root->u.arr.count >= 3U && root->u.arr.items[2]->type == DC_JSON_ARRAY)
        ? root->u.arr.items[2] : NULL;
    const DcJsonVal *urls = (root->u.arr.count >= 4U && root->u.arr.items[3]->type == DC_JSON_ARRAY)
        ? root->u.arr.items[3] : NULL;

    char lang[16];
    const char *lang_source = base_url;
    if ((!lang_source || !dc_strcasestr(lang_source, ".wikisource.org")) &&
        urls && urls->u.arr.count > 0) {
        lang_source = dc_json_str(urls->u.arr.items[0]);
    }
    dc_extract_wikisource_lang(lang_source, lang);

    k93_discover_feed_free(out_feed);
    k93_discover_feed_init(out_feed);
    out_feed->detected_format = K93_DISCOVER_FMT_WIKISOURCE_JSON;

    char title_buf[64];
    char lang_upper[16];
    for (size_t i = 0; lang[i] != '\0' && i < sizeof(lang_upper) - 1U; i++) {
        lang_upper[i] = (char)toupper((unsigned char)lang[i]);
        lang_upper[i + 1] = '\0';
    }
    snprintf(title_buf, sizeof(title_buf), "Wikisource (%s)", lang_upper);
    dc_set_str(&out_feed->title, title_buf);
    dc_set_str(&out_feed->base_url, base_url ? base_url : "");

    char search_buf[256];
    snprintf(search_buf, sizeof(search_buf),
             "https://%s.wikisource.org/w/api.php?action=opensearch&search={searchTerms}&limit=25&format=json",
             lang);
    dc_set_str(&out_feed->search_template_url, search_buf);
    out_feed->total_results = (int)titles->u.arr.count;

    for (size_t i = 0; i < titles->u.arr.count; i++) {
        const char *page_title = dc_json_str(titles->u.arr.items[i]);
        if (!page_title || page_title[0] == '\0') continue;

        K93DiscoverEntry *e = dc_feed_push_entry(out_feed);
        if (!e) break;
        dc_set_str(&e->title, page_title);
        dc_set_str(&e->author, "Wikisource");
        dc_set_str(&e->language, lang);

        const char *desc = (descs && i < descs->u.arr.count) ? dc_json_str(descs->u.arr.items[i]) : NULL;
        if (desc && desc[0] != '\0') {
            dc_set_str(&e->summary, desc);
        } else {
            char sbuf[128];
            snprintf(sbuf, sizeof(sbuf), "Wikisource %s public domain EPUB via ws-export.", lang_upper);
            dc_set_str(&e->summary, sbuf);
        }

        char enc_page[1024];
        if (k93_discover_url_encode(page_title, enc_page, sizeof(enc_page)) == 0) {
            char dlbuf[1400];
            snprintf(dlbuf, sizeof(dlbuf),
                     "https://ws-export.wmcloud.org/?format=epub&lang=%s&page=%s",
                     lang, enc_page);
            dc_set_str(&e->download_url, dlbuf);
            dc_set_str(&e->format, "EPUB");
            e->is_navigation = 0;

            K93DiscoverLink *lk = dc_entry_push_link(e);
            if (lk) {
                lk->href = dc_strdup(dlbuf);
                lk->rel = dc_strdup("http://opds-spec.org/acquisition");
                lk->mime_type = dc_strdup("application/epub+zip");
                lk->format = dc_strdup("EPUB");
                lk->title = dc_strdup("EPUB (ws-export)");
                lk->is_acquisition = 1;
            }
        }
    }

    dc_json_free(root);
    return 0;
}

/* ============================================================================
 * Format Auto-Detection & Unified Dispatch
 * ============================================================================ */

K93DiscoverSourceFormat k93_discover_detect_format(const char *data,
                                                   size_t len,
                                                   const char *base_url) {
    if (!data || len == 0) return K93_DISCOVER_FMT_AUTO;
    size_t i = 0;
    if (len >= 3U && (unsigned char)data[0] == 0xEF &&
        (unsigned char)data[1] == 0xBB && (unsigned char)data[2] == 0xBF) {
        i = 3U;
    }
    while (i < len && isspace((unsigned char)data[i])) i++;
    if (i >= len) return K93_DISCOVER_FMT_AUTO;

    if (data[i] == '<') {
        return K93_DISCOVER_FMT_OPDS1_XML;
    }
    if (data[i] == '[') {
        return K93_DISCOVER_FMT_WIKISOURCE_JSON;
    }
    if (data[i] == '{') {
        /* URL hints first when unambiguous, verified against JSON structure */
        DcJsonVal *root = dc_json_parse(data, len);
        if (!root || root->type != DC_JSON_OBJECT) {
            dc_json_free(root);
            return K93_DISCOVER_FMT_AUTO;
        }
        K93DiscoverSourceFormat fmt = K93_DISCOVER_FMT_AUTO;
        if (dc_json_get(root, "response") && dc_json_get(dc_json_get(root, "response"), "docs")) {
            fmt = K93_DISCOVER_FMT_ARCHIVE_JSON;
        } else if (dc_json_get(root, "books") &&
                   dc_json_get(root, "books")->type == DC_JSON_ARRAY) {
            fmt = K93_DISCOVER_FMT_LIBRIVOX_JSON;
        } else if (dc_json_get(root, "results") &&
                   dc_json_get(root, "results")->type == DC_JSON_ARRAY) {
            fmt = K93_DISCOVER_FMT_GUTENDEX_JSON;
        } else if ((dc_json_get(root, "items") && dc_json_get(root, "items")->type == DC_JSON_ARRAY &&
                    dc_json_get(root, "meta")) ||
                   (base_url && dc_strcasestr(base_url, "openstax.org")) ||
                   dc_json_get(root, "high_resolution_pdf_url")) {
            fmt = K93_DISCOVER_FMT_OPENSTAX_JSON;
        } else if (dc_json_get(root, "publications") ||
                   dc_json_get(root, "navigation") ||
                   dc_json_get(root, "groups") ||
                   dc_json_get(root, "@context") ||
                   dc_json_get(root, "metadata")) {
            fmt = K93_DISCOVER_FMT_OPDS2_JSON;
        }
        dc_json_free(root);
        return fmt;
    }
    return K93_DISCOVER_FMT_AUTO;
}

int k93_discover_parse_feed(const char *data,
                            size_t len,
                            const char *base_url,
                            K93DiscoverSourceFormat format_hint,
                            K93DiscoverFeed *out_feed) {
    if (!data || len == 0 || !out_feed) return -1;
    K93DiscoverSourceFormat fmt = format_hint;
    if (fmt == K93_DISCOVER_FMT_AUTO) {
        fmt = k93_discover_detect_format(data, len, base_url);
    }
    switch (fmt) {
        case K93_DISCOVER_FMT_OPDS1_XML:
            return k93_discover_parse_opds1_xml(data, len, base_url, out_feed);
        case K93_DISCOVER_FMT_OPDS2_JSON:
            return k93_discover_parse_opds2_json(data, len, base_url, out_feed);
        case K93_DISCOVER_FMT_GUTENDEX_JSON:
            return k93_discover_parse_gutendex_json(data, len, base_url, out_feed);
        case K93_DISCOVER_FMT_ARCHIVE_JSON:
            return k93_discover_parse_archive_json(data, len, base_url, out_feed);
        case K93_DISCOVER_FMT_LIBRIVOX_JSON:
            return k93_discover_parse_librivox_json(data, len, base_url, out_feed);
        case K93_DISCOVER_FMT_OPENSTAX_JSON:
            return k93_discover_parse_openstax_json(data, len, base_url, out_feed);
        case K93_DISCOVER_FMT_WIKISOURCE_JSON:
            return k93_discover_parse_wikisource_json(data, len, base_url, out_feed);
        default:
            return -10;
    }
}

/* ============================================================================
 * Magic-Byte Payload Validator (Prevents Saving HTML/XML Error Pages as Books)
 * ============================================================================ */

static void dc_set_reason(char *out, size_t cap, const char *msg) {
    if (out && cap > 0) {
        snprintf(out, cap, "%s", msg ? msg : "");
    }
}

static int dc_starts_with_ci_bytes(const uint8_t *buf, size_t len, const char *prefix) {
    size_t plen = strlen(prefix);
    if (len < plen) return 0;
    for (size_t i = 0; i < plen; i++) {
        if (dc_tolower_ascii(buf[i]) != dc_tolower_ascii((unsigned char)prefix[i])) {
            return 0;
        }
    }
    return 1;
}

static int dc_looks_like_html_page(const uint8_t *p, size_t n) {
    if (dc_starts_with_ci_bytes(p, n, "<!doctype html") ||
        dc_starts_with_ci_bytes(p, n, "<!doctype") ||
        dc_starts_with_ci_bytes(p, n, "<html") ||
        dc_starts_with_ci_bytes(p, n, "<head") ||
        dc_starts_with_ci_bytes(p, n, "<body") ||
        dc_starts_with_ci_bytes(p, n, "<title") ||
        dc_starts_with_ci_bytes(p, n, "<script")) {
        return 1;
    }
    return 0;
}

static int dc_looks_like_xml_doc(const uint8_t *p, size_t n) {
    if (dc_starts_with_ci_bytes(p, n, "<?xml") ||
        dc_starts_with_ci_bytes(p, n, "<error") ||
        dc_starts_with_ci_bytes(p, n, "<feed") ||
        dc_starts_with_ci_bytes(p, n, "<rss")) {
        return 1;
    }
    return 0;
}

K93DiscoverDownloadStatus k93_discover_validate_download_bytes(const uint8_t *bytes,
                                                               size_t len,
                                                               const char *expected_ext,
                                                               char *out_reason,
                                                               size_t reason_cap) {
    dc_set_reason(out_reason, reason_cap, "");
    if (!bytes || len == 0) {
        dc_set_reason(out_reason, reason_cap, "Downloaded file is empty (0 bytes).");
        return K93_DL_ERR_EMPTY;
    }

    /* Normalize expected extension (strip leading '.') */
    char ext[32];
    ext[0] = '\0';
    if (expected_ext) {
        const char *s = expected_ext;
        while (*s == '.' || isspace((unsigned char)*s)) s++;
        size_t k = 0;
        while (s[k] && k + 1U < sizeof(ext)) {
            ext[k] = (char)dc_tolower_ascii((unsigned char)s[k]);
            k++;
        }
        ext[k] = '\0';
    }

    int expect_html = (strcmp(ext, "html") == 0 || strcmp(ext, "htm") == 0 || strcmp(ext, "xhtml") == 0);
    int expect_fb2  = (strcmp(ext, "fb2") == 0);
    int expect_xml  = (expect_fb2 || strcmp(ext, "xml") == 0 || expect_html);

    /* Skip optional UTF-8 BOM and leading whitespace for text/HTML/XML error detection */
    size_t skip = 0;
    if (len >= 3U && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        skip = 3U;
    }
    while (skip < len && isspace(bytes[skip])) skip++;
    const uint8_t *trimmed = bytes + skip;
    size_t tlen = len - skip;

    if (!expect_html && dc_looks_like_html_page(trimmed, tlen)) {
        dc_set_reason(out_reason, reason_cap,
                      "Server returned an HTML web page instead of a valid book file.");
        return K93_DL_ERR_HTML_ERROR_PAGE;
    }
    if (!expect_xml && dc_looks_like_xml_doc(trimmed, tlen)) {
        dc_set_reason(out_reason, reason_cap,
                      "Server returned an XML error/feed document instead of a valid book file.");
        return K93_DL_ERR_XML_ERROR_PAGE;
    }

    /* Format-specific magic-byte verification */
    if (strcmp(ext, "epub") == 0 || strcmp(ext, "cbz") == 0 ||
        strcmp(ext, "zip") == 0 || strcmp(ext, "docx") == 0 ||
        strcmp(ext, "fb2.zip") == 0) {
        if (len < 4U) {
            dc_set_reason(out_reason, reason_cap, "Archive file is truncated (< 4 bytes).");
            return K93_DL_ERR_TOO_SMALL;
        }
        if (bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04) {
            return K93_DL_VALID;
        }
        dc_set_reason(out_reason, reason_cap,
                      "Invalid ZIP/EPUB header (expected PK\\x03\\x04 signature).");
        return K93_DL_ERR_MAGIC_MISMATCH;
    }

    if (strcmp(ext, "pdf") == 0) {
        if (len < 5U) {
            dc_set_reason(out_reason, reason_cap, "PDF file is truncated (< 5 bytes).");
            return K93_DL_ERR_TOO_SMALL;
        }
        /* PDF header %PDF- is normally at offset 0 (spec permits small preamble) */
        size_t max_scan = (len < 1024U) ? len : 1024U;
        for (size_t i = 0; i + 5U <= max_scan; i++) {
            if (memcmp(bytes + i, "%PDF-", 5) == 0) {
                return K93_DL_VALID;
            }
        }
        dc_set_reason(out_reason, reason_cap, "Invalid PDF header (expected %PDF- signature).");
        return K93_DL_ERR_MAGIC_MISMATCH;
    }

    if (strcmp(ext, "djvu") == 0 || strcmp(ext, "djv") == 0) {
        if (len < 8U) {
            dc_set_reason(out_reason, reason_cap, "DjVu file is truncated (< 8 bytes).");
            return K93_DL_ERR_TOO_SMALL;
        }
        if (memcmp(bytes, "AT&TFORM", 8) == 0) {
            return K93_DL_VALID;
        }
        dc_set_reason(out_reason, reason_cap, "Invalid DjVu header (expected AT&TFORM signature).");
        return K93_DL_ERR_MAGIC_MISMATCH;
    }

    if (strcmp(ext, "mp3") == 0) {
        if (len < 3U) {
            dc_set_reason(out_reason, reason_cap, "MP3 file is truncated (< 3 bytes).");
            return K93_DL_ERR_TOO_SMALL;
        }
        /* ID3v2 tag */
        if (bytes[0] == 'I' && bytes[1] == 'D' && bytes[2] == '3') {
            return K93_DL_VALID;
        }
        /* Raw MPEG audio frame sync: 11 set bits, valid version (!= 01), valid layer (!= 00) */
        if (bytes[0] == 0xFF &&
            (bytes[1] & 0xE0U) == 0xE0U &&
            (bytes[1] & 0x18U) != 0x08U &&
            (bytes[1] & 0x06U) != 0x00U) {
            return K93_DL_VALID;
        }
        dc_set_reason(out_reason, reason_cap, "Invalid MP3 audio header (expected ID3 or MPEG sync).");
        return K93_DL_ERR_MAGIC_MISMATCH;
    }

    if (strcmp(ext, "m4b") == 0 || strcmp(ext, "m4a") == 0 || strcmp(ext, "mp4") == 0) {
        if (len < 8U) {
            dc_set_reason(out_reason, reason_cap, "M4B audio file is truncated (< 8 bytes).");
            return K93_DL_ERR_TOO_SMALL;
        }
        if (memcmp(bytes + 4, "ftyp", 4) == 0) {
            return K93_DL_VALID;
        }
        dc_set_reason(out_reason, reason_cap, "Invalid M4B/MP4 container (expected ftyp atom).");
        return K93_DL_ERR_MAGIC_MISMATCH;
    }

    if (strcmp(ext, "rtf") == 0) {
        if (tlen < 5U) {
            dc_set_reason(out_reason, reason_cap, "RTF file is truncated (< 5 bytes).");
            return K93_DL_ERR_TOO_SMALL;
        }
        if (memcmp(trimmed, "{\\rtf", 5) == 0) {
            return K93_DL_VALID;
        }
        dc_set_reason(out_reason, reason_cap, "Invalid RTF header (expected {\\rtf).");
        return K93_DL_ERR_MAGIC_MISMATCH;
    }

    if (expect_fb2) {
        if (len >= 4U && bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04) {
            return K93_DL_VALID;
        }
        if (dc_starts_with_ci_bytes(trimmed, tlen, "<?xml") ||
            dc_starts_with_ci_bytes(trimmed, tlen, "<fictionbook")) {
            return K93_DL_VALID;
        }
        dc_set_reason(out_reason, reason_cap, "Invalid FB2 header (expected XML or FictionBook).");
        return K93_DL_ERR_MAGIC_MISMATCH;
    }

    if (strcmp(ext, "mobi") == 0 || strcmp(ext, "prc") == 0 ||
        strcmp(ext, "azw") == 0 || strcmp(ext, "azw3") == 0) {
        if (len < 68U) {
            dc_set_reason(out_reason, reason_cap, "MOBI/PRC file is truncated (< 68 bytes).");
            return K93_DL_ERR_TOO_SMALL;
        }
        if (memcmp(bytes + 60, "BOOKMOBI", 8) == 0 || memcmp(bytes + 60, "TEXtREAd", 8) == 0) {
            return K93_DL_VALID;
        }
        dc_set_reason(out_reason, reason_cap, "Invalid MOBI/PRC header (expected BOOKMOBI/TEXtREAd).");
        return K93_DL_ERR_MAGIC_MISMATCH;
    }

    return K93_DL_VALID;
}

const char *k93_discover_download_status_string(K93DiscoverDownloadStatus status) {
    switch (status) {
        case K93_DL_VALID:               return "valid";
        case K93_DL_ERR_EMPTY:           return "empty";
        case K93_DL_ERR_TOO_SMALL:       return "too_small";
        case K93_DL_ERR_HTML_ERROR_PAGE: return "html_error_page";
        case K93_DL_ERR_XML_ERROR_PAGE:  return "xml_error_page";
        case K93_DL_ERR_MAGIC_MISMATCH:  return "magic_mismatch";
        default:                         return "unknown";
    }
}

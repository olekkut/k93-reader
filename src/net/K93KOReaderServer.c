#include "K93KOReaderServer.h"

#include <ctype.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* === Growable String Builder === */

typedef struct {
    char *data;
    size_t len;
    size_t cap;
    bool oom;
} k93_ks_sb_t;

static void ks_sb_init(k93_ks_sb_t *sb, size_t init_cap) {
    sb->len = 0u;
    sb->cap = (init_cap >= 64u) ? init_cap : 256u;
    sb->data = (char *)malloc(sb->cap);
    sb->oom = (sb->data == NULL);
    if (sb->data) {
        sb->data[0] = '\0';
    }
}

static bool ks_sb_reserve(k93_ks_sb_t *sb, size_t extra) {
    if (sb->oom) return false;
    if (extra > SIZE_MAX - sb->len - 1u) {
        sb->oom = true;
        return false;
    }
    size_t needed = sb->len + extra + 1u;
    if (needed <= sb->cap) return true;
    size_t new_cap = sb->cap;
    while (new_cap < needed) {
        if (new_cap > (SIZE_MAX / 2u)) {
            sb->oom = true;
            return false;
        }
        new_cap *= 2u;
    }
    char *p = (char *)realloc(sb->data, new_cap);
    if (!p) {
        sb->oom = true;
        return false;
    }
    sb->data = p;
    sb->cap = new_cap;
    return true;
}

static void ks_sb_append_mem(k93_ks_sb_t *sb, const char *s, size_t n) {
    if (!s || n == 0u) return;
    if (!ks_sb_reserve(sb, n)) return;
    memcpy(sb->data + sb->len, s, n);
    sb->len += n;
    sb->data[sb->len] = '\0';
}

static void ks_sb_append_str(k93_ks_sb_t *sb, const char *s) {
    if (!s) return;
    ks_sb_append_mem(sb, s, strlen(s));
}

static void ks_sb_append_char(k93_ks_sb_t *sb, char c) {
    if (!ks_sb_reserve(sb, 1u)) return;
    sb->data[sb->len++] = c;
    sb->data[sb->len] = '\0';
}

static void ks_sb_append_xml_escaped(k93_ks_sb_t *sb, const char *s) {
    if (!s) return;
    for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
        unsigned char c = *p;
        if (c == '&') {
            ks_sb_append_mem(sb, "&amp;", 5u);
        } else if (c == '<') {
            ks_sb_append_mem(sb, "&lt;", 4u);
        } else if (c == '>') {
            ks_sb_append_mem(sb, "&gt;", 4u);
        } else if (c == '"') {
            ks_sb_append_mem(sb, "&quot;", 6u);
        } else if (c == '\'') {
            ks_sb_append_mem(sb, "&apos;", 6u);
        } else if ((c < 0x20u && c != '\t' && c != '\n' && c != '\r') || c == 0x7Fu) {
            ks_sb_append_char(sb, ' ');
        } else {
            ks_sb_append_char(sb, (char)c);
        }
    }
}

static void ks_sb_append_json_string(k93_ks_sb_t *sb, const char *s) {
    ks_sb_append_char(sb, '"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
            unsigned char c = *p;
            switch (c) {
                case '"':  ks_sb_append_mem(sb, "\\\"", 2u); break;
                case '\\': ks_sb_append_mem(sb, "\\\\", 2u); break;
                case '\b': ks_sb_append_mem(sb, "\\b", 2u); break;
                case '\f': ks_sb_append_mem(sb, "\\f", 2u); break;
                case '\n': ks_sb_append_mem(sb, "\\n", 2u); break;
                case '\r': ks_sb_append_mem(sb, "\\r", 2u); break;
                case '\t': ks_sb_append_mem(sb, "\\t", 2u); break;
                default:
                    if (c < 0x20u) {
                        char esc[8];
                        int n = snprintf(esc, sizeof(esc), "\\u%04x", (unsigned int)c);
                        if (n > 0) ks_sb_append_mem(sb, esc, (size_t)n);
                    } else {
                        ks_sb_append_char(sb, (char)c);
                    }
                    break;
            }
        }
    }
    ks_sb_append_char(sb, '"');
}

static void ks_sb_append_url_attr(k93_ks_sb_t *sb, const char *base_url, const char *rel_path) {
    if (base_url && base_url[0] != '\0') {
        size_t blen = strlen(base_url);
        while (blen > 0u && base_url[blen - 1u] == '/') {
            blen--;
        }
        for (size_t i = 0u; i < blen; i++) {
            char tmp[2] = { base_url[i], '\0' };
            ks_sb_append_xml_escaped(sb, tmp);
        }
    }
    if (rel_path) {
        ks_sb_append_xml_escaped(sb, rel_path);
    }
}

/* === ISO-8601 UTC Timestamp Formatting === */

static void ks_days_to_ymd(int64_t z, int *out_y, int *out_m, int *out_d) {
    z += 719468;
    int64_t era = (z >= 0 ? z : z - 146096) / 146097;
    uint64_t doe = (uint64_t)(z - era * 146097);
    uint64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    int64_t y = (int64_t)yoe + era * 400;
    uint64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    uint64_t mp = (5 * doy + 2) / 153;
    uint64_t d = doy - (153 * mp + 2) / 5 + 1;
    uint64_t m = mp + (mp < 10 ? 3 : (uint64_t)(-9));
    if (m <= 2) {
        y += 1;
    }
    *out_y = (int)y;
    *out_m = (int)m;
    *out_d = (int)d;
}

static void ks_format_iso_utc(double epoch_sec, char out[24]) {
    if (!(epoch_sec > 0.0) || !isfinite(epoch_sec) || epoch_sec > 253402300799.0) {
        snprintf(out, 24u, "2026-01-01T00:00:00Z");
        return;
    }
    int64_t sec = (int64_t)epoch_sec;
    int64_t days = sec / 86400;
    int64_t rem = sec % 86400;
    if (rem < 0) {
        rem += 86400;
        days -= 1;
    }
    int y = 1970, m = 1, d = 1;
    ks_days_to_ymd(days, &y, &m, &d);
    if (y < 1970) y = 1970;
    if (y > 9999) y = 9999;
    int hh = (int)(rem / 3600);
    int mm = (int)((rem % 3600) / 60);
    int ss = (int)(rem % 60);
    snprintf(out, 24u, "%04d-%02d-%02dT%02d:%02d:%02dZ", y, m, d, hh, mm, ss);
}

/* === ASCII Helpers === */

static bool ks_ieq_ascii(const char *a, const char *b) {
    if (!a || !b) return false;
    while (*a && *b) {
        unsigned char ca = (unsigned char)*a;
        unsigned char cb = (unsigned char)*b;
        if (ca >= 'A' && ca <= 'Z') ca = (unsigned char)(ca + 32u);
        if (cb >= 'A' && cb <= 'Z') cb = (unsigned char)(cb + 32u);
        if (ca != cb) return false;
        a++;
        b++;
    }
    return (*a == '\0' && *b == '\0');
}

static bool ks_const_time_eq_lower(const char *a, const char *b) {
    if (!a || !b) return false;
    size_t la = strlen(a);
    size_t lb = strlen(b);
    if (la == 0u || la != lb) return false;
    unsigned char diff = 0u;
    for (size_t i = 0u; i < la; i++) {
        unsigned char ca = (unsigned char)a[i];
        unsigned char cb = (unsigned char)b[i];
        if (ca >= 'A' && ca <= 'Z') ca = (unsigned char)(ca + 32u);
        if (cb >= 'A' && cb <= 'Z') cb = (unsigned char)(cb + 32u);
        diff |= (unsigned char)(ca ^ cb);
    }
    return (diff == 0u);
}

static bool ks_const_time_eq_exact(const char *a, const char *b) {
    if (!a || !b) return false;
    size_t la = strlen(a);
    size_t lb = strlen(b);
    if (la == 0u || la != lb) return false;
    unsigned char diff = 0u;
    for (size_t i = 0u; i < la; i++) {
        diff |= (unsigned char)((unsigned char)a[i] ^ (unsigned char)b[i]);
    }
    return (diff == 0u);
}

/* === Local OPDS 1.2 Feed Generator === */

const char *k93_koreader_mime_for_format(const char *format) {
    if (!format || format[0] == '\0') return "application/octet-stream";
    if (ks_ieq_ascii(format, "EPUB")) return "application/epub+zip";
    if (ks_ieq_ascii(format, "PDF")) return "application/pdf";
    if (ks_ieq_ascii(format, "DJVU") || ks_ieq_ascii(format, "DJV")) return "image/vnd.djvu";
    if (ks_ieq_ascii(format, "CBZ")) return "application/vnd.comicbook+zip";
    if (ks_ieq_ascii(format, "FB2") || ks_ieq_ascii(format, "FB2.ZIP")) return "application/x-fictionbook+xml";
    if (ks_ieq_ascii(format, "MOBI") || ks_ieq_ascii(format, "PRC") || ks_ieq_ascii(format, "AZW")) {
        return "application/x-mobipocket-ebook";
    }
    if (ks_ieq_ascii(format, "RTF")) return "application/rtf";
    if (ks_ieq_ascii(format, "HTML") || ks_ieq_ascii(format, "HTM")) return "text/html";
    if (ks_ieq_ascii(format, "DOCX")) {
        return "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
    }
    if (ks_ieq_ascii(format, "MD") || ks_ieq_ascii(format, "MARKDOWN")) return "text/markdown";
    if (ks_ieq_ascii(format, "TXT")) return "text/plain";
    if (ks_ieq_ascii(format, "M4B") || ks_ieq_ascii(format, "M4A")) return "audio/mp4";
    if (ks_ieq_ascii(format, "MP3")) return "audio/mpeg";
    return "application/octet-stream";
}

char *k93_koreader_build_opds_root(const char *base_url,
                                   const char *library_title,
                                   size_t total_book_count,
                                   double updated_epoch,
                                   size_t *out_len) {
    k93_ks_sb_t sb;
    ks_sb_init(&sb, 1024u);
    if (sb.oom) {
        if (out_len) *out_len = 0u;
        return NULL;
    }

    const char *title = (library_title && library_title[0] != '\0') ? library_title : "K93Reader Library";
    char ts[24];
    ks_format_iso_utc(updated_epoch, ts);

    ks_sb_append_str(&sb,
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        "<feed xmlns=\"http://www.w3.org/2005/Atom\" "
        "xmlns:opds=\"http://opds-spec.org/2010/catalog\" "
        "xmlns:dc=\"http://purl.org/dc/terms/\">\n"
        "  <id>urn:k93reader:opds:root</id>\n"
        "  <title>");
    ks_sb_append_xml_escaped(&sb, title);
    ks_sb_append_str(&sb, "</title>\n  <updated>");
    ks_sb_append_str(&sb, ts);
    ks_sb_append_str(&sb, "</updated>\n  <author><name>K93Reader</name></author>\n");

    ks_sb_append_str(&sb, "  <link rel=\"self\" href=\"");
    ks_sb_append_url_attr(&sb, base_url, "/opds");
    ks_sb_append_str(&sb, "\" type=\"application/atom+xml;profile=opds-catalog;kind=navigation\"/>\n");

    ks_sb_append_str(&sb, "  <link rel=\"start\" href=\"");
    ks_sb_append_url_attr(&sb, base_url, "/opds");
    ks_sb_append_str(&sb, "\" type=\"application/atom+xml;profile=opds-catalog;kind=navigation\"/>\n");

    ks_sb_append_str(&sb, "  <link rel=\"search\" href=\"");
    ks_sb_append_url_attr(&sb, base_url, "/opds/search?q={searchTerms}");
    ks_sb_append_str(&sb, "\" type=\"application/atom+xml;profile=opds-catalog;kind=acquisition\"/>\n");

    /* Entry 1: All Books */
    char desc[128];
    snprintf(desc, sizeof(desc), "Browse all %zu %s in this K93Reader library.",
             total_book_count, (total_book_count == 1u) ? "book" : "books");

    ks_sb_append_str(&sb,
        "  <entry>\n"
        "    <title>All Books</title>\n"
        "    <id>urn:k93reader:opds:all</id>\n"
        "    <updated>");
    ks_sb_append_str(&sb, ts);
    ks_sb_append_str(&sb, "</updated>\n    <content type=\"text\">");
    ks_sb_append_xml_escaped(&sb, desc);
    ks_sb_append_str(&sb, "</content>\n    <link rel=\"subsection\" href=\"");
    ks_sb_append_url_attr(&sb, base_url, "/opds/all");
    ks_sb_append_str(&sb,
        "\" type=\"application/atom+xml;profile=opds-catalog;kind=acquisition\"/>\n"
        "  </entry>\n"
        "</feed>\n");

    if (sb.oom) {
        free(sb.data);
        if (out_len) *out_len = 0u;
        return NULL;
    }
    if (out_len) *out_len = sb.len;
    return sb.data;
}

char *k93_koreader_build_opds_books(const char *base_url,
                                    const char *feed_id,
                                    const char *feed_title,
                                    const char *self_href,
                                    const K93KOReaderOPDSBook *books,
                                    size_t book_count,
                                    double updated_epoch,
                                    size_t *out_len) {
    k93_ks_sb_t sb;
    ks_sb_init(&sb, 1024u + book_count * 512u);
    if (sb.oom) {
        if (out_len) *out_len = 0u;
        return NULL;
    }

    const char *fid = (feed_id && feed_id[0] != '\0') ? feed_id : "urn:k93reader:opds:all";
    const char *ftitle = (feed_title && feed_title[0] != '\0') ? feed_title : "All Books";
    const char *shref = (self_href && self_href[0] != '\0') ? self_href : "/opds/all";

    char feed_ts[24];
    ks_format_iso_utc(updated_epoch, feed_ts);

    ks_sb_append_str(&sb,
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        "<feed xmlns=\"http://www.w3.org/2005/Atom\" "
        "xmlns:opds=\"http://opds-spec.org/2010/catalog\" "
        "xmlns:dc=\"http://purl.org/dc/terms/\">\n"
        "  <id>");
    ks_sb_append_xml_escaped(&sb, fid);
    ks_sb_append_str(&sb, "</id>\n  <title>");
    ks_sb_append_xml_escaped(&sb, ftitle);
    ks_sb_append_str(&sb, "</title>\n  <updated>");
    ks_sb_append_str(&sb, feed_ts);
    ks_sb_append_str(&sb, "</updated>\n  <author><name>K93Reader</name></author>\n");

    ks_sb_append_str(&sb, "  <link rel=\"self\" href=\"");
    ks_sb_append_url_attr(&sb, base_url, shref);
    ks_sb_append_str(&sb, "\" type=\"application/atom+xml;profile=opds-catalog;kind=acquisition\"/>\n");

    ks_sb_append_str(&sb, "  <link rel=\"start\" href=\"");
    ks_sb_append_url_attr(&sb, base_url, "/opds");
    ks_sb_append_str(&sb, "\" type=\"application/atom+xml;profile=opds-catalog;kind=navigation\"/>\n");

    ks_sb_append_str(&sb, "  <link rel=\"search\" href=\"");
    ks_sb_append_url_attr(&sb, base_url, "/opds/search?q={searchTerms}");
    ks_sb_append_str(&sb, "\" type=\"application/atom+xml;profile=opds-catalog;kind=acquisition\"/>\n");

    for (size_t i = 0u; i < book_count; i++) {
        if (!books) break;
        const K93KOReaderOPDSBook *b = &books[i];
        const char *btitle = (b->title && b->title[0] != '\0') ? b->title : "Untitled";
        const char *bauthor = (b->author && b->author[0] != '\0') ? b->author : "Unknown Author";
        const char *bfmt = (b->format && b->format[0] != '\0') ? b->format : "BOOK";
        const char *mime = k93_koreader_mime_for_format(bfmt);

        char book_ts[24];
        ks_format_iso_utc((b->updated_epoch > 0.0) ? b->updated_epoch : updated_epoch, book_ts);

        char id_str[64];
        snprintf(id_str, sizeof(id_str), "urn:k93reader:book:%lld", (long long)b->id);

        char cover_path[64];
        snprintf(cover_path, sizeof(cover_path), "/api/books/%lld/cover", (long long)b->id);

        char file_path[64];
        snprintf(file_path, sizeof(file_path), "/api/books/%lld/file", (long long)b->id);

        ks_sb_append_str(&sb, "  <entry>\n    <id>");
        ks_sb_append_str(&sb, id_str);
        ks_sb_append_str(&sb, "</id>\n    <title>");
        ks_sb_append_xml_escaped(&sb, btitle);
        ks_sb_append_str(&sb, "</title>\n    <author><name>");
        ks_sb_append_xml_escaped(&sb, bauthor);
        ks_sb_append_str(&sb, "</name></author>\n    <updated>");
        ks_sb_append_str(&sb, book_ts);
        ks_sb_append_str(&sb, "</updated>\n");

        if (b->language && b->language[0] != '\0') {
            ks_sb_append_str(&sb, "    <dc:language>");
            ks_sb_append_xml_escaped(&sb, b->language);
            ks_sb_append_str(&sb, "</dc:language>\n");
        }

        if (b->summary && b->summary[0] != '\0') {
            ks_sb_append_str(&sb, "    <summary type=\"text\">");
            ks_sb_append_xml_escaped(&sb, b->summary);
            ks_sb_append_str(&sb, "</summary>\n");
        } else {
            ks_sb_append_str(&sb, "    <summary type=\"text\">Format: ");
            ks_sb_append_xml_escaped(&sb, bfmt);
            if (b->series_name && b->series_name[0] != '\0') {
                ks_sb_append_str(&sb, " | Series: ");
                ks_sb_append_xml_escaped(&sb, b->series_name);
                if (isfinite(b->series_index) && b->series_index > 0.0 && b->series_index <= 1e9) {
                    char idx_buf[32];
                    snprintf(idx_buf, sizeof(idx_buf), " #%.0f", b->series_index);
                    ks_sb_append_str(&sb, idx_buf);
                }
            }
            ks_sb_append_str(&sb, "</summary>\n");
        }

        if (b->has_cover) {
            ks_sb_append_str(&sb, "    <link rel=\"http://opds-spec.org/image\" href=\"");
            ks_sb_append_url_attr(&sb, base_url, cover_path);
            ks_sb_append_str(&sb, "\" type=\"image/jpeg\"/>\n");

            ks_sb_append_str(&sb, "    <link rel=\"http://opds-spec.org/image/thumbnail\" href=\"");
            ks_sb_append_url_attr(&sb, base_url, cover_path);
            ks_sb_append_str(&sb, "\" type=\"image/jpeg\"/>\n");
        }

        ks_sb_append_str(&sb, "    <link rel=\"http://opds-spec.org/acquisition\" href=\"");
        ks_sb_append_url_attr(&sb, base_url, file_path);
        ks_sb_append_str(&sb, "\" type=\"");
        ks_sb_append_xml_escaped(&sb, mime);
        if (b->file_size > 0) {
            char len_attr[48];
            snprintf(len_attr, sizeof(len_attr), "\" length=\"%lld\"/>\n", (long long)b->file_size);
            ks_sb_append_str(&sb, len_attr);
        } else {
            ks_sb_append_str(&sb, "\"/>\n");
        }
        ks_sb_append_str(&sb, "  </entry>\n");
    }

    ks_sb_append_str(&sb, "</feed>\n");

    if (sb.oom) {
        free(sb.data);
        if (out_len) *out_len = 0u;
        return NULL;
    }
    if (out_len) *out_len = sb.len;
    return sb.data;
}

char *k93_koreader_build_opds_opensearch(const char *base_url,
                                         const char *short_name,
                                         size_t *out_len) {
    k93_ks_sb_t sb;
    ks_sb_init(&sb, 512u);
    if (sb.oom) {
        if (out_len) *out_len = 0u;
        return NULL;
    }

    const char *name = (short_name && short_name[0] != '\0') ? short_name : "K93Reader";
    ks_sb_append_str(&sb,
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        "<OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\">\n"
        "  <ShortName>");
    ks_sb_append_xml_escaped(&sb, name);
    ks_sb_append_str(&sb,
        "</ShortName>\n"
        "  <Description>Search K93Reader local library</Description>\n"
        "  <InputEncoding>UTF-8</InputEncoding>\n"
        "  <Url type=\"application/atom+xml;profile=opds-catalog;kind=acquisition\" template=\"");
    ks_sb_append_url_attr(&sb, base_url, "/opds/search?q={searchTerms}");
    ks_sb_append_str(&sb, "\"/>\n</OpenSearchDescription>\n");

    if (sb.oom) {
        free(sb.data);
        if (out_len) *out_len = 0u;
        return NULL;
    }
    if (out_len) *out_len = sb.len;
    return sb.data;
}

/* === Self-Contained RFC 1321 MD5 === */

static const uint32_t ks_md5_k[64] = {
    0xd76aa478U, 0xe8c7b756U, 0x242070dbU, 0xc1bdceeeU,
    0xf57c0fafU, 0x4787c62aU, 0xa8304613U, 0xfd469501U,
    0x698098d8U, 0x8b44f7afU, 0xffff5bb1U, 0x895cd7beU,
    0x6b901122U, 0xfd987193U, 0xa679438eU, 0x49b40821U,
    0xf61e2562U, 0xc040b340U, 0x265e5a51U, 0xe9b6c7aaU,
    0xd62f105dU, 0x02441453U, 0xd8a1e681U, 0xe7d3fbc8U,
    0x21e1cde6U, 0xc33707d6U, 0xf4d50d87U, 0x455a14edU,
    0xa9e3e905U, 0xfcefa3f8U, 0x676f02d9U, 0x8d2a4c8aU,
    0xfffa3942U, 0x8771f681U, 0x6d9d6122U, 0xfde5380cU,
    0xa4beea44U, 0x4bdecfa9U, 0xf6bb4b60U, 0xbebfbc70U,
    0x289b7ec6U, 0xeaa127faU, 0xd4ef3085U, 0x04881d05U,
    0xd9d4d039U, 0xe6db99e5U, 0x1fa27cf8U, 0xc4ac5665U,
    0xf4292244U, 0x432aff97U, 0xab9423a7U, 0xfc93a039U,
    0x655b59c3U, 0x8f0ccc92U, 0xffeff47dU, 0x85845dd1U,
    0x6fa87e4fU, 0xfe2ce6e0U, 0xa3014314U, 0x4e0811a1U,
    0xf7537e82U, 0xbd3af235U, 0x2ad7d2bbU, 0xeb86d391U
};

static const uint8_t ks_md5_s[64] = {
    7, 12, 17, 22,  7, 12, 17, 22,  7, 12, 17, 22,  7, 12, 17, 22,
    5,  9, 14, 20,  5,  9, 14, 20,  5,  9, 14, 20,  5,  9, 14, 20,
    4, 11, 16, 23,  4, 11, 16, 23,  4, 11, 16, 23,  4, 11, 16, 23,
    6, 10, 15, 21,  6, 10, 15, 21,  6, 10, 15, 21,  6, 10, 15, 21
};

static uint32_t ks_rotl32(uint32_t x, uint8_t s) {
    return (x << s) | (x >> (32U - s));
}

static uint32_t ks_load_le32(const uint8_t *p) {
    return ((uint32_t)p[0]) |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static void ks_store_le32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
    p[2] = (uint8_t)((v >> 16) & 0xFFU);
    p[3] = (uint8_t)((v >> 24) & 0xFFU);
}

static void ks_md5_transform(uint32_t state[4], const uint8_t block[64]) {
    uint32_t m[16];
    for (int i = 0; i < 16; i++) {
        m[i] = ks_load_le32(block + (size_t)i * 4U);
    }
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    for (int i = 0; i < 64; i++) {
        uint32_t f = 0u;
        int g = 0;
        if (i < 16) {
            f = (b & c) | ((~b) & d);
            g = i;
        } else if (i < 32) {
            f = (d & b) | ((~d) & c);
            g = (5 * i + 1) & 15;
        } else if (i < 48) {
            f = b ^ c ^ d;
            g = (3 * i + 5) & 15;
        } else {
            f = c ^ (b | (~d));
            g = (7 * i) & 15;
        }
        uint32_t tmp = d;
        d = c;
        c = b;
        b = b + ks_rotl32(a + f + ks_md5_k[i] + m[g], ks_md5_s[i]);
        a = tmp;
    }
    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
}

static void ks_md5_bytes(const uint8_t *data, size_t len, char out_hex[33]) {
    uint32_t state[4] = { 0x67452301U, 0xefcdab89U, 0x98badcfeU, 0x10325476U };
    uint8_t block[64];
    size_t i = 0u;
    while (i + 64u <= len) {
        ks_md5_transform(state, data + i);
        i += 64u;
    }
    size_t rem = len - i;
    memset(block, 0, sizeof(block));
    if (rem > 0u && data) {
        memcpy(block, data + i, rem);
    }
    block[rem] = 0x80U;
    if (rem >= 56u) {
        ks_md5_transform(state, block);
        memset(block, 0, sizeof(block));
    }
    uint64_t bits = (uint64_t)len << 3;
    ks_store_le32(block + 56, (uint32_t)(bits & 0xFFFFFFFFULL));
    ks_store_le32(block + 60, (uint32_t)((bits >> 32) & 0xFFFFFFFFULL));
    ks_md5_transform(state, block);

    uint8_t digest[16];
    for (int j = 0; j < 4; j++) {
        ks_store_le32(digest + (size_t)j * 4u, state[j]);
    }
    static const char hex[] = "0123456789abcdef";
    for (int j = 0; j < 16; j++) {
        out_hex[j * 2]     = hex[(digest[j] >> 4) & 0x0Fu];
        out_hex[j * 2 + 1] = hex[digest[j] & 0x0Fu];
    }
    out_hex[32] = '\0';
}

bool k93_kosync_is_valid_md5_hex(const char *s) {
    if (!s) return false;
    size_t n = 0u;
    while (s[n] != '\0') {
        unsigned char c = (unsigned char)s[n];
        bool ok = (c >= '0' && c <= '9') ||
                  (c >= 'a' && c <= 'f') ||
                  (c >= 'A' && c <= 'F');
        if (!ok || n >= 32u) return false;
        n++;
    }
    return (n == 32u);
}

void k93_kosync_hash_password(const char *plain_password, char out_md5_hex[33]) {
    if (!out_md5_hex) return;
    if (!plain_password) plain_password = "";
    ks_md5_bytes((const uint8_t *)plain_password, strlen(plain_password), out_md5_hex);
}

static void ks_copy_lower_if_hex(char *dst, size_t dst_cap, const char *src) {
    if (!dst || dst_cap == 0u) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    bool is_hex = k93_kosync_is_valid_md5_hex(src);
    size_t w = 0u;
    for (size_t i = 0u; src[i] != '\0' && w + 1u < dst_cap; i++) {
        unsigned char c = (unsigned char)src[i];
        if (is_hex && c >= 'A' && c <= 'F') {
            c = (unsigned char)(c + 32u);
        }
        dst[w++] = (char)c;
    }
    dst[w] = '\0';
}

/* === Minimal Pure C99 JSON Object Scanner === */

typedef struct {
    const char *s;
    size_t len;
    size_t pos;
} ks_json_t;

static void ks_json_skip_ws(ks_json_t *j) {
    while (j->pos < j->len) {
        char c = j->s[j->pos];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            j->pos++;
        } else {
            break;
        }
    }
}

static int ks_hex_digit(char c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}

static bool ks_append_utf8(char *out, size_t cap, size_t *w, uint32_t cp) {
    if (cp == 0u || (cp >= 0xD800u && cp <= 0xDFFFu) || cp > 0x10FFFFu) {
        return false;
    }
    if (!out || cap == 0u) return true;
    if (cp < 0x80u) {
        if (*w + 1u >= cap) return false;
        out[(*w)++] = (char)cp;
        return true;
    } else if (cp < 0x800u) {
        if (*w + 2u >= cap) return false;
        out[(*w)++] = (char)(0xC0u | (cp >> 6));
        out[(*w)++] = (char)(0x80u | (cp & 0x3Fu));
        return true;
    } else if (cp < 0x10000u) {
        if (*w + 3u >= cap) return false;
        out[(*w)++] = (char)(0xE0u | (cp >> 12));
        out[(*w)++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
        out[(*w)++] = (char)(0x80u | (cp & 0x3Fu));
        return true;
    } else {
        if (*w + 4u >= cap) return false;
        out[(*w)++] = (char)(0xF0u | (cp >> 18));
        out[(*w)++] = (char)(0x80u | ((cp >> 12) & 0x3Fu));
        out[(*w)++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
        out[(*w)++] = (char)(0x80u | (cp & 0x3Fu));
        return true;
    }
}

static bool ks_json_parse_string(ks_json_t *j, char *out, size_t cap) {
    ks_json_skip_ws(j);
    if (j->pos >= j->len || j->s[j->pos] != '"') return false;
    j->pos++;
    size_t w = 0u;
    while (j->pos < j->len) {
        char c = j->s[j->pos++];
        if (c == '"') {
            if (out && cap > 0u) out[w] = '\0';
            return true;
        }
        if (c == '\\') {
            if (j->pos >= j->len) return false;
            char esc = j->s[j->pos++];
            char decoded = 0;
            switch (esc) {
                case '"':  decoded = '"'; break;
                case '\\': decoded = '\\'; break;
                case '/':  decoded = '/'; break;
                case 'b':  decoded = '\b'; break;
                case 'f':  decoded = '\f'; break;
                case 'n':  decoded = '\n'; break;
                case 'r':  decoded = '\r'; break;
                case 't':  decoded = '\t'; break;
                case 'u': {
                    if (j->pos + 4u > j->len) return false;
                    int d0 = ks_hex_digit(j->s[j->pos]);
                    int d1 = ks_hex_digit(j->s[j->pos + 1u]);
                    int d2 = ks_hex_digit(j->s[j->pos + 2u]);
                    int d3 = ks_hex_digit(j->s[j->pos + 3u]);
                    if (d0 < 0 || d1 < 0 || d2 < 0 || d3 < 0) return false;
                    j->pos += 4u;
                    uint32_t cp = (uint32_t)((d0 << 12) | (d1 << 8) | (d2 << 4) | d3);
                    if (cp >= 0xD800u && cp <= 0xDBFFu) {
                        if (j->pos + 6u > j->len || j->s[j->pos] != '\\' || j->s[j->pos + 1u] != 'u') {
                            return false;
                        }
                        int l0 = ks_hex_digit(j->s[j->pos + 2u]);
                        int l1 = ks_hex_digit(j->s[j->pos + 3u]);
                        int l2 = ks_hex_digit(j->s[j->pos + 4u]);
                        int l3 = ks_hex_digit(j->s[j->pos + 5u]);
                        if (l0 < 0 || l1 < 0 || l2 < 0 || l3 < 0) return false;
                        uint32_t low = (uint32_t)((l0 << 12) | (l1 << 8) | (l2 << 4) | l3);
                        if (low < 0xDC00u || low > 0xDFFFu) return false;
                        j->pos += 6u;
                        cp = 0x10000u + (((cp - 0xD800u) << 10) | (low - 0xDC00u));
                    } else if (cp >= 0xDC00u && cp <= 0xDFFFu) {
                        return false;
                    }
                    if (!ks_append_utf8(out, cap, &w, cp)) return false;
                    continue;
                }
                default:
                    return false;
            }
            if (out) {
                if (w + 1u >= cap) return false;
                out[w++] = decoded;
            }
        } else if ((unsigned char)c < 0x20u) {
            return false;
        } else {
            if (out) {
                if (w + 1u >= cap) return false;
                out[w++] = c;
            }
        }
    }
    return false;
}

static bool ks_json_parse_number(ks_json_t *j, double *out_val, char *out_raw, size_t raw_cap) {
    ks_json_skip_ws(j);
    size_t start = j->pos;
    if (j->pos < j->len && j->s[j->pos] == '-') j->pos++;
    size_t digits_before = 0u;
    while (j->pos < j->len && j->s[j->pos] >= '0' && j->s[j->pos] <= '9') {
        j->pos++;
        digits_before++;
    }
    if (digits_before == 0u) return false;
    if (j->pos < j->len && j->s[j->pos] == '.') {
        j->pos++;
        size_t frac = 0u;
        while (j->pos < j->len && j->s[j->pos] >= '0' && j->s[j->pos] <= '9') {
            j->pos++;
            frac++;
        }
        if (frac == 0u) return false;
    }
    if (j->pos < j->len && (j->s[j->pos] == 'e' || j->s[j->pos] == 'E')) {
        j->pos++;
        if (j->pos < j->len && (j->s[j->pos] == '+' || j->s[j->pos] == '-')) j->pos++;
        size_t expd = 0u;
        while (j->pos < j->len && j->s[j->pos] >= '0' && j->s[j->pos] <= '9') {
            j->pos++;
            expd++;
        }
        if (expd == 0u) return false;
    }
    size_t nlen = j->pos - start;
    if (nlen == 0u || nlen >= 64u) return false;
    char tmp[64];
    memcpy(tmp, j->s + start, nlen);
    tmp[nlen] = '\0';
    if (out_raw && raw_cap > 0u) {
        snprintf(out_raw, raw_cap, "%s", tmp);
    }
    if (out_val) {
        char *endp = NULL;
        double v = strtod(tmp, &endp);
        if (!endp || *endp != '\0' || !isfinite(v)) return false;
        *out_val = v;
    }
    return true;
}

static bool ks_json_skip_value(ks_json_t *j, int depth) {
    if (depth > 16) return false;
    ks_json_skip_ws(j);
    if (j->pos >= j->len) return false;
    char c = j->s[j->pos];
    if (c == '"') {
        return ks_json_parse_string(j, NULL, 0u);
    }
    if (c == '-' || (c >= '0' && c <= '9')) {
        return ks_json_parse_number(j, NULL, NULL, 0u);
    }
    if (c == '{') {
        j->pos++;
        ks_json_skip_ws(j);
        if (j->pos < j->len && j->s[j->pos] == '}') {
            j->pos++;
            return true;
        }
        for (;;) {
            if (!ks_json_parse_string(j, NULL, 0u)) return false;
            ks_json_skip_ws(j);
            if (j->pos >= j->len || j->s[j->pos] != ':') return false;
            j->pos++;
            if (!ks_json_skip_value(j, depth + 1)) return false;
            ks_json_skip_ws(j);
            if (j->pos >= j->len) return false;
            if (j->s[j->pos] == '}') {
                j->pos++;
                return true;
            }
            if (j->s[j->pos] != ',') return false;
            j->pos++;
        }
    }
    if (c == '[') {
        j->pos++;
        ks_json_skip_ws(j);
        if (j->pos < j->len && j->s[j->pos] == ']') {
            j->pos++;
            return true;
        }
        for (;;) {
            if (!ks_json_skip_value(j, depth + 1)) return false;
            ks_json_skip_ws(j);
            if (j->pos >= j->len) return false;
            if (j->s[j->pos] == ']') {
                j->pos++;
                return true;
            }
            if (j->s[j->pos] != ',') return false;
            j->pos++;
        }
    }
    if (j->pos + 4u <= j->len && memcmp(j->s + j->pos, "true", 4u) == 0) {
        j->pos += 4u;
        return true;
    }
    if (j->pos + 5u <= j->len && memcmp(j->s + j->pos, "false", 5u) == 0) {
        j->pos += 5u;
        return true;
    }
    if (j->pos + 4u <= j->len && memcmp(j->s + j->pos, "null", 4u) == 0) {
        j->pos += 4u;
        return true;
    }
    return false;
}

bool k93_kosync_parse_user_json(const char *json,
                                size_t len,
                                char *out_user,
                                size_t user_cap,
                                char *out_pass,
                                size_t pass_cap) {
    if (!json || len == 0u || !out_user || user_cap == 0u || !out_pass || pass_cap == 0u) {
        return false;
    }
    out_user[0] = '\0';
    out_pass[0] = '\0';

    ks_json_t j = { json, len, 0u };
    ks_json_skip_ws(&j);
    if (j.pos >= j.len || j.s[j.pos] != '{') return false;
    j.pos++;
    ks_json_skip_ws(&j);
    if (j.pos < j.len && j.s[j.pos] == '}') return false;

    bool got_user = false;
    bool got_pass = false;

    for (;;) {
        char key[64];
        if (!ks_json_parse_string(&j, key, sizeof(key))) return false;
        ks_json_skip_ws(&j);
        if (j.pos >= j.len || j.s[j.pos] != ':') return false;
        j.pos++;
        ks_json_skip_ws(&j);

        if (strcmp(key, "username") == 0) {
            if (!ks_json_parse_string(&j, out_user, user_cap)) return false;
            got_user = (out_user[0] != '\0');
        } else if (strcmp(key, "password") == 0) {
            if (!ks_json_parse_string(&j, out_pass, pass_cap)) return false;
            got_pass = (out_pass[0] != '\0');
        } else {
            if (!ks_json_skip_value(&j, 0)) return false;
        }

        ks_json_skip_ws(&j);
        if (j.pos >= j.len) return false;
        if (j.s[j.pos] == '}') {
            j.pos++;
            break;
        }
        if (j.s[j.pos] != ',') return false;
        j.pos++;
    }

    return (got_user && got_pass);
}

bool k93_kosync_parse_progress_json(const char *json,
                                    size_t len,
                                    K93KoSyncProgressRecord *out_rec) {
    if (!json || len == 0u || !out_rec) return false;
    memset(out_rec, 0, sizeof(*out_rec));

    ks_json_t j = { json, len, 0u };
    ks_json_skip_ws(&j);
    if (j.pos >= j.len || j.s[j.pos] != '{') return false;
    j.pos++;
    ks_json_skip_ws(&j);
    if (j.pos < j.len && j.s[j.pos] == '}') return false;

    bool got_doc = false;

    for (;;) {
        char key[64];
        if (!ks_json_parse_string(&j, key, sizeof(key))) return false;
        ks_json_skip_ws(&j);
        if (j.pos >= j.len || j.s[j.pos] != ':') return false;
        j.pos++;
        ks_json_skip_ws(&j);

        if (strcmp(key, "document") == 0) {
            char doc_raw[K93_KOSYNC_MAX_DOC_LEN];
            if (!ks_json_parse_string(&j, doc_raw, sizeof(doc_raw))) return false;
            ks_copy_lower_if_hex(out_rec->document, sizeof(out_rec->document), doc_raw);
            got_doc = (out_rec->document[0] != '\0');
        } else if (strcmp(key, "progress") == 0) {
            if (j.pos < j.len && j.s[j.pos] == '"') {
                if (!ks_json_parse_string(&j, out_rec->progress, sizeof(out_rec->progress))) return false;
            } else {
                if (!ks_json_parse_number(&j, NULL, out_rec->progress, sizeof(out_rec->progress))) return false;
            }
        } else if (strcmp(key, "percentage") == 0) {
            double pct = 0.0;
            if (!ks_json_parse_number(&j, &pct, NULL, 0u) || !isfinite(pct)) return false;
            if (pct < 0.0) pct = 0.0;
            if (pct > 1.0) pct = 1.0;
            out_rec->percentage = pct;
        } else if (strcmp(key, "device") == 0) {
            if (!ks_json_parse_string(&j, out_rec->device, sizeof(out_rec->device))) return false;
        } else if (strcmp(key, "device_id") == 0) {
            if (!ks_json_parse_string(&j, out_rec->device_id, sizeof(out_rec->device_id))) return false;
        } else if (strcmp(key, "timestamp") == 0) {
            double ts = 0.0;
            if (!ks_json_parse_number(&j, &ts, NULL, 0u)) return false;
            if (!isfinite(ts) || ts < 0.0 || ts > 253402300799.0) return false;
            out_rec->timestamp = (int64_t)ts;
        } else {
            if (!ks_json_skip_value(&j, 0)) return false;
        }

        ks_json_skip_ws(&j);
        if (j.pos >= j.len) return false;
        if (j.s[j.pos] == '}') {
            j.pos++;
            break;
        }
        if (j.s[j.pos] != ',') return false;
        j.pos++;
    }

    return got_doc;
}

char *k93_kosync_format_progress_json(const K93KoSyncProgressRecord *rec,
                                      size_t *out_len) {
    if (!rec || rec->document[0] == '\0') {
        if (out_len) *out_len = 0u;
        return NULL;
    }

    k93_ks_sb_t sb;
    ks_sb_init(&sb, 256u);
    if (sb.oom) {
        if (out_len) *out_len = 0u;
        return NULL;
    }

    double pct = rec->percentage;
    if (!isfinite(pct) || pct < 0.0) pct = 0.0;
    if (pct > 1.0) pct = 1.0;

    char num_buf[64];

    ks_sb_append_str(&sb, "{\"document\":");
    ks_sb_append_json_string(&sb, rec->document);
    ks_sb_append_str(&sb, ",\"progress\":");
    ks_sb_append_json_string(&sb, rec->progress);
    ks_sb_append_str(&sb, ",\"percentage\":");
    snprintf(num_buf, sizeof(num_buf), "%.6f", pct);
    ks_sb_append_str(&sb, num_buf);
    ks_sb_append_str(&sb, ",\"device\":");
    ks_sb_append_json_string(&sb, rec->device[0] ? rec->device : "K93Reader-iPad2");
    ks_sb_append_str(&sb, ",\"device_id\":");
    ks_sb_append_json_string(&sb, rec->device_id[0] ? rec->device_id : "k93reader");
    ks_sb_append_str(&sb, ",\"timestamp\":");
    snprintf(num_buf, sizeof(num_buf), "%lld", (long long)rec->timestamp);
    ks_sb_append_str(&sb, num_buf);
    ks_sb_append_char(&sb, '}');

    if (sb.oom) {
        free(sb.data);
        if (out_len) *out_len = 0u;
        return NULL;
    }
    if (out_len) *out_len = sb.len;
    return sb.data;
}

/* === Local kosync Engine State & Auth === */

static bool ks_is_safe_identifier(const char *s, size_t max_len) {
    if (!s || s[0] == '\0') return false;
    size_t len = strlen(s);
    if (len == 0u || len >= max_len) return false;
    for (size_t i = 0u; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c < 0x20u || c == 0x7Fu) return false;
    }
    return true;
}

static bool ks_is_safe_document_id(const char *doc) {
    if (!doc || doc[0] == '\0') return false;
    size_t len = strlen(doc);
    if (len == 0u || len >= K93_KOSYNC_MAX_DOC_LEN) return false;
    for (size_t i = 0u; i < len; i++) {
        unsigned char c = (unsigned char)doc[i];
        bool ok = (c >= '0' && c <= '9') ||
                  (c >= 'a' && c <= 'z') ||
                  (c >= 'A' && c <= 'Z') ||
                  c == '-' || c == '_' || c == '.';
        if (!ok) return false;
        if (c == '.' && i + 1u < len && doc[i + 1u] == '.') return false;
    }
    return true;
}

void k93_kosync_engine_init(K93KoSyncEngine *engine) {
    if (!engine) return;
    memset(engine, 0, sizeof(*engine));
}

void k93_kosync_engine_free(K93KoSyncEngine *engine) {
    if (!engine) return;
    free(engine->users);
    free(engine->records);
    memset(engine, 0, sizeof(*engine));
}

static int ks_find_user_index(const K93KoSyncEngine *engine, const char *username) {
    if (!engine || !username || username[0] == '\0') return -1;
    for (size_t i = 0u; i < engine->user_count; i++) {
        if (strcmp(engine->users[i].username, username) == 0) {
            return (int)i;
        }
    }
    return -1;
}

bool k93_kosync_engine_add_user(K93KoSyncEngine *engine,
                                const char *username,
                                const char *password_md5) {
    if (!engine || !ks_is_safe_identifier(username, K93_KOSYNC_MAX_USER_LEN) ||
        !ks_is_safe_identifier(password_md5, K93_KOSYNC_MAX_KEY_LEN)) {
        return false;
    }

    int existing = ks_find_user_index(engine, username);
    if (existing >= 0) {
        ks_copy_lower_if_hex(engine->users[existing].password_md5,
                             sizeof(engine->users[existing].password_md5),
                             password_md5);
        return true;
    }

    if (engine->user_count >= K93_KOSYNC_MAX_USERS) {
        return false;
    }

    if (engine->user_count >= engine->user_cap) {
        size_t new_cap = (engine->user_cap == 0u) ? 4u : (engine->user_cap * 2u);
        if (new_cap > K93_KOSYNC_MAX_USERS) new_cap = K93_KOSYNC_MAX_USERS;
        K93KoSyncUser *grown = (K93KoSyncUser *)realloc(engine->users, new_cap * sizeof(K93KoSyncUser));
        if (!grown) return false;
        engine->users = grown;
        engine->user_cap = new_cap;
    }

    K93KoSyncUser *u = &engine->users[engine->user_count++];
    memset(u, 0, sizeof(*u));
    snprintf(u->username, sizeof(u->username), "%s", username);
    ks_copy_lower_if_hex(u->password_md5, sizeof(u->password_md5), password_md5);
    return true;
}

bool k93_kosync_engine_add_user_plain(K93KoSyncEngine *engine,
                                      const char *username,
                                      const char *plain_password) {
    if (!plain_password || plain_password[0] == '\0') return false;
    char md5_hex[33];
    k93_kosync_hash_password(plain_password, md5_hex);
    return k93_kosync_engine_add_user(engine, username, md5_hex);
}

bool k93_kosync_engine_verify_auth(const K93KoSyncEngine *engine,
                                   const char *auth_user,
                                   const char *auth_key) {
    if (!engine || !auth_user || !auth_key || auth_user[0] == '\0' || auth_key[0] == '\0') {
        return false;
    }
    int idx = ks_find_user_index(engine, auth_user);
    if (idx < 0) return false;
    const char *stored = engine->users[idx].password_md5;
    if (k93_kosync_is_valid_md5_hex(stored)) {
        return ks_const_time_eq_lower(stored, auth_key);
    }
    return ks_const_time_eq_exact(stored, auth_key);
}

static bool ks_upsert_record(K93KoSyncEngine *engine, const K93KoSyncProgressRecord *rec) {
    if (!engine || !rec || rec->document[0] == '\0') return false;

    for (size_t i = 0u; i < engine->record_count; i++) {
        if (strcmp(engine->records[i].username, rec->username) == 0 &&
            ks_ieq_ascii(engine->records[i].document, rec->document)) {
            engine->records[i] = *rec;
            return true;
        }
    }

    if (engine->record_count >= K93_KOSYNC_MAX_RECORDS) {
        /* Evict oldest timestamp record to keep RAM strictly bounded */
        size_t oldest = 0u;
        for (size_t i = 1u; i < engine->record_count; i++) {
            if (engine->records[i].timestamp < engine->records[oldest].timestamp) {
                oldest = i;
            }
        }
        engine->records[oldest] = *rec;
        return true;
    }

    if (engine->record_count >= engine->record_cap) {
        size_t new_cap = (engine->record_cap == 0u) ? 16u : (engine->record_cap * 2u);
        if (new_cap > K93_KOSYNC_MAX_RECORDS) new_cap = K93_KOSYNC_MAX_RECORDS;
        K93KoSyncProgressRecord *grown =
            (K93KoSyncProgressRecord *)realloc(engine->records, new_cap * sizeof(K93KoSyncProgressRecord));
        if (!grown) return false;
        engine->records = grown;
        engine->record_cap = new_cap;
    }

    engine->records[engine->record_count++] = *rec;
    return true;
}

bool k93_kosync_engine_get_record(const K93KoSyncEngine *engine,
                                  const char *username,
                                  const char *document_md5,
                                  K93KoSyncProgressRecord *out_record) {
    if (!engine || !username || !document_md5 || !out_record) return false;
    for (size_t i = 0u; i < engine->record_count; i++) {
        if (strcmp(engine->records[i].username, username) == 0 &&
            ks_ieq_ascii(engine->records[i].document, document_md5)) {
            *out_record = engine->records[i];
            return true;
        }
    }
    return false;
}

void k93_kosync_merge_progress(const K93KoSyncProgressRecord *a,
                               const K93KoSyncProgressRecord *b,
                               K93KoSyncProgressRecord *out) {
    if (!out) return;
    if (!a && !b) {
        memset(out, 0, sizeof(*out));
        return;
    }
    if (!a) {
        *out = *b;
        return;
    }
    if (!b) {
        *out = *a;
        return;
    }
    if (b->timestamp > a->timestamp) {
        *out = *b;
    } else if (a->timestamp > b->timestamp) {
        *out = *a;
    } else if (b->percentage > a->percentage) {
        *out = *b;
    } else {
        *out = *a;
    }
}

/* === kosync REST Dispatcher === */

static void ks_set_json_resp(K93KoSyncHTTPResponse *resp, int status, const char *json_str) {
    resp->status_code = status;
    resp->content_type = "application/json; charset=utf-8";
    size_t n = json_str ? strlen(json_str) : 0u;
    resp->body = (char *)malloc(n + 1u);
    if (resp->body) {
        if (n > 0u) memcpy(resp->body, json_str, n);
        resp->body[n] = '\0';
        resp->body_len = n;
    } else {
        resp->body_len = 0u;
    }
}

void k93_kosync_response_free(K93KoSyncHTTPResponse *resp) {
    if (!resp) return;
    free(resp->body);
    resp->body = NULL;
    resp->body_len = 0u;
}

bool k93_kosync_handle_request(K93KoSyncEngine *engine,
                               const char *method,
                               const char *path,
                               const char *auth_user,
                               const char *auth_key,
                               const char *req_body,
                               size_t req_body_len,
                               int64_t now_epoch,
                               const K93KoSyncCallbacks *callbacks,
                               K93KoSyncHTTPResponse *out_resp) {
    if (!engine || !method || !path || !out_resp) return false;
    memset(out_resp, 0, sizeof(*out_resp));

    /* Strip query string for route matching */
    char clean_path[256];
    size_t plen = 0u;
    while (path[plen] != '\0' && path[plen] != '?' && plen + 1u < sizeof(clean_path)) {
        clean_path[plen] = path[plen];
        plen++;
    }
    clean_path[plen] = '\0';

    /* Strip trailing slash (except root "/") */
    while (plen > 1u && clean_path[plen - 1u] == '/') {
        clean_path[--plen] = '\0';
    }

    /* Route 1: POST /users/create */
    if (strcmp(clean_path, "/users/create") == 0) {
        if (!ks_ieq_ascii(method, "POST")) {
            ks_set_json_resp(out_resp, 405, "{\"message\":\"Method Not Allowed\"}");
            return true;
        }
        char user[K93_KOSYNC_MAX_USER_LEN];
        char pass[K93_KOSYNC_MAX_KEY_LEN];
        if (!k93_kosync_parse_user_json(req_body, req_body_len, user, sizeof(user), pass, sizeof(pass)) ||
            !ks_is_safe_identifier(user, sizeof(user)) ||
            !ks_is_safe_identifier(pass, sizeof(pass))) {
            ks_set_json_resp(out_resp, 400, "{\"message\":\"Invalid request.\"}");
            return true;
        }
        if (ks_find_user_index(engine, user) >= 0) {
            ks_set_json_resp(out_resp, 409, "{\"message\":\"Username is already registered.\"}");
            return true;
        }
        if (!k93_kosync_engine_add_user(engine, user, pass)) {
            ks_set_json_resp(out_resp, 500, "{\"message\":\"Unable to register user.\"}");
            return true;
        }
        int u_idx = ks_find_user_index(engine, user);
        if (callbacks && callbacks->on_user_created && u_idx >= 0) {
            callbacks->on_user_created(callbacks->user_ctx,
                                       engine->users[u_idx].username,
                                       engine->users[u_idx].password_md5);
        }
        k93_ks_sb_t sb;
        ks_sb_init(&sb, 128u);
        ks_sb_append_str(&sb, "{\"username\":");
        ks_sb_append_json_string(&sb, user);
        ks_sb_append_char(&sb, '}');
        if (sb.oom) {
            free(sb.data);
            ks_set_json_resp(out_resp, 500, "{\"message\":\"Out of memory\"}");
        } else {
            out_resp->status_code = 201;
            out_resp->body = sb.data;
            out_resp->body_len = sb.len;
            out_resp->content_type = "application/json; charset=utf-8";
        }
        return true;
    }

    /* Route 2: GET /users/auth */
    if (strcmp(clean_path, "/users/auth") == 0) {
        if (!ks_ieq_ascii(method, "GET")) {
            ks_set_json_resp(out_resp, 405, "{\"message\":\"Method Not Allowed\"}");
            return true;
        }
        if (!k93_kosync_engine_verify_auth(engine, auth_user, auth_key)) {
            ks_set_json_resp(out_resp, 401, "{\"message\":\"Unauthorized\"}");
            return true;
        }
        ks_set_json_resp(out_resp, 200, "{\"authorized\":\"OK\"}");
        return true;
    }

    /* Route 3: PUT /syncs/progress */
    if (strcmp(clean_path, "/syncs/progress") == 0) {
        if (!ks_ieq_ascii(method, "PUT")) {
            ks_set_json_resp(out_resp, 405, "{\"message\":\"Method Not Allowed\"}");
            return true;
        }
        if (!k93_kosync_engine_verify_auth(engine, auth_user, auth_key)) {
            ks_set_json_resp(out_resp, 401, "{\"message\":\"Unauthorized\"}");
            return true;
        }
        K93KoSyncProgressRecord rec;
        if (!k93_kosync_parse_progress_json(req_body, req_body_len, &rec) ||
            !ks_is_safe_document_id(rec.document)) {
            ks_set_json_resp(out_resp, 400, "{\"message\":\"Invalid progress payload.\"}");
            return true;
        }
        snprintf(rec.username, sizeof(rec.username), "%s", auth_user);
        rec.timestamp = (now_epoch > 0) ? now_epoch : rec.timestamp;

        if (!ks_upsert_record(engine, &rec)) {
            ks_set_json_resp(out_resp, 500, "{\"message\":\"Unable to store progress.\"}");
            return true;
        }
        if (callbacks && callbacks->update_book_progress) {
            (void)callbacks->update_book_progress(callbacks->user_ctx, &rec);
        }

        k93_ks_sb_t sb;
        ks_sb_init(&sb, 160u);
        ks_sb_append_str(&sb, "{\"document\":");
        ks_sb_append_json_string(&sb, rec.document);
        ks_sb_append_str(&sb, ",\"timestamp\":");
        char ts_buf[32];
        snprintf(ts_buf, sizeof(ts_buf), "%lld", (long long)rec.timestamp);
        ks_sb_append_str(&sb, ts_buf);
        ks_sb_append_char(&sb, '}');
        if (sb.oom) {
            free(sb.data);
            ks_set_json_resp(out_resp, 500, "{\"message\":\"Out of memory\"}");
        } else {
            out_resp->status_code = 200;
            out_resp->body = sb.data;
            out_resp->body_len = sb.len;
            out_resp->content_type = "application/json; charset=utf-8";
        }
        return true;
    }

    /* Route 4: GET /syncs/progress/{document} */
    const char *prog_pfx = "/syncs/progress/";
    size_t prog_pfx_len = strlen(prog_pfx);
    if (strncmp(clean_path, prog_pfx, prog_pfx_len) == 0) {
        if (!ks_ieq_ascii(method, "GET")) {
            ks_set_json_resp(out_resp, 405, "{\"message\":\"Method Not Allowed\"}");
            return true;
        }
        if (!k93_kosync_engine_verify_auth(engine, auth_user, auth_key)) {
            ks_set_json_resp(out_resp, 401, "{\"message\":\"Unauthorized\"}");
            return true;
        }
        const char *raw_doc = clean_path + prog_pfx_len;
        if (!ks_is_safe_document_id(raw_doc)) {
            ks_set_json_resp(out_resp, 400, "{\"message\":\"Invalid document identifier.\"}");
            return true;
        }

        char doc_norm[K93_KOSYNC_MAX_DOC_LEN];
        ks_copy_lower_if_hex(doc_norm, sizeof(doc_norm), raw_doc);

        K93KoSyncProgressRecord stored_rec;
        bool has_stored = k93_kosync_engine_get_record(engine, auth_user, doc_norm, &stored_rec);

        K93KoSyncProgressRecord local_rec;
        memset(&local_rec, 0, sizeof(local_rec));
        bool has_local = false;
        if (callbacks && callbacks->lookup_book_progress) {
            has_local = callbacks->lookup_book_progress(callbacks->user_ctx, doc_norm, &local_rec);
            if (has_local && local_rec.document[0] == '\0') {
                snprintf(local_rec.document, sizeof(local_rec.document), "%s", doc_norm);
            }
        }

        if (!has_stored && !has_local) {
            ks_set_json_resp(out_resp, 200, "{}");
            return true;
        }

        K93KoSyncProgressRecord winner;
        k93_kosync_merge_progress(has_stored ? &stored_rec : NULL,
                                  has_local ? &local_rec : NULL,
                                  &winner);

        size_t jlen = 0u;
        char *jbody = k93_kosync_format_progress_json(&winner, &jlen);
        if (!jbody) {
            ks_set_json_resp(out_resp, 500, "{\"message\":\"Out of memory\"}");
            return true;
        }
        out_resp->status_code = 200;
        out_resp->body = jbody;
        out_resp->body_len = jlen;
        out_resp->content_type = "application/json; charset=utf-8";
        return true;
    }

    return false;
}

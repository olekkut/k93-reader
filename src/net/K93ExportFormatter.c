#include "K93ExportFormatter.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char *data;
    size_t len;
    size_t cap;
    bool oom;
} k93_strbuf_t;

static void sb_init(k93_strbuf_t *sb, size_t initial_cap) {
    sb->len = 0;
    sb->cap = (initial_cap > 0) ? initial_cap : 256;
    sb->data = (char *)malloc(sb->cap);
    sb->oom = (sb->data == NULL);
    if (sb->data) {
        sb->data[0] = '\0';
    }
}

static bool sb_reserve(k93_strbuf_t *sb, size_t extra) {
    if (sb->oom) return false;
    if (extra > SIZE_MAX - 1u || sb->len > SIZE_MAX - 1u - extra) {
        sb->oom = true;
        return false;
    }
    size_t needed = sb->len + extra + 1u;
    if (needed <= sb->cap) return true;
    size_t new_cap = sb->cap;
    while (new_cap < needed) {
        if (new_cap > (SIZE_MAX / 2u)) {
            new_cap = needed;
            break;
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

static void sb_append_mem(k93_strbuf_t *sb, const char *s, size_t n) {
    if (!s || n == 0) return;
    if (!sb_reserve(sb, n)) return;
    memcpy(sb->data + sb->len, s, n);
    sb->len += n;
    sb->data[sb->len] = '\0';
}

static void sb_append_str(k93_strbuf_t *sb, const char *s) {
    if (!s) return;
    sb_append_mem(sb, s, strlen(s));
}

static void sb_append_char(k93_strbuf_t *sb, char c) {
    if (!sb_reserve(sb, 1)) return;
    sb->data[sb->len++] = c;
    sb->data[sb->len] = '\0';
}

static void k93_days_to_ymd(int64_t z, int *out_y, int *out_m, int *out_d) {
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

size_t k93_export_format_iso_date(double epoch_sec, char out_date[16]) {
    if (!out_date) return 0;
    if (!(epoch_sec > 0.0) || epoch_sec > 253402300799.0) {
        out_date[0] = '\0';
        return 0;
    }
    int64_t sec = (int64_t)epoch_sec;
    int64_t days = sec / 86400;
    if (sec < 0 && (sec % 86400) != 0) {
        days -= 1;
    }
    int y = 1970, m = 1, d = 1;
    k93_days_to_ymd(days, &y, &m, &d);
    if (y < 0) y = 0;
    if (y > 9999) y = 9999;
    int n = snprintf(out_date, 16, "%04d-%02d-%02d", y, m, d);
    return (n > 0) ? (size_t)n : 0;
}

size_t k93_export_obsidian_filename(const char *book_title,
                                    char *out_buf,
                                    size_t out_cap) {
    if (!out_buf || out_cap < 5) return 0;

    const char *src = (book_title && book_title[0]) ? book_title : "Untitled";
    size_t max_base = out_cap - 4; /* room for ".md\0" */
    if (max_base > 96) max_base = 96;

    size_t w = 0;
    bool prev_space = true;
    for (size_t i = 0; src[i] != '\0' && w < max_base; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c < 0x20 || c == 0x7f) {
            continue;
        }
        if (c == '/' || c == '\\' || c == ':' || c == '*' ||
            c == '?' || c == '"' || c == '<' || c == '>' || c == '|') {
            if (!prev_space && w < max_base) {
                out_buf[w++] = ' ';
                prev_space = true;
            }
            continue;
        }
        if (c == ' ' || c == '\t') {
            if (!prev_space && w < max_base) {
                out_buf[w++] = ' ';
                prev_space = true;
            }
            continue;
        }
        if (c == '.' && (w == 0 || out_buf[w - 1] == '.')) {
            continue;
        }
        out_buf[w++] = (char)c;
        prev_space = false;
    }

    while (w > 0 && (out_buf[w - 1] == ' ' || out_buf[w - 1] == '.')) {
        w--;
    }

    if (w == 0) {
        const char *fallback = "Untitled";
        size_t fl = strlen(fallback);
        if (fl > max_base) fl = max_base;
        memcpy(out_buf, fallback, fl);
        w = fl;
    }

    memcpy(out_buf + w, ".md", 4);
    return w + 3;
}

static bool k93_ieq_ascii(const char *a, const char *b) {
    while (*a && *b) {
        char ca = (*a >= 'A' && *a <= 'Z') ? (char)(*a + 32) : *a;
        char cb = (*b >= 'A' && *b <= 'Z') ? (char)(*b + 32) : *b;
        if (ca != cb) return false;
        a++;
        b++;
    }
    return (*a == '\0' && *b == '\0');
}

static bool k93_yaml_needs_quotes(const char *s) {
    if (!s || s[0] == '\0') return true;
    size_t len = strlen(s);
    if (s[0] == ' ' || s[0] == '\t' || s[len - 1] == ' ' || s[len - 1] == '\t') {
        return true;
    }
    if (k93_ieq_ascii(s, "true") || k93_ieq_ascii(s, "false") ||
        k93_ieq_ascii(s, "yes") || k93_ieq_ascii(s, "no") ||
        k93_ieq_ascii(s, "on") || k93_ieq_ascii(s, "off") ||
        k93_ieq_ascii(s, "null") || strcmp(s, "~") == 0) {
        return true;
    }
    /* Numeric-looking scalars should be quoted if intended as strings */
    if ((s[0] >= '0' && s[0] <= '9') || s[0] == '-' || s[0] == '+') {
        return true;
    }
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c < 0x20 || c == 0x7f) return true;
        switch (c) {
            case ':': case '#': case '{': case '}': case '[': case ']':
            case ',': case '&': case '*': case '?': case '|': case '-':
            case '<': case '>': case '=': case '!': case '%': case '@':
            case '`': case '"': case '\'': case '\\':
                return true;
            default:
                break;
        }
    }
    return false;
}

static void sb_append_yaml_scalar(k93_strbuf_t *sb, const char *s) {
    if (!s) s = "";
    if (!k93_yaml_needs_quotes(s)) {
        sb_append_str(sb, s);
        return;
    }
    sb_append_char(sb, '"');
    for (const char *p = s; *p != '\0'; p++) {
        unsigned char c = (unsigned char)*p;
        if (c == '\\') {
            sb_append_mem(sb, "\\\\", 2);
        } else if (c == '"') {
            sb_append_mem(sb, "\\\"", 2);
        } else if (c == '\n') {
            sb_append_mem(sb, "\\n", 2);
        } else if (c == '\r') {
            sb_append_mem(sb, "\\r", 2);
        } else if (c == '\t') {
            sb_append_mem(sb, "\\t", 2);
        } else if (c < 0x20 || c == 0x7f) {
            sb_append_char(sb, ' ');
        } else {
            sb_append_char(sb, (char)c);
        }
    }
    sb_append_char(sb, '"');
}

/* Sanitizes a YAML tag so it NEVER contains '#' or whitespace or YAML-special chars. */
static void sb_append_yaml_tag_item(k93_strbuf_t *sb, const char *raw_tag) {
    if (!raw_tag || raw_tag[0] == '\0') return;
    char clean[64];
    size_t w = 0;
    for (size_t i = 0; raw_tag[i] != '\0' && w < sizeof(clean) - 1; i++) {
        char c = raw_tag[i];
        if (c == '#') continue;
        if (c >= 'A' && c <= 'Z') c = (char)(c + ('a' - 'A'));
        bool ok = (c >= 'a' && c <= 'z') ||
                  (c >= '0' && c <= '9') ||
                  c == '-' || c == '_' || c == '/';
        if (ok) {
            clean[w++] = c;
        } else if (c == ' ' && w > 0 && clean[w - 1] != '-') {
            clean[w++] = '-';
        }
    }
    while (w > 0 && clean[w - 1] == '-') w--;
    clean[w] = '\0';
    if (w == 0) return;

    sb_append_str(sb, "  - ");
    sb_append_mem(sb, clean, w);
    sb_append_char(sb, '\n');
}

static void sb_append_md_blockquote(k93_strbuf_t *sb, const char *text) {
    if (!text || text[0] == '\0') {
        sb_append_str(sb, "> (No excerpt)\n");
        return;
    }
    sb_append_str(sb, "> ");
    for (const char *p = text; *p != '\0'; p++) {
        if (*p == '\r') {
            continue;
        }
        if (*p == '\n') {
            sb_append_str(sb, "\n> ");
        } else {
            sb_append_char(sb, *p);
        }
    }
    sb_append_char(sb, '\n');
}

static void sb_append_md_singleline(k93_strbuf_t *sb, const char *text) {
    if (!text) return;
    for (const char *p = text; *p != '\0'; p++) {
        if (*p == '\r') continue;
        if (*p == '\n' || *p == '\t') {
            sb_append_char(sb, ' ');
        } else {
            sb_append_char(sb, *p);
        }
    }
}

char *k93_export_format_obsidian_md(const char *book_title,
                                    const char *book_author,
                                    const char *book_format,
                                    double exported_at_epoch,
                                    const k93_export_entry_t *entries,
                                    size_t entry_count,
                                    size_t *out_len) {
    k93_strbuf_t sb;
    size_t hint_entries = (entry_count < 4096u) ? entry_count : 4096u;
    sb_init(&sb, 512u + hint_entries * 192u);
    if (sb.oom) {
        if (out_len) *out_len = 0;
        return NULL;
    }

    const char *title = (book_title && book_title[0]) ? book_title : "Untitled";
    const char *author = (book_author && book_author[0]) ? book_author : "Unknown";
    const char *fmt = (book_format && book_format[0]) ? book_format : "BOOK";

    bool has_audio = false;
    bool has_text = false;
    for (size_t i = 0; i < entry_count; i++) {
        if (entries && entries[i].is_audio_note) has_audio = true;
        else has_text = true;
    }

    char exp_date[16];
    k93_export_format_iso_date(exported_at_epoch, exp_date);

    /* YAML frontmatter strictly on line 1, space-indented, no '#' in tags */
    sb_append_str(&sb, "---\n");
    sb_append_str(&sb, "title: ");
    sb_append_yaml_scalar(&sb, title);
    sb_append_char(&sb, '\n');

    sb_append_str(&sb, "author: ");
    sb_append_yaml_scalar(&sb, author);
    sb_append_char(&sb, '\n');

    sb_append_str(&sb, "source: K93Reader\n");
    sb_append_str(&sb, "format: ");
    sb_append_yaml_scalar(&sb, fmt);
    sb_append_char(&sb, '\n');

    if (exp_date[0] != '\0') {
        sb_append_str(&sb, "exported: ");
        sb_append_str(&sb, exp_date);
        sb_append_char(&sb, '\n');
    }

    sb_append_str(&sb, "tags:\n");
    sb_append_yaml_tag_item(&sb, "k93reader");
    if (has_text || !has_audio) {
        sb_append_yaml_tag_item(&sb, "highlights");
    }
    if (has_audio) {
        sb_append_yaml_tag_item(&sb, "audiobook-notes");
    }
    sb_append_str(&sb, "---\n\n");

    sb_append_str(&sb, "# ");
    sb_append_md_singleline(&sb, title);
    sb_append_str(&sb, "\n\n");

    for (size_t i = 0; i < entry_count; i++) {
        if (!entries) break;
        const k93_export_entry_t *e = &entries[i];

        const char *loc = (e->location && e->location[0]) ? e->location : "Unknown";
        const char *col = (e->color && e->color[0]) ? e->color : (e->is_audio_note ? "Audio" : "Default");

        if (e->quote && e->quote[0]) {
            sb_append_md_blockquote(&sb, e->quote);
        } else if (e->is_audio_note) {
            sb_append_str(&sb, "> Audio timestamp note (");
            sb_append_md_singleline(&sb, loc);
            sb_append_str(&sb, ")\n");
        } else {
            sb_append_str(&sb, "> (Highlight)\n");
        }

        sb_append_char(&sb, '\n');
        sb_append_str(&sb, "- Location: ");
        sb_append_md_singleline(&sb, loc);
        sb_append_char(&sb, '\n');

        sb_append_str(&sb, "- Color: ");
        sb_append_md_singleline(&sb, col);
        sb_append_char(&sb, '\n');

        if (e->note && e->note[0]) {
            sb_append_str(&sb, "- Note: ");
            sb_append_md_singleline(&sb, e->note);
            sb_append_char(&sb, '\n');
        }

        char item_date[16];
        if (k93_export_format_iso_date(e->created_at, item_date) > 0) {
            sb_append_str(&sb, "- Date: ");
            sb_append_str(&sb, item_date);
            sb_append_char(&sb, '\n');
        }
        sb_append_char(&sb, '\n');
    }

    if (sb.oom) {
        free(sb.data);
        if (out_len) *out_len = 0;
        return NULL;
    }
    if (out_len) *out_len = sb.len;
    return sb.data;
}

static void sb_append_csv_field(k93_strbuf_t *sb, const char *s) {
    if (!s) s = "";
    bool needs_quotes = false;
    for (const char *p = s; *p != '\0'; p++) {
        if (*p == ',' || *p == '"' || *p == '\r' || *p == '\n') {
            needs_quotes = true;
            break;
        }
    }
    if (!needs_quotes) {
        sb_append_str(sb, s);
        return;
    }
    sb_append_char(sb, '"');
    for (const char *p = s; *p != '\0'; p++) {
        if (*p == '"') {
            sb_append_mem(sb, "\"\"", 2);
        } else {
            sb_append_char(sb, *p);
        }
    }
    sb_append_char(sb, '"');
}

char *k93_export_format_readwise_csv(const k93_export_entry_t *entries,
                                     size_t entry_count,
                                     size_t *out_len) {
    k93_strbuf_t sb;
    size_t hint_entries = (entry_count < 4096u) ? entry_count : 4096u;
    sb_init(&sb, 128u + hint_entries * 160u);
    if (sb.oom) {
        if (out_len) *out_len = 0;
        return NULL;
    }

    /* Exact RFC 4180 Readwise header */
    sb_append_str(&sb, "Highlight,Title,Author,URL,Note,Location,Date\r\n");

    for (size_t i = 0; i < entry_count; i++) {
        if (!entries) break;
        const k93_export_entry_t *e = &entries[i];

        char fallback_quote[96];
        const char *highlight = e->quote;
        if (!highlight || highlight[0] == '\0') {
            if (e->is_audio_note) {
                const char *loc = (e->location && e->location[0]) ? e->location : "00:00";
                snprintf(fallback_quote, sizeof(fallback_quote), "Audio note at %s", loc);
                highlight = fallback_quote;
            } else {
                highlight = "";
            }
        }

        char date_buf[16];
        k93_export_format_iso_date(e->created_at, date_buf);

        sb_append_csv_field(&sb, highlight);
        sb_append_char(&sb, ',');
        sb_append_csv_field(&sb, e->book_title ? e->book_title : "");
        sb_append_char(&sb, ',');
        sb_append_csv_field(&sb, e->book_author ? e->book_author : "");
        sb_append_char(&sb, ',');
        sb_append_csv_field(&sb, e->url ? e->url : "");
        sb_append_char(&sb, ',');
        sb_append_csv_field(&sb, e->note ? e->note : "");
        sb_append_char(&sb, ',');
        sb_append_csv_field(&sb, e->location ? e->location : "");
        sb_append_char(&sb, ',');
        sb_append_csv_field(&sb, date_buf);
        sb_append_str(&sb, "\r\n");
    }

    if (sb.oom) {
        free(sb.data);
        if (out_len) *out_len = 0;
        return NULL;
    }
    if (out_len) *out_len = sb.len;
    return sb.data;
}

size_t k93_export_format_iso_timestamp(double epoch_sec, char out_ts[24]) {
    if (!out_ts) return 0u;
    if (!(epoch_sec > 0.0) || epoch_sec > 253402300799.0) {
        out_ts[0] = '\0';
        return 0u;
    }
    int64_t sec = (int64_t)epoch_sec;
    int64_t days = sec / 86400;
    int64_t rem = sec % 86400;
    if (rem < 0) {
        rem += 86400;
        days -= 1;
    }
    int y = 1970, m = 1, d = 1;
    k93_days_to_ymd(days, &y, &m, &d);
    if (y < 0) y = 0;
    if (y > 9999) y = 9999;
    int hh = (int)(rem / 3600);
    int mm = (int)((rem % 3600) / 60);
    int ss = (int)(rem % 60);
    int n = snprintf(out_ts, 24u, "%04d-%02d-%02dT%02d:%02d:%02dZ", y, m, d, hh, mm, ss);
    return (n > 0) ? (size_t)n : 0u;
}

size_t k93_export_base64_encode(const uint8_t *src, size_t src_len, char *dst, size_t dst_cap) {
    static const char b64_tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    if (!dst || dst_cap == 0u) return 0u;
    if (!src || src_len == 0u) {
        dst[0] = '\0';
        return 0u;
    }
    if (src_len > ((SIZE_MAX - 5u) / 4u) * 3u) {
        dst[0] = '\0';
        return 0u;
    }
    size_t needed = ((src_len + 2u) / 3u) * 4u;
    if (needed >= dst_cap) {
        dst[0] = '\0';
        return 0u;
    }

    size_t w = 0u;
    size_t i = 0u;
    while (i + 3u <= src_len) {
        uint32_t v = ((uint32_t)src[i] << 16) | ((uint32_t)src[i + 1u] << 8) | (uint32_t)src[i + 2u];
        dst[w++] = b64_tbl[(v >> 18) & 0x3Fu];
        dst[w++] = b64_tbl[(v >> 12) & 0x3Fu];
        dst[w++] = b64_tbl[(v >> 6) & 0x3Fu];
        dst[w++] = b64_tbl[v & 0x3Fu];
        i += 3u;
    }
    size_t rem = src_len - i;
    if (rem == 1u) {
        uint32_t v = (uint32_t)src[i] << 16;
        dst[w++] = b64_tbl[(v >> 18) & 0x3Fu];
        dst[w++] = b64_tbl[(v >> 12) & 0x3Fu];
        dst[w++] = '=';
        dst[w++] = '=';
    } else if (rem == 2u) {
        uint32_t v = ((uint32_t)src[i] << 16) | ((uint32_t)src[i + 1u] << 8);
        dst[w++] = b64_tbl[(v >> 18) & 0x3Fu];
        dst[w++] = b64_tbl[(v >> 12) & 0x3Fu];
        dst[w++] = b64_tbl[(v >> 6) & 0x3Fu];
        dst[w++] = '=';
    }
    dst[w] = '\0';
    return w;
}

static int k93_exp_b64_val(unsigned char c) {
    if (c >= 'A' && c <= 'Z') return (int)(c - 'A');
    if (c >= 'a' && c <= 'z') return (int)(c - 'a' + 26);
    if (c >= '0' && c <= '9') return (int)(c - '0' + 52);
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

bool k93_export_base64_decode(const char *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) {
    if (out_len) *out_len = 0u;
    if (!src) return false;
    if (src_len == 0u) return true;

    int quad[4] = {0, 0, 0, 0};
    int qlen = 0;
    int pad = 0;
    size_t w = 0u;

    for (size_t i = 0u; i < src_len; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') continue;
        if (c == '=') {
            if (qlen < 2 || pad >= 2) return false;
            quad[qlen++] = 0;
            pad++;
        } else {
            int v = k93_exp_b64_val(c);
            if (v < 0 || pad > 0) return false;
            quad[qlen++] = v;
        }
        if (qlen == 4) {
            size_t emit = (pad == 0) ? 3u : ((pad == 1) ? 2u : 1u);
            if (dst && w + emit > dst_cap) return false;
            uint32_t triple = ((uint32_t)quad[0] << 18) |
                              ((uint32_t)quad[1] << 12) |
                              ((uint32_t)quad[2] << 6) |
                              (uint32_t)quad[3];
            if (dst) {
                dst[w] = (uint8_t)((triple >> 16) & 0xFFu);
                if (pad < 2) dst[w + 1u] = (uint8_t)((triple >> 8) & 0xFFu);
                if (pad < 1) dst[w + 2u] = (uint8_t)(triple & 0xFFu);
            }
            w += emit;
            qlen = 0;
        }
    }
    if (qlen != 0) return false;
    if (out_len) *out_len = w;
    return true;
}

static double k93_exp_safe_double(double v) {
    if (!(v == v) || (v - v) != 0.0 || v < -1e15 || v > 1e15) return 0.0;
    return v;
}

static void sb_append_json_str(k93_strbuf_t *sb, const char *s) {
    sb_append_char(sb, '"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p != '\0'; p++) {
            unsigned char c = *p;
            switch (c) {
                case '"':  sb_append_mem(sb, "\\\"", 2u); break;
                case '\\': sb_append_mem(sb, "\\\\", 2u); break;
                case '\b': sb_append_mem(sb, "\\b", 2u); break;
                case '\f': sb_append_mem(sb, "\\f", 2u); break;
                case '\n': sb_append_mem(sb, "\\n", 2u); break;
                case '\r': sb_append_mem(sb, "\\r", 2u); break;
                case '\t': sb_append_mem(sb, "\\t", 2u); break;
                default:
                    if (c < 0x20u) {
                        char esc[8];
                        int n = snprintf(esc, sizeof(esc), "\\u%04x", (unsigned int)c);
                        if (n > 0) sb_append_mem(sb, esc, (size_t)n);
                    } else {
                        sb_append_char(sb, (char)c);
                    }
                    break;
            }
        }
    }
    sb_append_char(sb, '"');
}

static void sb_append_b64_blob_json_str(k93_strbuf_t *sb, const uint8_t *blob, size_t blob_len) {
    sb_append_char(sb, '"');
    if (blob && blob_len > 0u) {
        if (blob_len > ((SIZE_MAX - 5u) / 4u) * 3u) {
            sb->oom = true;
            return;
        }
        size_t b64_cap = ((blob_len + 2u) / 3u) * 4u + 1u;
        char *tmp = (char *)malloc(b64_cap);
        if (!tmp) {
            sb->oom = true;
            return;
        }
        size_t enc_len = k93_export_base64_encode(blob, blob_len, tmp, b64_cap);
        sb_append_mem(sb, tmp, enc_len);
        free(tmp);
    }
    sb_append_char(sb, '"');
}

static void sb_append_drawing_object(k93_strbuf_t *sb, const k93_export_drawing_t *d) {
    char num[96];
    const char *tool_name = (d->tool == 1) ? "highlighter" : "pen";

    sb_append_str(sb, "{\"id\":");
    snprintf(num, sizeof(num), "%lld", (long long)d->id);
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"book_id\":");
    snprintf(num, sizeof(num), "%lld", (long long)d->book_id);
    sb_append_str(sb, num);

    if (d->book_title && d->book_title[0] != '\0') {
        sb_append_str(sb, ",\"book_title\":");
        sb_append_json_str(sb, d->book_title);
    }
    if (d->book_file_name && d->book_file_name[0] != '\0') {
        sb_append_str(sb, ",\"book_file_name\":");
        sb_append_json_str(sb, d->book_file_name);
    }

    sb_append_str(sb, ",\"page_index\":");
    snprintf(num, sizeof(num), "%d", (int)d->page_index);
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"tool\":");
    snprintf(num, sizeof(num), "%d", (int)d->tool);
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"tool_name\":");
    sb_append_json_str(sb, tool_name);

    sb_append_str(sb, ",\"color_argb\":");
    snprintf(num, sizeof(num), "%u", (unsigned int)d->color_argb);
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"color_hex\":\"#");
    snprintf(num, sizeof(num), "%08X", (unsigned int)d->color_argb);
    sb_append_str(sb, num);
    sb_append_char(sb, '"');

    sb_append_str(sb, ",\"width_norm\":");
    snprintf(num, sizeof(num), "%.6f", k93_exp_safe_double(d->width_norm));
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"bbox_min_x\":");
    snprintf(num, sizeof(num), "%.6f", k93_exp_safe_double(d->bbox_min_x));
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"bbox_min_y\":");
    snprintf(num, sizeof(num), "%.6f", k93_exp_safe_double(d->bbox_min_y));
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"bbox_max_x\":");
    snprintf(num, sizeof(num), "%.6f", k93_exp_safe_double(d->bbox_max_x));
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"bbox_max_y\":");
    snprintf(num, sizeof(num), "%.6f", k93_exp_safe_double(d->bbox_max_y));
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"points_blob_b64\":");
    sb_append_b64_blob_json_str(sb, d->points_blob, d->points_blob_len);

    sb_append_str(sb, ",\"points_blob_len\":");
    snprintf(num, sizeof(num), "%zu", d->points_blob ? d->points_blob_len : 0u);
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"created_at\":");
    snprintf(num, sizeof(num), "%.3f", k93_exp_safe_double(d->created_at));
    sb_append_str(sb, num);

    sb_append_str(sb, ",\"updated_at\":");
    snprintf(num, sizeof(num), "%.3f", k93_exp_safe_double(d->updated_at));
    sb_append_str(sb, num);

    sb_append_char(sb, '}');
}

char *k93_export_format_drawings_json(const k93_export_drawing_t *drawings,
                                      size_t drawing_count,
                                      double exported_at_epoch,
                                      size_t *out_len) {
    k93_strbuf_t sb;
    size_t hint_drawings = (drawing_count < 4096u) ? drawing_count : 4096u;
    sb_init(&sb, 256u + hint_drawings * 256u);
    if (sb.oom) {
        if (out_len) *out_len = 0u;
        return NULL;
    }

    char ts[24];
    k93_export_format_iso_timestamp(exported_at_epoch, ts);

    char num[64];
    sb_append_str(&sb, "{\"ok\":true,\"schemaVersion\":7,\"exportedAt\":");
    sb_append_json_str(&sb, ts);
    sb_append_str(&sb, ",\"count\":");
    snprintf(num, sizeof(num), "%zu", drawings ? drawing_count : 0u);
    sb_append_str(&sb, num);
    sb_append_str(&sb, ",\"page_drawings\":[");

    if (drawings) {
        for (size_t i = 0u; i < drawing_count; i++) {
            if (i > 0u) sb_append_char(&sb, ',');
            sb_append_drawing_object(&sb, &drawings[i]);
        }
    }
    sb_append_str(&sb, "]}\n");

    if (sb.oom) {
        free(sb.data);
        if (out_len) *out_len = 0u;
        return NULL;
    }
    if (out_len) *out_len = sb.len;
    return sb.data;
}

char *k93_export_format_study_backup_json(double exported_at_epoch,
                                          const k93_export_entry_t *entries,
                                          size_t entry_count,
                                          const k93_export_drawing_t *drawings,
                                          size_t drawing_count,
                                          size_t *out_len) {
    k93_strbuf_t sb;
    size_t hint_entries = (entry_count < 4096u) ? entry_count : 4096u;
    size_t hint_drawings = (drawing_count < 4096u) ? drawing_count : 4096u;
    sb_init(&sb, 512u + hint_entries * 256u + hint_drawings * 256u);
    if (sb.oom) {
        if (out_len) *out_len = 0u;
        return NULL;
    }

    char ts[24];
    k93_export_format_iso_timestamp(exported_at_epoch, ts);

    size_t eff_entries = entries ? entry_count : 0u;
    size_t eff_drawings = drawings ? drawing_count : 0u;

    char num[64];
    sb_append_str(&sb, "{\"ok\":true,\"schemaVersion\":7,\"exportedAt\":");
    sb_append_json_str(&sb, ts);
    sb_append_str(&sb, ",\"count\":");
    snprintf(num, sizeof(num), "%zu", eff_entries);
    sb_append_str(&sb, num);
    sb_append_str(&sb, ",\"drawingCount\":");
    snprintf(num, sizeof(num), "%zu", eff_drawings);
    sb_append_str(&sb, num);
    sb_append_str(&sb, ",\"items\":[");

    for (size_t i = 0u; i < eff_entries; i++) {
        const k93_export_entry_t *e = &entries[i];
        if (i > 0u) sb_append_char(&sb, ',');

        char d_iso[16];
        char ts_iso[24];
        k93_export_format_iso_date(e->created_at, d_iso);
        k93_export_format_iso_timestamp(e->created_at, ts_iso);

        sb_append_str(&sb, "{\"kind\":");
        sb_append_json_str(&sb, e->is_audio_note ? "audio_note" : "highlight");
        sb_append_str(&sb, ",\"title\":");
        sb_append_json_str(&sb, e->book_title ? e->book_title : "");
        sb_append_str(&sb, ",\"author\":");
        sb_append_json_str(&sb, e->book_author ? e->book_author : "");
        sb_append_str(&sb, ",\"format\":");
        sb_append_json_str(&sb, e->book_format ? e->book_format : "");
        sb_append_str(&sb, ",\"quote\":");
        sb_append_json_str(&sb, e->quote ? e->quote : "");
        sb_append_str(&sb, ",\"note\":");
        sb_append_json_str(&sb, e->note ? e->note : "");
        sb_append_str(&sb, ",\"location\":");
        sb_append_json_str(&sb, e->location ? e->location : "");
        sb_append_str(&sb, ",\"color\":");
        sb_append_json_str(&sb, e->color ? e->color : "");
        sb_append_str(&sb, ",\"url\":");
        sb_append_json_str(&sb, e->url ? e->url : "");
        sb_append_str(&sb, ",\"createdAt\":");
        snprintf(num, sizeof(num), "%.3f", k93_exp_safe_double(e->created_at));
        sb_append_str(&sb, num);
        sb_append_str(&sb, ",\"date\":");
        sb_append_json_str(&sb, d_iso);
        sb_append_str(&sb, ",\"timestamp\":");
        sb_append_json_str(&sb, ts_iso);
        sb_append_char(&sb, '}');
    }

    sb_append_str(&sb, "],\"page_drawings\":[");
    for (size_t i = 0u; i < eff_drawings; i++) {
        if (i > 0u) sb_append_char(&sb, ',');
        sb_append_drawing_object(&sb, &drawings[i]);
    }
    sb_append_str(&sb, "]}\n");

    if (sb.oom) {
        free(sb.data);
        if (out_len) *out_len = 0u;
        return NULL;
    }
    if (out_len) *out_len = sb.len;
    return sb.data;
}

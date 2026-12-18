#include "K93MultipartParser.h"

#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define K93_MP_MAX_HEADER_BYTES 16384

typedef enum {
    MP_STATE_PREAMBLE = 0,
    MP_STATE_HEADERS,
    MP_STATE_BODY,
    MP_STATE_DONE,
    MP_STATE_ERROR
} mp_state_t;

struct k93_multipart_parser {
    mp_state_t state;
    k93_mp_status_t error_code;

    char boundary[K93_MULTIPART_MAX_BOUNDARY];
    size_t boundary_len;

    /* "\r\n--" + boundary */
    char crlf_delim[K93_MULTIPART_MAX_BOUNDARY + 8];
    size_t crlf_delim_len;

    /* "--" + boundary */
    char dash_delim[K93_MULTIPART_MAX_BOUNDARY + 4];
    size_t dash_delim_len;

    char dest_dir[K93_MULTIPART_MAX_PATH];
    bool has_dest_dir;

    k93_mp_callbacks_t callbacks;
    bool has_callbacks;

    /* Streaming window buffer (~64 KB + delimiter margin) */
    uint8_t *buf;
    size_t buf_cap;
    size_t buf_len;

    /* Header accumulation buffer for current part */
    char header_buf[K93_MP_MAX_HEADER_BYTES + 1];
    size_t header_len;

    /* Active part state */
    bool is_file_part;
    char field_name[K93_MULTIPART_MAX_FILENAME];
    char filename[K93_MULTIPART_MAX_FILENAME];
    char part_content_type[256];
    char tmp_path[K93_MULTIPART_MAX_PATH];
    char final_path[K93_MULTIPART_MAX_PATH];
    FILE *fp;
    uint64_t part_bytes;

    /* Completed file tracking */
    size_t files_completed;
    unsigned int file_seq;
    char last_filename[K93_MULTIPART_MAX_FILENAME];
    char last_saved_path[K93_MULTIPART_MAX_PATH];
    uint64_t last_file_bytes;
};

static int ascii_strncasecmp(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        unsigned char ca = (unsigned char)a[i];
        unsigned char cb = (unsigned char)b[i];
        int la = tolower(ca);
        int lb = tolower(cb);
        if (la != lb || ca == '\0' || cb == '\0') {
            return la - lb;
        }
    }
    return 0;
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
    return -1;
}

static void percent_decode(const char *src, size_t src_len, char *dst, size_t dst_size) {
    if (dst_size == 0) return;
    size_t out = 0;
    for (size_t i = 0; i < src_len && out + 1 < dst_size; i++) {
        if (src[i] == '%' && i + 2 < src_len) {
            int hi = hex_val(src[i + 1]);
            int lo = hex_val(src[i + 2]);
            if (hi >= 0 && lo >= 0) {
                char decoded = (char)((hi << 4) | lo);
                if (decoded != '\0') {
                    dst[out++] = decoded;
                }
                i += 2;
                continue;
            }
        }
        dst[out++] = src[i];
    }
    dst[out] = '\0';
}

int k93r_multipart_extract_boundary(const char *content_type,
                                   char *out_boundary,
                                   size_t out_size) {
    if (!content_type || !out_boundary || out_size < 2) {
        return K93_MP_ERR_INVALID_ARG;
    }

    const char *p = content_type;
    while (*p != '\0') {
        while (*p == ' ' || *p == '\t' || *p == ';') {
            p++;
        }
        if (ascii_strncasecmp(p, "boundary=", 9) == 0) {
            p += 9;
            size_t len = 0;
            if (*p == '"') {
                p++;
                while (*p != '\0' && *p != '"' && *p != '\r' && *p != '\n') {
                    if (*p == '\\' && p[1] != '\0') {
                        p++;
                    }
                    if (len + 1 >= out_size || len + 1 >= K93_MULTIPART_MAX_BOUNDARY) {
                        return K93_MP_ERR_INVALID_ARG;
                    }
                    out_boundary[len++] = *p++;
                }
            } else {
                while (*p != '\0' && *p != ';' && *p != ' ' && *p != '\t' &&
                       *p != '\r' && *p != '\n') {
                    if (len + 1 >= out_size || len + 1 >= K93_MULTIPART_MAX_BOUNDARY) {
                        return K93_MP_ERR_INVALID_ARG;
                    }
                    out_boundary[len++] = *p++;
                }
            }
            if (len == 0) {
                return K93_MP_ERR_MALFORMED;
            }
            out_boundary[len] = '\0';
            return K93_MP_OK;
        }
        /* Advance to next parameter after ';' */
        while (*p != '\0' && *p != ';') {
            if (*p == '"') {
                p++;
                while (*p != '\0' && *p != '"') {
                    if (*p == '\\' && p[1] != '\0') p++;
                    p++;
                }
                if (*p == '"') p++;
            } else {
                p++;
            }
        }
    }
    return K93_MP_ERR_MALFORMED;
}

int k93_multipart_sanitize_filename(const char *raw_name,
                                    char *out_name,
                                    size_t out_size) {
    if (!raw_name || !out_name || out_size < 2) {
        return K93_MP_ERR_INVALID_ARG;
    }

    /* Strip any path directory prefix (both Unix '/' and Windows '\'). */
    const char *base = raw_name;
    for (const char *p = raw_name; *p != '\0'; p++) {
        if (*p == '/' || *p == '\\') {
            base = p + 1;
        }
    }

    /* Skip leading whitespace. */
    while (*base == ' ' || *base == '\t') {
        base++;
    }

    if (*base == '\0') {
        return K93_MP_ERR_BAD_FILENAME;
    }

    /* Reject literal "." or "..". */
    if (strcmp(base, ".") == 0 || strcmp(base, "..") == 0) {
        return K93_MP_ERR_BAD_FILENAME;
    }

    size_t max_len = out_size - 1;
    if (max_len > 240) {
        max_len = 240;
    }

    size_t out = 0;
    for (const unsigned char *p = (const unsigned char *)base; *p != '\0'; p++) {
        unsigned char c = *p;
        if (c < 0x20 || c == 0x7F) {
            continue;
        }
        if (c == '/' || c == '\\' || c == ':' || c == '*' || c == '?' ||
            c == '"' || c == '<' || c == '>' || c == '|') {
            c = '_';
        }
        if (out >= max_len) {
            break;
        }
        out_name[out++] = (char)c;
    }

    /* Trim trailing whitespace and dots. */
    while (out > 0 && (out_name[out - 1] == ' ' || out_name[out - 1] == '\t')) {
        out--;
    }

    /* Avoid cutting a multi-byte UTF-8 sequence in half (or leaving a dangling lead byte) if truncated. */
    while (out > 0) {
        unsigned char last = (unsigned char)out_name[out - 1];
        if (last < 0x80) {
            break;
        }
        size_t lead = out - 1;
        while (lead > 0 && (((unsigned char)out_name[lead]) & 0xC0) == 0x80) {
            lead--;
        }
        unsigned char b0 = (unsigned char)out_name[lead];
        size_t expected = 0;
        if ((b0 & 0xE0) == 0xC0) expected = 2;
        else if ((b0 & 0xF0) == 0xE0) expected = 3;
        else if ((b0 & 0xF8) == 0xF0) expected = 4;
        if (expected >= 2 && (out - lead) == expected) {
            break;
        }
        out = lead;
    }

    out_name[out] = '\0';

    /* Prevent hidden dotfiles or "." / "..". */
    if (out == 0 || strcmp(out_name, ".") == 0 || strcmp(out_name, "..") == 0) {
        return K93_MP_ERR_BAD_FILENAME;
    }
    if (out_name[0] == '.') {
        out_name[0] = '_';
    }

    return K93_MP_OK;
}

static void abort_active_file(k93_multipart_parser_t *p) {
    if (p->fp) {
        fclose(p->fp);
        p->fp = NULL;
    }
    if (p->tmp_path[0] != '\0') {
        unlink(p->tmp_path);
        p->tmp_path[0] = '\0';
    }
    p->final_path[0] = '\0';
    p->is_file_part = false;
    p->part_bytes = 0;
}

static int begin_part(k93_multipart_parser_t *p) {
    p->part_bytes = 0;
    p->tmp_path[0] = '\0';
    p->final_path[0] = '\0';

    if (!p->is_file_part) {
        return K93_MP_OK;
    }

    char sanitized[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(p->filename, sanitized, sizeof(sanitized)) != K93_MP_OK) {
        return K93_MP_ERR_BAD_FILENAME;
    }
    snprintf(p->filename, sizeof(p->filename), "%s", sanitized);

    if (p->has_dest_dir) {
        p->file_seq++;
        int n1 = snprintf(p->tmp_path, sizeof(p->tmp_path), "%s/.k93up.%lu.%lx.%u.tmp",
                          p->dest_dir, (unsigned long)getpid(),
                          (unsigned long)(uintptr_t)p, p->file_seq);
        int n2 = snprintf(p->final_path, sizeof(p->final_path), "%s/%s",
                          p->dest_dir, p->filename);
        if (n1 < 0 || (size_t)n1 >= sizeof(p->tmp_path) ||
            n2 < 0 || (size_t)n2 >= sizeof(p->final_path)) {
            p->tmp_path[0] = '\0';
            p->final_path[0] = '\0';
            return K93_MP_ERR_IO;
        }
        p->fp = fopen(p->tmp_path, "wb");
        if (!p->fp) {
            p->tmp_path[0] = '\0';
            return K93_MP_ERR_IO;
        }
    }

    if (p->has_callbacks && p->callbacks.on_file_begin) {
        if (p->callbacks.on_file_begin(p->field_name, p->filename,
                                       p->part_content_type,
                                       p->callbacks.user_data) != 0) {
            abort_active_file(p);
            return K93_MP_ERR_IO;
        }
    }

    return K93_MP_OK;
}

static int emit_body_bytes(k93_multipart_parser_t *p, const uint8_t *data, size_t len) {
    if (len == 0 || !p->is_file_part) {
        return K93_MP_OK;
    }

    size_t offset = 0;
    while (offset < len) {
        size_t chunk = len - offset;
        if (chunk > K93_MULTIPART_CHUNK_SIZE) {
            chunk = K93_MULTIPART_CHUNK_SIZE;
        }
        if (p->fp) {
            if (fwrite(data + offset, 1, chunk, p->fp) != chunk) {
                abort_active_file(p);
                return K93_MP_ERR_IO;
            }
        }
        if (p->has_callbacks && p->callbacks.on_file_data) {
            if (p->callbacks.on_file_data(data + offset, chunk,
                                          p->callbacks.user_data) != 0) {
                abort_active_file(p);
                return K93_MP_ERR_IO;
            }
        }
        p->part_bytes += chunk;
        offset += chunk;
    }
    return K93_MP_OK;
}

static int finish_part(k93_multipart_parser_t *p) {
    if (!p->is_file_part) {
        return K93_MP_OK;
    }

    if (p->fp) {
        int close_rc = fclose(p->fp);
        p->fp = NULL;
        if (close_rc != 0) {
            unlink(p->tmp_path);
            p->tmp_path[0] = '\0';
            return K93_MP_ERR_IO;
        }
        if (rename(p->tmp_path, p->final_path) != 0) {
            unlink(p->tmp_path);
            p->tmp_path[0] = '\0';
            return K93_MP_ERR_IO;
        }
        p->tmp_path[0] = '\0';
    }

    p->files_completed++;
    snprintf(p->last_filename, sizeof(p->last_filename), "%s", p->filename);
    snprintf(p->last_saved_path, sizeof(p->last_saved_path), "%s", p->final_path);
    p->last_file_bytes = p->part_bytes;

    if (p->has_callbacks && p->callbacks.on_file_end) {
        if (p->callbacks.on_file_end(p->filename, p->final_path,
                                     p->part_bytes,
                                     p->callbacks.user_data) != 0) {
            p->is_file_part = false;
            return K93_MP_ERR_IO;
        }
    }

    p->is_file_part = false;
    p->part_bytes = 0;
    return K93_MP_OK;
}

/* Extract param value like name="foo" or filename="bar.epub" or filename*=UTF-8''... */
static void parse_content_disposition(k93_multipart_parser_t *p, const char *val) {
    bool have_ext_filename = false;
    const char *s = val;

    while (*s != '\0') {
        while (*s == ' ' || *s == '\t' || *s == ';') {
            s++;
        }
        if (*s == '\0') break;

        const char *key_start = s;
        while (*s != '\0' && *s != '=' && *s != ';') {
            s++;
        }
        size_t key_len = (size_t)(s - key_start);
        while (key_len > 0 && (key_start[key_len - 1] == ' ' || key_start[key_len - 1] == '\t')) {
            key_len--;
        }

        if (*s != '=') {
            continue;
        }
        s++; /* skip '=' */
        while (*s == ' ' || *s == '\t') {
            s++;
        }

        char parsed[1024];
        size_t plen = 0;
        if (*s == '"') {
            s++;
            while (*s != '\0' && *s != '"') {
                if (*s == '\\' && s[1] != '\0') {
                    s++;
                }
                if (plen + 1 < sizeof(parsed)) {
                    parsed[plen++] = *s;
                }
                s++;
            }
            if (*s == '"') s++;
        } else {
            while (*s != '\0' && *s != ';') {
                if (plen + 1 < sizeof(parsed)) {
                    parsed[plen++] = *s;
                }
                s++;
            }
            while (plen > 0 && (parsed[plen - 1] == ' ' || parsed[plen - 1] == '\t')) {
                plen--;
            }
        }
        parsed[plen] = '\0';

        if (key_len == 4 && ascii_strncasecmp(key_start, "name", 4) == 0) {
            snprintf(p->field_name, sizeof(p->field_name), "%.*s",
                     (int)(sizeof(p->field_name) - 1U), parsed);
        } else if (key_len == 8 && ascii_strncasecmp(key_start, "filename", 8) == 0) {
            if (!have_ext_filename && plen > 0) {
                snprintf(p->filename, sizeof(p->filename), "%.*s",
                         (int)(sizeof(p->filename) - 1U), parsed);
                p->is_file_part = true;
            }
        } else if (key_len == 9 && ascii_strncasecmp(key_start, "filename*", 9) == 0) {
            /* RFC 5987: charset'lang'percent-encoded-value */
            const char *q1 = strchr(parsed, '\'');
            const char *q2 = q1 ? strchr(q1 + 1, '\'') : NULL;
            const char *enc = q2 ? (q2 + 1) : parsed;
            char decoded[K93_MULTIPART_MAX_FILENAME];
            percent_decode(enc, strlen(enc), decoded, sizeof(decoded));
            if (decoded[0] != '\0') {
                snprintf(p->filename, sizeof(p->filename), "%s", decoded);
                p->is_file_part = true;
                have_ext_filename = true;
            }
        }
    }
}

static void parse_part_headers(k93_multipart_parser_t *p) {
    p->is_file_part = false;
    p->field_name[0] = '\0';
    p->filename[0] = '\0';
    p->part_content_type[0] = '\0';

    char *line = p->header_buf;
    while (*line != '\0') {
        char *eol = strchr(line, '\n');
        size_t line_len = eol ? (size_t)(eol - line) : strlen(line);
        if (line_len > 0 && line[line_len - 1] == '\r') {
            line_len--;
        }
        line[line_len] = '\0';

        if (ascii_strncasecmp(line, "Content-Disposition:", 20) == 0) {
            const char *val = line + 20;
            while (*val == ' ' || *val == '\t') val++;
            parse_content_disposition(p, val);
        } else if (ascii_strncasecmp(line, "Content-Type:", 13) == 0) {
            const char *val = line + 13;
            while (*val == ' ' || *val == '\t') val++;
            snprintf(p->part_content_type, sizeof(p->part_content_type), "%s", val);
        }

        if (!eol) break;
        line = eol + 1;
    }
}

static void consume_buf(k93_multipart_parser_t *p, size_t n) {
    if (n >= p->buf_len) {
        p->buf_len = 0;
        return;
    }
    memmove(p->buf, p->buf + n, p->buf_len - n);
    p->buf_len -= n;
}

/* Find needle of length nlen in haystack of length hlen; returns index or (size_t)-1. */
static size_t find_bytes(const uint8_t *hay, size_t hlen, const char *needle, size_t nlen) {
    if (nlen == 0 || hlen < nlen) {
        return (size_t)-1;
    }
    const uint8_t first = (uint8_t)needle[0];
    size_t limit = hlen - nlen + 1;
    const uint8_t *cur = hay;
    while ((size_t)(cur - hay) < limit) {
        size_t rem = limit - (size_t)(cur - hay);
        const uint8_t *hit = (const uint8_t *)memchr(cur, first, rem);
        if (!hit) {
            return (size_t)-1;
        }
        if (memcmp(hit, needle, nlen) == 0) {
            return (size_t)(hit - hay);
        }
        cur = hit + 1;
    }
    return (size_t)-1;
}

k93_multipart_parser_t *k93_multipart_create(const char *boundary,
                                             const char *dest_dir,
                                             const k93_mp_callbacks_t *callbacks) {
    if (!boundary || boundary[0] == '\0') {
        return NULL;
    }
    size_t blen = strlen(boundary);
    if (blen >= K93_MULTIPART_MAX_BOUNDARY) {
        return NULL;
    }

    k93_multipart_parser_t *p = (k93_multipart_parser_t *)calloc(1, sizeof(*p));
    if (!p) {
        return NULL;
    }

    memcpy(p->boundary, boundary, blen + 1);
    p->boundary_len = blen;

    snprintf(p->dash_delim, sizeof(p->dash_delim), "--%s", boundary);
    p->dash_delim_len = blen + 2;

    snprintf(p->crlf_delim, sizeof(p->crlf_delim), "\r\n--%s", boundary);
    p->crlf_delim_len = blen + 4;

    if (dest_dir && dest_dir[0] != '\0') {
        if (strlen(dest_dir) >= sizeof(p->dest_dir)) {
            free(p);
            return NULL;
        }
        snprintf(p->dest_dir, sizeof(p->dest_dir), "%s", dest_dir);
        p->has_dest_dir = true;
    }

    if (callbacks) {
        p->callbacks = *callbacks;
        p->has_callbacks = true;
    }

    p->buf_cap = K93_MULTIPART_CHUNK_SIZE + p->crlf_delim_len + 64;
    p->buf = (uint8_t *)malloc(p->buf_cap);
    if (!p->buf) {
        free(p);
        return NULL;
    }

    p->state = MP_STATE_PREAMBLE;
    return p;
}

/* Process as much of p->buf as possible in current state.
 * Returns K93_MP_OK (need more input), K93_MP_DONE, or negative error. */
static k93_mp_status_t process_buffer(k93_multipart_parser_t *p) {
    for (;;) {
        if (p->state == MP_STATE_DONE) {
            p->buf_len = 0;
            return K93_MP_DONE;
        }
        if (p->state == MP_STATE_ERROR) {
            return p->error_code;
        }

        if (p->state == MP_STATE_PREAMBLE) {
            size_t pos = find_bytes(p->buf, p->buf_len, p->dash_delim, p->dash_delim_len);
            if (pos == (size_t)-1) {
                /* Keep at most dash_delim_len - 1 trailing bytes. */
                if (p->buf_len >= p->dash_delim_len) {
                    consume_buf(p, p->buf_len - (p->dash_delim_len - 1));
                }
                return K93_MP_OK;
            }
            /* Discard preamble before dash_delim. */
            if (pos > 0) {
                consume_buf(p, pos);
            }
            /* Need at least 2 bytes after dash_delim to check "--" or "\r\n" or "\n". */
            if (p->buf_len < p->dash_delim_len + 2) {
                return K93_MP_OK;
            }
            size_t after = p->dash_delim_len;
            if (p->buf[after] == '-' && p->buf[after + 1] == '-') {
                consume_buf(p, after + 2);
                p->state = MP_STATE_DONE;
                return K93_MP_DONE;
            }
            /* Skip optional linear whitespace before CRLF. */
            size_t ws = after;
            while (ws < p->buf_len && (p->buf[ws] == ' ' || p->buf[ws] == '\t')) {
                ws++;
            }
            if (ws + 1 < p->buf_len && p->buf[ws] == '\r' && p->buf[ws + 1] == '\n') {
                consume_buf(p, ws + 2);
                p->header_len = 0;
                p->header_buf[0] = '\0';
                p->state = MP_STATE_HEADERS;
                continue;
            }
            if (ws < p->buf_len && p->buf[ws] == '\n') {
                consume_buf(p, ws + 1);
                p->header_len = 0;
                p->header_buf[0] = '\0';
                p->state = MP_STATE_HEADERS;
                continue;
            }
            if (ws == p->buf_len || (ws + 1 == p->buf_len && p->buf[ws] == '\r')) {
                return K93_MP_OK;
            }
            /* False match in preamble; advance past first byte. */
            consume_buf(p, 1);
            continue;
        }

        if (p->state == MP_STATE_HEADERS) {
            /* Consume bytes one by one or by line into header_buf until blank line. */
            size_t i = 0;
            bool found_end = false;
            while (i < p->buf_len) {
                if (p->header_len >= K93_MP_MAX_HEADER_BYTES) {
                    p->state = MP_STATE_ERROR;
                    p->error_code = K93_MP_ERR_HEADER_TOO_LARGE;
                    return p->error_code;
                }
                p->header_buf[p->header_len++] = (char)p->buf[i++];
                p->header_buf[p->header_len] = '\0';

                if (p->header_len >= 4 &&
                    memcmp(p->header_buf + p->header_len - 4, "\r\n\r\n", 4) == 0) {
                    p->header_len -= 4;
                    p->header_buf[p->header_len] = '\0';
                    found_end = true;
                    break;
                }
                if (p->header_len >= 2 &&
                    memcmp(p->header_buf + p->header_len - 2, "\n\n", 2) == 0) {
                    p->header_len -= 2;
                    p->header_buf[p->header_len] = '\0';
                    found_end = true;
                    break;
                }
                if (p->header_len == 2 &&
                    p->header_buf[0] == '\r' && p->header_buf[1] == '\n') {
                    p->header_len = 0;
                    p->header_buf[0] = '\0';
                    found_end = true;
                    break;
                }
                if (p->header_len == 1 && p->header_buf[0] == '\n') {
                    p->header_len = 0;
                    p->header_buf[0] = '\0';
                    found_end = true;
                    break;
                }
            }
            consume_buf(p, i);
            if (!found_end) {
                return K93_MP_OK;
            }
            parse_part_headers(p);
            int rc = begin_part(p);
            if (rc != K93_MP_OK) {
                p->state = MP_STATE_ERROR;
                p->error_code = (k93_mp_status_t)rc;
                return p->error_code;
            }
            p->state = MP_STATE_BODY;
            continue;
        }

        if (p->state == MP_STATE_BODY) {
            /* Edge case: empty body where client omitted CRLF before --boundary */
            if (p->part_bytes == 0 && p->buf_len >= p->dash_delim_len + 2 &&
                memcmp(p->buf, p->dash_delim, p->dash_delim_len) == 0) {
                size_t after = p->dash_delim_len;
                if (p->buf[after] == '-' && p->buf[after + 1] == '-') {
                    int rc = finish_part(p);
                    if (rc != K93_MP_OK) {
                        p->state = MP_STATE_ERROR;
                        p->error_code = (k93_mp_status_t)rc;
                        return p->error_code;
                    }
                    consume_buf(p, after + 2);
                    p->state = MP_STATE_DONE;
                    return K93_MP_DONE;
                }
                if (p->buf[after] == '\r' && p->buf[after + 1] == '\n') {
                    int rc = finish_part(p);
                    if (rc != K93_MP_OK) {
                        p->state = MP_STATE_ERROR;
                        p->error_code = (k93_mp_status_t)rc;
                        return p->error_code;
                    }
                    consume_buf(p, after + 2);
                    p->header_len = 0;
                    p->header_buf[0] = '\0';
                    p->state = MP_STATE_HEADERS;
                    continue;
                }
            }

            size_t pos = find_bytes(p->buf, p->buf_len, p->crlf_delim, p->crlf_delim_len);
            if (pos == (size_t)-1) {
                /* Safe to flush everything except the last (crlf_delim_len - 1) bytes. */
                if (p->buf_len >= p->crlf_delim_len) {
                    size_t safe = p->buf_len - (p->crlf_delim_len - 1);
                    int rc = emit_body_bytes(p, p->buf, safe);
                    if (rc != K93_MP_OK) {
                        p->state = MP_STATE_ERROR;
                        p->error_code = (k93_mp_status_t)rc;
                        return p->error_code;
                    }
                    consume_buf(p, safe);
                }
                return K93_MP_OK;
            }

            /* Flush guaranteed payload before delimiter. */
            if (pos > 0) {
                int rc = emit_body_bytes(p, p->buf, pos);
                if (rc != K93_MP_OK) {
                    p->state = MP_STATE_ERROR;
                    p->error_code = (k93_mp_status_t)rc;
                    return p->error_code;
                }
                consume_buf(p, pos);
            }

            /* Now p->buf starts with crlf_delim. Need 2 bytes after to classify. */
            if (p->buf_len < p->crlf_delim_len + 2) {
                return K93_MP_OK;
            }

            size_t after = p->crlf_delim_len;
            if (p->buf[after] == '-' && p->buf[after + 1] == '-') {
                int rc = finish_part(p);
                if (rc != K93_MP_OK) {
                    p->state = MP_STATE_ERROR;
                    p->error_code = (k93_mp_status_t)rc;
                    return p->error_code;
                }
                consume_buf(p, after + 2);
                p->state = MP_STATE_DONE;
                return K93_MP_DONE;
            }

            size_t ws = after;
            while (ws < p->buf_len && (p->buf[ws] == ' ' || p->buf[ws] == '\t')) {
                ws++;
            }
            if (ws + 1 < p->buf_len && p->buf[ws] == '\r' && p->buf[ws + 1] == '\n') {
                int rc = finish_part(p);
                if (rc != K93_MP_OK) {
                    p->state = MP_STATE_ERROR;
                    p->error_code = (k93_mp_status_t)rc;
                    return p->error_code;
                }
                consume_buf(p, ws + 2);
                p->header_len = 0;
                p->header_buf[0] = '\0';
                p->state = MP_STATE_HEADERS;
                continue;
            }
            if (ws < p->buf_len && p->buf[ws] == '\n') {
                int rc = finish_part(p);
                if (rc != K93_MP_OK) {
                    p->state = MP_STATE_ERROR;
                    p->error_code = (k93_mp_status_t)rc;
                    return p->error_code;
                }
                consume_buf(p, ws + 1);
                p->header_len = 0;
                p->header_buf[0] = '\0';
                p->state = MP_STATE_HEADERS;
                continue;
            }
            if (ws == p->buf_len || (ws + 1 == p->buf_len && p->buf[ws] == '\r')) {
                return K93_MP_OK;
            }

            /* False positive boundary prefix inside body payload: emit '\r' and continue. */
            int rc = emit_body_bytes(p, p->buf, 1);
            if (rc != K93_MP_OK) {
                p->state = MP_STATE_ERROR;
                p->error_code = (k93_mp_status_t)rc;
                return p->error_code;
            }
            consume_buf(p, 1);
            continue;
        }
    }
}

k93_mp_status_t k93r_multipart_feed(k93_multipart_parser_t *parser,
                                   const uint8_t *data,
                                   size_t len) {
    if (!parser) {
        return K93_MP_ERR_INVALID_ARG;
    }
    if (parser->state == MP_STATE_DONE) {
        return K93_MP_DONE;
    }
    if (parser->state == MP_STATE_ERROR) {
        return parser->error_code;
    }
    if (len == 0) {
        return K93_MP_OK;
    }
    if (!data) {
        return K93_MP_ERR_INVALID_ARG;
    }

    size_t offset = 0;
    while (offset < len) {
        size_t space = parser->buf_cap - parser->buf_len;
        if (space == 0) {
            /* Should never happen unless degenerate LWSP after boundary; fail safely. */
            abort_active_file(parser);
            parser->state = MP_STATE_ERROR;
            parser->error_code = K93_MP_ERR_MALFORMED;
            return parser->error_code;
        }
        size_t take = len - offset;
        if (take > space) {
            take = space;
        }
        memcpy(parser->buf + parser->buf_len, data + offset, take);
        parser->buf_len += take;
        offset += take;

        k93_mp_status_t st = process_buffer(parser);
        if (st == K93_MP_DONE || st < 0) {
            return st;
        }
    }
    return K93_MP_OK;
}

k93_mp_status_t k93r_multipart_finish(k93_multipart_parser_t *parser) {
    if (!parser) {
        return K93_MP_ERR_INVALID_ARG;
    }
    if (parser->state == MP_STATE_DONE) {
        return K93_MP_DONE;
    }
    if (parser->state == MP_STATE_ERROR) {
        abort_active_file(parser);
        return parser->error_code;
    }
    abort_active_file(parser);
    parser->state = MP_STATE_ERROR;
    parser->error_code = K93_MP_ERR_MALFORMED;
    return K93_MP_ERR_MALFORMED;
}

size_t k93_multipart_files_completed(const k93_multipart_parser_t *parser) {
    return parser ? parser->files_completed : 0;
}

const char *k93_multipart_last_filename(const k93_multipart_parser_t *parser) {
    return (parser && parser->last_filename[0] != '\0') ? parser->last_filename : "";
}

const char *k93_multipart_last_saved_path(const k93_multipart_parser_t *parser) {
    return (parser && parser->last_saved_path[0] != '\0') ? parser->last_saved_path : "";
}

uint64_t k93_multipart_last_file_bytes(const k93_multipart_parser_t *parser) {
    return parser ? parser->last_file_bytes : 0;
}

void k93_multipart_destroy(k93_multipart_parser_t *parser) {
    if (!parser) {
        return;
    }
    abort_active_file(parser);
    free(parser->buf);
    free(parser);
}

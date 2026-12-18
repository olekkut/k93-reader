#include "K93SecretKeyHelper.h"

#include <ctype.h>
#include <stdio.h>
#include <string.h>

static char k93_sk_lower(char c) {
    if (c >= 'A' && c <= 'Z') {
        return (char)(c + ('a' - 'A'));
    }
    return c;
}

static bool k93_sk_is_space(char c) {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

static int k93_sk_normalize_url(const char *url,
                                const char *prefix,
                                bool trim_trailing_slash,
                                bool reject_truncation,
                                char *out_buf,
                                size_t out_cap) {
    if (!url || !out_buf || out_cap < 8u) {
        return -1;
    }

    const char *start = url;
    while (*start != '\0' && k93_sk_is_space(*start)) {
        start++;
    }
    size_t raw_len = strlen(start);
    while (raw_len > 0u && k93_sk_is_space(start[raw_len - 1u])) {
        raw_len--;
    }
    if (raw_len == 0u) {
        out_buf[0] = '\0';
        return -1;
    }

    /* Strip query string and fragment */
    size_t cut_len = raw_len;
    for (size_t i = 0u; i < raw_len; i++) {
        if (start[i] == '?' || start[i] == '#') {
            cut_len = i;
            break;
        }
    }
    if (cut_len == 0u) {
        out_buf[0] = '\0';
        return -1;
    }

    bool truncated = false;
    size_t pos = 0u;
    if (prefix && prefix[0] != '\0') {
        size_t plen = strlen(prefix);
        if (plen + 1u > out_cap) {
            out_buf[0] = '\0';
            return -1;
        }
        memcpy(out_buf, prefix, plen);
        pos = plen;
    }

    /* Locate "://" scheme separator */
    const char *scheme_sep = NULL;
    for (size_t i = 0u; i + 2u < cut_len; i++) {
        if (start[i] == ':' && start[i + 1u] == '/' && start[i + 2u] == '/') {
            scheme_sep = start + i;
            break;
        }
        if (start[i] == '/') {
            break;
        }
    }

    size_t idx = 0u;
    if (scheme_sep != NULL) {
        size_t scheme_len = (size_t)(scheme_sep - start);
        for (size_t i = 0u; i < scheme_len; i++) {
            if (pos + 1u < out_cap) {
                out_buf[pos++] = k93_sk_lower(start[i]);
            } else {
                truncated = true;
            }
        }
        if (pos + 3u < out_cap) {
            out_buf[pos++] = ':';
            out_buf[pos++] = '/';
            out_buf[pos++] = '/';
        } else {
            truncated = true;
        }
        idx = scheme_len + 3u;

        /* Find end of authority (first '/' after scheme://) */
        size_t auth_end = cut_len;
        for (size_t i = idx; i < cut_len; i++) {
            if (start[i] == '/') {
                auth_end = i;
                break;
            }
        }

        /* Skip embedded userinfo (user:pass@) inside authority */
        size_t host_start = idx;
        for (size_t i = idx; i < auth_end; i++) {
            if (start[i] == '@') {
                host_start = i + 1u;
            }
        }

        /* Lowercase authority (host[:port]) */
        for (size_t i = host_start; i < auth_end; i++) {
            if (pos + 1u < out_cap) {
                out_buf[pos++] = k93_sk_lower(start[i]);
            } else {
                truncated = true;
            }
        }
        idx = auth_end;
    } else {
        /* No scheme: conservatively skip anything before '@' if present before first '/' */
        size_t first_slash = cut_len;
        for (size_t i = 0u; i < cut_len; i++) {
            if (start[i] == '/') {
                first_slash = i;
                break;
            }
        }
        size_t at_pos = 0u;
        bool has_at = false;
        for (size_t i = 0u; i < first_slash; i++) {
            if (start[i] == '@') {
                at_pos = i;
                has_at = true;
            }
        }
        if (has_at) {
            idx = at_pos + 1u;
        }
    }

    /* Copy path verbatim (preserving case) */
    size_t path_start_pos = pos;
    if (idx < cut_len) {
        for (size_t i = idx; i < cut_len; i++) {
            char ch = start[i];
            if ((unsigned char)ch < 0x20u || ch == 0x7Fu) {
                continue;
            }
            if (pos + 1u < out_cap) {
                out_buf[pos++] = ch;
            } else {
                truncated = true;
            }
        }
    } else if (scheme_sep != NULL) {
        if (pos + 1u < out_cap) {
            out_buf[pos++] = '/';
        } else {
            truncated = true;
        }
    }

    if (trim_trailing_slash) {
        while (pos > path_start_pos + 1u && out_buf[pos - 1u] == '/') {
            pos--;
        }
    }

    if (reject_truncation && truncated) {
        out_buf[0] = '\0';
        return -1;
    }

    out_buf[pos] = '\0';
    return (pos > (prefix ? strlen(prefix) : 0u)) ? 0 : -1;
}

int k93_secret_opds_account_key(const char *url, char *out_key, size_t out_cap) {
    return k93_sk_normalize_url(url, "opds:", true, true, out_key, out_cap);
}

int k93_secret_sanitize_url_for_log(const char *url, char *out_buf, size_t out_cap) {
    return k93_sk_normalize_url(url, "", false, false, out_buf, out_cap);
}

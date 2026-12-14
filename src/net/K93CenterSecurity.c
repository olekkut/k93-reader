#include "K93CenterSecurity.h"

#include <string.h>

static char k93_lower_ascii(char c) {
    if (c >= 'A' && c <= 'Z') {
        return (char)(c + ('a' - 'A'));
    }
    return c;
}

static bool k93_ieq_n(const char *a, size_t a_len, const char *b, size_t b_len) {
    if (a_len != b_len) return false;
    for (size_t i = 0; i < a_len; i++) {
        if (k93_lower_ascii(a[i]) != k93_lower_ascii(b[i])) {
            return false;
        }
    }
    return true;
}

static bool k93_eq_n(const char *a, size_t a_len, const char *b) {
    if (!b) return false;
    size_t b_len = strlen(b);
    if (a_len != b_len) return false;
    return (memcmp(a, b, a_len) == 0);
}

static bool k93_is_valid_mdns_local_host(const char *host, size_t len) {
    /* Must end with ".local" and have at least one valid DNS label before it. */
    if (len <= 6 || len > 253) return false;
    if (!k93_ieq_n(host + (len - 6), 6, ".local", 6)) {
        return false;
    }

    size_t prefix_len = len - 6;
    if (prefix_len == 0) return false;

    size_t label_len = 0;
    for (size_t i = 0; i < prefix_len; i++) {
        char c = host[i];
        if (c == '.') {
            if (label_len == 0 || label_len > 63) return false;
            if (host[i - 1] == '-') return false;
            label_len = 0;
        } else {
            bool is_alnum = (c >= 'a' && c <= 'z') ||
                            (c >= 'A' && c <= 'Z') ||
                            (c >= '0' && c <= '9');
            if (!is_alnum && c != '-') {
                return false;
            }
            if (label_len == 0 && c == '-') {
                return false;
            }
            label_len++;
            if (label_len > 63) return false;
        }
    }

    if (label_len == 0 || host[prefix_len - 1] == '-') {
        return false;
    }
    return true;
}

static bool k93_parse_host_and_port(const char *raw,
                                    size_t raw_len,
                                    const char **out_host,
                                    size_t *out_host_len,
                                    bool *out_has_port,
                                    uint16_t *out_port) {
    if (!raw || raw_len == 0 || raw_len > 260) return false;

    size_t colon_pos = raw_len;
    for (size_t i = 0; i < raw_len; i++) {
        unsigned char uc = (unsigned char)raw[i];
        if (uc <= 0x20 || uc >= 0x7f) return false;
        if (uc == '/' || uc == '\\' || uc == '@' || uc == '?' ||
            uc == '#' || uc == '[' || uc == ']') {
            return false;
        }
        if (uc == ':') {
            if (colon_pos != raw_len) {
                /* Multiple colons rejected */
                return false;
            }
            colon_pos = i;
        }
    }

    if (colon_pos == 0) return false;

    if (colon_pos < raw_len) {
        size_t port_start = colon_pos + 1;
        size_t port_len = raw_len - port_start;
        if (port_len == 0 || port_len > 5) return false;
        if (raw[port_start] == '0') return false;

        uint32_t port_val = 0;
        for (size_t i = port_start; i < raw_len; i++) {
            char c = raw[i];
            if (c < '0' || c > '9') return false;
            port_val = port_val * 10u + (uint32_t)(c - '0');
            if (port_val > 65535u) return false;
        }
        if (port_val == 0) return false;

        *out_host = raw;
        *out_host_len = colon_pos;
        *out_has_port = true;
        *out_port = (uint16_t)port_val;
        return true;
    }

    *out_host = raw;
    *out_host_len = raw_len;
    *out_has_port = false;
    *out_port = 0;
    return true;
}

bool k93_sec_validate_host(const char *host_header,
                           const char *en0_ip,
                           uint16_t bound_port) {
    if (!host_header || host_header[0] == '\0' || bound_port == 0) {
        return false;
    }

    const char *host = NULL;
    size_t host_len = 0;
    bool has_port = false;
    uint16_t parsed_port = 0;

    if (!k93_parse_host_and_port(host_header, strlen(host_header),
                                 &host, &host_len, &has_port, &parsed_port)) {
        return false;
    }

    if (has_port) {
        if (parsed_port != bound_port) {
            return false;
        }
    } else {
        /* Bare host/IP without port is ONLY allowed when listening on port 80 */
        if (bound_port != 80) {
            return false;
        }
    }

    if (host_len == 0 || host_len > 253) {
        return false;
    }

    if (k93_eq_n(host, host_len, "127.0.0.1")) {
        return true;
    }
    if (k93_ieq_n(host, host_len, "localhost", 9)) {
        return true;
    }
    if (en0_ip && en0_ip[0] != '\0' && k93_eq_n(host, host_len, en0_ip)) {
        return true;
    }
    if (k93_is_valid_mdns_local_host(host, host_len)) {
        return true;
    }

    return false;
}

static void k93_trim_ascii(const char *s, const char **out_start, size_t *out_len) {
    if (!s) {
        *out_start = "";
        *out_len = 0;
        return;
    }
    const char *start = s;
    while (*start == ' ' || *start == '\t') {
        start++;
    }
    size_t len = strlen(start);
    while (len > 0 && (start[len - 1] == ' ' || start[len - 1] == '\t')) {
        len--;
    }
    *out_start = start;
    *out_len = len;
}

k93_csrf_result_t k93_sec_check_csrf(const char *method,
                                     const char *csrf_header,
                                     const char *origin_header,
                                     const char *host_header,
                                     const char *en0_ip,
                                     uint16_t bound_port) {
    if (!method || method[0] == '\0') {
        return K93_CSRF_ERR_MISSING_HEADER;
    }

    size_t mlen = strlen(method);
    if (k93_ieq_n(method, mlen, "GET", 3) ||
        k93_ieq_n(method, mlen, "HEAD", 4) ||
        k93_ieq_n(method, mlen, "OPTIONS", 7)) {
        return K93_CSRF_OK;
    }

    /* Require X-K93-CSRF: 1 on all mutating routes (POST/PUT/DELETE/PATCH). */
    const char *csrf_s = NULL;
    size_t csrf_len = 0;
    k93_trim_ascii(csrf_header, &csrf_s, &csrf_len);
    if (csrf_len != 1 || csrf_s[0] != '1') {
        return K93_CSRF_ERR_MISSING_HEADER;
    }

    /* If Origin header is present and non-empty, verify its host[:port] matches Host & allowlist. */
    const char *orig_s = NULL;
    size_t orig_len = 0;
    k93_trim_ascii(origin_header, &orig_s, &orig_len);
    if (orig_len > 0) {
        const char *authority = NULL;
        size_t auth_len = 0;
        if (orig_len > 7 && k93_ieq_n(orig_s, 7, "http://", 7)) {
            authority = orig_s + 7;
            auth_len = orig_len - 7;
        } else if (orig_len > 8 && k93_ieq_n(orig_s, 8, "https://", 8)) {
            authority = orig_s + 8;
            auth_len = orig_len - 8;
        } else {
            return K93_CSRF_ERR_ORIGIN_MISMATCH;
        }

        const char *orig_host = NULL;
        size_t orig_host_len = 0;
        bool orig_has_port = false;
        uint16_t orig_port = 0;
        if (!k93_parse_host_and_port(authority, auth_len,
                                     &orig_host, &orig_host_len,
                                     &orig_has_port, &orig_port)) {
            return K93_CSRF_ERR_ORIGIN_MISMATCH;
        }

        char auth_buf[264];
        if (auth_len >= sizeof(auth_buf)) {
            return K93_CSRF_ERR_ORIGIN_MISMATCH;
        }
        memcpy(auth_buf, authority, auth_len);
        auth_buf[auth_len] = '\0';

        if (!k93_sec_validate_host(auth_buf, en0_ip, bound_port)) {
            return K93_CSRF_ERR_ORIGIN_MISMATCH;
        }

        if (host_header && host_header[0] != '\0') {
            const char *req_host = NULL;
            size_t req_host_len = 0;
            bool req_has_port = false;
            uint16_t req_port = 0;
            if (!k93_parse_host_and_port(host_header, strlen(host_header),
                                         &req_host, &req_host_len,
                                         &req_has_port, &req_port)) {
                return K93_CSRF_ERR_ORIGIN_MISMATCH;
            }
            uint16_t eff_orig_port = orig_has_port ? orig_port : bound_port;
            uint16_t eff_req_port = req_has_port ? req_port : bound_port;
            if (eff_orig_port != eff_req_port ||
                !k93_ieq_n(orig_host, orig_host_len, req_host, req_host_len)) {
                return K93_CSRF_ERR_ORIGIN_MISMATCH;
            }
        }
    }

    return K93_CSRF_OK;
}

void k93_rate_limiter_init(k93_rate_limiter_t *rl) {
    if (!rl) return;
    memset(rl, 0, sizeof(*rl));
}

static void k93_rate_limiter_prune(k93_rate_limiter_t *rl, double now_sec) {
    size_t write_idx = 0;
    for (size_t i = 0; i < rl->count && i < K93_RATE_LIMIT_MAX_FAILURES; i++) {
        double dt = now_sec - rl->fail_times[i];
        if (dt >= 0.0 && dt < K93_RATE_LIMIT_WINDOW_SEC) {
            rl->fail_times[write_idx++] = rl->fail_times[i];
        }
    }
    rl->count = write_idx;
}

bool k93_rate_limiter_allow(k93_rate_limiter_t *rl, double now_sec, int *out_retry_after_sec) {
    if (!rl) return true;
    k93_rate_limiter_prune(rl, now_sec);
    if (rl->count >= K93_RATE_LIMIT_MAX_FAILURES) {
        if (out_retry_after_sec) {
            double rem = K93_RATE_LIMIT_WINDOW_SEC - (now_sec - rl->fail_times[0]);
            int sec = (int)rem + 1;
            if (sec < 1) sec = 1;
            if (sec > (int)K93_RATE_LIMIT_WINDOW_SEC) sec = (int)K93_RATE_LIMIT_WINDOW_SEC;
            *out_retry_after_sec = sec;
        }
        return false;
    }
    if (out_retry_after_sec) {
        *out_retry_after_sec = 0;
    }
    return true;
}

size_t k93_rate_limiter_record_failure(k93_rate_limiter_t *rl, double now_sec) {
    if (!rl) return 0;
    k93_rate_limiter_prune(rl, now_sec);
    if (rl->count < K93_RATE_LIMIT_MAX_FAILURES) {
        rl->fail_times[rl->count++] = now_sec;
    } else {
        for (size_t i = 1; i < K93_RATE_LIMIT_MAX_FAILURES; i++) {
            rl->fail_times[i - 1] = rl->fail_times[i];
        }
        rl->fail_times[K93_RATE_LIMIT_MAX_FAILURES - 1] = now_sec;
        rl->count = K93_RATE_LIMIT_MAX_FAILURES;
    }
    return rl->count;
}

void k93_rate_limiter_reset(k93_rate_limiter_t *rl) {
    k93_rate_limiter_init(rl);
}

void k93_sec_format_token_hex(const uint8_t raw[16], char out_hex[33]) {
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < 16; i++) {
        out_hex[i * 2]     = hex[(raw[i] >> 4) & 0x0f];
        out_hex[i * 2 + 1] = hex[raw[i] & 0x0f];
    }
    out_hex[32] = '\0';
}

bool k93_sec_const_time_eq(const char *a, const char *b) {
    if (!a || !b) return false;
    size_t la = strlen(a);
    size_t lb = strlen(b);
    if (la == 0 || la != lb) return false;
    unsigned char diff = 0;
    for (size_t i = 0; i < la; i++) {
        diff |= (unsigned char)(a[i] ^ b[i]);
    }
    return (diff == 0);
}

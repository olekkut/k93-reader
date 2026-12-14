#ifndef K93_CENTER_SECURITY_H
#define K93_CENTER_SECURITY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_RATE_LIMIT_MAX_FAILURES 5
#define K93_RATE_LIMIT_WINDOW_SEC   60.0

typedef enum {
    K93_CSRF_OK = 0,
    K93_CSRF_ERR_MISSING_HEADER = 1,
    K93_CSRF_ERR_ORIGIN_MISMATCH = 2
} k93_csrf_result_t;

typedef struct {
    double fail_times[K93_RATE_LIMIT_MAX_FAILURES];
    size_t count;
} k93_rate_limiter_t;

/* Strict Host header allowlist to block DNS rebinding attacks.
 * Allows ONLY:
 *   - <en0_ip>:<bound_port>  (when en0_ip is non-NULL and non-empty)
 *   - 127.0.0.1:<bound_port>
 *   - localhost:<bound_port> (case-insensitive)
 *   - *.local:<bound_port>   (valid mDNS hostname, case-insensitive)
 * Plus bare IP/host (no ":<port>") ONLY when bound_port == 80.
 */
bool k93_sec_validate_host(const char *host_header,
                           const char *en0_ip,
                           uint16_t bound_port);

/* Validates X-K93-CSRF: 1 and optional Origin header on mutating HTTP methods
 * (POST, PUT, DELETE, PATCH). Safe methods (GET, HEAD, OPTIONS) return K93_CSRF_OK.
 */
k93_csrf_result_t k93_sec_check_csrf(const char *method,
                                     const char *csrf_header,
                                     const char *origin_header,
                                     const char *host_header,
                                     const char *en0_ip,
                                     uint16_t bound_port);

/* Sliding-window PIN failure rate limiter (max 5 failed attempts per 60s). */
void k93_rate_limiter_init(k93_rate_limiter_t *rl);
bool k93_rate_limiter_allow(k93_rate_limiter_t *rl, double now_sec, int *out_retry_after_sec);
size_t k93_rate_limiter_record_failure(k93_rate_limiter_t *rl, double now_sec);
void k93_rate_limiter_reset(k93_rate_limiter_t *rl);

/* Encodes 16 random bytes (128-bit session token) into 32 lowercase hex chars + NUL. */
void k93_sec_format_token_hex(const uint8_t raw[16], char out_hex[33]);

/* Constant-time comparison for non-empty NUL-terminated ASCII/UTF-8 strings. */
bool k93_sec_const_time_eq(const char *a, const char *b);

#ifdef __cplusplus
}
#endif

#endif /* K93_CENTER_SECURITY_H */

#ifndef K93_SECRET_KEY_HELPER_H
#define K93_SECRET_KEY_HELPER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_SECRET_SVC_OPDS     "org.olekkut.k93reader.opds"
#define K93_SECRET_SVC_KOSYNC   "org.olekkut.k93reader.kosync"
#define K93_SECRET_ACCT_KOSYNC  "kosync_password_md5"

/*
 * Produces a deterministic, canonical K93SecretStore account key for an OPDS
 * catalog URL ("opds:<scheme>://<host>[:<port>]<path>").
 * Strips embedded userinfo (user:pass@), query strings (?...), fragments (#...),
 * surrounding whitespace, and trailing slashes (except root "/"), and lowercases
 * scheme + host.
 * Returns 0 on success, -1 on invalid argument or empty URL.
 */
int k93_secret_opds_account_key(const char *url, char *out_key, size_t out_cap);

/*
 * Sanitizes a URL for telemetry logging by stripping any embedded userinfo
 * (user:pass@), query parameters (?...), and fragment (#...).
 * Returns 0 on success, -1 on invalid arguments.
 */
int k93_secret_sanitize_url_for_log(const char *url, char *out_buf, size_t out_cap);

#ifdef __cplusplus
}
#endif

#endif /* K93_SECRET_KEY_HELPER_H */

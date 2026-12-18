/*
 * test_reader_telemetry_secrets.c
 * Host x86_64 C99 unit tests for K93Reader v1.1.0:
 *   1. K93SecretKeyHelper canonical OPDS account keys & telemetry URL sanitization
 *   2. K93ApplianceKit v2.0.0 K93TelemetryCore JSONL persistence, rotation, redaction,
 *      read-only HTTP /api/telemetry/ endpoints & crash breadcrumb recovery
 *   3. K93ApplianceKit v2.0.0 K93Crypto AES-256-GCM SecretStore vault envelopes,
 *      HKDF domain separation, AAD binding, tamper rejection & non-destructive migration
 */

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93SecretKeyHelper.h"
#include "core/K93TelemetryCore.h"
#include "core/K93Crypto.h"

#define CHECK(cond, msg)                                                           \
    do {                                                                           \
        if (!(cond)) {                                                             \
            fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg));     \
            exit(1);                                                               \
        }                                                                          \
    } while (0)

static char *read_entire_file(const char *path, size_t *out_len) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return NULL;
    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return NULL;
    }
    long sz = ftell(fp);
    if (sz < 0) {
        fclose(fp);
        return NULL;
    }
    rewind(fp);
    char *buf = (char *)malloc((size_t)sz + 1u);
    if (!buf) {
        fclose(fp);
        return NULL;
    }
    size_t got = (sz > 0) ? fread(buf, 1u, (size_t)sz, fp) : 0u;
    fclose(fp);
    buf[got] = '\0';
    if (out_len) *out_len = got;
    return buf;
}

static int buf_contains_bytes(const uint8_t *hay, size_t hay_len,
                              const uint8_t *needle, size_t needle_len) {
    if (!hay || !needle || needle_len == 0 || needle_len > hay_len) return 0;
    for (size_t i = 0; i + needle_len <= hay_len; i++) {
        if (memcmp(hay + i, needle, needle_len) == 0) return 1;
    }
    return 0;
}

static void test_secret_key_helper(void) {
    char key1[256];
    char key2[256];
    char key3[256];
    char safe[256];

    /* Canonical OPDS account keys: case-folding, trailing slash, userinfo/query/fragment stripped */
    CHECK(k93_secret_opds_account_key("HTTPS://Books.Example.ORG:8080/opds/?page=3#top", key1, sizeof(key1)) == 0,
          "opds key uppercase + query + fragment");
    CHECK(strcmp(key1, "opds:https://books.example.org:8080/opds") == 0,
          "expected canonical opds key with normalized scheme/host and stripped trailing slash/query");

    CHECK(k93_secret_opds_account_key("  https://alice:SecretPass99!@books.example.org:8080/opds  ", key2, sizeof(key2)) == 0,
          "opds key with embedded userinfo");
    CHECK(strcmp(key1, key2) == 0,
          "URL with embedded userinfo and whitespace must normalize to identical canonical OPDS account key");
    CHECK(strstr(key2, "SecretPass99!") == NULL && strstr(key2, "alice") == NULL,
          "canonical OPDS account key must never contain userinfo or password");

    CHECK(k93_secret_opds_account_key("http://LOCALHOST:8085/", key3, sizeof(key3)) == 0,
          "opds key root path");
    CHECK(strcmp(key3, "opds:http://localhost:8085/") == 0,
          "root path slash should be preserved");

    CHECK(k93_secret_opds_account_key("", key1, sizeof(key1)) != 0, "empty URL rejected");
    CHECK(k93_secret_opds_account_key("   ", key1, sizeof(key1)) != 0, "whitespace URL rejected");
    CHECK(k93_secret_opds_account_key("https://ok/opds", key1, 8u) != 0, "tiny buffer rejected");

    /* Telemetry URL log sanitization */
    CHECK(k93_secret_sanitize_url_for_log(
              "https://reader_user:TopSecretPassword42@catalog.example.net/opds/v1?token=deadbeef&password=leak#sec",
              safe, sizeof(safe)) == 0,
          "sanitize URL with credentials and sensitive query");
    CHECK(strcmp(safe, "https://catalog.example.net/opds/v1") == 0,
          "sanitized URL must strip userinfo, query, and fragment");
    CHECK(strstr(safe, "TopSecretPassword42") == NULL &&
          strstr(safe, "deadbeef") == NULL &&
          strstr(safe, "leak") == NULL,
          "sanitized URL must contain zero credential substrings");

    /* Fragment-only secret (no query string) & schemeless userinfo fallback */
    CHECK(k93_secret_sanitize_url_for_log(
              "https://books.example.net/opds/root#access_token=FragSecret77",
              safe, sizeof(safe)) == 0 &&
          strcmp(safe, "https://books.example.net/opds/root") == 0 &&
          strstr(safe, "FragSecret77") == NULL,
          "sanitized URL must strip fragment-only secrets even without query string");
    CHECK(k93_secret_sanitize_url_for_log(
              "alice:Pass99@books.example.net/feed#fragSecret",
              safe, sizeof(safe)) == 0 &&
          strstr(safe, "Pass99") == NULL &&
          strstr(safe, "fragSecret") == NULL,
          "sanitized schemeless URL must strip userinfo and fragment");
}

static void test_telemetry_jsonl_redaction_and_http(const char *tmp_dir) {
    const char *opds_secret   = "OpdsVaultSecret_987654!";
    const char *kosync_secret = "f1e2d3c4b5a69788796a5b4c3d2e1f00";
    const char *basic_b64     = "cmVhZGVyOlN1cGVyU2VjcmV0";

    K93TelemetryConfig cfg;
    k93_telemetry_config_init(&cfg, tmp_dir, "K93Reader", "1.1.0");
    cfg.max_sessions = 4u;
    cfg.max_total_bytes = 64u * 1024u;
    cfg.ring_capacity = 128u;
    cfg.enable_disk_log = true;
    cfg.append_subdir = true;

    K93TelemetryCore *core = k93_telemetry_create(&cfg);
    CHECK(core != NULL, "k93_telemetry_create");

    char tel_dir[512];
    char session_id[96];
    char session_path[512];
    CHECK(k93_telemetry_get_dir(core, tel_dir, sizeof(tel_dir)) == 0, "get_dir");
    CHECK(strstr(tel_dir, "K93Telemetry") != NULL, "telemetry dir uses K93Telemetry subdir");
    CHECK(k93_telemetry_get_active_session_id(core, session_id, sizeof(session_id)) == 0, "get_active_session_id");
    CHECK(strncmp(session_id, "session_", 8u) == 0, "session id starts with session_");
    CHECK(k93_telemetry_get_active_session_path(core, session_path, sizeof(session_path)) == 0, "get_active_session_path");

    /* Register ephemeral OPDS & KOReader secrets for runtime scrubbing */
    CHECK(k93_telemetry_register_secret(core, opds_secret) == 0, "register opds secret");
    CHECK(k93_telemetry_register_secret(core, kosync_secret) == 0, "register kosync secret");

    /* Record K93Reader-specific events (book open, layout, render, OPDS, kosync, webserver, memory) */
    CHECK(k93_telemetry_log(core, K93_TELEMETRY_LEVEL_INFO, K93_TELEMETRY_CAT_PERF,
                            "reader", "book_open", 0, 0, 42.5,
                            "Opened EPUB (320 pages, 42.5 ms, cache=hit)",
                            "{\"format\":\"EPUB\",\"pages\":320,\"cache_hit\":true}") > 0,
          "log book_open");
    CHECK(k93_telemetry_log(core, K93_TELEMETRY_LEVEL_INFO, K93_TELEMETRY_CAT_PERF,
                            "layout", "pagination_complete", 0, 0, 118.2,
                            "Paginated EPUB (320 pages, 18 chapters)",
                            "{\"format\":\"EPUB\",\"pages\":320,\"chapters\":18}") > 0,
          "log pagination_complete");
    CHECK(k93_telemetry_log(core, K93_TELEMETRY_LEVEL_WARN, K93_TELEMETRY_CAT_PERF,
                            "render", "slow_page_render", 0, 0, 74.0,
                            "Rendered PDF p.12 in 74.0 ms",
                            "{\"format\":\"PDF\",\"page\":11}") > 0,
          "log slow_page_render");

    /* Deliberately attempt to log OPDS Basic Auth + registered password + KOReader auth key */
    char opds_msg[256];
    char opds_fields[384];
    snprintf(opds_msg, sizeof(opds_msg),
             "OPDS fetch failed Authorization: Basic %s password=%s",
             basic_b64, opds_secret);
    snprintf(opds_fields, sizeof(opds_fields),
             "{\"url\":\"https://catalog.example/opds\",\"password\":\"%s\",\"authorization\":\"Basic %s\",\"status\":401}",
             opds_secret, basic_b64);
    CHECK(k93_telemetry_log(core, K93_TELEMETRY_LEVEL_ERROR, K93_TELEMETRY_CAT_NETWORK,
                            "opds", "net_fetch", 401, 0, 88.4, opds_msg, opds_fields) > 0,
          "log opds error with sensitive tokens");

    char ko_msg[256];
    char ko_fields[384];
    snprintf(ko_msg, sizeof(ko_msg), "KOReader sync x-auth-key=%s failed", kosync_secret);
    snprintf(ko_fields, sizeof(ko_fields),
             "{\"x-auth-key\":\"%s\",\"token\":\"tok_live_999999\",\"status\":401}",
             kosync_secret);
    CHECK(k93_telemetry_log(core, K93_TELEMETRY_LEVEL_ERROR, K93_TELEMETRY_CAT_PROTOCOL,
                            "kosync", "pull", 401, 0, 61.0, ko_msg, ko_fields) > 0,
          "log kosync error with sensitive tokens");

    CHECK(k93_telemetry_log(core, K93_TELEMETRY_LEVEL_INFO, K93_TELEMETRY_CAT_NETWORK,
                            "webserver", "http_request", 0, 0, 4.2,
                            "GET /api/books -> 200 (4.2 ms)",
                            "{\"method\":\"GET\",\"path\":\"/api/books\",\"status\":200}") > 0,
          "log webserver request");

    CHECK(k93_telemetry_log_memory_pressure(core, 2,
                                            24u * 1024u * 1024u,
                                            26u * 1024u * 1024u,
                                            30u * 1024u * 1024u) > 0,
          "log memory pressure tier 2");

    k93_telemetry_record_metric(core, K93_TELEMETRY_METRIC_DECODE_MS, 42.5);
    k93_telemetry_record_metric(core, K93_TELEMETRY_METRIC_RTT_MS, 88.4);
    k93_telemetry_record_metric(core, K93_TELEMETRY_METRIC_RSS_MB, 24.0);
    CHECK(k93_telemetry_flush(core) == 0, "flush active jsonl");

    /* Verify persisted JSONL file on disk has all events and ZERO leaked secrets */
    size_t file_len = 0u;
    char *disk_jsonl = read_entire_file(session_path, &file_len);
    CHECK(disk_jsonl != NULL && file_len > 200u, "persisted session JSONL readable and non-empty");
    CHECK(strstr(disk_jsonl, "\"book_open\"") != NULL, "book_open persisted");
    CHECK(strstr(disk_jsonl, "\"pagination_complete\"") != NULL, "pagination_complete persisted");
    CHECK(strstr(disk_jsonl, "\"slow_page_render\"") != NULL, "slow_page_render persisted");
    CHECK(strstr(disk_jsonl, "\"webserver\"") != NULL, "webserver persisted");
    CHECK(strstr(disk_jsonl, "\"memory_pressure\"") != NULL, "memory_pressure persisted");
    CHECK(strstr(disk_jsonl, "[REDACTED]") != NULL, "redaction marker present");
    CHECK(strstr(disk_jsonl, opds_secret) == NULL, "ZERO OPDS password leaked to JSONL disk log");
    CHECK(strstr(disk_jsonl, kosync_secret) == NULL, "ZERO KOReader x-auth-key leaked to JSONL disk log");
    CHECK(strstr(disk_jsonl, basic_b64) == NULL, "ZERO Basic auth base64 leaked to JSONL disk log");
    CHECK(strstr(disk_jsonl, "tok_live_999999") == NULL, "ZERO bearer/token leaked to JSONL disk log");
    free(disk_jsonl);

    /* Verify in-memory ring events are also redacted */
    K93TelemetryEvent evs[32];
    size_t n_err = k93_telemetry_read_events(core, evs, 32u, true, NULL);
    CHECK(n_err == 2u, "expected 2 error events (opds + kosync)");
    for (size_t i = 0; i < n_err; i++) {
        CHECK(strstr(evs[i].message, opds_secret) == NULL, "ring message has zero opds secret");
        CHECK(strstr(evs[i].message, kosync_secret) == NULL, "ring message has zero kosync secret");
        CHECK(strstr(evs[i].fields_json, opds_secret) == NULL, "ring fields_json has zero opds secret");
        CHECK(strstr(evs[i].fields_json, kosync_secret) == NULL, "ring fields_json has zero kosync secret");
    }

    /* Verify read-only HTTP dispatcher (/api/telemetry/sessions, /latest, /export/<id>) */
    int status = 0;
    char ctype[96];
    char fname[128];
    char *body = NULL;
    size_t body_len = 0u;

    CHECK(k93_telemetry_handle_http_request(core, "GET", "/api/telemetry/sessions", NULL,
                                            &status, ctype, sizeof(ctype), fname, sizeof(fname),
                                            &body, &body_len) == 0,
          "GET /api/telemetry/sessions matched");
    CHECK(status == 200 && body != NULL && strstr(body, session_id) != NULL,
          "sessions JSON contains active session id");
    free(body);
    body = NULL;

    CHECK(k93_telemetry_handle_http_request(core, "GET", "/api/telemetry/latest", "limit=20",
                                            &status, ctype, sizeof(ctype), fname, sizeof(fname),
                                            &body, &body_len) == 0,
          "GET /api/telemetry/latest matched");
    CHECK(status == 200 && body != NULL && strstr(body, "K93Reader") != NULL && strstr(body, "1.1.0") != NULL,
          "latest JSON contains K93Reader 1.1.0 summary");
    CHECK(strstr(body, opds_secret) == NULL && strstr(body, kosync_secret) == NULL && strstr(body, basic_b64) == NULL,
          "latest HTTP response leaks zero secrets");
    free(body);
    body = NULL;

    char export_path[160];
    snprintf(export_path, sizeof(export_path), "/api/telemetry/export/%s", session_id);
    CHECK(k93_telemetry_handle_http_request(core, "GET", export_path, NULL,
                                            &status, ctype, sizeof(ctype), fname, sizeof(fname),
                                            &body, &body_len) == 0,
          "GET /api/telemetry/export/<id> matched");
    CHECK(status == 200 && body != NULL && strstr(body, "\"book_open\"") != NULL,
          "export/<id> returns JSONL events");
    CHECK(strstr(body, opds_secret) == NULL && strstr(body, kosync_secret) == NULL,
          "export/<id> leaks zero secrets");
    free(body);
    body = NULL;

    CHECK(k93_telemetry_handle_http_request(core, "GET", "/api/telemetry/export/bundle", NULL,
                                            &status, ctype, sizeof(ctype), fname, sizeof(fname),
                                            &body, &body_len) == 0,
          "GET /api/telemetry/export/bundle matched");
    CHECK(status == 200 && body != NULL && body_len > 100u && strstr(body, opds_secret) == NULL,
          "export/bundle returns redacted postmortem bundle");
    free(body);
    body = NULL;

    /* Strict read-only enforcement & traversal rejection */
    CHECK(k93_telemetry_handle_http_request(core, "POST", "/api/telemetry/latest", NULL,
                                            &status, ctype, sizeof(ctype), fname, sizeof(fname),
                                            &body, &body_len) == 0,
          "POST /api/telemetry/latest handled");
    CHECK(status == 405, "POST to telemetry endpoint must return 405 Method Not Allowed");
    free(body);
    body = NULL;

    CHECK(k93_telemetry_handle_http_request(core, "GET", "/api/telemetry/export/../../etc/passwd", NULL,
                                            &status, ctype, sizeof(ctype), fname, sizeof(fname),
                                            &body, &body_len) == 0,
          "traversal path handled");
    CHECK(status == 400 || status == 404, "path traversal on /api/telemetry/export must return 400 or 404");
    free(body);
    body = NULL;

    CHECK(k93_telemetry_handle_http_request(core, "GET", "/api/books", NULL,
                                            &status, ctype, sizeof(ctype), fname, sizeof(fname),
                                            &body, &body_len) == 1,
          "non-telemetry route returns 1");
    free(body);
    body = NULL;

    /* Rotation pruning bound check (max_sessions = 4) */
    for (int i = 0; i < 6; i++) {
        CHECK(k93_telemetry_rotate_session(core, "rotation_test") == 0, "rotate session");
        CHECK(k93_telemetry_log(core, K93_TELEMETRY_LEVEL_INFO, K93_TELEMETRY_CAT_LIFECYCLE,
                                "reader", "rotation_marker", 0, 0, 1.0, "rotated", NULL) > 0,
              "log after rotation");
    }
    K93TelemetrySessionInfo sess_list[16];
    size_t sess_count = k93_telemetry_list_sessions(core, sess_list, 16u);
    CHECK(sess_count >= 1u && sess_count <= 4u, "rotation strictly retains <= max_sessions files");

    /* Crash breadcrumb write + recovery across fresh restart */
    CHECK(k93_telemetry_write_exception_breadcrumb(core,
                                                   "NSRangeException",
                                                   "Simulated crash with password=OpdsVaultSecret_987654!",
                                                   "frame0 | frame1") == 0,
          "write exception breadcrumb");
    k93_telemetry_destroy(core);

    K93TelemetryCore *restarted = k93_telemetry_create(&cfg);
    CHECK(restarted != NULL, "recreate core for crash recovery");
    K93TelemetryPostmortemSummary sum;
    CHECK(k93_telemetry_get_summary(restarted, &sum) == 0, "get summary after restart");
    CHECK(sum.has_recovered_crash, "recovered crash breadcrumb flag set");
    CHECK(strstr(sum.recovered_crash_summary, "NSRangeException") != NULL,
          "recovered crash summary preserves exception name");
    CHECK(strstr(sum.recovered_crash_summary, opds_secret) == NULL,
          "recovered crash summary never leaks password");
    k93_telemetry_destroy(restarted);
}

static void test_secret_store_crypto_and_migration(void) {
    /* Master device/vault material + salt */
    const uint8_t master[32] = {
        0x10, 0x22, 0x34, 0x46, 0x58, 0x6a, 0x7c, 0x8e,
        0x91, 0xa3, 0xb5, 0xc7, 0xd9, 0xeb, 0xfd, 0x0f,
        0x21, 0x43, 0x65, 0x87, 0xa9, 0xcb, 0xed, 0x12,
        0x35, 0x57, 0x79, 0x9b, 0xbd, 0xdf, 0xe1, 0x03
    };
    const uint8_t salt[16] = {
        0x5a, 0x11, 0x82, 0xc3, 0x44, 0x95, 0x06, 0x77,
        0x18, 0x29, 0x3a, 0x4b, 0x5c, 0x6d, 0x7e, 0x8f
    };

    uint8_t opds_key[K93_AES256_KEY_LEN];
    uint8_t kosync_key[K93_AES256_KEY_LEN];
    CHECK(k93_secret_derive_key(master, sizeof(master), salt, sizeof(salt),
                                K93_SECRET_SVC_OPDS, opds_key) == 0,
          "derive OPDS vault key");
    CHECK(k93_secret_derive_key(master, sizeof(master), salt, sizeof(salt),
                                K93_SECRET_SVC_KOSYNC, kosync_key) == 0,
          "derive KoSync vault key");
    CHECK(memcmp(opds_key, kosync_key, sizeof(opds_key)) != 0,
          "HKDF domain separation between OPDS and KoSync services");

    /* Simulate non-destructive migration of legacy OPDS catalog entry */
    struct {
        char title[64];
        char url[128];
        char username[64];
        char legacy_password[64];
        char secret_account[128];
        uint8_t sealed[256];
        size_t sealed_len;
    } catalog;
    memset(&catalog, 0, sizeof(catalog));
    snprintf(catalog.title, sizeof(catalog.title), "Home Calibre Library");
    snprintf(catalog.url, sizeof(catalog.url), "https://Calibre.Local:8080/opds/");
    snprintf(catalog.username, sizeof(catalog.username), "olek");
    snprintf(catalog.legacy_password, sizeof(catalog.legacy_password), "OPDS-Migration-Pass#2026");

    /* Step 1: Compute canonical account key and AAD */
    CHECK(k93_secret_opds_account_key(catalog.url, catalog.secret_account, sizeof(catalog.secret_account)) == 0,
          "canonical account key for catalog migration");
    CHECK(strcmp(catalog.secret_account, "opds:https://calibre.local:8080/opds") == 0,
          "expected canonical account key");

    char aad[256];
    int aad_n = snprintf(aad, sizeof(aad), "%s|%s", K93_SECRET_SVC_OPDS, catalog.secret_account);
    CHECK(aad_n > 0 && (size_t)aad_n < sizeof(aad), "build AAD");

    /* Step 2: Seal legacy plaintext into K93S AES-256-GCM envelope */
    size_t pw_len = strlen(catalog.legacy_password);
    CHECK(k93_secret_envelope_seal(opds_key,
                                   (const uint8_t *)aad, (size_t)aad_n,
                                   (const uint8_t *)catalog.legacy_password, pw_len,
                                   catalog.sealed, sizeof(catalog.sealed), &catalog.sealed_len) == 0,
          "seal OPDS password into AES-256-GCM envelope");
    CHECK(catalog.sealed_len == pw_len + K93_SECRET_ENVELOPE_OVERHEAD, "envelope overhead exact");
    CHECK(memcmp(catalog.sealed, "K93S", 4u) == 0, "envelope magic K93S");
    CHECK(!buf_contains_bytes(catalog.sealed, catalog.sealed_len,
                              (const uint8_t *)catalog.legacy_password, pw_len),
          "sealed envelope contains zero plaintext password bytes");

    /* Verify nonce randomness: second seal of identical secret yields different bytes */
    uint8_t sealed2[256];
    size_t sealed2_len = 0u;
    CHECK(k93_secret_envelope_seal(opds_key,
                                   (const uint8_t *)aad, (size_t)aad_n,
                                   (const uint8_t *)catalog.legacy_password, pw_len,
                                   sealed2, sizeof(sealed2), &sealed2_len) == 0,
          "second seal succeeds");
    CHECK(sealed2_len == catalog.sealed_len &&
          memcmp(catalog.sealed, sealed2, catalog.sealed_len) != 0,
          "random 96-bit nonce produces distinct ciphertexts");

    /* Step 3: Scrub legacy plaintext field non-destructively (preserving title/url/username) */
    k93_secure_zero(catalog.legacy_password, sizeof(catalog.legacy_password));
    CHECK(catalog.legacy_password[0] == '\0', "legacy plaintext scrubbed");
    CHECK(strcmp(catalog.title, "Home Calibre Library") == 0 &&
          strcmp(catalog.url, "https://Calibre.Local:8080/opds/") == 0 &&
          strcmp(catalog.username, "olek") == 0,
          "non-destructive migration preserves catalog metadata");

    /* Step 4: Recover secret via envelope open */
    uint8_t opened[128];
    size_t opened_len = 0u;
    CHECK(k93_secret_envelope_open(opds_key,
                                   (const uint8_t *)aad, (size_t)aad_n,
                                   catalog.sealed, catalog.sealed_len,
                                   opened, sizeof(opened), &opened_len) == 0,
          "open sealed OPDS envelope");
    CHECK(opened_len == pw_len && memcmp(opened, "OPDS-Migration-Pass#2026", pw_len) == 0,
          "recovered OPDS secret matches original");

    /* Step 5: Wrong AAD must fail and zero output buffer */
    memset(opened, 0xAA, sizeof(opened));
    const char *wrong_aad = "org.olekkut.k93reader.opds|opds:https://other.host/opds";
    CHECK(k93_secret_envelope_open(opds_key,
                                   (const uint8_t *)wrong_aad, strlen(wrong_aad),
                                   catalog.sealed, catalog.sealed_len,
                                   opened, sizeof(opened), &opened_len) != 0,
          "wrong AAD must fail authentication");
    for (size_t i = 0; i < pw_len; i++) {
        CHECK(opened[i] == 0u, "failed open must zeroize output buffer");
    }

    /* Step 6: Single-bit tamper in ciphertext/tag must fail and zero output buffer */
    uint8_t tampered[256];
    memcpy(tampered, catalog.sealed, catalog.sealed_len);
    tampered[catalog.sealed_len - 1u] ^= 0x01u;
    memset(opened, 0xBB, sizeof(opened));
    CHECK(k93_secret_envelope_open(opds_key,
                                   (const uint8_t *)aad, (size_t)aad_n,
                                   tampered, catalog.sealed_len,
                                   opened, sizeof(opened), &opened_len) != 0,
          "tampered GCM tag must fail authentication");
    CHECK(opened[0] == 0u, "tampered open zeroes output buffer");

    /* Step 7: KOReader sync MD5 hash seal/open roundtrip under KoSync key */
    const char *kosync_md5 = "0123456789abcdef0123456789abcdef";
    const char *ko_aad = K93_SECRET_SVC_KOSYNC "|" K93_SECRET_ACCT_KOSYNC;
    uint8_t ko_env[256];
    size_t ko_env_len = 0u;
    CHECK(k93_secret_envelope_seal(kosync_key,
                                   (const uint8_t *)ko_aad, strlen(ko_aad),
                                   (const uint8_t *)kosync_md5, strlen(kosync_md5),
                                   ko_env, sizeof(ko_env), &ko_env_len) == 0,
          "seal KoSync MD5 secret");
    CHECK(!buf_contains_bytes(ko_env, ko_env_len, (const uint8_t *)kosync_md5, strlen(kosync_md5)),
          "KoSync envelope contains zero plaintext MD5");
    CHECK(k93_secret_envelope_open(kosync_key,
                                   (const uint8_t *)ko_aad, strlen(ko_aad),
                                   ko_env, ko_env_len,
                                   opened, sizeof(opened), &opened_len) == 0,
          "open KoSync MD5 secret");
    CHECK(opened_len == strlen(kosync_md5) && memcmp(opened, kosync_md5, opened_len) == 0,
          "recovered KoSync MD5 matches");
    /* Cross-service key isolation: OPDS key cannot decrypt KoSync envelope */
    CHECK(k93_secret_envelope_open(opds_key,
                                   (const uint8_t *)ko_aad, strlen(ko_aad),
                                   ko_env, ko_env_len,
                                   opened, sizeof(opened), &opened_len) != 0,
          "OPDS key must not open KoSync envelope");

    k93_secure_zero(opds_key, sizeof(opds_key));
    k93_secure_zero(kosync_key, sizeof(kosync_key));
    k93_secure_zero(opened, sizeof(opened));
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <tmp_dir>\n", argv[0]);
        return 2;
    }

    test_secret_key_helper();
    test_telemetry_jsonl_redaction_and_http(argv[1]);
    test_secret_store_crypto_and_migration();

    printf("PASS: K93Reader v1.1.0 Telemetry JSONL + Redaction + HTTP Pull + SecretStore AES-256-GCM Migration\n");
    return 0;
}

#include <ctype.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93CABundle.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static int b64_val(unsigned char c) {
    if (c >= 'A' && c <= 'Z') return (int)(c - 'A');
    if (c >= 'a' && c <= 'z') return (int)(c - 'a' + 26);
    if (c >= '0' && c <= '9') return (int)(c - '0' + 52);
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

static size_t decode_pem_der(const char *pem, uint8_t *out, size_t out_cap) {
    const char *begin_marker = "-----BEGIN CERTIFICATE-----";
    const char *end_marker = "-----END CERTIFICATE-----";

    const char *start = strstr(pem, begin_marker);
    CHECK(start != NULL, "missing BEGIN CERTIFICATE marker");
    start += strlen(begin_marker);

    const char *end = strstr(start, end_marker);
    CHECK(end != NULL && end > start, "missing END CERTIFICATE marker");

    size_t out_len = 0;
    int quad[4];
    int qlen = 0;
    int pad = 0;

    for (const char *p = start; p < end; p++) {
        unsigned char c = (unsigned char)*p;
        if (c == '\r' || c == '\n' || c == ' ' || c == '\t') {
            continue;
        }
        if (c == '=') {
            quad[qlen++] = 0;
            pad++;
        } else {
            int v = b64_val(c);
            CHECK(v >= 0, "invalid base64 character inside PEM certificate");
            CHECK(pad == 0, "unexpected base64 data after padding");
            quad[qlen++] = v;
        }
        if (qlen == 4) {
            CHECK(out_len + 3 <= out_cap, "certificate DER buffer overflow");
            uint32_t triple = ((uint32_t)quad[0] << 18) |
                              ((uint32_t)quad[1] << 12) |
                              ((uint32_t)quad[2] << 6) |
                              ((uint32_t)quad[3]);
            out[out_len++] = (uint8_t)((triple >> 16) & 0xFF);
            if (pad < 2) out[out_len++] = (uint8_t)((triple >> 8) & 0xFF);
            if (pad < 1) out[out_len++] = (uint8_t)(triple & 0xFF);
            qlen = 0;
        }
    }

    CHECK(qlen == 0, "truncated base64 quantum in PEM certificate");
    return out_len;
}

typedef struct {
    size_t seen;
    size_t stop_after;
} iter_ctx_t;

static int test_iter_cb(const char *pem_cert, size_t pem_len, void *user_ctx) {
    iter_ctx_t *ctx = (iter_ctx_t *)user_ctx;
    CHECK(pem_cert != NULL && pem_len > 64u, "iterated PEM cert unexpectedly empty");
    CHECK(pem_cert[pem_len] == '\0', "iterated PEM cert not NUL-terminated");
    CHECK(strstr(pem_cert, "-----BEGIN CERTIFICATE-----") == pem_cert, "iterated PEM missing BEGIN");
    CHECK(strstr(pem_cert, "-----END CERTIFICATE-----") != NULL, "iterated PEM missing END");
    ctx->seen++;
    if (ctx->stop_after > 0u && ctx->seen >= ctx->stop_after) {
        return 1;
    }
    return 0;
}

static void test_pem_validator(void) {
    K93CABundleInfo info;

    /* 1. Build a curl.se/ca/cacert.pem-style concatenated bundle with comments and CRLF */
    size_t total_cap = 512u * 1024u;
    char *bundle = (char *)malloc(total_cap);
    CHECK(bundle != NULL, "OOM allocating test bundle");
    size_t pos = 0u;

    const char *hdr = "##\r\n## Bundle of CA Root Certificates\r\n##\r\n\r\n";
    memcpy(bundle + pos, hdr, strlen(hdr));
    pos += strlen(hdr);

    for (size_t i = 0; i < k93_mozilla_ca_cert_count; i++) {
        char comment[64];
        int cn = snprintf(comment, sizeof(comment), "Root CA #%zu\r\n==========\r\n", i + 1u);
        CHECK(cn > 0 && pos + (size_t)cn + strlen(k93_mozilla_ca_certs[i]) + 16u < total_cap,
              "test bundle buffer too small");
        memcpy(bundle + pos, comment, (size_t)cn);
        pos += (size_t)cn;

        /* Convert LF to CRLF on odd entries to verify mixed line endings */
        const char *src = k93_mozilla_ca_certs[i];
        if ((i & 1u) == 1u) {
            for (const char *p = src; *p != '\0'; p++) {
                if (*p == '\n') {
                    bundle[pos++] = '\r';
                }
                bundle[pos++] = *p;
            }
        } else {
            size_t sl = strlen(src);
            memcpy(bundle + pos, src, sl);
            pos += sl;
        }
        bundle[pos++] = '\n';
    }
    bundle[pos] = '\0';

    int ret = k93_ca_validate_pem((const uint8_t *)bundle, pos, &info);
    CHECK(ret == K93_CA_OK, "concatenated Mozilla bundle must validate OK");
    CHECK(info.status == K93_CA_OK, "info.status must be K93_CA_OK");
    CHECK(info.cert_count == k93_mozilla_ca_cert_count, "cert_count mismatch on full bundle");
    CHECK(info.min_der_bytes >= 256u && info.max_der_bytes >= info.min_der_bytes, "invalid DER min/max");
    CHECK(info.total_pem_bytes == pos, "total_pem_bytes mismatch");

    /* 2. Iterator walks all certs cleanly and honors early stop */
    iter_ctx_t ictx = { 0u, 0u };
    int emitted = k93_ca_foreach_pem_cert((const uint8_t *)bundle, pos, test_iter_cb, &ictx);
    CHECK((size_t)emitted == k93_mozilla_ca_cert_count && ictx.seen == k93_mozilla_ca_cert_count,
          "foreach_pem_cert emitted wrong count");

    iter_ctx_t stop_ctx = { 0u, 5u };
    int stopped = k93_ca_foreach_pem_cert((const uint8_t *)bundle, pos, test_iter_cb, &stop_ctx);
    CHECK(stopped == 5 && stop_ctx.seen == 5u, "foreach_pem_cert early stop failed");
    free(bundle);

    /* 3. Negative / adversarial validation tests */
    CHECK(k93_ca_validate_pem(NULL, 10u, &info) == K93_CA_ERR_INVALID_ARG, "NULL buffer must fail");
    CHECK(k93_ca_validate_pem((const uint8_t *)"", 0u, &info) == K93_CA_ERR_EMPTY, "empty buffer must fail");
    CHECK(k93_ca_validate_pem((const uint8_t *)"x", K93_CA_MAX_PEM_BYTES + 1u, &info) == K93_CA_ERR_TOO_LARGE,
          "oversized buffer must fail");

    const char *html_err = "<!DOCTYPE html><html><body>502 Bad Gateway</body></html>";
    CHECK(k93_ca_validate_pem((const uint8_t *)html_err, strlen(html_err), &info) == K93_CA_ERR_NO_CERTS,
          "HTML error page must fail with NO_CERTS");

    const char *comments_only = "## Just comments\n# No certs here\n";
    CHECK(k93_ca_validate_pem((const uint8_t *)comments_only, strlen(comments_only), &info) == K93_CA_ERR_NO_CERTS,
          "comments-only text must fail with NO_CERTS");

    const uint8_t binary_zip[16] = { 'P','K',0x03,0x04,0x00,0x14,0x00,0x00,0x08,0x00,0,0,0,0,0,0 };
    CHECK(k93_ca_validate_pem(binary_zip, sizeof(binary_zip), &info) == K93_CA_ERR_MALFORMED_PEM,
          "binary file with NUL bytes must fail");

    const char *unclosed = "-----BEGIN CERTIFICATE-----\nMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A\n";
    CHECK(k93_ca_validate_pem((const uint8_t *)unclosed, strlen(unclosed), &info) == K93_CA_ERR_MALFORMED_PEM,
          "unclosed BEGIN block must fail");

    const char *stray_end = "-----END CERTIFICATE-----\n";
    CHECK(k93_ca_validate_pem((const uint8_t *)stray_end, strlen(stray_end), &info) == K93_CA_ERR_MALFORMED_PEM,
          "stray END marker must fail");

    const char *nested_begin =
        "-----BEGIN CERTIFICATE-----\n"
        "MIIBIjAN\n"
        "-----BEGIN CERTIFICATE-----\n"
        "-----END CERTIFICATE-----\n";
    CHECK(k93_ca_validate_pem((const uint8_t *)nested_begin, strlen(nested_begin), &info) == K93_CA_ERR_MALFORMED_PEM,
          "nested BEGIN block must fail");

    const char *bad_b64_char =
        "-----BEGIN CERTIFICATE-----\n"
        "MIIBIjANBgkq!@#$%^&*()\n"
        "-----END CERTIFICATE-----\n";
    CHECK(k93_ca_validate_pem((const uint8_t *)bad_b64_char, strlen(bad_b64_char), &info) == K93_CA_ERR_INVALID_BASE64,
          "invalid base64 char must fail");

    const char *bad_b64_len =
        "-----BEGIN CERTIFICATE-----\n"
        "MIIBIjA\n"
        "-----END CERTIFICATE-----\n";
    CHECK(k93_ca_validate_pem((const uint8_t *)bad_b64_len, strlen(bad_b64_len), &info) == K93_CA_ERR_INVALID_BASE64,
          "truncated base64 quantum must fail");

    const char *bad_b64_pad =
        "-----BEGIN CERTIFICATE-----\n"
        "MIIB==AA\n"
        "-----END CERTIFICATE-----\n";
    CHECK(k93_ca_validate_pem((const uint8_t *)bad_b64_pad, strlen(bad_b64_pad), &info) == K93_CA_ERR_INVALID_BASE64,
          "data after base64 padding must fail");

    /* Valid base64 decoding to 150 bytes of 'A' (not ASN.1 DER SEQUENCE 0x30) */
    const char *not_der =
        "-----BEGIN CERTIFICATE-----\n"
        "QUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFB\n"
        "QUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFB\n"
        "QUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFBQUFB\n"
        "QUFBQUFB\n"
        "-----END CERTIFICATE-----\n";
    CHECK(k93_ca_validate_pem((const uint8_t *)not_der, strlen(not_der), &info) == K93_CA_ERR_INVALID_DER,
          "non-ASN.1 DER payload must fail");

    /* Good cert followed by a truncated/corrupt cert must fail atomically */
    char mixed[8192];
    int mn = snprintf(mixed, sizeof(mixed), "%s\n%s", k93_mozilla_ca_certs[0], not_der);
    CHECK(mn > 0 && (size_t)mn < sizeof(mixed), "mixed test buffer overflow");
    CHECK(k93_ca_validate_pem((const uint8_t *)mixed, (size_t)mn, &info) == K93_CA_ERR_INVALID_DER,
          "bundle containing one good + one corrupt cert must fail");
}

int main(void) {
    CHECK(k93_mozilla_ca_cert_count >= 100u,
          "Mozilla CA bundle must contain at least 100 root certificates");

    uint8_t der_buf[16384];
    size_t min_der = 16384;
    size_t max_der = 0;

    for (size_t i = 0; i < k93_mozilla_ca_cert_count; i++) {
        const char *pem = k93_mozilla_ca_certs[i];
        CHECK(pem != NULL && pem[0] != '\0', "NULL or empty PEM cert entry");

        size_t der_len = decode_pem_der(pem, der_buf, sizeof(der_buf));
        CHECK(der_len >= 256u, "decoded X.509 DER certificate unexpectedly short");
        /* X.509 certificates are ASN.1 DER SEQUENCE (tag 0x30) */
        CHECK(der_buf[0] == 0x30u, "decoded X.509 DER certificate does not start with ASN.1 SEQUENCE (0x30)");

        K93CABundleInfo single_info;
        int vret = k93_ca_validate_pem((const uint8_t *)pem, strlen(pem), &single_info);
        CHECK(vret == K93_CA_OK && single_info.cert_count == 1u && single_info.min_der_bytes == der_len,
              "k93_ca_validate_pem failed on bundled Mozilla root CA");

        if (der_len < min_der) min_der = der_len;
        if (der_len > max_der) max_der = der_len;

        /* Ensure no duplicate root certificates */
        for (size_t j = i + 1; j < k93_mozilla_ca_cert_count; j++) {
            CHECK(k93_mozilla_ca_certs[j] != NULL, "NULL PEM cert entry");
            CHECK(strcmp(pem, k93_mozilla_ca_certs[j]) != 0, "duplicate root CA certificate in bundle");
        }
    }

    test_pem_validator();

    printf("PASS: test_ca_bundle (%zu valid X.509 PEM root CAs, der_size=%zu..%zu B, 0 duplicates, k93_ca_validate_pem + iterator + 13 negative checks)\n",
           k93_mozilla_ca_cert_count, min_der, max_der);
    return 0;
}

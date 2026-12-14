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

        if (der_len < min_der) min_der = der_len;
        if (der_len > max_der) max_der = der_len;

        /* Ensure no duplicate root certificates */
        for (size_t j = i + 1; j < k93_mozilla_ca_cert_count; j++) {
            CHECK(k93_mozilla_ca_certs[j] != NULL, "NULL PEM cert entry");
            CHECK(strcmp(pem, k93_mozilla_ca_certs[j]) != 0, "duplicate root CA certificate in bundle");
        }
    }

    printf("PASS: test_ca_bundle (%zu valid X.509 PEM root CAs, der_size=%zu..%zu B, 0 duplicates)\n",
           k93_mozilla_ca_cert_count, min_der, max_der);
    return 0;
}

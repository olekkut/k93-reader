#define _POSIX_C_SOURCE 200809L
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "K93MOBICore.h"
#include "K93XMLHelpers.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1e6;
}

static uint8_t *read_file_all(const char *path, size_t *out_len) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return NULL;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    if (sz < 0) {
        fclose(fp);
        return NULL;
    }
    fseek(fp, 0, SEEK_SET);
    uint8_t *buf = (uint8_t *)malloc((size_t)sz + 1);
    if (!buf) {
        fclose(fp);
        return NULL;
    }
    size_t n = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    buf[n] = '\0';
    *out_len = n;
    return buf;
}

static void test_synth_palmdoc(const char *path) {
    size_t len = 0;
    uint8_t *raw = read_file_all(path, &len);
    CHECK(raw != NULL && len > 0, "Failed to read synthetic PalmDOC MOBI");

    k93_mobi_info_t info;
    memset(&info, 0, sizeof(info));
    k93_mobi_error_t err = k93_mobi_parse_headers(raw, len, &info);
    CHECK(err == K93_MOBI_OK, "PalmDOC header parse failed");
    CHECK(info.compression == K93_MOBI_COMP_PALMDOC, "Expected PalmDOC compression=2");
    CHECK(info.has_exth == 1, "Expected EXTH present");
    CHECK(info.exth_title != NULL && strstr(info.exth_title, "PalmDOC") != NULL, "EXTH title mismatch");
    CHECK(info.exth_author != NULL && strstr(info.exth_author, "\xD0\x98\xD0\xB2\xD0\xB0\xD0\xBD") != NULL,
          "EXTH Cyrillic author mismatch");
    CHECK(info.extra_data_flags == 0x03, "Expected extra_data_flags=0x03");

    const uint8_t *cov = NULL;
    size_t cov_len = 0;
    const uint8_t png_sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'};
    CHECK(k93_mobi_get_cover_image(raw, len, &info, &cov, &cov_len) == 1, "Cover extraction failed");
    CHECK(cov != NULL && cov_len > 20 && memcmp(cov, png_sig, 8) == 0, "Cover PNG magic mismatch");

    uint8_t *text = NULL;
    size_t text_len = 0;
    err = k93_mobi_decompress_text(raw, len, &info, &text, &text_len);
    CHECK(err == K93_MOBI_OK && text != NULL && text_len > 100, "PalmDOC text decompression failed");
    CHECK(k93_is_valid_utf8(text, text_len) == 1, "Decompressed PalmDOC text is not valid UTF-8");
    CHECK(strstr((const char *)text, "\xD0\x93\xD0\xBB\xD0\xB0\xD0\xB2\xD0\xB0 1") != NULL,
          "PalmDOC Cyrillic Chapter 1 missing");
    CHECK(strstr((const char *)text, "za\xC5\xBC\xC3\xB3\xC5\x82\xC4\x87") != NULL,
          "PalmDOC Polish text missing");
    CHECK(strstr((const char *)text, "<mbp:pagebreak/>") != NULL,
          "PalmDOC pagebreak missing");

    /* Prefix decompression (1 record) must match exact prefix of full text */
    uint8_t *prefix = NULL;
    size_t prefix_len = 0;
    err = k93_mobi_decompress_text_prefix(raw, len, &info, 1, &prefix, &prefix_len);
    CHECK(err == K93_MOBI_OK && prefix != NULL && prefix_len > 0 && prefix_len < text_len,
          "PalmDOC prefix decompression failed");
    CHECK(memcmp(prefix, text, prefix_len) == 0, "PalmDOC prefix bytes mismatch full text");

    free(prefix);
    free(text);
    k93_mobi_info_free(&info);
    free(raw);
}

static void test_synth_huffcdic(const char *path) {
    size_t len = 0;
    uint8_t *raw = read_file_all(path, &len);
    CHECK(raw != NULL && len > 0, "Failed to read synthetic HuffCDIC MOBI");

    k93_mobi_info_t info;
    memset(&info, 0, sizeof(info));
    k93_mobi_error_t err = k93_mobi_parse_headers(raw, len, &info);
    CHECK(err == K93_MOBI_OK, "HuffCDIC header parse failed");
    CHECK(info.compression == K93_MOBI_COMP_HUFFCDIC, "Expected HuffCDIC compression=17480");
    CHECK(info.huff_record_count == 2, "Expected huff_record_count=2");

    uint8_t *text = NULL;
    size_t text_len = 0;
    err = k93_mobi_decompress_text(raw, len, &info, &text, &text_len);
    if (err != K93_MOBI_OK) {
        fprintf(stderr, "FAIL: HuffCDIC decompress returned err=%d (%s)\n",
                (int)err, k93_mobi_error_string(err));
        exit(1);
    }
    CHECK(text != NULL && text_len > 30, "HuffCDIC output too short");
    CHECK(k93_is_valid_utf8(text, text_len) == 1, "HuffCDIC output not valid UTF-8");
    CHECK(strstr((const char *)text, "HuffCDIC Test") != NULL, "HuffCDIC heading missing");
    CHECK(strstr((const char *)text, "\xD0\x9A\xD0\xB8\xD1\x80\xD0\xB8\xD0\xBB\xD0\xBB\xD0\xB8\xD1\x86\xD0\xB0") != NULL,
          "HuffCDIC Cyrillic text missing");
    CHECK(strstr((const char *)text, ": OK ") != NULL, "HuffCDIC recursive slice 'OK' missing");

    /* Prefix decompression on HuffCDIC */
    uint8_t *prefix = NULL;
    size_t prefix_len = 0;
    err = k93_mobi_decompress_text_prefix(raw, len, &info, 1, &prefix, &prefix_len);
    CHECK(err == K93_MOBI_OK && prefix != NULL && prefix_len > 0 && prefix_len <= text_len,
          "HuffCDIC prefix decompression failed");
    CHECK(memcmp(prefix, text, prefix_len) == 0, "HuffCDIC prefix bytes mismatch full text");

    free(prefix);
    free(text);
    k93_mobi_info_free(&info);
    free(raw);
}

static void test_synth_drm(const char *path) {
    size_t len = 0;
    uint8_t *raw = read_file_all(path, &len);
    CHECK(raw != NULL && len > 0, "Failed to read synthetic DRM MOBI");

    k93_mobi_info_t info;
    memset(&info, 0, sizeof(info));
    k93_mobi_error_t err = k93_mobi_parse_headers(raw, len, &info);
    CHECK(err == K93_MOBI_ERR_DRM, "DRM MOBI must return K93_MOBI_ERR_DRM");
    CHECK(info.encryption_type == 2, "DRM encryption_type should be 2");

    k93_mobi_info_free(&info);
    free(raw);
}

static void test_real_mobi(const char *path) {
    size_t len = 0;
    uint8_t *raw = read_file_all(path, &len);
    CHECK(raw != NULL && len > 0, "Failed to read real MOBI");

    k93_mobi_info_t info;
    memset(&info, 0, sizeof(info));
    k93_mobi_error_t err = k93_mobi_parse_headers(raw, len, &info);
    CHECK(err == K93_MOBI_OK, "Real MOBI header parse failed");

    /* v0.3.0 fast 12-record prefix decompression timing */
    uint8_t *prefix = NULL;
    size_t prefix_len = 0;
    double t0 = now_ms();
    err = k93_mobi_decompress_text_prefix(raw, len, &info, 12, &prefix, &prefix_len);
    double prefix_ms = now_ms() - t0;
    CHECK(err == K93_MOBI_OK && prefix != NULL && prefix_len > 10000, "Real MOBI prefix decompression failed");
    CHECK(prefix_ms < 50.0, "Real MOBI 12-record prefix decompression exceeded 50 ms host budget");

    uint8_t *text = NULL;
    size_t text_len = 0;
    double t1 = now_ms();
    err = k93_mobi_decompress_text(raw, len, &info, &text, &text_len);
    double full_ms = now_ms() - t1;
    CHECK(err == K93_MOBI_OK && text != NULL && text_len > 10000, "Real MOBI text decompression failed");
    CHECK(prefix_len <= text_len && memcmp(prefix, text, prefix_len) == 0,
          "Real MOBI prefix bytes mismatch full decompressed text");
    if (info.text_encoding == K93_MOBI_ENC_UTF8) {
        CHECK(k93_is_valid_utf8(text, text_len) == 1, "Real UTF-8 MOBI decompressed output invalid UTF-8");
    }

    const uint8_t *cov = NULL;
    size_t cov_len = 0;
    int has_cov = k93_mobi_get_cover_image(raw, len, &info, &cov, &cov_len);
    printf("  real MOBI OK: comp=%u cp=%u prefix12=%.2fms(%zuB) full=%.2fms(%zuB) cover=%s(%zuB)\n",
           info.compression, info.text_encoding, prefix_ms, prefix_len, full_ms, text_len,
           has_cov ? "yes" : "no", cov_len);

    free(prefix);
    free(text);
    k93_mobi_info_free(&info);
    free(raw);
}

int main(int argc, char **argv) {
    CHECK(argc >= 4, "Usage: test_mobi_core <palmdoc.mobi> <huffcdic.mobi> <drm.mobi> [real.mobi ...]");
    test_synth_palmdoc(argv[1]);
    test_synth_huffcdic(argv[2]);
    test_synth_drm(argv[3]);

    int real_count = 0;
    for (int i = 4; i < argc; i++) {
        test_real_mobi(argv[i]);
        real_count++;
    }
    printf("PASS: test_mobi_core (PalmDOC + prefix12 + extra_data_flags + HuffCDIC recursive + DRM + %d real MOBIs)\n",
           real_count);
    return 0;
}

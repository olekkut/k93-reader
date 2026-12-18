#define _POSIX_C_SOURCE 200809L

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "K93MultipartParser.h"

static int g_tests_passed = 0;

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

typedef struct {
    int begin_count;
    int end_count;
    uint64_t cb_total_bytes;
    char last_field[128];
    char last_filename[256];
    char last_content_type[128];
    uint8_t *captured;
    size_t captured_len;
    size_t captured_cap;
    size_t max_chunk_seen;
} cb_capture_t;

static int on_begin(const char *field_name, const char *sanitized_filename,
                    const char *content_type, void *user_data) {
    cb_capture_t *cap = (cb_capture_t *)user_data;
    cap->begin_count++;
    snprintf(cap->last_field, sizeof(cap->last_field), "%s", field_name ? field_name : "");
    snprintf(cap->last_filename, sizeof(cap->last_filename), "%s", sanitized_filename ? sanitized_filename : "");
    snprintf(cap->last_content_type, sizeof(cap->last_content_type), "%s", content_type ? content_type : "");
    return 0;
}

static int on_data(const uint8_t *data, size_t len, void *user_data) {
    cb_capture_t *cap = (cb_capture_t *)user_data;
    if (len > cap->max_chunk_seen) cap->max_chunk_seen = len;
    if (cap->captured_len + len > cap->captured_cap) {
        size_t new_cap = cap->captured_cap ? cap->captured_cap * 2 : 65536;
        while (new_cap < cap->captured_len + len) new_cap *= 2;
        cap->captured = (uint8_t *)realloc(cap->captured, new_cap);
        assert(cap->captured != NULL);
        cap->captured_cap = new_cap;
    }
    memcpy(cap->captured + cap->captured_len, data, len);
    cap->captured_len += len;
    cap->cb_total_bytes += len;
    return 0;
}

static int on_end(const char *sanitized_filename, const char *saved_path,
                  uint64_t total_bytes, void *user_data) {
    (void)sanitized_filename;
    (void)saved_path;
    cb_capture_t *cap = (cb_capture_t *)user_data;
    cap->end_count++;
    CHECK(total_bytes == cap->cb_total_bytes, "callback total_bytes mismatch");
    return 0;
}

static uint8_t *read_entire_file(const char *path, size_t *out_len) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return NULL;
    fseek(fp, 0, SEEK_END);
    long sz = ftell(fp);
    fseek(fp, 0, SEEK_SET);
    if (sz < 0) {
        fclose(fp);
        return NULL;
    }
    uint8_t *buf = (uint8_t *)malloc((size_t)sz + 1);
    assert(buf != NULL);
    if (sz > 0) {
        size_t rd = fread(buf, 1, (size_t)sz, fp);
        assert(rd == (size_t)sz);
    }
    buf[sz] = 0;
    fclose(fp);
    *out_len = (size_t)sz;
    return buf;
}

static void test_extract_boundary(void) {
    char b[K93_MULTIPART_MAX_BOUNDARY];
    CHECK(k93r_multipart_extract_boundary(
              "multipart/form-data; boundary=----WebKitFormBoundary7MA4YWxkTrZu0gW",
              b, sizeof(b)) == 0,
          "extract unquoted boundary");
    CHECK(strcmp(b, "----WebKitFormBoundary7MA4YWxkTrZu0gW") == 0, "boundary value mismatch");

    CHECK(k93r_multipart_extract_boundary(
              "multipart/form-data; charset=utf-8; BOUNDARY=\"abc-123_XYZ\"",
              b, sizeof(b)) == 0,
          "extract quoted uppercase boundary");
    CHECK(strcmp(b, "abc-123_XYZ") == 0, "quoted boundary mismatch");

    CHECK(k93r_multipart_extract_boundary("application/json", b, sizeof(b)) < 0,
          "non-multipart should fail");
    CHECK(k93r_multipart_extract_boundary("multipart/form-data; boundary=", b, sizeof(b)) < 0,
          "empty boundary should fail");
    g_tests_passed++;
}

static void test_sanitize_filename(void) {
    char out[K93_MULTIPART_MAX_FILENAME];

    CHECK(k93_multipart_sanitize_filename("../../etc/passwd", out, sizeof(out)) == 0,
          "path traversal should sanitize cleanly");
    CHECK(strstr(out, "..") == NULL && strchr(out, '/') == NULL,
          "sanitized filename must not contain .. or /");
    CHECK(strcmp(out, "passwd") == 0, "basename of traversal should be passwd");

    CHECK(k93_multipart_sanitize_filename("C:\\Users\\olek\\Books\\my book.epub", out, sizeof(out)) == 0,
          "windows path should sanitize to basename");
    CHECK(strchr(out, '\\') == NULL && strcmp(out, "my book.epub") == 0,
          "windows basename mismatch");

    CHECK(k93_multipart_sanitize_filename("zażółć gęślą jaźń.epub", out, sizeof(out)) == 0,
          "Polish UTF-8 filename should be preserved");
    CHECK(strcmp(out, "zażółć gęślą jaźń.epub") == 0, "Polish UTF-8 altered");

    /* Dot-only or hidden dotfiles */
    int rc_dotdot = k93_multipart_sanitize_filename("..", out, sizeof(out));
    if (rc_dotdot == 0) {
        CHECK(strcmp(out, "..") != 0 && strcmp(out, ".") != 0, "must not allow dotdot");
    }
    CHECK(k93_multipart_sanitize_filename("", out, sizeof(out)) < 0,
          "empty filename must fail");
    g_tests_passed++;
}

/* Build a complete multipart body with a binary payload (including NULs and fake boundary prefixes) */
static uint8_t *build_multipart_body(const char *boundary,
                                     const char *filename,
                                     const uint8_t *payload,
                                     size_t payload_len,
                                     size_t *out_len) {
    char hdr[1024];
    int hlen = snprintf(hdr, sizeof(hdr),
                        "--%s\r\n"
                        "Content-Disposition: form-data; name=\"file\"; filename=\"%s\"\r\n"
                        "Content-Type: application/octet-stream\r\n"
                        "\r\n",
                        boundary, filename);
    assert(hlen > 0 && (size_t)hlen < sizeof(hdr));

    char ftr[512];
    int flen = snprintf(ftr, sizeof(ftr), "\r\n--%s--\r\n", boundary);
    assert(flen > 0 && (size_t)flen < sizeof(ftr));

    size_t total = (size_t)hlen + payload_len + (size_t)flen;
    uint8_t *buf = (uint8_t *)malloc(total);
    assert(buf != NULL);
    memcpy(buf, hdr, (size_t)hlen);
    memcpy(buf + hlen, payload, payload_len);
    memcpy(buf + hlen + payload_len, ftr, (size_t)flen);
    *out_len = total;
    return buf;
}

static void run_chunked_upload_test(const char *tmp_dir, size_t payload_len, size_t feed_chunk_size,
                                    const char *filename) {
    const char *boundary = "----K93Boundary9876543210";

    /* Generate deterministic pseudo-random binary payload with NUL bytes, CR/LF, and near-boundary bytes */
    uint8_t *payload = (uint8_t *)malloc(payload_len);
    assert(payload != NULL);
    uint32_t seed = 0x12345678u;
    for (size_t i = 0; i < payload_len; i++) {
        seed = seed * 1664525u + 1013904223u;
        payload[i] = (uint8_t)(seed >> 24);
    }
    /* Inject tricky sequences inside payload: NULs, \r\n--partial, \r\n--<boundary prefix> */
    if (payload_len > 200) {
        const char *tricky = "\r\n------K93Boundary987654321X\r\n\0\0\r\n--notaboundary\r\n";
        memcpy(payload + 64, tricky, 54);
    }

    size_t body_len = 0;
    uint8_t *body = build_multipart_body(boundary, filename, payload, payload_len, &body_len);

    cb_capture_t cap;
    memset(&cap, 0, sizeof(cap));
    k93_mp_callbacks_t cbs = { on_begin, on_data, on_end, &cap };

    k93_multipart_parser_t *p = k93_multipart_create(boundary, tmp_dir, &cbs);
    CHECK(p != NULL, "parser create failed");

    k93_mp_status_t st = K93_MP_OK;
    for (size_t off = 0; off < body_len; off += feed_chunk_size) {
        size_t n = body_len - off;
        if (n > feed_chunk_size) n = feed_chunk_size;
        st = k93r_multipart_feed(p, body + off, n);
        CHECK(st == K93_MP_OK || st == K93_MP_DONE, "feed returned unexpected error");
    }

    st = k93r_multipart_finish(p);
    CHECK(st == K93_MP_DONE, "finish must return K93_MP_DONE");
    CHECK(k93_multipart_files_completed(p) == 1, "expected 1 completed file");
    CHECK(k93_multipart_last_file_bytes(p) == payload_len, "last_file_bytes mismatch");
    CHECK(cap.begin_count == 1 && cap.end_count == 1, "callback begin/end count mismatch");
    CHECK(cap.captured_len == payload_len, "callback captured length mismatch");
    CHECK(memcmp(cap.captured, payload, payload_len) == 0, "callback payload byte mismatch");
    CHECK(cap.max_chunk_seen <= K93_MULTIPART_CHUNK_SIZE, "chunk exceeded 64KB streaming cap");

    const char *saved_path = k93_multipart_last_saved_path(p);
    CHECK(saved_path != NULL && saved_path[0] != '\0', "saved_path empty");

    size_t disk_len = 0;
    uint8_t *disk_bytes = read_entire_file(saved_path, &disk_len);
    CHECK(disk_bytes != NULL, "failed to read saved file from disk");
    CHECK(disk_len == payload_len, "disk file size mismatch");
    CHECK(memcmp(disk_bytes, payload, payload_len) == 0, "disk payload byte mismatch");

    unlink(saved_path);
    free(disk_bytes);
    free(cap.captured);
    free(body);
    free(payload);
    k93_multipart_destroy(p);
    g_tests_passed++;
}

static void test_truncated_upload_fails_and_cleans_up(const char *tmp_dir) {
    const char *boundary = "----TruncBoundary";
    uint8_t payload[4096];
    memset(payload, 'A', sizeof(payload));

    size_t body_len = 0;
    uint8_t *body = build_multipart_body(boundary, "truncated.epub", payload, sizeof(payload), &body_len);

    k93_multipart_parser_t *p = k93_multipart_create(boundary, tmp_dir, NULL);
    CHECK(p != NULL, "create failed");

    /* Feed only first half (missing closing boundary) */
    k93_mp_status_t st = k93r_multipart_feed(p, body, body_len / 2);
    CHECK(st == K93_MP_OK, "half feed should return OK");

    st = k93r_multipart_finish(p);
    CHECK(st == K93_MP_ERR_MALFORMED, "truncated finish must return ERR_MALFORMED");
    CHECK(k93_multipart_files_completed(p) == 0, "truncated file must not count as completed");

    char final_path[512];
    snprintf(final_path, sizeof(final_path), "%s/truncated.epub", tmp_dir);
    CHECK(access(final_path, F_OK) != 0, "truncated final file must not exist");

    k93_multipart_destroy(p);
    free(body);
    g_tests_passed++;
}

int main(void) {
    char tmp_dir[] = "/tmp/k93-mp-test-XXXXXX";
    CHECK(mkdtemp(tmp_dir) != NULL, "mkdtemp failed");

    test_extract_boundary();
    test_sanitize_filename();

    /* 1-byte feeding (worst-case split across EVERY byte of headers, data, and boundary!) */
    run_chunked_upload_test(tmp_dir, 4096, 1, "split1.epub");

    /* Odd prime chunk size (13 bytes) splitting headers & boundaries */
    run_chunked_upload_test(tmp_dir, 70000, 13, "split13.pdf");

    /* Exact 64 KB chunk boundaries with multi-chunk (> 200 KB) binary payload */
    run_chunked_upload_test(tmp_dir, 262144 + 777, 65536, "../../evil/zażółć.cbz");

    /* 65535-byte chunks (1 byte off from 64 KB) */
    run_chunked_upload_test(tmp_dir, 196608, 65535, "boundary64k.bin");

    /* Truncated UTF-8 lead byte at boundary must not survive filename truncation */
    {
        char long_utf8[300];
        memset(long_utf8, 'a', 199);
        /* 3-byte UTF-8 sequence starting at offset 199 (straddles 200-byte cap) */
        long_utf8[199] = (char)0xE2;
        long_utf8[200] = (char)0x82;
        long_utf8[201] = (char)0xAC;
        long_utf8[202] = '\0';
        char sanitized[201];
        CHECK(k93_multipart_sanitize_filename(long_utf8, sanitized, sizeof(sanitized)) == 0,
              "long UTF-8 sanitize failed");
        CHECK(strlen(sanitized) == 199, "orphaned UTF-8 lead byte must be stripped on truncation");
    }

    /* Truncated stream error & cleanup */
    test_truncated_upload_fails_and_cleans_up(tmp_dir);

    rmdir(tmp_dir);
    printf("PASS: test_multipart (%d test groups passed)\n", g_tests_passed);
    return 0;
}

#define _POSIX_C_SOURCE 200809L

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "K93PartialMD5.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void test_standard_md5_vectors(void) {
    char hex[K93_MD5_HEX_LEN + 1];

    /* RFC 1321 official test vectors */
    k93_md5_hex((const uint8_t *)"", 0, hex);
    CHECK(strcmp(hex, "d41d8cd98f00b204e9800998ecf8427e") == 0, "MD5('') mismatch");

    k93_md5_hex((const uint8_t *)"a", 1, hex);
    CHECK(strcmp(hex, "0cc175b9c0f1b6a831c399e269772661") == 0, "MD5('a') mismatch");

    k93_md5_hex((const uint8_t *)"abc", 3, hex);
    CHECK(strcmp(hex, "900150983cd24fb0d6963f7d28e17f72") == 0, "MD5('abc') mismatch");

    k93_md5_hex((const uint8_t *)"message digest", 14, hex);
    CHECK(strcmp(hex, "f96b697d7cb7938d525a2f31aaf161d0") == 0, "MD5('message digest') mismatch");

    const char *alpha = "abcdefghijklmnopqrstuvwxyz";
    k93_md5_hex((const uint8_t *)alpha, strlen(alpha), hex);
    CHECK(strcmp(hex, "c3fcd3d76192e4007dfb496cca67e13b") == 0, "MD5(a..z) mismatch");

    const char *num = "12345678901234567890123456789012345678901234567890123456789012345678901234567890";
    k93_md5_hex((const uint8_t *)num, strlen(num), hex);
    CHECK(strcmp(hex, "57edf4a22be3c955ac49da2e2107b67a") == 0, "MD5(80 digits) mismatch");
}

static void test_buffer_vs_file_consistency(void) {
    /* Verify k93_partial_md5_file == k93_partial_md5_buffer across edge sizes */
    const size_t sizes[] = {0, 1, 512, 1023, 1024, 1025, 2048, 4096, 5120, 16384, 70000, 300000};
    char tmpl[] = "/tmp/k93-pmd5-XXXXXX";
    int fd = mkstemp(tmpl);
    CHECK(fd >= 0, "mkstemp failed");
    close(fd);

    for (size_t s = 0; s < sizeof(sizes) / sizeof(sizes[0]); s++) {
        size_t len = sizes[s];
        uint8_t *buf = (uint8_t *)malloc(len ? len : 1);
        assert(buf != NULL);
        for (size_t i = 0; i < len; i++) {
            buf[i] = (uint8_t)((i * 131u + 17u) & 0xFFu);
        }

        FILE *fp = fopen(tmpl, "wb");
        CHECK(fp != NULL, "fopen temp write failed");
        if (len > 0) CHECK(fwrite(buf, 1, len, fp) == len, "fwrite failed");
        fclose(fp);

        char h_buf[K93_MD5_HEX_LEN + 1];
        char h_file[K93_MD5_HEX_LEN + 1];
        CHECK(k93_partial_md5_buffer(buf, len, h_buf) == 0, "partial_md5_buffer failed");
        CHECK(k93_partial_md5_file(tmpl, h_file) == 0, "partial_md5_file failed");
        CHECK(strcmp(h_buf, h_file) == 0, "buffer vs file partial_md5 mismatch");
        free(buf);
    }

    unlink(tmpl);

    /* Non-existent file must return error */
    char h_err[K93_MD5_HEX_LEN + 1];
    CHECK(k93_partial_md5_file("/tmp/k93-does-not-exist-9999999", h_err) != 0,
          "non-existent file should return error");
}

int main(int argc, char **argv) {
    /* CLI mode: `test_partial_md5 --hash <path>` prints `<hex>` for Python cross-check */
    if (argc == 3 && strcmp(argv[1], "--hash") == 0) {
        char hex[K93_MD5_HEX_LEN + 1];
        if (k93_partial_md5_file(argv[2], hex) != 0) {
            fprintf(stderr, "ERROR hashing %s\n", argv[2]);
            return 2;
        }
        printf("%s\n", hex);
        return 0;
    }

    test_standard_md5_vectors();
    test_buffer_vs_file_consistency();
    printf("PASS: test_partial_md5 (RFC 1321 + 12 edge-size file/buffer consistency)\n");
    return 0;
}

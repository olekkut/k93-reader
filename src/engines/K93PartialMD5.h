#ifndef K93_PARTIAL_MD5_H
#define K93_PARTIAL_MD5_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_MD5_DIGEST_LEN 16
#define K93_MD5_HEX_LEN 32

typedef struct {
    uint32_t state[4];
    uint64_t bit_count;
    uint8_t buffer[64];
} k93_md5_ctx;

void k93_md5_init(k93_md5_ctx *ctx);
void k93_md5_update(k93_md5_ctx *ctx, const uint8_t *data, size_t len);
void k93_md5_final(k93_md5_ctx *ctx, uint8_t out_digest[K93_MD5_DIGEST_LEN]);

/* Computes standard lowercase hex MD5 of a memory buffer. out_hex must hold >= 33 bytes. */
void k93_md5_hex(const uint8_t *data, size_t len, char out_hex[K93_MD5_HEX_LEN + 1]);

/*
 * Exact KOReader kosync util.partialMD5 algorithm:
 * Reads 1024-byte chunks at offsets:
 *   i = -1 -> 0
 *   i =  0..10 -> 1024 << (2 * i)  (1024, 4096, 16384, 65536, ..., 1073741824)
 * Stops on first read at or past EOF (0 bytes read).
 * Returns 0 on success, -1 on file I/O error.
 */
int k93_partial_md5_file(const char *path, char out_hex[K93_MD5_HEX_LEN + 1]);

/* In-memory equivalent of k93_partial_md5_file for unit tests. Returns 0 on success. */
int k93_partial_md5_buffer(const uint8_t *data, size_t len, char out_hex[K93_MD5_HEX_LEN + 1]);

#ifdef __cplusplus
}
#endif

#endif /* K93_PARTIAL_MD5_H */

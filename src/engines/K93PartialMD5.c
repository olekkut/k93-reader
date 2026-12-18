#define _POSIX_C_SOURCE 200809L
#include "K93PartialMD5.h"

#include <stdio.h>
#include <string.h>

static const uint32_t k93_md5_k[64] = {
    0xd76aa478U, 0xe8c7b756U, 0x242070dbU, 0xc1bdceeeU,
    0xf57c0fafU, 0x4787c62aU, 0xa8304613U, 0xfd469501U,
    0x698098d8U, 0x8b44f7afU, 0xffff5bb1U, 0x895cd7beU,
    0x6b901122U, 0xfd987193U, 0xa679438eU, 0x49b40821U,
    0xf61e2562U, 0xc040b340U, 0x265e5a51U, 0xe9b6c7aaU,
    0xd62f105dU, 0x02441453U, 0xd8a1e681U, 0xe7d3fbc8U,
    0x21e1cde6U, 0xc33707d6U, 0xf4d50d87U, 0x455a14edU,
    0xa9e3e905U, 0xfcefa3f8U, 0x676f02d9U, 0x8d2a4c8aU,
    0xfffa3942U, 0x8771f681U, 0x6d9d6122U, 0xfde5380cU,
    0xa4beea44U, 0x4bdecfa9U, 0xf6bb4b60U, 0xbebfbc70U,
    0x289b7ec6U, 0xeaa127faU, 0xd4ef3085U, 0x04881d05U,
    0xd9d4d039U, 0xe6db99e5U, 0x1fa27cf8U, 0xc4ac5665U,
    0xf4292244U, 0x432aff97U, 0xab9423a7U, 0xfc93a039U,
    0x655b59c3U, 0x8f0ccc92U, 0xffeff47dU, 0x85845dd1U,
    0x6fa87e4fU, 0xfe2ce6e0U, 0xa3014314U, 0x4e0811a1U,
    0xf7537e82U, 0xbd3af235U, 0x2ad7d2bbU, 0xeb86d391U
};

static const uint8_t k93_md5_s[64] = {
    7, 12, 17, 22,  7, 12, 17, 22,  7, 12, 17, 22,  7, 12, 17, 22,
    5,  9, 14, 20,  5,  9, 14, 20,  5,  9, 14, 20,  5,  9, 14, 20,
    4, 11, 16, 23,  4, 11, 16, 23,  4, 11, 16, 23,  4, 11, 16, 23,
    6, 10, 15, 21,  6, 10, 15, 21,  6, 10, 15, 21,  6, 10, 15, 21
};

static inline uint32_t k93_rotl32(uint32_t x, uint8_t s) {
    return (x << s) | (x >> (32U - s));
}

static inline uint32_t k93_load_le32(const uint8_t *p) {
    return ((uint32_t)p[0]) |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static inline void k93_store_le32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xffU);
    p[1] = (uint8_t)((v >> 8) & 0xffU);
    p[2] = (uint8_t)((v >> 16) & 0xffU);
    p[3] = (uint8_t)((v >> 24) & 0xffU);
}

static void k93_md5_transform(uint32_t state[4], const uint8_t block[64]) {
    uint32_t m[16];
    for (int i = 0; i < 16; i++) {
        m[i] = k93_load_le32(block + (size_t)i * 4U);
    }

    uint32_t a = state[0];
    uint32_t b = state[1];
    uint32_t c = state[2];
    uint32_t d = state[3];

    for (int i = 0; i < 64; i++) {
        uint32_t f = 0;
        int g = 0;
        if (i < 16) {
            f = (b & c) | ((~b) & d);
            g = i;
        } else if (i < 32) {
            f = (d & b) | ((~d) & c);
            g = (5 * i + 1) & 15;
        } else if (i < 48) {
            f = b ^ c ^ d;
            g = (3 * i + 5) & 15;
        } else {
            f = c ^ (b | (~d));
            g = (7 * i) & 15;
        }

        uint32_t temp = d;
        d = c;
        c = b;
        b = b + k93_rotl32(a + f + k93_md5_k[i] + m[g], k93_md5_s[i]);
        a = temp;
    }

    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
}

void k93_md5_init(k93_md5_ctx *ctx) {
    ctx->state[0] = 0x67452301U;
    ctx->state[1] = 0xefcdab89U;
    ctx->state[2] = 0x98badcfeU;
    ctx->state[3] = 0x10325476U;
    ctx->bit_count = 0;
    memset(ctx->buffer, 0, sizeof(ctx->buffer));
}

void k93_md5_update(k93_md5_ctx *ctx, const uint8_t *data, size_t len) {
    if (len == 0 || data == NULL) {
        return;
    }

    size_t idx = (size_t)((ctx->bit_count >> 3) & 63U);
    ctx->bit_count += (uint64_t)len << 3;

    size_t i = 0;
    if (idx > 0) {
        size_t part = 64U - idx;
        if (len < part) {
            memcpy(ctx->buffer + idx, data, len);
            return;
        }
        memcpy(ctx->buffer + idx, data, part);
        k93_md5_transform(ctx->state, ctx->buffer);
        i = part;
    }

    while (i + 64U <= len) {
        k93_md5_transform(ctx->state, data + i);
        i += 64U;
    }

    if (i < len) {
        memcpy(ctx->buffer, data + i, len - i);
    }
}

void k93_md5_final(k93_md5_ctx *ctx, uint8_t out_digest[K93_MD5_DIGEST_LEN]) {
    uint8_t bits[8];
    k93_store_le32(bits, (uint32_t)(ctx->bit_count & 0xffffffffU));
    k93_store_le32(bits + 4, (uint32_t)((ctx->bit_count >> 32) & 0xffffffffU));

    size_t idx = (size_t)((ctx->bit_count >> 3) & 63U);
    size_t pad_len = (idx < 56U) ? (56U - idx) : (120U - idx);

    uint8_t pad[64];
    memset(pad, 0, sizeof(pad));
    pad[0] = 0x80U;

    k93_md5_update(ctx, pad, pad_len);
    k93_md5_update(ctx, bits, 8U);

    for (int i = 0; i < 4; i++) {
        k93_store_le32(out_digest + (size_t)i * 4U, ctx->state[i]);
    }
}

static void k93_digest_to_hex(const uint8_t digest[K93_MD5_DIGEST_LEN],
                              char out_hex[K93_MD5_HEX_LEN + 1]) {
    static const char hex_chars[] = "0123456789abcdef";
    for (int i = 0; i < K93_MD5_DIGEST_LEN; i++) {
        out_hex[i * 2]     = hex_chars[(digest[i] >> 4) & 0x0fU];
        out_hex[i * 2 + 1] = hex_chars[digest[i] & 0x0fU];
    }
    out_hex[K93_MD5_HEX_LEN] = '\0';
}

void k93_md5_hex(const uint8_t *data, size_t len, char out_hex[K93_MD5_HEX_LEN + 1]) {
    k93_md5_ctx ctx;
    uint8_t digest[K93_MD5_DIGEST_LEN];
    k93_md5_init(&ctx);
    k93_md5_update(&ctx, data, len);
    k93_md5_final(&ctx, digest);
    k93_digest_to_hex(digest, out_hex);
}

int k93_partial_md5_file(const char *path, char out_hex[K93_MD5_HEX_LEN + 1]) {
    if (path == NULL || out_hex == NULL) {
        return -1;
    }

    FILE *fp = fopen(path, "rb");
    if (fp == NULL) {
        return -1;
    }

    k93_md5_ctx ctx;
    k93_md5_init(&ctx);

    uint8_t chunk[1024];
    for (int i = -1; i <= 10; i++) {
        uint64_t offset = (i < 0) ? 0ULL : (1024ULL << (2 * i));
        if (fseeko(fp, (off_t)offset, SEEK_SET) != 0) {
            break;
        }
        size_t n = fread(chunk, 1, sizeof(chunk), fp);
        if (n > 0) {
            k93_md5_update(&ctx, chunk, n);
        }
        if (ferror(fp)) {
            fclose(fp);
            return -1;
        }
        if (n == 0) {
            break;
        }
    }

    fclose(fp);

    uint8_t digest[K93_MD5_DIGEST_LEN];
    k93_md5_final(&ctx, digest);
    k93_digest_to_hex(digest, out_hex);
    return 0;
}

int k93_partial_md5_buffer(const uint8_t *data, size_t len, char out_hex[K93_MD5_HEX_LEN + 1]) {
    if ((data == NULL && len > 0) || out_hex == NULL) {
        return -1;
    }

    k93_md5_ctx ctx;
    k93_md5_init(&ctx);

    for (int i = -1; i <= 10; i++) {
        uint64_t offset = (i < 0) ? 0ULL : (1024ULL << (2 * i));
        if (offset >= (uint64_t)len) {
            break;
        }
        size_t avail = len - (size_t)offset;
        size_t n = (avail < 1024U) ? avail : 1024U;
        k93_md5_update(&ctx, data + (size_t)offset, n);
    }

    uint8_t digest[K93_MD5_DIGEST_LEN];
    k93_md5_final(&ctx, digest);
    k93_digest_to_hex(digest, out_hex);
    return 0;
}

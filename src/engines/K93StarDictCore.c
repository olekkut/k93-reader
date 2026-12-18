#include "K93StarDictCore.h"
#include "miniz.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define K93_SD_SIDECAR_VERSION    1U
#define K93_SD_SIDECAR_HEADER_LEN 24U
#define K93_SD_MAX_BLOCK_BYTES    (64U * 1024U)
#define K93_SD_MAX_ENTRY_BYTES    (2U * 1024U * 1024U)
#define K93_SD_MAX_CACHED_DZ_CH   2048U
#define K93_SD_MAX_GUNZIP_BYTES   (256ULL * 1024ULL * 1024ULL)

struct k93_stardict {
    k93_stardict_ifo_t ifo;
    char *idx_path;
    char *dict_path;
    char *syn_path;

    uint32_t idx_filesize;
    uint32_t idx_entry_count;
    uint32_t idx_stride_count;
    uint32_t *idx_strides;

    int has_syn;
    uint32_t syn_filesize;
    uint32_t syn_entry_count;
    uint32_t syn_stride_count;
    uint32_t *syn_strides;

    int is_dictzip;
    uint32_t dz_data_offset;
    uint32_t dz_ra_chunks_offset;
    uint16_t dz_chlen;
    uint16_t dz_chcnt;
    uint16_t *dz_chunk_lens;
};

/* ---------- Byte & String Helpers ---------- */

static uint16_t read_le16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint32_t read_le32(const uint8_t *p) {
    return (uint32_t)p[0] |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static uint32_t read_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) |
           ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) |
           (uint32_t)p[3];
}

static void write_le32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
    p[2] = (uint8_t)((v >> 16) & 0xFFU);
    p[3] = (uint8_t)((v >> 24) & 0xFFU);
}

static int ascii_tolower_u8(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ? (int)(c - 'A' + 'a') : (int)c;
}

static int ascii_strcasecmp(const char *s1, const char *s2) {
    const unsigned char *p1 = (const unsigned char *)s1;
    const unsigned char *p2 = (const unsigned char *)s2;
    while (*p1 && *p2) {
        int c1 = ascii_tolower_u8(*p1);
        int c2 = ascii_tolower_u8(*p2);
        if (c1 != c2) return c1 - c2;
        p1++;
        p2++;
    }
    return ascii_tolower_u8(*p1) - ascii_tolower_u8(*p2);
}

int k93_stardict_strcmp(const char *s1, const char *s2) {
    if (!s1) s1 = "";
    if (!s2) s2 = "";
    int ci = ascii_strcasecmp(s1, s2);
    if (ci != 0) return ci;
    return strcmp(s1, s2);
}

static int file_exists_and_size(const char *path, uint64_t *out_size) {
    if (!path || !path[0]) return 0;
    struct stat st;
    if (stat(path, &st) != 0) return 0;
    if (!S_ISREG(st.st_mode)) return 0;
    if (out_size) *out_size = (uint64_t)st.st_size;
    return 1;
}

/* ---------- UTF-8 Decode / Encode / Lowercase ---------- */

static size_t utf8_decode_one(const char *s, size_t len, uint32_t *out_cp) {
    if (len == 0) {
        *out_cp = 0;
        return 0;
    }
    unsigned char b0 = (unsigned char)s[0];
    if (b0 < 0x80U) {
        *out_cp = b0;
        return 1;
    }
    if ((b0 & 0xE0U) == 0xC0U && len >= 2) {
        unsigned char b1 = (unsigned char)s[1];
        if ((b1 & 0xC0U) == 0x80U) {
            *out_cp = (((uint32_t)(b0 & 0x1FU)) << 6) | (uint32_t)(b1 & 0x3FU);
            return 2;
        }
    }
    if ((b0 & 0xF0U) == 0xE0U && len >= 3) {
        unsigned char b1 = (unsigned char)s[1];
        unsigned char b2 = (unsigned char)s[2];
        if ((b1 & 0xC0U) == 0x80U && (b2 & 0xC0U) == 0x80U) {
            *out_cp = (((uint32_t)(b0 & 0x0FU)) << 12) |
                      (((uint32_t)(b1 & 0x3FU)) << 6) |
                      (uint32_t)(b2 & 0x3FU);
            return 3;
        }
    }
    if ((b0 & 0xF8U) == 0xF0U && len >= 4) {
        unsigned char b1 = (unsigned char)s[1];
        unsigned char b2 = (unsigned char)s[2];
        unsigned char b3 = (unsigned char)s[3];
        if ((b1 & 0xC0U) == 0x80U && (b2 & 0xC0U) == 0x80U && (b3 & 0xC0U) == 0x80U) {
            *out_cp = (((uint32_t)(b0 & 0x07U)) << 18) |
                      (((uint32_t)(b1 & 0x3FU)) << 12) |
                      (((uint32_t)(b2 & 0x3FU)) << 6) |
                      (uint32_t)(b3 & 0x3FU);
            return 4;
        }
    }
    *out_cp = b0;
    return 1;
}

static size_t utf8_encode_one(uint32_t cp, char *out, size_t cap) {
    if (cp < 0x80U) {
        if (cap < 1) return 0;
        out[0] = (char)cp;
        return 1;
    }
    if (cp < 0x800U) {
        if (cap < 2) return 0;
        out[0] = (char)(0xC0U | (cp >> 6));
        out[1] = (char)(0x80U | (cp & 0x3FU));
        return 2;
    }
    if (cp < 0x10000U) {
        if (cap < 3) return 0;
        out[0] = (char)(0xE0U | (cp >> 12));
        out[1] = (char)(0x80U | ((cp >> 6) & 0x3FU));
        out[2] = (char)(0x80U | (cp & 0x3FU));
        return 3;
    }
    if (cp <= 0x10FFFFU) {
        if (cap < 4) return 0;
        out[0] = (char)(0xF0U | (cp >> 18));
        out[1] = (char)(0x80U | ((cp >> 12) & 0x3FU));
        out[2] = (char)(0x80U | ((cp >> 6) & 0x3FU));
        out[3] = (char)(0x80U | (cp & 0x3FU));
        return 4;
    }
    return 0;
}

static uint32_t unicode_tolower(uint32_t cp) {
    if (cp >= 'A' && cp <= 'Z') return cp + 32U;
    /* Latin-1 Supplement uppercase (includes Polish O-acute 0x00D3) */
    if ((cp >= 0x00C0U && cp <= 0x00D6U) || (cp >= 0x00D8U && cp <= 0x00DEU)) {
        return cp + 32U;
    }
    /* Polish & Central European Latin Extended-A uppercase pairs */
    switch (cp) {
        case 0x0104U: return 0x0105U; /* A-ogonek */
        case 0x0106U: return 0x0107U; /* C-acute */
        case 0x0118U: return 0x0119U; /* E-ogonek */
        case 0x0141U: return 0x0142U; /* L-stroke */
        case 0x0143U: return 0x0144U; /* N-acute */
        case 0x015AU: return 0x015BU; /* S-acute */
        case 0x0179U: return 0x017AU; /* Z-acute */
        case 0x017BU: return 0x017CU; /* Z-dot */
        default: break;
    }
    /* Cyrillic basic uppercase A..Ya */
    if (cp >= 0x0410U && cp <= 0x042FU) return cp + 0x20U;
    /* Cyrillic extended uppercase (Yo 0x0401, Ie/I/Yi etc.) */
    if (cp >= 0x0400U && cp <= 0x040FU) return cp + 0x50U;
    return cp;
}

static size_t utf8_tolower(const char *src, char *dst, size_t dst_cap) {
    if (!src || !dst || dst_cap == 0) return 0;
    size_t slen = strlen(src);
    size_t i = 0;
    size_t o = 0;
    while (i < slen && o + 1U < dst_cap) {
        uint32_t cp = 0;
        size_t step = utf8_decode_one(src + i, slen - i, &cp);
        if (step == 0) break;
        i += step;
        uint32_t lcp = unicode_tolower(cp);
        size_t written = utf8_encode_one(lcp, dst + o, dst_cap - 1U - o);
        if (written == 0) break;
        o += written;
    }
    dst[o] = '\0';
    return o;
}

static size_t utf8_char_count(const char *s) {
    size_t len = strlen(s);
    size_t i = 0;
    size_t count = 0;
    while (i < len) {
        uint32_t cp = 0;
        size_t step = utf8_decode_one(s + i, len - i, &cp);
        if (step == 0) break;
        i += step;
        count++;
    }
    return count;
}

static size_t utf8_common_prefix_ci(const char *a, const char *b) {
    size_t alen = strlen(a);
    size_t blen = strlen(b);
    size_t ia = 0, ib = 0, common = 0;
    while (ia < alen && ib < blen) {
        uint32_t cpa = 0, cpb = 0;
        size_t sa = utf8_decode_one(a + ia, alen - ia, &cpa);
        size_t sb = utf8_decode_one(b + ib, blen - ib, &cpb);
        if (sa == 0 || sb == 0) break;
        if (unicode_tolower(cpa) != unicode_tolower(cpb)) break;
        ia += sa;
        ib += sb;
        common++;
    }
    return common;
}

/* ---------- .ifo Parser & Validator ---------- */

static int parse_u64_strict(const char *s, uint64_t *out_val) {
    if (!s || !s[0]) return 0;
    uint64_t v = 0;
    for (const char *p = s; *p; p++) {
        if (*p < '0' || *p > '9') return 0;
        uint64_t digit = (uint64_t)(*p - '0');
        if (v > (UINT64_MAX - digit) / 10ULL) return 0;
        v = v * 10ULL + digit;
    }
    *out_val = v;
    return 1;
}

k93_sd_error_t k93_stardict_parse_ifo_buffer(const char *buf,
                                             size_t len,
                                             k93_stardict_ifo_t *out_ifo) {
    if (!buf || len == 0 || !out_ifo) return K93_SD_ERR_INVALID_ARG;
    memset(out_ifo, 0, sizeof(*out_ifo));
    out_ifo->idxoffsetbits = 32U;

    size_t pos = 0;
    /* Optional UTF-8 BOM */
    if (len >= 3 &&
        (unsigned char)buf[0] == 0xEFU &&
        (unsigned char)buf[1] == 0xBBU &&
        (unsigned char)buf[2] == 0xBFU) {
        pos = 3;
    }

    /* Line 1 MUST be "StarDict's dict ifo file" */
    size_t line_start = pos;
    while (pos < len && buf[pos] != '\n') pos++;
    size_t line_end = pos;
    if (line_end > line_start && buf[line_end - 1] == '\r') line_end--;
    if (pos < len && buf[pos] == '\n') pos++;

    const char *magic = "StarDict's dict ifo file";
    size_t magic_len = strlen(magic);
    if ((line_end - line_start) != magic_len ||
        memcmp(buf + line_start, magic, magic_len) != 0) {
        return K93_SD_ERR_INVALID_IFO;
    }

    int has_version = 0;
    int has_bookname = 0;
    int has_wordcount = 0;
    int has_idxfilesize = 0;

    while (pos < len) {
        size_t ls = pos;
        while (pos < len && buf[pos] != '\n') pos++;
        size_t le = pos;
        if (le > ls && buf[le - 1] == '\r') le--;
        if (pos < len && buf[pos] == '\n') pos++;

        if (le == ls) continue;

        /* Find '=' separator */
        const char *line = buf + ls;
        size_t llen = le - ls;
        const char *eq = (const char *)memchr(line, '=', llen);
        if (!eq) continue;

        size_t klen = (size_t)(eq - line);
        const char *val = eq + 1;
        size_t vlen = llen - klen - 1U;

        char vbuf[512];
        if (vlen >= sizeof(vbuf)) vlen = sizeof(vbuf) - 1U;
        memcpy(vbuf, val, vlen);
        vbuf[vlen] = '\0';

        if (klen == 7 && memcmp(line, "version", 7) == 0) {
            if (strcmp(vbuf, "2.4.2") != 0 && strcmp(vbuf, "3.0.0") != 0) {
                return K93_SD_ERR_UNSUPPORTED_VERSION;
            }
            strncpy(out_ifo->version, vbuf, sizeof(out_ifo->version) - 1U);
            out_ifo->version[sizeof(out_ifo->version) - 1U] = '\0';
            has_version = 1;
        } else if (klen == 8 && memcmp(line, "bookname", 8) == 0) {
            if (vlen == 0) return K93_SD_ERR_INVALID_IFO;
            size_t copy_n = vlen < (K93_STARDICT_MAX_BOOKNAME - 1U) ? vlen : (K93_STARDICT_MAX_BOOKNAME - 1U);
            memcpy(out_ifo->bookname, vbuf, copy_n);
            out_ifo->bookname[copy_n] = '\0';
            has_bookname = 1;
        } else if (klen == 9 && memcmp(line, "wordcount", 9) == 0) {
            uint64_t wc = 0;
            if (!parse_u64_strict(vbuf, &wc) || wc == 0 || wc > 50000000ULL) {
                return K93_SD_ERR_INVALID_IFO;
            }
            out_ifo->wordcount = (uint32_t)wc;
            has_wordcount = 1;
        } else if (klen == 11 && memcmp(line, "idxfilesize", 11) == 0) {
            uint64_t sz = 0;
            if (!parse_u64_strict(vbuf, &sz) || sz == 0 || sz > 0x7FFFFFFFULL) {
                return K93_SD_ERR_64BIT_UNSUPPORTED;
            }
            out_ifo->idxfilesize = (uint32_t)sz;
            has_idxfilesize = 1;
        } else if (klen == 12 && memcmp(line, "synwordcount", 12) == 0) {
            uint64_t swc = 0;
            if (!parse_u64_strict(vbuf, &swc) || swc > 50000000ULL) {
                return K93_SD_ERR_INVALID_IFO;
            }
            out_ifo->synwordcount = (uint32_t)swc;
        } else if (klen == 16 && memcmp(line, "sametypesequence", 16) == 0) {
            size_t copy_n = vlen < (K93_STARDICT_MAX_SEQ - 1U) ? vlen : (K93_STARDICT_MAX_SEQ - 1U);
            memcpy(out_ifo->sametypesequence, vbuf, copy_n);
            out_ifo->sametypesequence[copy_n] = '\0';
        } else if (klen == 13 && memcmp(line, "idxoffsetbits", 13) == 0) {
            uint64_t bits = 0;
            if (!parse_u64_strict(vbuf, &bits)) return K93_SD_ERR_INVALID_IFO;
            if (bits == 64ULL) {
                /* Reject 64-bit offsets exceeding 32-bit armv7 limits cleanly */
                return K93_SD_ERR_64BIT_UNSUPPORTED;
            }
            if (bits != 32ULL) return K93_SD_ERR_INVALID_IFO;
            out_ifo->idxoffsetbits = 32U;
        }
    }

    if (!has_version || !has_bookname || !has_wordcount || !has_idxfilesize) {
        return K93_SD_ERR_INVALID_IFO;
    }
    return K93_SD_OK;
}

k93_sd_error_t k93_stardict_parse_ifo(const char *ifo_path,
                                      k93_stardict_ifo_t *out_ifo) {
    if (!ifo_path || !out_ifo) return K93_SD_ERR_INVALID_ARG;
    FILE *fp = fopen(ifo_path, "rb");
    if (!fp) return K93_SD_ERR_IO;

    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return K93_SD_ERR_IO;
    }
    long fsz = ftell(fp);
    if (fsz <= 0 || fsz > 65536L) {
        fclose(fp);
        return K93_SD_ERR_INVALID_IFO;
    }
    if (fseek(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return K93_SD_ERR_IO;
    }

    char *buf = (char *)malloc((size_t)fsz + 1U);
    if (!buf) {
        fclose(fp);
        return K93_SD_ERR_OOM;
    }
    size_t nread = fread(buf, 1, (size_t)fsz, fp);
    fclose(fp);
    if (nread != (size_t)fsz) {
        free(buf);
        return K93_SD_ERR_IO;
    }
    buf[fsz] = '\0';

    k93_sd_error_t rc = k93_stardict_parse_ifo_buffer(buf, (size_t)fsz, out_ifo);
    free(buf);
    return rc;
}

/* ---------- Streaming Gzip Unpack (.idx.gz -> .idx) via miniz ---------- */

static int skip_gzip_header(FILE *fp) {
    uint8_t hdr[10];
    if (fread(hdr, 1, 10, fp) != 10) return 0;
    if (hdr[0] != 0x1FU || hdr[1] != 0x8BU || hdr[2] != 8U) return 0;
    uint8_t flg = hdr[3];
    if (flg & 0xE0U) return 0; /* reserved bits */

    if (flg & 0x04U) { /* FEXTRA */
        uint8_t xl[2];
        if (fread(xl, 1, 2, fp) != 2) return 0;
        uint16_t xlen = read_le16(xl);
        if (fseek(fp, (long)xlen, SEEK_CUR) != 0) return 0;
    }
    if (flg & 0x08U) { /* FNAME */
        int ch;
        do {
            ch = fgetc(fp);
            if (ch == EOF) return 0;
        } while (ch != 0);
    }
    if (flg & 0x10U) { /* FCOMMENT */
        int ch;
        do {
            ch = fgetc(fp);
            if (ch == EOF) return 0;
        } while (ch != 0);
    }
    if (flg & 0x02U) { /* FHCRC */
        if (fseek(fp, 2, SEEK_CUR) != 0) return 0;
    }
    return 1;
}

k93_sd_error_t k93_stardict_gunzip_file(const char *gz_path,
                                        const char *out_path) {
    if (!gz_path || !out_path) return K93_SD_ERR_INVALID_ARG;

    FILE *fin = fopen(gz_path, "rb");
    if (!fin) return K93_SD_ERR_IO;

    if (!skip_gzip_header(fin)) {
        fclose(fin);
        return K93_SD_ERR_DECOMPRESS;
    }

    size_t out_path_len = strlen(out_path);
    char *tmp_path = (char *)malloc(out_path_len + 8U);
    if (!tmp_path) {
        fclose(fin);
        return K93_SD_ERR_OOM;
    }
    memcpy(tmp_path, out_path, out_path_len);
    memcpy(tmp_path + out_path_len, ".tmp", 5U);

    FILE *fout = fopen(tmp_path, "wb");
    if (!fout) {
        free(tmp_path);
        fclose(fin);
        return K93_SD_ERR_IO;
    }

    tinfl_decompressor *decomp = (tinfl_decompressor *)malloc(sizeof(tinfl_decompressor));
    uint8_t *in_buf = (uint8_t *)malloc(16384U);
    uint8_t *dict_buf = (uint8_t *)malloc(TINFL_LZ_DICT_SIZE);
    if (!decomp || !in_buf || !dict_buf) {
        free(decomp);
        free(in_buf);
        free(dict_buf);
        fclose(fout);
        remove(tmp_path);
        free(tmp_path);
        fclose(fin);
        return K93_SD_ERR_OOM;
    }

    tinfl_init(decomp);
    memset(dict_buf, 0, TINFL_LZ_DICT_SIZE);

    size_t in_pos = 0;
    size_t in_len = 0;
    size_t out_pos = 0;
    int eof_reached = 0;
    mz_ulong crc = MZ_CRC32_INIT;
    uint64_t total_out = 0;
    k93_sd_error_t rc = K93_SD_OK;

    for (;;) {
        if (in_pos == in_len && !eof_reached) {
            in_len = fread(in_buf, 1, 16384U, fin);
            in_pos = 0;
            if (ferror(fin)) {
                rc = K93_SD_ERR_IO;
                break;
            }
            if (in_len < 16384U) {
                eof_reached = 1;
            }
        }

        size_t in_bytes = in_len - in_pos;
        size_t out_bytes = TINFL_LZ_DICT_SIZE - out_pos;
        mz_uint32 flags = eof_reached ? 0U : TINFL_FLAG_HAS_MORE_INPUT;

        tinfl_status st = tinfl_decompress(decomp,
                                           in_buf + in_pos,
                                           &in_bytes,
                                           dict_buf,
                                           dict_buf + out_pos,
                                           &out_bytes,
                                           flags);
        in_pos += in_bytes;

        if (out_bytes > 0) {
            if (total_out > K93_SD_MAX_GUNZIP_BYTES - (uint64_t)out_bytes) {
                rc = K93_SD_ERR_DECOMPRESS;
                break;
            }
            if (fwrite(dict_buf + out_pos, 1, out_bytes, fout) != out_bytes) {
                rc = K93_SD_ERR_IO;
                break;
            }
            crc = mz_crc32(crc, dict_buf + out_pos, out_bytes);
            total_out += out_bytes;
            out_pos = (out_pos + out_bytes) & (TINFL_LZ_DICT_SIZE - 1U);
        }

        if (st == TINFL_STATUS_DONE) {
            /* Verify 8-byte gzip trailer (CRC32 + ISIZE) */
            uint8_t trailer[8];
            size_t t_have = 0;
            while (t_have < 8U && in_pos < in_len) {
                trailer[t_have++] = in_buf[in_pos++];
            }
            if (t_have < 8U) {
                t_have += fread(trailer + t_have, 1, 8U - t_have, fin);
            }
            if (t_have != 8U) {
                rc = K93_SD_ERR_DECOMPRESS;
            } else {
                uint32_t exp_crc = read_le32(trailer);
                uint32_t exp_isize = read_le32(trailer + 4);
                if (exp_crc != (uint32_t)crc || exp_isize != (uint32_t)(total_out & 0xFFFFFFFFULL)) {
                    rc = K93_SD_ERR_DECOMPRESS;
                }
            }
            break;
        }
        if (st < 0) {
            rc = K93_SD_ERR_DECOMPRESS;
            break;
        }
    }

    free(decomp);
    free(in_buf);
    free(dict_buf);
    fclose(fin);

    if (rc == K93_SD_OK) {
        if (fflush(fout) != 0 || fclose(fout) != 0) {
            remove(tmp_path);
            free(tmp_path);
            return K93_SD_ERR_IO;
        }
        if (rename(tmp_path, out_path) != 0) {
            remove(tmp_path);
            free(tmp_path);
            return K93_SD_ERR_IO;
        }
    } else {
        fclose(fout);
        remove(tmp_path);
    }

    free(tmp_path);
    return rc;
}

/* ---------- Stride-64 Sidecar Builder & Loader (.k93idx / .k93syn) ---------- */

static k93_sd_error_t build_sidecar_common(const char *src_path,
                                           const char *sidecar_path,
                                           const char magic[4],
                                           uint32_t trailing_bytes,
                                           uint32_t expected_count) {
    if (!src_path || !sidecar_path) return K93_SD_ERR_INVALID_ARG;

    uint64_t fsz64 = 0;
    if (!file_exists_and_size(src_path, &fsz64) || fsz64 == 0 || fsz64 > 0x7FFFFFFFULL) {
        return K93_SD_ERR_INVALID_IDX;
    }
    uint32_t src_size = (uint32_t)fsz64;

    FILE *fin = fopen(src_path, "rb");
    if (!fin) return K93_SD_ERR_IO;

    size_t sp_len = strlen(sidecar_path);
    char *tmp_path = (char *)malloc(sp_len + 8U);
    if (!tmp_path) {
        fclose(fin);
        return K93_SD_ERR_OOM;
    }
    memcpy(tmp_path, sidecar_path, sp_len);
    memcpy(tmp_path + sp_len, ".tmp", 5U);

    FILE *fout = fopen(tmp_path, "wb");
    if (!fout) {
        free(tmp_path);
        fclose(fin);
        return K93_SD_ERR_IO;
    }

    uint8_t header[K93_SD_SIDECAR_HEADER_LEN];
    memset(header, 0, sizeof(header));
    if (fwrite(header, 1, sizeof(header), fout) != sizeof(header)) {
        fclose(fout);
        remove(tmp_path);
        free(tmp_path);
        fclose(fin);
        return K93_SD_ERR_IO;
    }

    uint8_t *rbuf = (uint8_t *)malloc(16384U);
    if (!rbuf) {
        fclose(fout);
        remove(tmp_path);
        free(tmp_path);
        fclose(fin);
        return K93_SD_ERR_OOM;
    }

    size_t rpos = 0;
    size_t rlen = 0;
    uint32_t file_pos = 0;
    uint32_t entry_count = 0;
    uint32_t stride_count = 0;
    int state = 0; /* 0 = reading word bytes, 1 = skipping trailing bytes */
    uint32_t word_len = 0;
    uint32_t skip_rem = 0;
    k93_sd_error_t rc = K93_SD_OK;

    while (file_pos < src_size) {
        if (rpos == rlen) {
            rlen = fread(rbuf, 1, 16384U, fin);
            rpos = 0;
            if (rlen == 0) {
                rc = K93_SD_ERR_INVALID_IDX;
                break;
            }
        }

        if (state == 0) {
            if (word_len == 0) {
                if ((entry_count % K93_STARDICT_STRIDE) == 0U) {
                    uint8_t off_le[4];
                    write_le32(off_le, file_pos);
                    if (fwrite(off_le, 1, 4, fout) != 4) {
                        rc = K93_SD_ERR_IO;
                        break;
                    }
                    stride_count++;
                }
            }
            uint8_t b = rbuf[rpos++];
            file_pos++;
            if (b == 0U) {
                state = 1;
                skip_rem = trailing_bytes;
                word_len = 0;
            } else {
                word_len++;
                if (word_len > 1024U) {
                    rc = K93_SD_ERR_INVALID_IDX;
                    break;
                }
            }
        } else {
            size_t avail = rlen - rpos;
            size_t take = (avail < (size_t)skip_rem) ? avail : (size_t)skip_rem;
            rpos += take;
            file_pos += (uint32_t)take;
            skip_rem -= (uint32_t)take;
            if (skip_rem == 0U) {
                entry_count++;
                state = 0;
            }
        }
    }

    free(rbuf);
    fclose(fin);

    if (rc == K93_SD_OK) {
        if (state != 0 || word_len != 0 || entry_count == 0) {
            rc = K93_SD_ERR_INVALID_IDX;
        } else if (expected_count > 0 && entry_count != expected_count) {
            rc = K93_SD_ERR_INVALID_IDX;
        }
    }

    if (rc == K93_SD_OK) {
        memcpy(header, magic, 4);
        write_le32(header + 4, K93_SD_SIDECAR_VERSION);
        write_le32(header + 8, K93_STARDICT_STRIDE);
        write_le32(header + 12, src_size);
        write_le32(header + 16, entry_count);
        write_le32(header + 20, stride_count);
        if (fseek(fout, 0, SEEK_SET) != 0 ||
            fwrite(header, 1, sizeof(header), fout) != sizeof(header) ||
            fflush(fout) != 0 ||
            fclose(fout) != 0) {
            remove(tmp_path);
            free(tmp_path);
            return K93_SD_ERR_IO;
        }
        if (rename(tmp_path, sidecar_path) != 0) {
            remove(tmp_path);
            free(tmp_path);
            return K93_SD_ERR_IO;
        }
    } else {
        fclose(fout);
        remove(tmp_path);
    }

    free(tmp_path);
    return rc;
}

k93_sd_error_t k93_stardict_build_idx_sidecar(const char *idx_path,
                                              const char *sidecar_path,
                                              uint32_t expected_wordcount) {
    return build_sidecar_common(idx_path, sidecar_path, "K93I", 8U, expected_wordcount);
}

k93_sd_error_t k93_stardict_build_syn_sidecar(const char *syn_path,
                                              const char *sidecar_path,
                                              uint32_t expected_synwordcount) {
    return build_sidecar_common(syn_path, sidecar_path, "K93S", 4U, expected_synwordcount);
}

static k93_sd_error_t load_sidecar_common(const char *sidecar_path,
                                          const char magic[4],
                                          uint32_t expected_src_size,
                                          uint32_t *out_entry_count,
                                          uint32_t *out_stride_count,
                                          uint32_t **out_strides) {
    uint64_t fsz64 = 0;
    if (!file_exists_and_size(sidecar_path, &fsz64) || fsz64 < K93_SD_SIDECAR_HEADER_LEN) {
        return K93_SD_ERR_IO;
    }

    FILE *fp = fopen(sidecar_path, "rb");
    if (!fp) return K93_SD_ERR_IO;

    uint8_t header[K93_SD_SIDECAR_HEADER_LEN];
    if (fread(header, 1, sizeof(header), fp) != sizeof(header)) {
        fclose(fp);
        return K93_SD_ERR_IO;
    }

    uint32_t ver = read_le32(header + 4);
    uint32_t stride = read_le32(header + 8);
    uint32_t src_size = read_le32(header + 12);
    uint32_t entry_count = read_le32(header + 16);
    uint32_t stride_count = read_le32(header + 20);

    uint32_t expected_sc = (entry_count > 0U)
        ? (((entry_count - 1U) / K93_STARDICT_STRIDE) + 1U)
        : 0U;
    if (memcmp(header, magic, 4) != 0 ||
        ver != K93_SD_SIDECAR_VERSION ||
        stride != K93_STARDICT_STRIDE ||
        src_size != expected_src_size ||
        entry_count == 0 ||
        stride_count != expected_sc ||
        fsz64 != (uint64_t)K93_SD_SIDECAR_HEADER_LEN + (uint64_t)stride_count * 4ULL) {
        fclose(fp);
        return K93_SD_ERR_INVALID_IDX;
    }

    uint32_t *table = (uint32_t *)malloc((size_t)stride_count * sizeof(uint32_t));
    if (!table) {
        fclose(fp);
        return K93_SD_ERR_OOM;
    }

    uint8_t raw[1024];
    uint32_t loaded = 0;
    while (loaded < stride_count) {
        uint32_t chunk = stride_count - loaded;
        if (chunk > 256U) chunk = 256U;
        if (fread(raw, 4, chunk, fp) != chunk) {
            free(table);
            fclose(fp);
            return K93_SD_ERR_IO;
        }
        for (uint32_t i = 0; i < chunk; i++) {
            uint32_t off = read_le32(raw + i * 4U);
            if (off >= src_size) {
                free(table);
                fclose(fp);
                return K93_SD_ERR_INVALID_IDX;
            }
            table[loaded + i] = off;
        }
        loaded += chunk;
    }

    fclose(fp);
    *out_entry_count = entry_count;
    *out_stride_count = stride_count;
    *out_strides = table;
    return K93_SD_OK;
}

/* ---------- RFC 1952 DictZip (.dict.dz) Header Parser ---------- */

static k93_sd_error_t parse_dictzip_header(k93_stardict_t *dict, const char *dz_path) {
    FILE *fp = fopen(dz_path, "rb");
    if (!fp) return K93_SD_ERR_IO;

    uint8_t hdr[10];
    if (fread(hdr, 1, 10, fp) != 10) {
        fclose(fp);
        return K93_SD_ERR_INVALID_DICTZIP;
    }
    if (hdr[0] != 0x1FU || hdr[1] != 0x8BU || hdr[2] != 8U) {
        fclose(fp);
        return K93_SD_ERR_INVALID_DICTZIP;
    }
    uint8_t flg = hdr[3];
    if ((flg & 0x04U) == 0U) {
        /* FEXTRA is required for RFC 1952 DictZip RA chunk table */
        fclose(fp);
        return K93_SD_ERR_INVALID_DICTZIP;
    }

    uint8_t xlen_raw[2];
    if (fread(xlen_raw, 1, 2, fp) != 2) {
        fclose(fp);
        return K93_SD_ERR_INVALID_DICTZIP;
    }
    uint16_t xlen = read_le16(xlen_raw);
    long extra_start = ftell(fp);
    if (extra_start < 0) {
        fclose(fp);
        return K93_SD_ERR_IO;
    }
    long extra_end = extra_start + (long)xlen;

    int found_ra = 0;
    while (ftell(fp) + 4L <= extra_end) {
        uint8_t sf[4];
        if (fread(sf, 1, 4, fp) != 4) {
            fclose(fp);
            return K93_SD_ERR_INVALID_DICTZIP;
        }
        uint16_t slen = read_le16(sf + 2);
        long sf_data_start = ftell(fp);
        if (sf_data_start < 0 || sf_data_start + (long)slen > extra_end) {
            fclose(fp);
            return K93_SD_ERR_INVALID_DICTZIP;
        }

        if (sf[0] == 'R' && sf[1] == 'A') {
            if (found_ra) {
                fclose(fp);
                return K93_SD_ERR_INVALID_DICTZIP;
            }
            if (slen < 6U) {
                fclose(fp);
                return K93_SD_ERR_INVALID_DICTZIP;
            }
            uint8_t ra[6];
            if (fread(ra, 1, 6, fp) != 6) {
                fclose(fp);
                return K93_SD_ERR_INVALID_DICTZIP;
            }
            uint16_t ver = read_le16(ra);
            uint16_t chlen = read_le16(ra + 2);
            uint16_t chcnt = read_le16(ra + 4);
            if (ver != 1U || chlen == 0U || chcnt == 0U ||
                (uint32_t)slen < 6U + 2U * (uint32_t)chcnt) {
                fclose(fp);
                return K93_SD_ERR_INVALID_DICTZIP;
            }
            long chunks_pos = ftell(fp);
            if (chunks_pos < 0) {
                fclose(fp);
                return K93_SD_ERR_IO;
            }
            dict->dz_chlen = chlen;
            dict->dz_chcnt = chcnt;
            dict->dz_ra_chunks_offset = (uint32_t)chunks_pos;

            /* Cache chunk lengths in RAM only if compact and within 40 KB total resident budget */
            size_t current_res = k93_stardict_resident_bytes(dict);
            size_t table_bytes = (size_t)chcnt * sizeof(uint16_t);
            if (chcnt <= K93_SD_MAX_CACHED_DZ_CH &&
                current_res + table_bytes < (38U * 1024U)) {
                uint16_t *lens = (uint16_t *)malloc(table_bytes);
                if (lens) {
                    uint8_t raw[512];
                    uint16_t loaded = 0;
                    int ok = 1;
                    while (loaded < chcnt) {
                        uint16_t n = chcnt - loaded;
                        if (n > 256U) n = 256U;
                        if (fread(raw, 2, n, fp) != n) {
                            ok = 0;
                            break;
                        }
                        for (uint16_t i = 0; i < n; i++) {
                            lens[loaded + i] = read_le16(raw + (size_t)i * 2U);
                        }
                        loaded = (uint16_t)(loaded + n);
                    }
                    if (ok) {
                        dict->dz_chunk_lens = lens;
                    } else {
                        free(lens);
                        fclose(fp);
                        return K93_SD_ERR_INVALID_DICTZIP;
                    }
                }
            }
            found_ra = 1;
        }

        if (fseek(fp, sf_data_start + (long)slen, SEEK_SET) != 0) {
            fclose(fp);
            return K93_SD_ERR_IO;
        }
    }

    if (!found_ra) {
        fclose(fp);
        return K93_SD_ERR_INVALID_DICTZIP;
    }

    if (fseek(fp, extra_end, SEEK_SET) != 0) {
        fclose(fp);
        return K93_SD_ERR_IO;
    }

    if (flg & 0x08U) { /* FNAME */
        int ch;
        do {
            ch = fgetc(fp);
            if (ch == EOF) {
                fclose(fp);
                return K93_SD_ERR_INVALID_DICTZIP;
            }
        } while (ch != 0);
    }
    if (flg & 0x10U) { /* FCOMMENT */
        int ch;
        do {
            ch = fgetc(fp);
            if (ch == EOF) {
                fclose(fp);
                return K93_SD_ERR_INVALID_DICTZIP;
            }
        } while (ch != 0);
    }
    if (flg & 0x02U) { /* FHCRC */
        if (fseek(fp, 2, SEEK_CUR) != 0) {
            fclose(fp);
            return K93_SD_ERR_INVALID_DICTZIP;
        }
    }

    long data_off = ftell(fp);
    fclose(fp);
    if (data_off < 0) return K93_SD_ERR_IO;
    dict->dz_data_offset = (uint32_t)data_off;
    dict->is_dictzip = 1;
    return K93_SD_OK;
}

/* ---------- Open / Close / Accessors ---------- */

static char *replace_ext(const char *ifo_path, const char *new_ext) {
    size_t len = strlen(ifo_path);
    size_t stem_len = len;
    if (len >= 4 && ascii_strcasecmp(ifo_path + len - 4U, ".ifo") == 0) {
        stem_len = len - 4U;
    }
    size_t ext_len = strlen(new_ext);
    char *out = (char *)malloc(stem_len + ext_len + 1U);
    if (!out) return NULL;
    memcpy(out, ifo_path, stem_len);
    memcpy(out + stem_len, new_ext, ext_len + 1U);
    return out;
}

k93_sd_error_t k93_stardict_open(const char *ifo_path,
                                 k93_stardict_t **out_dict) {
    if (!ifo_path || !out_dict) return K93_SD_ERR_INVALID_ARG;
    *out_dict = NULL;

    k93_stardict_t *dict = (k93_stardict_t *)calloc(1, sizeof(k93_stardict_t));
    if (!dict) return K93_SD_ERR_OOM;

    k93_sd_error_t rc = k93_stardict_parse_ifo(ifo_path, &dict->ifo);
    if (rc != K93_SD_OK) {
        k93_stardict_close(dict);
        return rc;
    }

    char *idx_path = replace_ext(ifo_path, ".idx");
    char *idx_gz_path = replace_ext(ifo_path, ".idx.gz");
    char *k93idx_path = replace_ext(ifo_path, ".k93idx");
    char *dict_path = replace_ext(ifo_path, ".dict");
    char *dict_dz_path = replace_ext(ifo_path, ".dict.dz");
    char *syn_path = replace_ext(ifo_path, ".syn");
    char *k93syn_path = replace_ext(ifo_path, ".k93syn");

    if (!idx_path || !idx_gz_path || !k93idx_path ||
        !dict_path || !dict_dz_path || !syn_path || !k93syn_path) {
        free(idx_path); free(idx_gz_path); free(k93idx_path);
        free(dict_path); free(dict_dz_path); free(syn_path); free(k93syn_path);
        k93_stardict_close(dict);
        return K93_SD_ERR_OOM;
    }

    /* 1. Ensure flat .idx exists (one-time unpack from .idx.gz if needed) */
    uint64_t idx_sz = 0;
    if (!file_exists_and_size(idx_path, &idx_sz)) {
        if (file_exists_and_size(idx_gz_path, NULL)) {
            rc = k93_stardict_gunzip_file(idx_gz_path, idx_path);
            if (rc != K93_SD_OK) {
                goto fail;
            }
            if (!file_exists_and_size(idx_path, &idx_sz)) {
                rc = K93_SD_ERR_IO;
                goto fail;
            }
        } else {
            rc = K93_SD_ERR_IO;
            goto fail;
        }
    }
    if (idx_sz == 0 || idx_sz > 0x7FFFFFFFULL) {
        rc = K93_SD_ERR_INVALID_IDX;
        goto fail;
    }
    dict->idx_filesize = (uint32_t)idx_sz;
    dict->idx_path = idx_path;
    idx_path = NULL;

    /* 2. Load or build Stride-64 .k93idx sidecar */
    rc = load_sidecar_common(k93idx_path, "K93I", dict->idx_filesize,
                             &dict->idx_entry_count, &dict->idx_stride_count, &dict->idx_strides);
    if (rc != K93_SD_OK) {
        rc = k93_stardict_build_idx_sidecar(dict->idx_path, k93idx_path, dict->ifo.wordcount);
        if (rc != K93_SD_OK) goto fail;
        rc = load_sidecar_common(k93idx_path, "K93I", dict->idx_filesize,
                                 &dict->idx_entry_count, &dict->idx_stride_count, &dict->idx_strides);
        if (rc != K93_SD_OK) goto fail;
    }

    /* 3. Optional .syn + .k93syn sidecar */
    uint64_t syn_sz = 0;
    if (file_exists_and_size(syn_path, &syn_sz) && syn_sz > 0 && syn_sz <= 0x7FFFFFFFULL) {
        dict->syn_filesize = (uint32_t)syn_sz;
        k93_sd_error_t syn_rc = load_sidecar_common(k93syn_path, "K93S", dict->syn_filesize,
                                                    &dict->syn_entry_count, &dict->syn_stride_count,
                                                    &dict->syn_strides);
        if (syn_rc != K93_SD_OK) {
            syn_rc = k93_stardict_build_syn_sidecar(syn_path, k93syn_path, dict->ifo.synwordcount);
            if (syn_rc == K93_SD_OK) {
                syn_rc = load_sidecar_common(k93syn_path, "K93S", dict->syn_filesize,
                                             &dict->syn_entry_count, &dict->syn_stride_count,
                                             &dict->syn_strides);
            }
        }
        if (syn_rc == K93_SD_OK) {
            dict->has_syn = 1;
            dict->syn_path = syn_path;
            syn_path = NULL;
        }
    }

    /* 4. Locate .dict.dz (preferred if present) or uncompressed .dict */
    if (file_exists_and_size(dict_dz_path, NULL)) {
        rc = parse_dictzip_header(dict, dict_dz_path);
        if (rc != K93_SD_OK) goto fail;
        dict->dict_path = dict_dz_path;
        dict_dz_path = NULL;
    } else if (file_exists_and_size(dict_path, NULL)) {
        dict->is_dictzip = 0;
        dict->dict_path = dict_path;
        dict_path = NULL;
    } else {
        rc = K93_SD_ERR_IO;
        goto fail;
    }

    free(idx_path); free(idx_gz_path); free(k93idx_path);
    free(dict_path); free(dict_dz_path); free(syn_path); free(k93syn_path);
    *out_dict = dict;
    return K93_SD_OK;

fail:
    free(idx_path); free(idx_gz_path); free(k93idx_path);
    free(dict_path); free(dict_dz_path); free(syn_path); free(k93syn_path);
    k93_stardict_close(dict);
    return rc;
}

void k93_stardict_close(k93_stardict_t *dict) {
    if (!dict) return;
    free(dict->idx_path);
    free(dict->dict_path);
    free(dict->syn_path);
    free(dict->idx_strides);
    free(dict->syn_strides);
    free(dict->dz_chunk_lens);
    free(dict);
}

const k93_stardict_ifo_t *k93_stardict_get_ifo(const k93_stardict_t *dict) {
    return dict ? &dict->ifo : NULL;
}

int k93_stardict_is_dictzip(const k93_stardict_t *dict) {
    return dict ? dict->is_dictzip : 0;
}

int k93_stardict_has_syn(const k93_stardict_t *dict) {
    return dict ? dict->has_syn : 0;
}

size_t k93_stardict_resident_bytes(const k93_stardict_t *dict) {
    if (!dict) return 0;
    size_t total = sizeof(*dict);
    if (dict->idx_path) total += strlen(dict->idx_path) + 1U;
    if (dict->dict_path) total += strlen(dict->dict_path) + 1U;
    if (dict->syn_path) total += strlen(dict->syn_path) + 1U;
    if (dict->idx_strides) total += (size_t)dict->idx_stride_count * sizeof(uint32_t);
    if (dict->syn_strides) total += (size_t)dict->syn_stride_count * sizeof(uint32_t);
    if (dict->dz_chunk_lens) total += (size_t)dict->dz_chcnt * sizeof(uint16_t);
    return total;
}

/* ---------- Disk-Backed Binary Search (.idx & .syn) ---------- */

static int read_word_at_offset(FILE *fp, uint32_t offset, char *out, size_t cap) {
    if (!out || cap == 0) return 0;
    if ((uint64_t)offset > (uint64_t)LONG_MAX) return 0;
    if (fseek(fp, (long)offset, SEEK_SET) != 0) return 0;
    size_t n = 0;
    int ch;
    while ((ch = fgetc(fp)) != EOF && ch != 0) {
        if (n + 1U < cap) {
            out[n++] = (char)ch;
        }
    }
    out[n] = '\0';
    return (ch == 0) ? 1 : 0;
}

static uint32_t binary_search_stride_block(FILE *fp,
                                           const uint32_t *strides,
                                           uint32_t stride_count,
                                           const char *target) {
    if (stride_count <= 1U) return 0U;
    uint32_t lo = 0U;
    uint32_t hi = stride_count;
    char wbuf[K93_STARDICT_MAX_WORD];

    while (lo < hi) {
        uint32_t mid = lo + (hi - lo) / 2U;
        if (!read_word_at_offset(fp, strides[mid], wbuf, sizeof(wbuf))) {
            hi = mid;
            continue;
        }
        if (k93_stardict_strcmp(wbuf, target) <= 0) {
            lo = mid + 1U;
        } else {
            hi = mid;
        }
    }
    return (lo > 0U) ? (lo - 1U) : 0U;
}

typedef struct {
    int found_exact;
    int found_ci;
    int found_prefix;
    uint32_t exact_offset;
    uint32_t exact_size;
    char exact_word[K93_STARDICT_MAX_WORD];

    uint32_t ci_offset;
    uint32_t ci_size;
    char ci_word[K93_STARDICT_MAX_WORD];

    uint32_t prefix_offset;
    uint32_t prefix_size;
    size_t prefix_len;
    size_t prefix_len_diff;
    char prefix_word[K93_STARDICT_MAX_WORD];
} idx_scan_result_t;

static void consider_idx_entry(const char *word,
                               uint32_t data_off,
                               uint32_t data_sz,
                               const char *target,
                               size_t target_chars,
                               int allow_prefix,
                               idx_scan_result_t *res) {
    if (!res->found_exact && strcmp(word, target) == 0) {
        res->found_exact = 1;
        res->exact_offset = data_off;
        res->exact_size = data_sz;
        strncpy(res->exact_word, word, sizeof(res->exact_word) - 1U);
        res->exact_word[sizeof(res->exact_word) - 1U] = '\0';
        return;
    }
    if (!res->found_ci && ascii_strcasecmp(word, target) == 0) {
        res->found_ci = 1;
        res->ci_offset = data_off;
        res->ci_size = data_sz;
        strncpy(res->ci_word, word, sizeof(res->ci_word) - 1U);
        res->ci_word[sizeof(res->ci_word) - 1U] = '\0';
    }
    if (allow_prefix && !res->found_exact && !res->found_ci && target_chars >= 3U) {
        size_t common = utf8_common_prefix_ci(word, target);
        if (common >= 3U) {
            size_t word_chars = utf8_char_count(word);
            size_t max_chars = (word_chars > target_chars) ? word_chars : target_chars;
            /* Require >= 60% common prefix (or entire entry is prefix of query with len >= 3) */
            int ok_ratio = (common * 5U >= max_chars * 3U) ||
                           (common == word_chars && word_chars >= 3U && target_chars <= word_chars + 4U);
            if (ok_ratio) {
                size_t diff = (word_chars > target_chars) ? (word_chars - target_chars)
                                                          : (target_chars - word_chars);
                if (!res->found_prefix ||
                    common > res->prefix_len ||
                    (common == res->prefix_len && diff < res->prefix_len_diff)) {
                    res->found_prefix = 1;
                    res->prefix_offset = data_off;
                    res->prefix_size = data_sz;
                    res->prefix_len = common;
                    res->prefix_len_diff = diff;
                    strncpy(res->prefix_word, word, sizeof(res->prefix_word) - 1U);
                    res->prefix_word[sizeof(res->prefix_word) - 1U] = '\0';
                }
            }
        }
    }
}

static k93_sd_error_t scan_idx_block(const k93_stardict_t *dict,
                                     FILE *fp,
                                     uint32_t block,
                                     const char *target,
                                     int allow_prefix,
                                     idx_scan_result_t *res) {
    uint32_t start_off = dict->idx_strides[block];
    uint32_t end_off = (block + 1U < dict->idx_stride_count)
                           ? dict->idx_strides[block + 1U]
                           : dict->idx_filesize;
    if (end_off <= start_off) return K93_SD_ERR_INVALID_IDX;
    uint32_t blen = end_off - start_off;
    if (blen > K93_SD_MAX_BLOCK_BYTES) return K93_SD_ERR_INVALID_IDX;

    uint8_t *buf = (uint8_t *)malloc(blen);
    if (!buf) return K93_SD_ERR_OOM;

    if (fseek(fp, (long)start_off, SEEK_SET) != 0 || fread(buf, 1, blen, fp) != blen) {
        free(buf);
        return K93_SD_ERR_IO;
    }

    size_t target_chars = allow_prefix ? utf8_char_count(target) : 0U;
    uint32_t p = 0;
    while (p < blen) {
        const char *w = (const char *)(buf + p);
        uint8_t *nul = (uint8_t *)memchr(buf + p, 0, blen - p);
        if (!nul) break;
        uint32_t next_p = (uint32_t)(nul - buf) + 1U;
        if (next_p + 8U > blen) break;
        uint32_t data_off = read_be32(buf + next_p);
        uint32_t data_sz = read_be32(buf + next_p + 4U);
        consider_idx_entry(w, data_off, data_sz, target, target_chars, allow_prefix, res);
        p = next_p + 8U;
        if (res->found_exact) break;
    }

    free(buf);

    /* Peek first entry of next block to cover stride-boundary case/prefix neighbors */
    if (!res->found_exact && (block + 1U < dict->idx_stride_count)) {
        uint32_t next_off = dict->idx_strides[block + 1U];
        char wbuf[K93_STARDICT_MAX_WORD];
        if (read_word_at_offset(fp, next_off, wbuf, sizeof(wbuf))) {
            uint8_t meta[8];
            if (fread(meta, 1, 8, fp) == 8) {
                consider_idx_entry(wbuf, read_be32(meta), read_be32(meta + 4),
                                   target, target_chars, allow_prefix, res);
            }
        }
    }

    return K93_SD_OK;
}

static k93_sd_error_t idx_lookup_internal(const k93_stardict_t *dict,
                                          const char *target,
                                          int allow_prefix,
                                          idx_scan_result_t *out_res) {
    memset(out_res, 0, sizeof(*out_res));
    if (!dict || !dict->idx_path || !dict->idx_strides || dict->idx_stride_count == 0) {
        return K93_SD_ERR_INVALID_ARG;
    }
    if (!target || !target[0]) return K93_SD_ERR_NOT_FOUND;

    FILE *fp = fopen(dict->idx_path, "rb");
    if (!fp) return K93_SD_ERR_IO;

    uint32_t block = binary_search_stride_block(fp, dict->idx_strides, dict->idx_stride_count, target);
    k93_sd_error_t rc = scan_idx_block(dict, fp, block, target, allow_prefix, out_res);
    fclose(fp);
    return rc;
}

static k93_sd_error_t idx_read_by_index(const k93_stardict_t *dict,
                                        uint32_t word_index,
                                        uint32_t *out_offset,
                                        uint32_t *out_size,
                                        char *out_word,
                                        size_t out_word_cap) {
    if (!dict || word_index >= dict->idx_entry_count) return K93_SD_ERR_NOT_FOUND;

    uint32_t block = word_index / K93_STARDICT_STRIDE;
    uint32_t in_block = word_index % K93_STARDICT_STRIDE;
    if (block >= dict->idx_stride_count) return K93_SD_ERR_NOT_FOUND;

    uint32_t start_off = dict->idx_strides[block];
    uint32_t end_off = (block + 1U < dict->idx_stride_count)
                           ? dict->idx_strides[block + 1U]
                           : dict->idx_filesize;
    if (end_off <= start_off) return K93_SD_ERR_INVALID_IDX;
    uint32_t blen = end_off - start_off;
    if (blen > K93_SD_MAX_BLOCK_BYTES) return K93_SD_ERR_INVALID_IDX;

    FILE *fp = fopen(dict->idx_path, "rb");
    if (!fp) return K93_SD_ERR_IO;

    uint8_t *buf = (uint8_t *)malloc(blen);
    if (!buf) {
        fclose(fp);
        return K93_SD_ERR_OOM;
    }
    if (fseek(fp, (long)start_off, SEEK_SET) != 0 || fread(buf, 1, blen, fp) != blen) {
        free(buf);
        fclose(fp);
        return K93_SD_ERR_IO;
    }
    fclose(fp);

    uint32_t p = 0;
    uint32_t cur = 0;
    k93_sd_error_t rc = K93_SD_ERR_NOT_FOUND;
    while (p < blen) {
        const char *w = (const char *)(buf + p);
        uint8_t *nul = (uint8_t *)memchr(buf + p, 0, blen - p);
        if (!nul) break;
        uint32_t next_p = (uint32_t)(nul - buf) + 1U;
        if (next_p + 8U > blen) break;
        if (cur == in_block) {
            if (out_offset) *out_offset = read_be32(buf + next_p);
            if (out_size) *out_size = read_be32(buf + next_p + 4U);
            if (out_word && out_word_cap > 0) {
                strncpy(out_word, w, out_word_cap - 1U);
                out_word[out_word_cap - 1U] = '\0';
            }
            rc = K93_SD_OK;
            break;
        }
        p = next_p + 8U;
        cur++;
    }

    free(buf);
    return rc;
}

static k93_sd_error_t syn_lookup_word_index(const k93_stardict_t *dict,
                                            const char *target,
                                            uint32_t *out_word_index) {
    if (!dict || !dict->has_syn || !dict->syn_path || !dict->syn_strides || dict->syn_stride_count == 0) {
        return K93_SD_ERR_NOT_FOUND;
    }
    if (!target || !target[0]) return K93_SD_ERR_NOT_FOUND;

    FILE *fp = fopen(dict->syn_path, "rb");
    if (!fp) return K93_SD_ERR_IO;

    uint32_t block = binary_search_stride_block(fp, dict->syn_strides, dict->syn_stride_count, target);
    uint32_t start_off = dict->syn_strides[block];
    uint32_t end_off = (block + 1U < dict->syn_stride_count)
                           ? dict->syn_strides[block + 1U]
                           : dict->syn_filesize;
    if (end_off <= start_off || (end_off - start_off) > K93_SD_MAX_BLOCK_BYTES) {
        fclose(fp);
        return K93_SD_ERR_INVALID_IDX;
    }
    uint32_t blen = end_off - start_off;
    uint8_t *buf = (uint8_t *)malloc(blen);
    if (!buf) {
        fclose(fp);
        return K93_SD_ERR_OOM;
    }
    if (fseek(fp, (long)start_off, SEEK_SET) != 0 || fread(buf, 1, blen, fp) != blen) {
        free(buf);
        fclose(fp);
        return K93_SD_ERR_IO;
    }

    int found_exact = 0;
    int found_ci = 0;
    uint32_t exact_idx = 0;
    uint32_t ci_idx = 0;

    uint32_t p = 0;
    while (p < blen) {
        const char *w = (const char *)(buf + p);
        uint8_t *nul = (uint8_t *)memchr(buf + p, 0, blen - p);
        if (!nul) break;
        uint32_t next_p = (uint32_t)(nul - buf) + 1U;
        if (next_p + 4U > blen) break;
        uint32_t orig_idx = read_be32(buf + next_p);
        if (strcmp(w, target) == 0) {
            found_exact = 1;
            exact_idx = orig_idx;
            break;
        }
        if (!found_ci && ascii_strcasecmp(w, target) == 0) {
            found_ci = 1;
            ci_idx = orig_idx;
        }
        p = next_p + 4U;
    }
    free(buf);

    /* Peek first entry of next block for stride-boundary case match */
    if (!found_exact && (block + 1U < dict->syn_stride_count)) {
        char wbuf[K93_STARDICT_MAX_WORD];
        if (read_word_at_offset(fp, dict->syn_strides[block + 1U], wbuf, sizeof(wbuf))) {
            uint8_t meta[4];
            if (fread(meta, 1, 4, fp) == 4) {
                uint32_t orig_idx = read_be32(meta);
                if (strcmp(wbuf, target) == 0) {
                    found_exact = 1;
                    exact_idx = orig_idx;
                } else if (!found_ci && ascii_strcasecmp(wbuf, target) == 0) {
                    found_ci = 1;
                    ci_idx = orig_idx;
                }
            }
        }
    }

    fclose(fp);
    if (found_exact) {
        *out_word_index = exact_idx;
        return K93_SD_OK;
    }
    if (found_ci) {
        *out_word_index = ci_idx;
        return K93_SD_OK;
    }
    return K93_SD_ERR_NOT_FOUND;
}

k93_sd_error_t k93_stardict_find_exact(const k93_stardict_t *dict,
                                       const char *word,
                                       uint32_t *out_offset,
                                       uint32_t *out_size,
                                       char *out_matched_word,
                                       size_t matched_word_cap) {
    idx_scan_result_t scan;
    k93_sd_error_t rc = idx_lookup_internal(dict, word, 0, &scan);
    if (rc != K93_SD_OK) return rc;

    if (scan.found_exact) {
        if (out_offset) *out_offset = scan.exact_offset;
        if (out_size) *out_size = scan.exact_size;
        if (out_matched_word && matched_word_cap > 0) {
            strncpy(out_matched_word, scan.exact_word, matched_word_cap - 1U);
            out_matched_word[matched_word_cap - 1U] = '\0';
        }
        return K93_SD_OK;
    }
    if (scan.found_ci) {
        if (out_offset) *out_offset = scan.ci_offset;
        if (out_size) *out_size = scan.ci_size;
        if (out_matched_word && matched_word_cap > 0) {
            strncpy(out_matched_word, scan.ci_word, matched_word_cap - 1U);
            out_matched_word[matched_word_cap - 1U] = '\0';
        }
        return K93_SD_OK;
    }
    return K93_SD_ERR_NOT_FOUND;
}

/* ---------- Data Reader (.dict & RFC 1952 .dict.dz via miniz) ---------- */

static int get_dz_chunk_len(const k93_stardict_t *dict, FILE *fp, uint32_t chunk_idx, uint16_t *out_len) {
    if (chunk_idx >= dict->dz_chcnt) return 0;
    if (dict->dz_chunk_lens) {
        *out_len = dict->dz_chunk_lens[chunk_idx];
        return 1;
    }
    if (fseek(fp, (long)(dict->dz_ra_chunks_offset + chunk_idx * 2U), SEEK_SET) != 0) {
        return 0;
    }
    uint8_t raw[2];
    if (fread(raw, 1, 2, fp) != 2) return 0;
    *out_len = read_le16(raw);
    return 1;
}

static int sum_dz_prior_chunks(const k93_stardict_t *dict, FILE *fp, uint32_t start_chunk, uint64_t *out_offset) {
    if (start_chunk > dict->dz_chcnt) return 0;
    uint64_t off = dict->dz_data_offset;
    if (dict->dz_chunk_lens) {
        for (uint32_t i = 0; i < start_chunk; i++) {
            off += (uint64_t)dict->dz_chunk_lens[i];
        }
        *out_offset = off;
        return 1;
    }
    if (fseek(fp, (long)dict->dz_ra_chunks_offset, SEEK_SET) != 0) return 0;
    uint8_t raw[512];
    uint32_t done = 0;
    while (done < start_chunk) {
        uint32_t n = start_chunk - done;
        if (n > 256U) n = 256U;
        if (fread(raw, 2, n, fp) != n) return 0;
        for (uint32_t i = 0; i < n; i++) {
            off += (uint64_t)read_le16(raw + (size_t)i * 2U);
        }
        done += n;
    }
    *out_offset = off;
    return 1;
}

k93_sd_error_t k93_stardict_read_data(const k93_stardict_t *dict,
                                      uint32_t offset,
                                      uint32_t size,
                                      uint8_t **out_buf,
                                      size_t *out_len) {
    if (!dict || !dict->dict_path || !out_buf || !out_len) return K93_SD_ERR_INVALID_ARG;
    *out_buf = NULL;
    *out_len = 0;
    if (size == 0 || size > K93_SD_MAX_ENTRY_BYTES) return K93_SD_ERR_INVALID_ARG;

    FILE *fp = fopen(dict->dict_path, "rb");
    if (!fp) return K93_SD_ERR_IO;

    uint8_t *result = (uint8_t *)malloc((size_t)size + 1U);
    if (!result) {
        fclose(fp);
        return K93_SD_ERR_OOM;
    }

    if (!dict->is_dictzip) {
        if ((uint64_t)offset > (uint64_t)LONG_MAX ||
            fseek(fp, (long)offset, SEEK_SET) != 0 ||
            fread(result, 1, size, fp) != size) {
            free(result);
            fclose(fp);
            return K93_SD_ERR_IO;
        }
        fclose(fp);
        result[size] = '\0';
        *out_buf = result;
        *out_len = size;
        return K93_SD_OK;
    }

    /* RFC 1952 DictZip random-access inflate via miniz */
    uint32_t chlen = dict->dz_chlen;
    uint32_t start_chunk = offset / chlen;
    uint64_t end_byte = (uint64_t)offset + (uint64_t)size - 1ULL;
    uint64_t end_chunk64 = end_byte / (uint64_t)chlen;
    if (start_chunk >= dict->dz_chcnt || end_chunk64 >= (uint64_t)dict->dz_chcnt) {
        free(result);
        fclose(fp);
        return K93_SD_ERR_INVALID_DICTZIP;
    }
    uint32_t end_chunk = (uint32_t)end_chunk64;

    uint64_t comp_off = 0;
    if (!sum_dz_prior_chunks(dict, fp, start_chunk, &comp_off)) {
        free(result);
        fclose(fp);
        return K93_SD_ERR_IO;
    }

    /* Find max compressed chunk size in [start_chunk..end_chunk] to keep transient buffer small */
    uint32_t max_clen = 0;
    for (uint32_t c = start_chunk; c <= end_chunk; c++) {
        uint16_t cl = 0;
        if (!get_dz_chunk_len(dict, fp, c, &cl) || cl == 0) {
            free(result);
            fclose(fp);
            return K93_SD_ERR_INVALID_DICTZIP;
        }
        if ((uint32_t)cl > max_clen) max_clen = (uint32_t)cl;
    }

    /* Transient buffers strictly bounded (chlen <= 64 KB, max_clen <= 65 KB, total <= 160 KB) */
    uint8_t *inflate_buf = (uint8_t *)malloc(chlen);
    uint8_t *comp_buf = (uint8_t *)malloc((size_t)max_clen + 2U);
    if (!inflate_buf || !comp_buf) {
        free(inflate_buf);
        free(comp_buf);
        free(result);
        fclose(fp);
        return K93_SD_ERR_OOM;
    }

    uint32_t written = 0;
    k93_sd_error_t rc = K93_SD_OK;

    for (uint32_t c = start_chunk; c <= end_chunk; c++) {
        uint16_t clen = 0;
        if (!get_dz_chunk_len(dict, fp, c, &clen)) {
            rc = K93_SD_ERR_IO;
            break;
        }
        if (comp_off > (uint64_t)LONG_MAX ||
            fseek(fp, (long)comp_off, SEEK_SET) != 0 ||
            fread(comp_buf, 1, clen, fp) != clen) {
            rc = K93_SD_ERR_IO;
            break;
        }
        comp_off += (uint64_t)clen;

        /*
         * Raw deflate inflate via tinfl_decompress_mem_to_mem(..., 0).
         * First attempt direct raw inflate (handles final chunk and per-chunk BFINAL=1 streams).
         * If that fails, append 2-byte final empty fixed-Huffman block (0x03, 0x00) to cleanly
         * terminate standard DictZip Z_FULL_FLUSH non-final chunks.
         */
        size_t dec_len = tinfl_decompress_mem_to_mem(inflate_buf, chlen, comp_buf, clen, 0);
        if (dec_len == TINFL_DECOMPRESS_MEM_TO_MEM_FAILED) {
            comp_buf[clen] = 0x03U;
            comp_buf[clen + 1U] = 0x00U;
            dec_len = tinfl_decompress_mem_to_mem(inflate_buf, chlen, comp_buf, (size_t)clen + 2U, 0);
        }
        if (dec_len == TINFL_DECOMPRESS_MEM_TO_MEM_FAILED) {
            rc = K93_SD_ERR_DECOMPRESS;
            break;
        }

        uint32_t chunk_uncomp_start = c * chlen;
        uint32_t copy_from = (offset > chunk_uncomp_start) ? (offset - chunk_uncomp_start) : 0U;
        if (copy_from >= dec_len) {
            rc = K93_SD_ERR_DECOMPRESS;
            break;
        }
        uint32_t avail = (uint32_t)(dec_len - copy_from);
        uint32_t need = size - written;
        uint32_t take = (avail < need) ? avail : need;
        memcpy(result + written, inflate_buf + copy_from, take);
        written += take;
    }

    free(inflate_buf);
    free(comp_buf);
    fclose(fp);

    if (rc != K93_SD_OK || written != size) {
        free(result);
        return (rc != K93_SD_OK) ? rc : K93_SD_ERR_DECOMPRESS;
    }

    result[size] = '\0';
    *out_buf = result;
    *out_len = size;
    return K93_SD_OK;
}

/* ---------- Lightweight Markup Stripper (HTML / XDXF / Pango) ---------- */

static int tag_name_eq(const char *tag, size_t len, const char *lit) {
    size_t llen = strlen(lit);
    if (len != llen) return 0;
    for (size_t i = 0; i < len; i++) {
        if (ascii_tolower_u8((unsigned char)tag[i]) != ascii_tolower_u8((unsigned char)lit[i])) {
            return 0;
        }
    }
    return 1;
}

static size_t decode_entity(const char *s, size_t rem, char *out, size_t cap, size_t *out_written) {
    /* s points at '&', rem >= 1 */
    *out_written = 0;
    size_t semi = 0;
    size_t max_scan = rem < 12U ? rem : 12U;
    for (size_t i = 1; i < max_scan; i++) {
        if (s[i] == ';') {
            semi = i;
            break;
        }
        if (s[i] == '&' || s[i] == '<' || s[i] == ' ') break;
    }
    if (semi == 0) return 0;

    const char *ent = s + 1;
    size_t elen = semi - 1U;
    uint32_t cp = 0;
    int matched = 0;

    if (elen == 3 && memcmp(ent, "amp", 3) == 0) { cp = '&'; matched = 1; }
    else if (elen == 2 && memcmp(ent, "lt", 2) == 0) { cp = '<'; matched = 1; }
    else if (elen == 2 && memcmp(ent, "gt", 2) == 0) { cp = '>'; matched = 1; }
    else if (elen == 4 && memcmp(ent, "quot", 4) == 0) { cp = '"'; matched = 1; }
    else if (elen == 4 && memcmp(ent, "apos", 4) == 0) { cp = '\''; matched = 1; }
    else if (elen == 4 && memcmp(ent, "nbsp", 4) == 0) { cp = ' '; matched = 1; }
    else if (elen >= 2 && ent[0] == '#') {
        uint32_t v = 0;
        if (ent[1] == 'x' || ent[1] == 'X') {
            matched = (elen > 2);
            for (size_t i = 2; i < elen; i++) {
                char c = ent[i];
                uint32_t d;
                if (c >= '0' && c <= '9') d = (uint32_t)(c - '0');
                else if (c >= 'a' && c <= 'f') d = (uint32_t)(c - 'a' + 10);
                else if (c >= 'A' && c <= 'F') d = (uint32_t)(c - 'A' + 10);
                else { matched = 0; break; }
                v = (v << 4) | d;
                if (v > 0x10FFFFU) { matched = 0; break; }
            }
        } else {
            matched = 1;
            for (size_t i = 1; i < elen; i++) {
                char c = ent[i];
                if (c < '0' || c > '9') { matched = 0; break; }
                v = v * 10U + (uint32_t)(c - '0');
                if (v > 0x10FFFFU) { matched = 0; break; }
            }
        }
        if (matched && v > 0 && v <= 0x10FFFFU) {
            /* Map typographic punctuation entities to plain ASCII if needed */
            if (v == 0x00A0U) v = ' ';
            cp = v;
        } else {
            matched = 0;
        }
    }

    if (!matched) return 0;
    *out_written = utf8_encode_one(cp, out, cap);
    return semi + 1U;
}

static void append_char_clean(char c, char *out, size_t cap, size_t *pos, int *nl_run, int *sp_run) {
    if (*pos + 1U >= cap) return;
    if (c == '\r') return;
    if (c == '\n') {
        /* Trim trailing space before newline */
        while (*pos > 0 && out[*pos - 1U] == ' ') {
            (*pos)--;
        }
        if (*pos == 0 || *nl_run >= 2) return;
        out[(*pos)++] = '\n';
        (*nl_run)++;
        *sp_run = 0;
        return;
    }
    if (c == ' ' || c == '\t') {
        if (*pos == 0 || *nl_run > 0 || *sp_run > 0) return;
        out[(*pos)++] = ' ';
        *sp_run = 1;
        return;
    }
    out[(*pos)++] = c;
    *nl_run = 0;
    *sp_run = 0;
}

size_t k93_stardict_strip_markup(char type_code,
                                 const char *raw,
                                 size_t raw_len,
                                 char *out_buf,
                                 size_t out_cap) {
    if (!out_buf || out_cap == 0) return 0;
    out_buf[0] = '\0';
    if (!raw || raw_len == 0) return 0;

    int is_markup = (type_code == 'h' || type_code == 'x' || type_code == 'g');
    size_t pos = 0;
    int nl_run = 0;
    int sp_run = 0;
    int skip_block = 0; /* 1 = inside <script>, 2 = inside <style> */

    size_t i = 0;
    while (i < raw_len && pos + 1U < out_cap) {
        char c = raw[i];

        if (is_markup && c == '<') {
            /* Scan to closing '>' */
            size_t j = i + 1U;
            while (j < raw_len && raw[j] != '>') j++;
            if (j >= raw_len) {
                /* Unclosed '<' - treat as literal */
                if (!skip_block) {
                    append_char_clean(c, out_buf, out_cap, &pos, &nl_run, &sp_run);
                }
                i++;
                continue;
            }

            /* Parse tag name */
            size_t tstart = i + 1U;
            int is_close = 0;
            while (tstart < j && (raw[tstart] == ' ' || raw[tstart] == '\t')) tstart++;
            if (tstart < j && raw[tstart] == '/') {
                is_close = 1;
                tstart++;
            }
            size_t tend = tstart;
            while (tend < j &&
                   raw[tend] != ' ' && raw[tend] != '\t' &&
                   raw[tend] != '/' && raw[tend] != '\r' && raw[tend] != '\n') {
                tend++;
            }
            const char *tname = raw + tstart;
            size_t tlen = tend - tstart;

            if (tag_name_eq(tname, tlen, "script")) {
                skip_block = is_close ? 0 : 1;
            } else if (tag_name_eq(tname, tlen, "style")) {
                skip_block = is_close ? 0 : 2;
            } else if (!skip_block) {
                if (type_code == 'x' && tag_name_eq(tname, tlen, "tr")) {
                    if (!is_close) {
                        append_char_clean('[', out_buf, out_cap, &pos, &nl_run, &sp_run);
                    } else {
                        append_char_clean(']', out_buf, out_cap, &pos, &nl_run, &sp_run);
                        append_char_clean('\n', out_buf, out_cap, &pos, &nl_run, &sp_run);
                    }
                } else if (tag_name_eq(tname, tlen, "br") ||
                           tag_name_eq(tname, tlen, "p") ||
                           tag_name_eq(tname, tlen, "div") ||
                           tag_name_eq(tname, tlen, "def") ||
                           tag_name_eq(tname, tlen, "ex") ||
                           tag_name_eq(tname, tlen, "blockquote") ||
                           (type_code == 'h' && tag_name_eq(tname, tlen, "tr")) ||
                           (is_close && tag_name_eq(tname, tlen, "k")) ||
                           (is_close && tag_name_eq(tname, tlen, "dtrn"))) {
                    append_char_clean('\n', out_buf, out_cap, &pos, &nl_run, &sp_run);
                } else if (!is_close && tag_name_eq(tname, tlen, "li")) {
                    append_char_clean('\n', out_buf, out_cap, &pos, &nl_run, &sp_run);
                    append_char_clean('-', out_buf, out_cap, &pos, &nl_run, &sp_run);
                    append_char_clean(' ', out_buf, out_cap, &pos, &nl_run, &sp_run);
                }
            }

            i = j + 1U;
            continue;
        }

        if (skip_block) {
            i++;
            continue;
        }

        if (is_markup && c == '&') {
            char dec[8];
            size_t dec_n = 0;
            size_t consumed = decode_entity(raw + i, raw_len - i, dec, sizeof(dec), &dec_n);
            if (consumed > 0 && dec_n > 0) {
                for (size_t k = 0; k < dec_n; k++) {
                    append_char_clean(dec[k], out_buf, out_cap, &pos, &nl_run, &sp_run);
                }
                i += consumed;
                continue;
            }
        }

        append_char_clean(c, out_buf, out_cap, &pos, &nl_run, &sp_run);
        i++;
    }

    /* Trim trailing spaces and newlines */
    while (pos > 0 && (out_buf[pos - 1U] == ' ' || out_buf[pos - 1U] == '\n')) {
        pos--;
    }
    out_buf[pos] = '\0';
    return pos;
}

/* ---------- Entry Payload Extraction ---------- */

static void extract_xdxf_phonetic(const char *raw, size_t raw_len, char *out_phon, size_t cap) {
    if (!raw || !out_phon || cap == 0 || out_phon[0] != '\0') return;
    /* Look for <tr>...</tr> in XDXF */
    for (size_t i = 0; i + 4U < raw_len; i++) {
        if (raw[i] == '<' &&
            ascii_tolower_u8((unsigned char)raw[i + 1U]) == 't' &&
            ascii_tolower_u8((unsigned char)raw[i + 2U]) == 'r' &&
            raw[i + 3U] == '>') {
            size_t start = i + 4U;
            for (size_t j = start; j + 5U <= raw_len; j++) {
                if (raw[j] == '<' && raw[j + 1U] == '/' &&
                    ascii_tolower_u8((unsigned char)raw[j + 2U]) == 't' &&
                    ascii_tolower_u8((unsigned char)raw[j + 3U]) == 'r' &&
                    raw[j + 4U] == '>') {
                    k93_stardict_strip_markup('m', raw + start, j - start, out_phon, cap);
                    return;
                }
            }
        }
    }
}

static k93_sd_error_t format_entry_fields(const k93_stardict_t *dict,
                                          const uint8_t *raw,
                                          size_t raw_len,
                                          k93_stardict_result_t *res) {
    size_t out_cap = raw_len + 64U;
    if (out_cap < 256U) out_cap = 256U;
    char *def_buf = (char *)malloc(out_cap);
    if (!def_buf) return K93_SD_ERR_OOM;
    def_buf[0] = '\0';
    size_t def_len = 0;

    char *tmp_buf = (char *)malloc(out_cap);
    if (!tmp_buf) {
        free(def_buf);
        return K93_SD_ERR_OOM;
    }

    const char *seq = dict->ifo.sametypesequence;
    size_t seq_len = strlen(seq);

    if (seq_len > 0) {
        size_t pos = 0;
        for (size_t fi = 0; fi < seq_len && pos < raw_len; fi++) {
            char tc = seq[fi];
            int is_last = (fi + 1U == seq_len);
            const char *field_ptr = NULL;
            size_t field_len = 0;

            if (tc >= 'A' && tc <= 'Z') {
                /* Uppercase = binary field */
                if (is_last) {
                    pos = raw_len;
                } else {
                    if (pos + 4U > raw_len) break;
                    uint32_t blen = read_be32(raw + pos);
                    pos += 4U;
                    if (blen > raw_len - pos) break;
                    pos += blen;
                }
                continue;
            }

            if (is_last) {
                field_ptr = (const char *)(raw + pos);
                field_len = raw_len - pos;
                /* Trim trailing NUL if present */
                while (field_len > 0 && field_ptr[field_len - 1U] == '\0') field_len--;
                pos = raw_len;
            } else {
                const uint8_t *nul = (const uint8_t *)memchr(raw + pos, 0, raw_len - pos);
                field_ptr = (const char *)(raw + pos);
                if (nul) {
                    field_len = (size_t)(nul - (raw + pos));
                    pos = (size_t)(nul - raw) + 1U;
                } else {
                    field_len = raw_len - pos;
                    pos = raw_len;
                }
            }

            if (tc == 't') {
                if (res->phonetic[0] == '\0') {
                    k93_stardict_strip_markup('t', field_ptr, field_len,
                                              res->phonetic, sizeof(res->phonetic));
                }
            } else {
                if (tc == 'x') {
                    extract_xdxf_phonetic(field_ptr, field_len, res->phonetic, sizeof(res->phonetic));
                }
                size_t stripped = k93_stardict_strip_markup(tc, field_ptr, field_len, tmp_buf, out_cap);
                if (stripped > 0) {
                    if (def_len > 0 && def_len + 1U < out_cap) {
                        def_buf[def_len++] = '\n';
                    }
                    size_t avail = out_cap - 1U - def_len;
                    size_t copy_n = stripped < avail ? stripped : avail;
                    memcpy(def_buf + def_len, tmp_buf, copy_n);
                    def_len += copy_n;
                    def_buf[def_len] = '\0';
                }
            }
        }
    } else {
        /* Self-describing entries: [1-byte type][NUL-terminated or 4-byte-len payload] */
        size_t pos = 0;
        while (pos < raw_len) {
            char tc = (char)raw[pos++];
            if (tc >= 'A' && tc <= 'Z') {
                if (pos + 4U > raw_len) break;
                uint32_t blen = read_be32(raw + pos);
                pos += 4U;
                if (blen > raw_len - pos) break;
                pos += blen;
                continue;
            }
            const uint8_t *nul = (const uint8_t *)memchr(raw + pos, 0, raw_len - pos);
            const char *field_ptr = (const char *)(raw + pos);
            size_t field_len = nul ? (size_t)(nul - (raw + pos)) : (raw_len - pos);
            pos = nul ? ((size_t)(nul - raw) + 1U) : raw_len;

            if (tc == 't') {
                if (res->phonetic[0] == '\0') {
                    k93_stardict_strip_markup('t', field_ptr, field_len,
                                              res->phonetic, sizeof(res->phonetic));
                }
            } else {
                if (tc == 'x') {
                    extract_xdxf_phonetic(field_ptr, field_len, res->phonetic, sizeof(res->phonetic));
                }
                size_t stripped = k93_stardict_strip_markup(tc, field_ptr, field_len, tmp_buf, out_cap);
                if (stripped > 0) {
                    if (def_len > 0 && def_len + 1U < out_cap) {
                        def_buf[def_len++] = '\n';
                    }
                    size_t avail = out_cap - 1U - def_len;
                    size_t copy_n = stripped < avail ? stripped : avail;
                    memcpy(def_buf + def_len, tmp_buf, copy_n);
                    def_len += copy_n;
                    def_buf[def_len] = '\0';
                }
            }
        }
    }

    free(tmp_buf);
    res->definition = def_buf;
    res->definition_len = def_len;
    return K93_SD_OK;
}

/* ---------- Full Lookup Pipeline (Exact -> Syn -> Lower -> Stems -> Prefix) ---------- */

static int try_idx_or_syn(const k93_stardict_t *dict,
                          const char *candidate,
                          uint32_t *out_off,
                          uint32_t *out_sz,
                          char *out_word,
                          size_t word_cap,
                          int *out_via_syn) {
    if (out_via_syn) *out_via_syn = 0;
    if (k93_stardict_find_exact(dict, candidate, out_off, out_sz, out_word, word_cap) == K93_SD_OK) {
        return 1;
    }
    uint32_t orig_idx = 0;
    if (syn_lookup_word_index(dict, candidate, &orig_idx) == K93_SD_OK) {
        if (idx_read_by_index(dict, orig_idx, out_off, out_sz, out_word, word_cap) == K93_SD_OK) {
            if (out_via_syn) *out_via_syn = 1;
            return 1;
        }
    }
    return 0;
}

static int try_english_stems(const k93_stardict_t *dict,
                             const char *lower,
                             uint32_t *out_off,
                             uint32_t *out_sz,
                             char *out_word,
                             size_t word_cap) {
    size_t len = strlen(lower);
    if (len < 3U || len >= K93_STARDICT_MAX_WORD - 4U) return 0;

    char cand[K93_STARDICT_MAX_WORD];

    /* 1. -ies -> -y (e.g. studies -> study) */
    if (len > 4U && strcmp(lower + len - 3U, "ies") == 0) {
        memcpy(cand, lower, len - 3U);
        cand[len - 3U] = 'y';
        cand[len - 2U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;
    }

    /* 2. -ied -> -y (e.g. studied -> study) */
    if (len > 4U && strcmp(lower + len - 3U, "ied") == 0) {
        memcpy(cand, lower, len - 3U);
        cand[len - 3U] = 'y';
        cand[len - 2U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;
    }

    /* 3. -es -> strip es (boxes -> box) OR strip s (houses -> house) */
    if (len > 3U && strcmp(lower + len - 2U, "es") == 0) {
        memcpy(cand, lower, len - 2U);
        cand[len - 2U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;

        memcpy(cand, lower, len - 1U);
        cand[len - 1U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;
    }

    /* 4. -s -> strip s (books -> book; avoid stripping 'ss') */
    if (len > 2U && lower[len - 1U] == 's' && lower[len - 2U] != 's') {
        memcpy(cand, lower, len - 1U);
        cand[len - 1U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;
    }

    /* 5. -ed -> strip ed (walked -> walk), strip d (loved -> love), undouble (stopped -> stop) */
    if (len > 3U && strcmp(lower + len - 2U, "ed") == 0) {
        memcpy(cand, lower, len - 2U);
        cand[len - 2U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;

        memcpy(cand, lower, len - 1U);
        cand[len - 1U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;

        if (len > 4U && lower[len - 3U] == lower[len - 4U]) {
            memcpy(cand, lower, len - 3U);
            cand[len - 3U] = '\0';
            if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;
        }
    }

    /* 6. -ing -> strip ing (reading -> read), +e (making -> make), undouble (running -> run) */
    if (len > 4U && strcmp(lower + len - 3U, "ing") == 0) {
        memcpy(cand, lower, len - 3U);
        cand[len - 3U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;

        cand[len - 3U] = 'e';
        cand[len - 2U] = '\0';
        if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;

        if (len > 5U && lower[len - 4U] == lower[len - 5U]) {
            memcpy(cand, lower, len - 4U);
            cand[len - 4U] = '\0';
            if (try_idx_or_syn(dict, cand, out_off, out_sz, out_word, word_cap, NULL)) return 1;
        }
    }

    return 0;
}

k93_sd_error_t k93_stardict_lookup(const k93_stardict_t *dict,
                                   const char *word,
                                   k93_stardict_result_t *out_result) {
    if (!dict || !word || !out_result) return K93_SD_ERR_INVALID_ARG;
    memset(out_result, 0, sizeof(*out_result));

    /* Trim leading/trailing ASCII whitespace */
    while (*word == ' ' || *word == '\t' || *word == '\r' || *word == '\n') word++;
    size_t wlen = strlen(word);
    while (wlen > 0 && (word[wlen - 1U] == ' ' || word[wlen - 1U] == '\t' ||
                        word[wlen - 1U] == '\r' || word[wlen - 1U] == '\n')) {
        wlen--;
    }
    if (wlen == 0 || wlen >= K93_STARDICT_MAX_WORD) return K93_SD_ERR_NOT_FOUND;

    char query[K93_STARDICT_MAX_WORD];
    memcpy(query, word, wlen);
    query[wlen] = '\0';

    char lower[K93_STARDICT_MAX_WORD];
    utf8_tolower(query, lower, sizeof(lower));

    uint32_t data_off = 0;
    uint32_t data_sz = 0;
    char matched[K93_STARDICT_MAX_WORD];
    matched[0] = '\0';
    k93_sd_match_kind_t kind = K93_SD_MATCH_NONE;

    /* 1. Exact / ASCII case-insensitive match in .idx */
    idx_scan_result_t scan;
    k93_sd_error_t rc = idx_lookup_internal(dict, query, 1, &scan);
    if (rc != K93_SD_OK) return rc;

    if (scan.found_exact) {
        data_off = scan.exact_offset;
        data_sz = scan.exact_size;
        strncpy(matched, scan.exact_word, sizeof(matched) - 1U);
        kind = K93_SD_MATCH_EXACT;
    } else if (scan.found_ci) {
        data_off = scan.ci_offset;
        data_sz = scan.ci_size;
        strncpy(matched, scan.ci_word, sizeof(matched) - 1U);
        kind = K93_SD_MATCH_LOWERCASE;
    }

    /* 2. Check .syn for exact / case-insensitive synonym */
    if (kind == K93_SD_MATCH_NONE && dict->has_syn) {
        uint32_t orig_idx = 0;
        if (syn_lookup_word_index(dict, query, &orig_idx) == K93_SD_OK &&
            idx_read_by_index(dict, orig_idx, &data_off, &data_sz, matched, sizeof(matched)) == K93_SD_OK) {
            kind = K93_SD_MATCH_SYNONYM;
        }
    }

    /* 3. UTF-8 lowercase retry (handles Polish/Cyrillic uppercase like "Ksiazka" / "Kniga") */
    idx_scan_result_t lower_scan;
    memset(&lower_scan, 0, sizeof(lower_scan));
    int has_lower_scan = 0;
    if (kind == K93_SD_MATCH_NONE && strcmp(lower, query) != 0) {
        if (idx_lookup_internal(dict, lower, 1, &lower_scan) == K93_SD_OK) {
            has_lower_scan = 1;
            if (lower_scan.found_exact) {
                data_off = lower_scan.exact_offset;
                data_sz = lower_scan.exact_size;
                strncpy(matched, lower_scan.exact_word, sizeof(matched) - 1U);
                kind = K93_SD_MATCH_LOWERCASE;
            } else if (lower_scan.found_ci) {
                data_off = lower_scan.ci_offset;
                data_sz = lower_scan.ci_size;
                strncpy(matched, lower_scan.ci_word, sizeof(matched) - 1U);
                kind = K93_SD_MATCH_LOWERCASE;
            }
        }
        if (kind == K93_SD_MATCH_NONE && dict->has_syn) {
            uint32_t orig_idx = 0;
            if (syn_lookup_word_index(dict, lower, &orig_idx) == K93_SD_OK &&
                idx_read_by_index(dict, orig_idx, &data_off, &data_sz, matched, sizeof(matched)) == K93_SD_OK) {
                kind = K93_SD_MATCH_SYNONYM;
            }
        }
    }

    /* 4. English suffix stem fallback (-ies->-y, -ied->-y, -es, -s, -ed, -ing) */
    if (kind == K93_SD_MATCH_NONE) {
        if (try_english_stems(dict, lower, &data_off, &data_sz, matched, sizeof(matched))) {
            kind = K93_SD_MATCH_STEM;
        }
    }

    /* 5. Nearest prefix neighbor in bracketed 64-entry block (Polish/Cyrillic inflections) */
    if (kind == K93_SD_MATCH_NONE) {
        const idx_scan_result_t *pbest = NULL;
        if (has_lower_scan && lower_scan.found_prefix) {
            pbest = &lower_scan;
        }
        if (scan.found_prefix && (!pbest || scan.prefix_len > pbest->prefix_len)) {
            pbest = &scan;
        }
        if (pbest) {
            data_off = pbest->prefix_offset;
            data_sz = pbest->prefix_size;
            strncpy(matched, pbest->prefix_word, sizeof(matched) - 1U);
            kind = K93_SD_MATCH_PREFIX;
        }
    }

    if (kind == K93_SD_MATCH_NONE) {
        return K93_SD_ERR_NOT_FOUND;
    }

    uint8_t *raw = NULL;
    size_t raw_len = 0;
    rc = k93_stardict_read_data(dict, data_off, data_sz, &raw, &raw_len);
    if (rc != K93_SD_OK) return rc;

    strncpy(out_result->matched_word, matched, sizeof(out_result->matched_word) - 1U);
    out_result->matched_word[sizeof(out_result->matched_word) - 1U] = '\0';
    out_result->data_offset = data_off;
    out_result->data_size = data_sz;
    out_result->match_kind = kind;

    rc = format_entry_fields(dict, raw, raw_len, out_result);
    free(raw);
    if (rc != K93_SD_OK) {
        k93_stardict_result_free(out_result);
        return rc;
    }
    return K93_SD_OK;
}

void k93_stardict_result_free(k93_stardict_result_t *result) {
    if (!result) return;
    free(result->definition);
    result->definition = NULL;
    result->definition_len = 0;
}

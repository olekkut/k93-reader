#include "K93MOBICore.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Maximum safety bounds for iPad 2 (512 MB RAM) */
#define K93_MOBI_MAX_DECOMP_BYTES   (64U * 1024U * 1024U)
#define K93_MOBI_MAX_HUFF_DEPTH     32
#define K93_MOBI_MAX_CDIC_CACHE     (2U * 1024U * 1024U)
#define K93_MOBI_MAX_CDIC_RECORDS   256U

static inline uint16_t k93_be16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

static inline uint32_t k93_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) |
           ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  |
           (uint32_t)p[3];
}

static inline uint32_t k93_le32(const uint8_t *p) {
    return (uint32_t)p[0] |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static char *k93_dup_bytes(const uint8_t *src, size_t len) {
    char *dst = (char *)malloc(len + 1U);
    if (!dst) return NULL;
    if (len > 0) memcpy(dst, src, len);
    dst[len] = '\0';
    return dst;
}

static int k93_is_image_magic(const uint8_t *p, size_t len) {
    if (!p || len < 4U) return 0;
    /* JPEG */
    if (p[0] == 0xFF && p[1] == 0xD8 && p[2] == 0xFF) return 1;
    /* PNG */
    if (p[0] == 0x89 && p[1] == 0x50 && p[2] == 0x4E && p[3] == 0x47) return 1;
    /* GIF */
    if (p[0] == 'G' && p[1] == 'I' && p[2] == 'F' && p[3] == '8') return 1;
    /* BMP */
    if (p[0] == 'B' && p[1] == 'M' && len >= 14U) return 1;
    /* WebP (RIFF....WEBP) */
    if (len >= 12U && memcmp(p, "RIFF", 4) == 0 && memcmp(p + 8, "WEBP", 4) == 0) return 1;
    return 0;
}

void k93_mobi_info_free(k93_mobi_info_t *info) {
    if (!info) return;
    free(info->records);
    free(info->full_name);
    free(info->exth_title);
    free(info->exth_author);
    free(info->exth_language);
    memset(info, 0, sizeof(*info));
}

const char *k93_mobi_error_string(k93_mobi_error_t err) {
    switch (err) {
        case K93_MOBI_OK:              return "OK";
        case K93_MOBI_ERR_IO:          return "Failed to read MOBI file";
        case K93_MOBI_ERR_INVALID_PDB: return "Invalid PalmDB / MOBI header";
        case K93_MOBI_ERR_DRM:         return "DRM-protected MOBI/AZW file is not supported";
        case K93_MOBI_ERR_UNSUPPORTED: return "Unsupported MOBI compression format";
        case K93_MOBI_ERR_CORRUPT:     return "Corrupt or truncated MOBI stream";
        case K93_MOBI_ERR_OOM:         return "Out of memory while parsing MOBI";
        default:                       return "Unknown MOBI error";
    }
}

const char *k93_mobi_locale_language(uint32_t locale) {
    uint8_t primary = (uint8_t)(locale & 0xFFU);
    switch (primary) {
        case 0x01: return "ar";
        case 0x02: return "bg";
        case 0x03: return "ca";
        case 0x04: return "zh";
        case 0x05: return "cs";
        case 0x06: return "da";
        case 0x07: return "de";
        case 0x08: return "el";
        case 0x09: return "en";
        case 0x0A: return "es";
        case 0x0B: return "fi";
        case 0x0C: return "fr";
        case 0x0D: return "he";
        case 0x0E: return "hu";
        case 0x10: return "it";
        case 0x11: return "ja";
        case 0x12: return "ko";
        case 0x13: return "nl";
        case 0x14: return "no";
        case 0x15: return "pl";
        case 0x16: return "pt";
        case 0x18: return "ro";
        case 0x19: return "ru";
        case 0x1A: return "hr";
        case 0x1B: return "sk";
        case 0x1D: return "sv";
        case 0x1F: return "tr";
        case 0x22: return "uk";
        case 0x23: return "be";
        default:   return "";
    }
}

int k93_mobi_looks_like_win1251(const uint8_t *data, size_t len) {
    if (!data || len < 16U) return 0;

    /* Sample up to first 64 KB (skip HTML tags so ASCII tags don't dilute stats) */
    size_t limit = (len > 65536U) ? 65536U : len;
    size_t high_bytes = 0;
    size_t cyr_lower = 0;   /* 0xE0..0xFF: а..я */
    size_t cyr_upper = 0;   /* 0xC0..0xDF: А..Я */
    size_t cyr_common = 0;  /* о(0xEE), е(0xE5), а(0xE0), и(0xE8), н(0xED), т(0xF2), с(0xF1), р(0xF0) */
    size_t bad_ctrl = 0;    /* bytes rarely seen in Win1251 prose (0x80..0x9F except quotes/dashes) */
    size_t text_bytes = 0;
    int in_tag = 0;

    for (size_t i = 0; i < limit; i++) {
        uint8_t b = data[i];
        if (b == '<') { in_tag = 1; continue; }
        if (b == '>') { in_tag = 0; continue; }
        if (in_tag) continue;

        text_bytes++;
        if (b >= 0x80U) {
            high_bytes++;
            if (b >= 0xE0U) {
                cyr_lower++;
                if (b == 0xEE || b == 0xE5 || b == 0xE0 || b == 0xE8 ||
                    b == 0xED || b == 0xF2 || b == 0xF1 || b == 0xF0) {
                    cyr_common++;
                }
            } else if (b >= 0xC0U) {
                cyr_upper++;
            } else if (b != 0xA8 && b != 0xB8 && /* Ё ё */
                       b != 0xAB && b != 0xBB && /* « » */
                       b != 0x96 && b != 0x97 && /* – — */
                       b != 0x85 && b != 0xA0 && /* … NBSP */
                       b != 0xB9 && b != 0x93 && b != 0x94 && b != 0x84) {
                bad_ctrl++;
            }
        }
    }

    if (high_bytes < 20U) return 0;
    /* In Russian Win1251 text, >75% of high bytes are 0xC0..0xFF, mostly lowercase 0xE0..0xFF,
       and >40% of high bytes are the 8 most common Russian letters (о,е,а,и,н,т,с,р).
       Also check high_bytes make up a significant share of non-tag text (>= 25%). */
    size_t cyr_total = cyr_lower + cyr_upper;
    if (cyr_total * 100U >= high_bytes * 75U &&
        cyr_lower * 100U >= cyr_total * 60U &&
        cyr_common * 100U >= high_bytes * 30U &&
        bad_ctrl * 100U <= high_bytes * 15U &&
        (text_bytes == 0 || high_bytes * 100U >= text_bytes * 20U)) {
        return 1;
    }
    return 0;
}

/* ---------- Header & EXTH Parsing ---------- */

static void k93_parse_exth(const uint8_t *r0, size_t r0_len, size_t exth_off, k93_mobi_info_t *info) {
    if (exth_off > r0_len || r0_len - exth_off < 12U) return;
    if (memcmp(r0 + exth_off, "EXTH", 4) != 0) return;

    uint32_t exth_len = k93_be32(r0 + exth_off + 4U);
    uint32_t rec_count = k93_be32(r0 + exth_off + 8U);
    size_t exth_end;
    if (exth_len < 12U || (size_t)exth_len > r0_len - exth_off) {
        exth_end = r0_len;
    } else {
        exth_end = exth_off + (size_t)exth_len;
    }

    info->has_exth = 1;
    size_t pos = exth_off + 12U;

    for (uint32_t i = 0; i < rec_count; i++) {
        if (pos > exth_end || exth_end - pos < 8U) break;
        uint32_t rtype = k93_be32(r0 + pos);
        uint32_t rlen  = k93_be32(r0 + pos + 4U);
        if (rlen < 8U || (size_t)rlen > exth_end - pos) break;

        const uint8_t *val = r0 + pos + 8U;
        size_t vlen = (size_t)rlen - 8U;

        if (rtype == 100U && vlen > 0U) {
            /* Author (append with ", " if multiple EXTH 100 records exist) */
            if (!info->exth_author) {
                info->exth_author = k93_dup_bytes(val, vlen);
                info->exth_author_len = info->exth_author ? vlen : 0U;
            } else if (vlen <= SIZE_MAX - 3U &&
                       info->exth_author_len <= SIZE_MAX - 3U - vlen &&
                       info->exth_author_len + 2U + vlen <= 65536U) {
                size_t new_len = info->exth_author_len + 2U + vlen;
                char *joined = (char *)malloc(new_len + 1U);
                if (joined) {
                    memcpy(joined, info->exth_author, info->exth_author_len);
                    joined[info->exth_author_len] = ',';
                    joined[info->exth_author_len + 1U] = ' ';
                    memcpy(joined + info->exth_author_len + 2U, val, vlen);
                    joined[new_len] = '\0';
                    free(info->exth_author);
                    info->exth_author = joined;
                    info->exth_author_len = new_len;
                }
            }
        } else if (rtype == 503U && vlen > 0U) {
            /* Updated title */
            free(info->exth_title);
            info->exth_title = k93_dup_bytes(val, vlen);
            info->exth_title_len = info->exth_title ? vlen : 0U;
        } else if (rtype == 524U && vlen > 0U) {
            /* Language */
            if (!info->exth_language) {
                info->exth_language = k93_dup_bytes(val, vlen);
                info->exth_language_len = info->exth_language ? vlen : 0U;
            }
        } else if (rtype == 201U && vlen == 4U) {
            uint32_t off = k93_be32(val);
            if (off != 0xFFFFFFFFU) {
                info->cover_offset = off;
                info->has_cover_offset = 1;
            }
        } else if (rtype == 202U && vlen == 4U) {
            uint32_t off = k93_be32(val);
            if (off != 0xFFFFFFFFU) {
                info->thumb_offset = off;
                info->has_thumb_offset = 1;
            }
        }

        pos += (size_t)rlen;
    }
}

k93_mobi_error_t k93_mobi_parse_headers(const uint8_t *file_data,
                                        size_t file_len,
                                        k93_mobi_info_t *out_info) {
    if (!file_data || !out_info || file_len < 78U) {
        return K93_MOBI_ERR_INVALID_PDB;
    }

    memset(out_info, 0, sizeof(*out_info));
    out_info->first_image_index = 0xFFFFFFFFU;
    out_info->cover_offset = 0xFFFFFFFFU;
    out_info->thumb_offset = 0xFFFFFFFFU;
    out_info->text_encoding = K93_MOBI_ENC_CP1252;

    /* PDB header (78 bytes) */
    memcpy(out_info->pdb_name, file_data, 32);
    out_info->pdb_name[32] = '\0';
    memcpy(out_info->pdb_type, file_data + 60, 4);
    out_info->pdb_type[4] = '\0';
    memcpy(out_info->pdb_creator, file_data + 64, 4);
    out_info->pdb_creator[4] = '\0';

    uint16_t num_records = k93_be16(file_data + 76);
    if (num_records == 0U) {
        return K93_MOBI_ERR_INVALID_PDB;
    }
    size_t rec_table_end = 78U + (size_t)num_records * 8U;
    if (rec_table_end > file_len) {
        return K93_MOBI_ERR_INVALID_PDB;
    }

    k93_pdb_record_t *recs = (k93_pdb_record_t *)calloc((size_t)num_records, sizeof(k93_pdb_record_t));
    if (!recs) {
        return K93_MOBI_ERR_OOM;
    }

    for (uint16_t i = 0; i < num_records; i++) {
        uint32_t off = k93_be32(file_data + 78U + (size_t)i * 8U);
        if ((size_t)off > file_len) {
            off = (uint32_t)file_len;
        }
        recs[i].offset = off;
    }
    for (uint16_t i = 0; i < num_records; i++) {
        uint32_t next_off = (i + 1U < num_records) ? recs[i + 1U].offset : (uint32_t)file_len;
        if (next_off >= recs[i].offset) {
            recs[i].length = next_off - recs[i].offset;
        } else {
            recs[i].length = 0U;
        }
    }

    out_info->num_records = num_records;
    out_info->records = recs;

    /* Record 0: PalmDOC header (at least 16 bytes) */
    if (recs[0].length < 16U || (size_t)recs[0].offset > file_len ||
        (size_t)recs[0].length > file_len - (size_t)recs[0].offset) {
        k93_mobi_info_free(out_info);
        return K93_MOBI_ERR_INVALID_PDB;
    }

    const uint8_t *r0 = file_data + recs[0].offset;
    size_t r0_len = recs[0].length;

    out_info->compression       = k93_be16(r0 + 0);
    out_info->text_length       = k93_be32(r0 + 4);
    out_info->text_record_count = k93_be16(r0 + 8);
    out_info->record_size       = k93_be16(r0 + 10);
    if (out_info->record_size == 0U) {
        out_info->record_size = 4096U;
    }

    /* Check for MOBI header at offset 16 */
    if (r0_len >= 24U && memcmp(r0 + 16, "MOBI", 4) == 0) {
        out_info->has_mobi_header = 1;
        out_info->encryption_type = k93_be16(r0 + 12);
        out_info->mobi_header_len = k93_be32(r0 + 20);
        if (r0_len >= 32U) {
            out_info->mobi_type     = k93_be32(r0 + 24);
            out_info->text_encoding = k93_be32(r0 + 28);
        }
        if (r0_len >= 40U) {
            out_info->mobi_version  = k93_be32(r0 + 36);
        }
        if (r0_len >= 92U) {
            uint32_t fn_off = k93_be32(r0 + 84);
            uint32_t fn_len = k93_be32(r0 + 88);
            if (fn_len > 0U && (size_t)fn_off <= r0_len && (size_t)fn_len <= r0_len - (size_t)fn_off) {
                out_info->full_name = k93_dup_bytes(r0 + fn_off, (size_t)fn_len);
                out_info->full_name_len = out_info->full_name ? (size_t)fn_len : 0U;
            }
        }
        if (r0_len >= 96U) {
            out_info->locale = k93_be32(r0 + 92);
        }
        if (r0_len >= 112U) {
            out_info->first_image_index = k93_be32(r0 + 108);
        }
        if (r0_len >= 120U) {
            out_info->huff_record_offset = k93_be32(r0 + 112);
            out_info->huff_record_count  = k93_be32(r0 + 116);
        }
        if (r0_len >= 132U) {
            out_info->exth_flags = k93_be32(r0 + 128);
        }
        if (out_info->mobi_header_len >= 228U && r0_len >= 244U) {
            out_info->extra_data_flags = k93_be16(r0 + 242);
        }

        if ((out_info->exth_flags & 0x40U) != 0U) {
            size_t exth_off = 16U + (size_t)out_info->mobi_header_len;
            if (exth_off >= 16U && exth_off < r0_len) {
                k93_parse_exth(r0, r0_len, exth_off, out_info);
            }
        }

        if (out_info->encryption_type != 0U) {
            return K93_MOBI_ERR_DRM;
        }
    } else {
        /* Plain PalmDOC (.prc): validate PalmDOC creator/type or valid compression */
        if (out_info->compression != K93_MOBI_COMP_NONE &&
            out_info->compression != K93_MOBI_COMP_PALMDOC) {
            k93_mobi_info_free(out_info);
            return K93_MOBI_ERR_INVALID_PDB;
        }
    }

    if (out_info->compression != K93_MOBI_COMP_NONE &&
        out_info->compression != K93_MOBI_COMP_PALMDOC &&
        out_info->compression != K93_MOBI_COMP_HUFFCDIC) {
        k93_mobi_info_free(out_info);
        return K93_MOBI_ERR_UNSUPPORTED;
    }

    return K93_MOBI_OK;
}

/* ---------- Trailing Extra Data Stripping ---------- */

static uint32_t k93_read_backward_vwi(const uint8_t *buf, size_t len) {
    /* MOBI trailing entry length is a backward-encoded variable-width integer
     * in the last 1..4 bytes, where bit 7 (0x80) is set on the first (MSB) byte
     * of the integer when scanning forward over the last <=4 bytes. */
    size_t start = (len > 4U) ? (len - 4U) : 0U;
    uint32_t num = 0U;
    for (size_t i = start; i < len; i++) {
        uint8_t b = buf[i];
        if ((b & 0x80U) != 0U) {
            num = 0U;
        }
        num = (num << 7) | (uint32_t)(b & 0x7FU);
    }
    return num;
}

size_t k93_mobi_strip_trailing_data(const uint8_t *rec_data,
                                    size_t rec_len,
                                    uint16_t extra_data_flags) {
    if (!rec_data || rec_len == 0U || extra_data_flags == 0U) {
        return rec_len;
    }

    size_t len = rec_len;

    /* Bits 1..15: variable-length trailing entries (stripped from bit 1 up to bit 15) */
    uint16_t flags = (uint16_t)(extra_data_flags >> 1);
    while (flags != 0U) {
        if ((flags & 1U) != 0U) {
            if (len == 0U) break;
            uint32_t entry_size = k93_read_backward_vwi(rec_data, len);
            if (entry_size == 0U || (size_t)entry_size > len) {
                break;
            }
            len -= (size_t)entry_size;
        }
        flags >>= 1;
    }

    /* Bit 0: multibyte character overlap trailer */
    if ((extra_data_flags & 1U) != 0U && len > 0U) {
        size_t mb_size = (size_t)(rec_data[len - 1U] & 0x03U) + 1U;
        if (mb_size <= len) {
            len -= mb_size;
        } else {
            len = 0U;
        }
    }

    return len;
}

/* ---------- Dynamic Byte Buffer ---------- */

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
    size_t limit;
} k93_bytebuf_t;

static int k93_bb_reserve(k93_bytebuf_t *bb, size_t extra) {
    if (extra > bb->limit || bb->len > bb->limit - extra) {
        return -1;
    }
    size_t needed = bb->len + extra;
    if (needed <= bb->cap) return 0;

    size_t new_cap = (bb->cap > 0U) ? bb->cap : 4096U;
    while (new_cap < needed) {
        if (new_cap >= bb->limit / 2U) {
            new_cap = needed;
            break;
        }
        new_cap *= 2U;
    }
    uint8_t *p = (uint8_t *)realloc(bb->data, new_cap + 1U);
    if (!p) return -1;
    bb->data = p;
    bb->cap = new_cap;
    return 0;
}

static int k93_bb_append_byte(k93_bytebuf_t *bb, uint8_t b) {
    if (bb->len >= bb->cap) {
        if (k93_bb_reserve(bb, 1U) != 0) return -1;
    }
    bb->data[bb->len++] = b;
    return 0;
}

static int k93_bb_append_bytes(k93_bytebuf_t *bb, const uint8_t *src, size_t n) {
    if (n == 0U) return 0;
    if (k93_bb_reserve(bb, n) != 0) return -1;
    memcpy(bb->data + bb->len, src, n);
    bb->len += n;
    return 0;
}

/* ---------- PalmDOC LZ77 Decompression ---------- */

static k93_mobi_error_t k93_palmdoc_append(const uint8_t *src,
                                           size_t src_len,
                                           k93_bytebuf_t *out) {
    size_t i = 0U;
    while (i < src_len) {
        uint8_t c = src[i++];
        if (c == 0x00U || (c >= 0x09U && c <= 0x7FU)) {
            if (k93_bb_append_byte(out, c) != 0) return K93_MOBI_ERR_OOM;
        } else if (c >= 0x01U && c <= 0x08U) {
            size_t lit_len = (size_t)c;
            if (i + lit_len > src_len) {
                lit_len = src_len - i;
            }
            if (k93_bb_append_bytes(out, src + i, lit_len) != 0) return K93_MOBI_ERR_OOM;
            i += lit_len;
        } else if (c >= 0x80U && c <= 0xBFU) {
            if (i >= src_len) break;
            uint8_t c2 = src[i++];
            uint16_t pair = (uint16_t)((((uint16_t)c << 8) | (uint16_t)c2) & 0x3FFFU);
            size_t dist = (size_t)(pair >> 3);
            size_t copy_len = (size_t)(pair & 0x07U) + 3U;
            if (dist == 0U || dist > out->len) {
                /* Guard against malformed back-reference */
                continue;
            }
            if (k93_bb_reserve(out, copy_len) != 0) return K93_MOBI_ERR_OOM;
            for (size_t k = 0U; k < copy_len; k++) {
                uint8_t b = out->data[out->len - dist];
                out->data[out->len++] = b;
            }
        } else {
            /* 0xC0..0xFF: space followed by (c ^ 0x80) */
            if (k93_bb_reserve(out, 2U) != 0) return K93_MOBI_ERR_OOM;
            out->data[out->len++] = 0x20U;
            out->data[out->len++] = (uint8_t)(c ^ 0x80U);
        }
    }
    return K93_MOBI_OK;
}

k93_mobi_error_t k93_mobi_decompress_palmdoc(const uint8_t *src,
                                             size_t src_len,
                                             size_t max_out_len,
                                             uint8_t **out_buf,
                                             size_t *out_len) {
    if (!out_buf || !out_len || (!src && src_len > 0U)) return K93_MOBI_ERR_CORRUPT;
    *out_buf = NULL;
    *out_len = 0U;

    k93_bytebuf_t bb;
    memset(&bb, 0, sizeof(bb));
    bb.limit = (max_out_len > 0U) ? max_out_len : K93_MOBI_MAX_DECOMP_BYTES;

    size_t hint = (src_len > 0U && src_len <= bb.limit / 2U) ? (src_len * 2U) :
                  ((src_len > 0U) ? bb.limit : 16U);
    if (k93_bb_reserve(&bb, hint) != 0) {
        if (k93_bb_reserve(&bb, 64U) != 0) {
            return K93_MOBI_ERR_OOM;
        }
    }

    k93_mobi_error_t err = k93_palmdoc_append(src, src_len, &bb);
    if (err != K93_MOBI_OK) {
        free(bb.data);
        return err;
    }

    if (!bb.data) {
        bb.data = (uint8_t *)malloc(1U);
        if (!bb.data) return K93_MOBI_ERR_OOM;
    }
    bb.data[bb.len] = '\0';
    *out_buf = bb.data;
    *out_len = bb.len;
    return K93_MOBI_OK;
}

/* ---------- HuffCDIC Decompression ---------- */

typedef struct {
    const uint8_t *raw_ptr;
    uint16_t raw_len;
    uint8_t is_raw;      /* 1 = already uncompressed; 0 = needs recursive unpack */
    uint8_t cache_state; /* 0 = uncached, 1 = visiting (cycle guard), 2 = cached */
    uint8_t *cached_ptr;
    size_t cached_len;
} k93_cdic_entry_t;

typedef struct {
    uint32_t dict1[256];
    uint64_t mincode[33];
    uint64_t maxcode[33];
    uint32_t dict_bits;
    uint32_t entry_count;
    k93_cdic_entry_t *entries;
    size_t cache_bytes_used;
} k93_huffcdic_t;

static void k93_huffcdic_free(k93_huffcdic_t *hc) {
    if (!hc) return;
    if (hc->entries) {
        for (uint32_t i = 0; i < hc->entry_count; i++) {
            free(hc->entries[i].cached_ptr);
        }
        free(hc->entries);
    }
    memset(hc, 0, sizeof(*hc));
}

static k93_mobi_error_t k93_huffcdic_init(const uint8_t *file_data,
                                          size_t file_len,
                                          const k93_mobi_info_t *info,
                                          k93_huffcdic_t *hc) {
    memset(hc, 0, sizeof(*hc));

    if (info->huff_record_count < 2U ||
        info->huff_record_offset >= (uint32_t)info->num_records ||
        info->huff_record_count > (uint32_t)info->num_records - info->huff_record_offset) {
        return K93_MOBI_ERR_CORRUPT;
    }

    /* Parse HUFF record */
    const k93_pdb_record_t *hrec = &info->records[info->huff_record_offset];
    if (hrec->length < 24U || (size_t)hrec->offset > file_len ||
        (size_t)hrec->length > file_len - (size_t)hrec->offset) {
        return K93_MOBI_ERR_CORRUPT;
    }
    const uint8_t *hdata = file_data + hrec->offset;
    size_t hlen = hrec->length;

    if (memcmp(hdata, "HUFF", 4) != 0) {
        return K93_MOBI_ERR_CORRUPT;
    }

    uint32_t cache_off = k93_be32(hdata + 8);
    uint32_t base_off  = k93_be32(hdata + 12);

    if (hlen < 256U * 4U ||
        (size_t)cache_off > hlen - 256U * 4U ||
        (size_t)base_off > hlen - 64U * 4U) {
        return K93_MOBI_ERR_CORRUPT;
    }

    /* dict1: 256 little-endian uint32 entries */
    for (uint32_t i = 0; i < 256U; i++) {
        hc->dict1[i] = k93_le32(hdata + cache_off + i * 4U);
    }

    /* dict2: 32 pairs of little-endian (mincode, maxcode) for codelen 1..32 */
    hc->mincode[0] = 0ULL;
    hc->maxcode[0] = 0ULL;
    for (uint32_t cl = 1U; cl <= 32U; cl++) {
        uint32_t raw_min = k93_le32(hdata + base_off + (cl - 1U) * 8U);
        uint32_t raw_max = k93_le32(hdata + base_off + (cl - 1U) * 8U + 4U);
        unsigned shift = 32U - cl;
        hc->mincode[cl] = (uint64_t)raw_min << shift;
        hc->maxcode[cl] = (((uint64_t)raw_max + 1ULL) << shift) - 1ULL;
    }

    /* Parse CDIC records */
    uint32_t cdic_count = info->huff_record_count - 1U;
    if (cdic_count > K93_MOBI_MAX_CDIC_RECORDS) {
        return K93_MOBI_ERR_CORRUPT;
    }

    uint32_t total_phrases = 0U;
    uint32_t dict_bits = 0U;

    for (uint32_t c = 0; c < cdic_count; c++) {
        const k93_pdb_record_t *crec = &info->records[info->huff_record_offset + 1U + c];
        if (crec->length < 16U || (size_t)crec->offset > file_len ||
            (size_t)crec->length > file_len - (size_t)crec->offset) {
            k93_huffcdic_free(hc);
            return K93_MOBI_ERR_CORRUPT;
        }
        const uint8_t *cdata = file_data + crec->offset;
        size_t clen = crec->length;

        if (memcmp(cdata, "CDIC", 4) != 0) {
            k93_huffcdic_free(hc);
            return K93_MOBI_ERR_CORRUPT;
        }
        uint32_t hdr_len = k93_be32(cdata + 4);
        uint32_t phrases = k93_be32(cdata + 8);
        uint32_t bits    = k93_be32(cdata + 12);

        if (hdr_len < 16U || (size_t)hdr_len > clen || bits == 0U || bits > 20U) {
            k93_huffcdic_free(hc);
            return K93_MOBI_ERR_CORRUPT;
        }

        if (c == 0U) {
            total_phrases = phrases;
            dict_bits = bits;
            hc->dict_bits = dict_bits;
            uint32_t max_possible = cdic_count * (1U << dict_bits);
            if (total_phrases > max_possible) {
                total_phrases = max_possible;
            }
            if (total_phrases == 0U) {
                k93_huffcdic_free(hc);
                return K93_MOBI_ERR_CORRUPT;
            }
            hc->entries = (k93_cdic_entry_t *)calloc((size_t)total_phrases, sizeof(k93_cdic_entry_t));
            if (!hc->entries) {
                k93_huffcdic_free(hc);
                return K93_MOBI_ERR_OOM;
            }
            hc->entry_count = total_phrases;
        }

        uint32_t per_rec = 1U << dict_bits;
        uint32_t base_idx = c * per_rec;
        if (base_idx >= total_phrases) break;

        uint32_t n = total_phrases - base_idx;
        if (n > per_rec) n = per_rec;
        if ((size_t)hdr_len + (size_t)n * 2U > clen) {
            n = (uint32_t)((clen - (size_t)hdr_len) / 2U);
        }

        const uint8_t *base_ptr = cdata + hdr_len;
        size_t avail = clen - (size_t)hdr_len;

        for (uint32_t j = 0; j < n; j++) {
            uint16_t rel_off = k93_be16(base_ptr + (size_t)j * 2U);
            if ((size_t)rel_off + 2U > avail) {
                k93_huffcdic_free(hc);
                return K93_MOBI_ERR_CORRUPT;
            }
            uint16_t blen = k93_be16(base_ptr + rel_off);
            uint16_t slen = (uint16_t)(blen & 0x7FFFU);
            uint8_t is_raw = (uint8_t)((blen & 0x8000U) != 0U ? 1U : 0U);
            if ((size_t)rel_off + 2U + (size_t)slen > avail) {
                k93_huffcdic_free(hc);
                return K93_MOBI_ERR_CORRUPT;
            }
            k93_cdic_entry_t *e = &hc->entries[base_idx + j];
            e->raw_ptr = base_ptr + rel_off + 2U;
            e->raw_len = slen;
            e->is_raw = is_raw;
        }
    }

    return (hc->entry_count > 0U) ? K93_MOBI_OK : K93_MOBI_ERR_CORRUPT;
}

static inline uint32_t k93_peek_bits32(const uint8_t *src, size_t src_len, size_t bit_pos) {
    size_t byte_pos = bit_pos >> 3;
    unsigned shift = (unsigned)(bit_pos & 7U);
    uint64_t val = 0ULL;
    for (size_t k = 0; k < 5U; k++) {
        val <<= 8;
        if (byte_pos + k < src_len) {
            val |= (uint64_t)src[byte_pos + k];
        }
    }
    return (uint32_t)((val >> (8U - shift)) & 0xFFFFFFFFULL);
}

static k93_mobi_error_t k93_huffcdic_unpack_slice(k93_huffcdic_t *hc,
                                                  const uint8_t *src,
                                                  size_t src_len,
                                                  k93_bytebuf_t *out,
                                                  int depth) {
    if (depth > K93_MOBI_MAX_HUFF_DEPTH) {
        return K93_MOBI_ERR_CORRUPT;
    }

    size_t total_bits = src_len * 8U;
    size_t bit_pos = 0U;

    while (bit_pos < total_bits) {
        uint32_t r = k93_peek_bits32(src, src_len, bit_pos);
        uint32_t t1 = hc->dict1[r >> 24];
        uint32_t codelen = t1 & 0x1FU;
        uint64_t maxcode;

        if (codelen == 0U) {
            return K93_MOBI_ERR_CORRUPT;
        }
        if (bit_pos + (size_t)codelen > total_bits) {
            /* Remaining bits are trailing padding */
            break;
        }

        if ((t1 & 0x80U) != 0U) {
            maxcode = (((uint64_t)(t1 >> 8) + 1ULL) << (32U - codelen)) - 1ULL;
        } else {
            while (codelen <= 32U && (uint64_t)r < hc->mincode[codelen]) {
                codelen++;
                if (bit_pos + (size_t)codelen > total_bits) {
                    return K93_MOBI_OK;
                }
            }
            if (codelen > 32U) {
                return K93_MOBI_ERR_CORRUPT;
            }
            maxcode = hc->maxcode[codelen];
        }

        bit_pos += (size_t)codelen;

        if ((uint64_t)r > maxcode) {
            return K93_MOBI_ERR_CORRUPT;
        }

        uint32_t index = (uint32_t)((maxcode - (uint64_t)r) >> (32U - codelen));
        if (index >= hc->entry_count) {
            return K93_MOBI_ERR_CORRUPT;
        }

        k93_cdic_entry_t *e = &hc->entries[index];
        if (e->is_raw) {
            if (k93_bb_append_bytes(out, e->raw_ptr, e->raw_len) != 0) {
                return K93_MOBI_ERR_OOM;
            }
        } else if (e->cache_state == 2U) {
            if (k93_bb_append_bytes(out, e->cached_ptr, e->cached_len) != 0) {
                return K93_MOBI_ERR_OOM;
            }
        } else {
            if (e->cache_state == 1U) {
                /* Cycle detected in CDIC entries */
                return K93_MOBI_ERR_CORRUPT;
            }
            e->cache_state = 1U;
            size_t before_len = out->len;
            k93_mobi_error_t err = k93_huffcdic_unpack_slice(hc, e->raw_ptr, e->raw_len, out, depth + 1);
            if (err != K93_MOBI_OK) {
                e->cache_state = 0U;
                return err;
            }
            size_t expanded_len = out->len - before_len;
            if (hc->cache_bytes_used + expanded_len <= K93_MOBI_MAX_CDIC_CACHE && expanded_len > 0U) {
                uint8_t *copy = (uint8_t *)malloc(expanded_len);
                if (copy) {
                    memcpy(copy, out->data + before_len, expanded_len);
                    e->cached_ptr = copy;
                    e->cached_len = expanded_len;
                    e->cache_state = 2U;
                    hc->cache_bytes_used += expanded_len;
                } else {
                    e->cache_state = 0U;
                }
            } else {
                e->cache_state = 0U;
            }
        }
    }

    return K93_MOBI_OK;
}

/* ---------- Full Text Decompression ---------- */

k93_mobi_error_t k93_mobi_decompress_text(const uint8_t *file_data,
                                          size_t file_len,
                                          const k93_mobi_info_t *info,
                                          uint8_t **out_text,
                                          size_t *out_len) {
    return k93_mobi_decompress_text_prefix(file_data, file_len, info, 0U, out_text, out_len);
}

k93_mobi_error_t k93_mobi_decompress_text_prefix(const uint8_t *file_data,
                                                 size_t file_len,
                                                 const k93_mobi_info_t *info,
                                                 uint32_t max_records,
                                                 uint8_t **out_text,
                                                 size_t *out_len) {
    if (!file_data || !info || !out_text || !out_len) {
        return K93_MOBI_ERR_CORRUPT;
    }
    *out_text = NULL;
    *out_len = 0U;

    if (info->encryption_type != 0U) {
        return K93_MOBI_ERR_DRM;
    }

    uint32_t rec_cnt = info->text_record_count;
    if (rec_cnt == 0U || info->num_records <= 1U) {
        uint8_t *empty = (uint8_t *)calloc(1U, 1U);
        if (!empty) return K93_MOBI_ERR_OOM;
        *out_text = empty;
        *out_len = 0U;
        return K93_MOBI_OK;
    }
    if (rec_cnt > (uint32_t)(info->num_records - 1U)) {
        rec_cnt = (uint32_t)(info->num_records - 1U);
    }
    if (max_records > 0U && rec_cnt > max_records) {
        rec_cnt = max_records;
    }

    k93_huffcdic_t hc;
    int use_huff = (info->compression == K93_MOBI_COMP_HUFFCDIC);
    if (use_huff) {
        k93_mobi_error_t herr = k93_huffcdic_init(file_data, file_len, info, &hc);
        if (herr != K93_MOBI_OK) {
            return herr;
        }
    }

    k93_bytebuf_t bb;
    memset(&bb, 0, sizeof(bb));
    bb.limit = K93_MOBI_MAX_DECOMP_BYTES;

    size_t init_cap = (max_records > 0U)
        ? ((size_t)rec_cnt * (size_t)(info->record_size > 0 ? info->record_size : 4096U))
        : (size_t)info->text_length;
    if (init_cap == 0U) {
        init_cap = (size_t)rec_cnt * (size_t)(info->record_size > 0 ? info->record_size : 4096U);
    }
    if (init_cap > K93_MOBI_MAX_DECOMP_BYTES) {
        init_cap = K93_MOBI_MAX_DECOMP_BYTES;
    }
    if (init_cap > 0U && k93_bb_reserve(&bb, init_cap) != 0) {
        /* Fallback to smaller initial reservation */
        if (k93_bb_reserve(&bb, 65536U) != 0) {
            if (use_huff) k93_huffcdic_free(&hc);
            return K93_MOBI_ERR_OOM;
        }
    }

    k93_mobi_error_t err = K93_MOBI_OK;
    for (uint32_t i = 1U; i <= rec_cnt; i++) {
        const k93_pdb_record_t *rec = &info->records[i];
        if ((size_t)rec->offset > file_len || (size_t)rec->length > file_len - (size_t)rec->offset) {
            err = K93_MOBI_ERR_CORRUPT;
            break;
        }

        const uint8_t *rdata = file_data + rec->offset;
        size_t rlen = k93_mobi_strip_trailing_data(rdata, rec->length, info->extra_data_flags);

        if (info->compression == K93_MOBI_COMP_NONE) {
            if (k93_bb_append_bytes(&bb, rdata, rlen) != 0) {
                err = K93_MOBI_ERR_OOM;
                break;
            }
        } else if (info->compression == K93_MOBI_COMP_PALMDOC) {
            err = k93_palmdoc_append(rdata, rlen, &bb);
            if (err != K93_MOBI_OK) break;
        } else if (use_huff) {
            err = k93_huffcdic_unpack_slice(&hc, rdata, rlen, &bb, 0);
            if (err != K93_MOBI_OK) break;
        } else {
            err = K93_MOBI_ERR_UNSUPPORTED;
            break;
        }
    }

    if (use_huff) {
        k93_huffcdic_free(&hc);
    }

    if (err != K93_MOBI_OK) {
        free(bb.data);
        return err;
    }

    /* Trim to declared text_length if decompression produced trailing padding bytes */
    if (info->text_length > 0U && bb.len > (size_t)info->text_length) {
        bb.len = (size_t)info->text_length;
    }

    if (!bb.data) {
        bb.data = (uint8_t *)calloc(1U, 1U);
        if (!bb.data) return K93_MOBI_ERR_OOM;
    } else {
        bb.data[bb.len] = '\0';
    }

    *out_text = bb.data;
    *out_len = bb.len;
    return K93_MOBI_OK;
}

/* ---------- Image & Cover Extraction ---------- */

int k93_mobi_get_image_record(const uint8_t *file_data,
                              size_t file_len,
                              const k93_mobi_info_t *info,
                              uint32_t image_offset,
                              const uint8_t **out_ptr,
                              size_t *out_len) {
    if (out_ptr) *out_ptr = NULL;
    if (out_len) *out_len = 0U;
    if (!file_data || !info || info->first_image_index == 0xFFFFFFFFU) {
        return 0;
    }
    if (image_offset > 0xFFFFU || info->first_image_index >= (uint32_t)info->num_records) {
        return 0;
    }
    uint32_t rec_idx = info->first_image_index + image_offset;
    if (rec_idx >= (uint32_t)info->num_records) {
        return 0;
    }

    const k93_pdb_record_t *rec = &info->records[rec_idx];
    if (rec->length == 0U || (size_t)rec->offset > file_len ||
        (size_t)rec->length > file_len - (size_t)rec->offset) {
        return 0;
    }

    const uint8_t *ptr = file_data + rec->offset;
    if (!k93_is_image_magic(ptr, rec->length)) {
        return 0;
    }

    if (out_ptr) *out_ptr = ptr;
    if (out_len) *out_len = rec->length;
    return 1;
}

int k93_mobi_get_cover_image(const uint8_t *file_data,
                             size_t file_len,
                             const k93_mobi_info_t *info,
                             const uint8_t **out_ptr,
                             size_t *out_len) {
    if (out_ptr) *out_ptr = NULL;
    if (out_len) *out_len = 0U;
    if (!file_data || !info || info->first_image_index == 0xFFFFFFFFU) {
        return 0;
    }

    if (info->has_cover_offset &&
        k93_mobi_get_image_record(file_data, file_len, info, info->cover_offset, out_ptr, out_len)) {
        return 1;
    }
    if (info->has_thumb_offset &&
        k93_mobi_get_image_record(file_data, file_len, info, info->thumb_offset, out_ptr, out_len)) {
        return 1;
    }
    /* Fallback: first image record at first_image_index */
    if (k93_mobi_get_image_record(file_data, file_len, info, 0U, out_ptr, out_len)) {
        return 1;
    }
    return 0;
}

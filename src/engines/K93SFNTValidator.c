#include "K93SFNTValidator.h"

#include <limits.h>
#include <stdio.h>
#include <string.h>

#define K93_SFNT_TAG_WOFF 0x774F4646u /* 'wOFF' */
#define K93_SFNT_TAG_WOF2 0x774F4632u /* 'wOF2' */
#define K93_SFNT_TAG_TTCF 0x74746366u /* 'ttcf' */
#define K93_SFNT_TAG_FVAR 0x66766172u /* 'fvar' */
#define K93_SFNT_TAG_NAME 0x6E616D65u /* 'name' */

#define K93_SFNT_MAX_TABLES       512u
#define K93_SFNT_MAX_NAME_RECORDS 4096u
#define K93_SFNT_RAW_STR_BUF_LEN  512u

/* Standard Apple MacRoman high bytes (0x80..0xFF) mapped to Unicode BMP code points. */
static const uint16_t kMacRomanHigh[128] = {
    0x00C4, 0x00C5, 0x00C7, 0x00C9, 0x00D1, 0x00D6, 0x00DC, 0x00E1,
    0x00E0, 0x00E2, 0x00E4, 0x00E3, 0x00E5, 0x00E7, 0x00E9, 0x00E8,
    0x00EA, 0x00EB, 0x00ED, 0x00EC, 0x00EE, 0x00EF, 0x00F1, 0x00F3,
    0x00F2, 0x00F4, 0x00F6, 0x00F5, 0x00FA, 0x00F9, 0x00FB, 0x00FC,
    0x2020, 0x00B0, 0x00A2, 0x00A3, 0x00A7, 0x2022, 0x00B6, 0x00DF,
    0x00AE, 0x00A9, 0x2122, 0x00B4, 0x00A8, 0x2260, 0x00C6, 0x00D8,
    0x221E, 0x00B1, 0x2264, 0x2265, 0x00A5, 0x00B5, 0x2202, 0x2211,
    0x220F, 0x03C0, 0x222B, 0x00AA, 0x00BA, 0x03A9, 0x00E6, 0x00F8,
    0x00BF, 0x00A1, 0x00AC, 0x221A, 0x0192, 0x2248, 0x2206, 0x00AB,
    0x00BB, 0x2026, 0x00A0, 0x00C0, 0x00C3, 0x00D5, 0x0152, 0x0153,
    0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0x00F7, 0x25CA,
    0x00FF, 0x0178, 0x2044, 0x20AC, 0x2039, 0x203A, 0xFB01, 0xFB02,
    0x2021, 0x00B7, 0x201A, 0x201E, 0x2030, 0x00C2, 0x00CA, 0x00C1,
    0x00CB, 0x00C8, 0x00CD, 0x00CE, 0x00CF, 0x00CC, 0x00D3, 0x00D4,
    0xF8FF, 0x00D2, 0x00DA, 0x00DB, 0x00D9, 0x0131, 0x02C6, 0x02DC,
    0x00AF, 0x02D8, 0x02D9, 0x02DA, 0x00B8, 0x02DD, 0x02DB, 0x02C7
};

typedef struct {
    bool           is_file;
    FILE          *fp;
    const uint8_t *mem;
    uint64_t       total_len;
} k93_sfnt_reader_t;

static uint16_t k93_be16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

static uint32_t k93_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) |
           ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  |
           (uint32_t)p[3];
}

static void k93_set_err(char *err_buf, size_t err_buf_size, const char *msg) {
    if (!err_buf || err_buf_size == 0) {
        return;
    }
    if (!msg) {
        err_buf[0] = '\0';
        return;
    }
    size_t n = strlen(msg);
    if (n >= err_buf_size) {
        n = err_buf_size - 1;
    }
    memcpy(err_buf, msg, n);
    err_buf[n] = '\0';
}

static void k93_copy_str(char *dst, size_t dst_size, const char *src) {
    if (!dst || dst_size == 0) {
        return;
    }
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t n = strlen(src);
    if (n >= dst_size) {
        n = dst_size - 1;
    }
    memcpy(dst, src, n);
    dst[n] = '\0';
}

static bool k93_reader_read_at(const k93_sfnt_reader_t *r,
                               uint64_t offset,
                               void *dst,
                               size_t len) {
    if (!r || !dst) {
        return false;
    }
    if (offset > r->total_len || len > r->total_len - offset) {
        return false;
    }
    if (len == 0) {
        return true;
    }
    if (!r->is_file) {
        if (!r->mem) {
            return false;
        }
        memcpy(dst, r->mem + (size_t)offset, len);
        return true;
    }
    if (!r->fp || offset > (uint64_t)LONG_MAX) {
        return false;
    }
    if (fseek(r->fp, (long)offset, SEEK_SET) != 0) {
        return false;
    }
    return fread(dst, 1, len, r->fp) == len;
}

static size_t k93_append_utf8(char *dst, size_t dst_size, size_t pos, uint32_t cp) {
    if (cp == 0 || cp < 0x20u || cp == 0x7Fu) {
        return pos;
    }
    if (cp < 0x80u) {
        if (pos + 1 < dst_size) {
            dst[pos++] = (char)cp;
        }
    } else if (cp < 0x800u) {
        if (pos + 2 < dst_size) {
            dst[pos++] = (char)(0xC0u | (cp >> 6));
            dst[pos++] = (char)(0x80u | (cp & 0x3Fu));
        }
    } else if (cp < 0x10000u) {
        if (pos + 3 < dst_size) {
            dst[pos++] = (char)(0xE0u | (cp >> 12));
            dst[pos++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
            dst[pos++] = (char)(0x80u | (cp & 0x3Fu));
        }
    } else if (cp <= 0x10FFFFu) {
        if (pos + 4 < dst_size) {
            dst[pos++] = (char)(0xF0u | (cp >> 18));
            dst[pos++] = (char)(0x80u | ((cp >> 12) & 0x3Fu));
            dst[pos++] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
            dst[pos++] = (char)(0x80u | (cp & 0x3Fu));
        }
    }
    return pos;
}

static void k93_trim_ascii_spaces(char *buf) {
    if (!buf) {
        return;
    }
    size_t len = strlen(buf);
    size_t start = 0;
    while (start < len && (buf[start] == ' ' || buf[start] == '\t' || buf[start] == '\r' || buf[start] == '\n')) {
        start++;
    }
    while (len > start && (buf[len - 1] == ' ' || buf[len - 1] == '\t' || buf[len - 1] == '\r' || buf[len - 1] == '\n')) {
        len--;
    }
    size_t out_len = len - start;
    if (start > 0 && out_len > 0) {
        memmove(buf, buf + start, out_len);
    }
    buf[out_len] = '\0';
}

static size_t k93_decode_utf16be_to_utf8(const uint8_t *raw, size_t raw_len,
                                         char *dst, size_t dst_size) {
    if (!dst || dst_size == 0) {
        return 0;
    }
    size_t pos = 0;
    size_t i = 0;
    while (i + 1 < raw_len) {
        uint32_t u1 = k93_be16(raw + i);
        i += 2;
        uint32_t cp = u1;
        if (u1 >= 0xD800u && u1 <= 0xDBFFu && i + 1 < raw_len) {
            uint32_t u2 = k93_be16(raw + i);
            if (u2 >= 0xDC00u && u2 <= 0xDFFFu) {
                i += 2;
                cp = 0x10000u + (((u1 - 0xD800u) << 10) | (u2 - 0xDC00u));
            }
        }
        pos = k93_append_utf8(dst, dst_size, pos, cp);
    }
    dst[pos] = '\0';
    k93_trim_ascii_spaces(dst);
    return strlen(dst);
}

static size_t k93_decode_macroman_to_utf8(const uint8_t *raw, size_t raw_len,
                                          char *dst, size_t dst_size) {
    if (!dst || dst_size == 0) {
        return 0;
    }
    size_t pos = 0;
    for (size_t i = 0; i < raw_len; i++) {
        uint8_t b = raw[i];
        uint32_t cp = (b < 0x80u) ? (uint32_t)b : (uint32_t)kMacRomanHigh[b - 0x80u];
        pos = k93_append_utf8(dst, dst_size, pos, cp);
    }
    dst[pos] = '\0';
    k93_trim_ascii_spaces(dst);
    return strlen(dst);
}

static void k93_synthesize_postscript_name(const char *family,
                                           const char *style,
                                           char *dst,
                                           size_t dst_size) {
    if (!dst || dst_size == 0) {
        return;
    }
    size_t pos = 0;
    if (family) {
        for (size_t i = 0; family[i] != '\0' && pos + 1 < dst_size; i++) {
            unsigned char c = (unsigned char)family[i];
            if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                (c >= '0' && c <= '9') || c == '_' || c == '-') {
                dst[pos++] = (char)c;
            }
        }
    }
    if (style && style[0] != '\0' && strcmp(style, "Regular") != 0 && pos + 2 < dst_size) {
        dst[pos++] = '-';
        for (size_t i = 0; style[i] != '\0' && pos + 1 < dst_size; i++) {
            unsigned char c = (unsigned char)style[i];
            if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                (c >= '0' && c <= '9') || c == '_') {
                dst[pos++] = (char)c;
            }
        }
    }
    if (pos == 0 && dst_size > 1) {
        k93_copy_str(dst, dst_size, "CustomFont");
        return;
    }
    dst[pos] = '\0';
}

static int k93_name_record_priority(uint16_t platform_id,
                                    uint16_t encoding_id,
                                    uint16_t language_id,
                                    bool *out_is_utf16be) {
    if (platform_id == 3u && (encoding_id == 1u || encoding_id == 10u)) {
        *out_is_utf16be = true;
        return (language_id == 0x0409u) ? 40 : 30;
    }
    if (platform_id == 0u) {
        *out_is_utf16be = true;
        return 25;
    }
    if (platform_id == 1u && encoding_id == 0u) {
        *out_is_utf16be = false;
        return (language_id == 0u) ? 20 : 10;
    }
    return 0;
}

static k93_sfnt_status_t k93_parse_name_table(const k93_sfnt_reader_t *r,
                                              uint32_t name_offset,
                                              uint32_t name_length,
                                              k93_sfnt_info_t *info,
                                              char *err_buf,
                                              size_t err_buf_size) {
    if (name_length < 6u) {
        k93_set_err(err_buf, err_buf_size, "Truncated SFNT 'name' table header.");
        return K93_SFNT_ERR_CORRUPT;
    }

    uint8_t hdr[6];
    if (!k93_reader_read_at(r, (uint64_t)name_offset, hdr, sizeof(hdr))) {
        k93_set_err(err_buf, err_buf_size, "Failed to read SFNT 'name' table header.");
        return K93_SFNT_ERR_TRUNCATED;
    }

    uint16_t format = k93_be16(hdr);
    uint16_t count = k93_be16(hdr + 2);
    uint16_t string_offset = k93_be16(hdr + 4);

    if (format > 1u) {
        k93_set_err(err_buf, err_buf_size, "Unsupported SFNT 'name' table format.");
        return K93_SFNT_ERR_CORRUPT;
    }
    if ((uint64_t)6u + (uint64_t)count * 12u > (uint64_t)name_length ||
        (uint64_t)string_offset > (uint64_t)name_length) {
        k93_set_err(err_buf, err_buf_size, "Corrupt SFNT 'name' table directory bounds.");
        return K93_SFNT_ERR_CORRUPT;
    }

    uint16_t scan_count = count;
    if (scan_count > K93_SFNT_MAX_NAME_RECORDS) {
        scan_count = K93_SFNT_MAX_NAME_RECORDS;
    }

    int best_family_prio = 0;
    int best_style_prio = 0;
    int best_ps_prio = 0;

    uint8_t raw[K93_SFNT_RAW_STR_BUF_LEN];
    char decoded[256];

    for (uint16_t i = 0; i < scan_count; i++) {
        uint8_t rec[12];
        uint64_t rec_off = (uint64_t)name_offset + 6u + (uint64_t)i * 12u;
        if (!k93_reader_read_at(r, rec_off, rec, sizeof(rec))) {
            k93_set_err(err_buf, err_buf_size, "Truncated SFNT 'name' table record.");
            return K93_SFNT_ERR_TRUNCATED;
        }

        uint16_t platform_id = k93_be16(rec);
        uint16_t encoding_id = k93_be16(rec + 2);
        uint16_t language_id = k93_be16(rec + 4);
        uint16_t name_id     = k93_be16(rec + 6);
        uint16_t str_len     = k93_be16(rec + 8);
        uint16_t str_off     = k93_be16(rec + 10);

        if (name_id != 1u && name_id != 2u && name_id != 6u && name_id != 16u && name_id != 17u) {
            continue;
        }
        if (str_len == 0u) {
            continue;
        }

        bool is_utf16be = false;
        int prio = k93_name_record_priority(platform_id, encoding_id, language_id, &is_utf16be);
        if (prio <= 0) {
            continue;
        }

        /* Prefer Typographic Family/Subfamily (16/17) over legacy (1/2) when present. */
        int eff_prio = prio + ((name_id == 16u || name_id == 17u) ? 100 : 0);

        if ((name_id == 1u || name_id == 16u) && eff_prio <= best_family_prio) {
            continue;
        }
        if ((name_id == 2u || name_id == 17u) && eff_prio <= best_style_prio) {
            continue;
        }
        if (name_id == 6u && eff_prio <= best_ps_prio) {
            continue;
        }

        uint64_t rel_start = (uint64_t)string_offset + (uint64_t)str_off;
        if (rel_start > (uint64_t)name_length || (uint64_t)str_len > (uint64_t)name_length - rel_start) {
            continue;
        }

        size_t to_read = (size_t)str_len;
        if (to_read > sizeof(raw)) {
            to_read = is_utf16be ? (sizeof(raw) & ~(size_t)1u) : sizeof(raw);
        }

        if (!k93_reader_read_at(r, (uint64_t)name_offset + rel_start, raw, to_read)) {
            continue;
        }

        size_t dec_len = is_utf16be
            ? k93_decode_utf16be_to_utf8(raw, to_read, decoded, sizeof(decoded))
            : k93_decode_macroman_to_utf8(raw, to_read, decoded, sizeof(decoded));
        if (dec_len == 0u) {
            continue;
        }

        if (name_id == 1u || name_id == 16u) {
            best_family_prio = eff_prio;
            k93_copy_str(info->family_name, sizeof(info->family_name), decoded);
        } else if (name_id == 2u || name_id == 17u) {
            best_style_prio = eff_prio;
            k93_copy_str(info->style_name, sizeof(info->style_name), decoded);
        } else if (name_id == 6u) {
            best_ps_prio = eff_prio;
            k93_copy_str(info->postscript_name, sizeof(info->postscript_name), decoded);
        }
    }

    if (info->family_name[0] == '\0') {
        k93_set_err(err_buf, err_buf_size, "Font 'name' table is missing a readable family name.");
        return K93_SFNT_ERR_MISSING_NAME;
    }
    if (info->style_name[0] == '\0') {
        k93_copy_str(info->style_name, sizeof(info->style_name), "Regular");
    }
    if (info->postscript_name[0] == '\0') {
        k93_synthesize_postscript_name(info->family_name,
                                       info->style_name,
                                       info->postscript_name,
                                       sizeof(info->postscript_name));
    }
    return K93_SFNT_OK;
}

static k93_sfnt_status_t k93_sfnt_validate_reader(const k93_sfnt_reader_t *r,
                                                  k93_sfnt_info_t *out_info,
                                                  char *err_buf,
                                                  size_t err_buf_size) {
    k93_sfnt_info_t local_info;
    memset(&local_info, 0, sizeof(local_info));
    k93_sfnt_info_t *info = out_info ? out_info : &local_info;
    memset(info, 0, sizeof(*info));
    info->file_size = r->total_len;

    if (err_buf && err_buf_size > 0) {
        err_buf[0] = '\0';
    }

    if (r->total_len < 4u) {
        k93_set_err(err_buf, err_buf_size, "Font file is truncated (fewer than 4 bytes).");
        return K93_SFNT_ERR_TRUNCATED;
    }

    uint8_t magic[4];
    if (!k93_reader_read_at(r, 0, magic, sizeof(magic))) {
        k93_set_err(err_buf, err_buf_size, "Failed to read SFNT font header.");
        return K93_SFNT_ERR_IO;
    }

    uint32_t sfnt_ver = k93_be32(magic);
    info->sfnt_version = sfnt_ver;

    if (sfnt_ver == K93_SFNT_TAG_WOFF) {
        k93_set_err(err_buf, err_buf_size, "WOFF web fonts are not supported; please upload a static .ttf or .otf file.");
        return K93_SFNT_ERR_WOFF;
    }
    if (sfnt_ver == K93_SFNT_TAG_WOF2) {
        k93_set_err(err_buf, err_buf_size, "WOFF2 web fonts are not supported; please upload a static .ttf or .otf file.");
        return K93_SFNT_ERR_WOFF2;
    }
    if (sfnt_ver == K93_SFNT_TAG_TTCF) {
        k93_set_err(err_buf, err_buf_size, "TrueType Collection (.ttc) files are not supported; upload individual static .ttf or .otf files.");
        return K93_SFNT_ERR_UNSUPPORTED;
    }
    if (sfnt_ver != K93_SFNT_VERSION_TRUETYPE &&
        sfnt_ver != K93_SFNT_VERSION_OTTO &&
        sfnt_ver != K93_SFNT_VERSION_TRUE) {
        k93_set_err(err_buf, err_buf_size, "Unsupported font header: expected static TrueType (.ttf) or OpenType (.otf) SFNT file.");
        return K93_SFNT_ERR_UNSUPPORTED;
    }

    info->is_opentype_cff = (sfnt_ver == K93_SFNT_VERSION_OTTO);

    if (r->total_len < 12u) {
        k93_set_err(err_buf, err_buf_size, "SFNT offset table is truncated.");
        return K93_SFNT_ERR_TRUNCATED;
    }

    uint8_t offset_tbl[12];
    if (!k93_reader_read_at(r, 0, offset_tbl, sizeof(offset_tbl))) {
        k93_set_err(err_buf, err_buf_size, "Failed to read SFNT offset table.");
        return K93_SFNT_ERR_IO;
    }

    uint16_t num_tables = k93_be16(offset_tbl + 4);
    info->num_tables = num_tables;

    if (num_tables == 0u || num_tables > K93_SFNT_MAX_TABLES) {
        k93_set_err(err_buf, err_buf_size, "Corrupt SFNT table directory count.");
        return K93_SFNT_ERR_CORRUPT;
    }

    uint64_t dir_end = 12u + (uint64_t)num_tables * 16u;
    if (dir_end > r->total_len) {
        k93_set_err(err_buf, err_buf_size, "Truncated SFNT table directory.");
        return K93_SFNT_ERR_TRUNCATED;
    }

    uint32_t name_offset = 0;
    uint32_t name_length = 0;

    for (uint16_t i = 0; i < num_tables; i++) {
        uint8_t rec[16];
        uint64_t rec_off = 12u + (uint64_t)i * 16u;
        if (!k93_reader_read_at(r, rec_off, rec, sizeof(rec))) {
            k93_set_err(err_buf, err_buf_size, "Failed to read SFNT table directory entry.");
            return K93_SFNT_ERR_TRUNCATED;
        }

        uint32_t tag    = k93_be32(rec);
        uint32_t offset = k93_be32(rec + 8);
        uint32_t length = k93_be32(rec + 12);

        if ((uint64_t)offset < 12u ||
            (uint64_t)offset > r->total_len ||
            (uint64_t)length > r->total_len - (uint64_t)offset) {
            k93_set_err(err_buf, err_buf_size, "SFNT table offset or length exceeds file size.");
            return K93_SFNT_ERR_TRUNCATED;
        }

        if (tag == K93_SFNT_TAG_FVAR) {
            info->has_fvar = true;
            k93_set_err(err_buf, err_buf_size,
                        "Variable fonts (fvar table) are not supported on iOS 8 CoreText; upload static .ttf or .otf weights instead.");
            return K93_SFNT_ERR_VARIABLE_FONT;
        }

        if (tag == K93_SFNT_TAG_NAME) {
            info->has_name_table = true;
            name_offset = offset;
            name_length = length;
        }
    }

    if (!info->has_name_table) {
        k93_set_err(err_buf, err_buf_size, "SFNT font is missing required 'name' table.");
        return K93_SFNT_ERR_MISSING_NAME;
    }

    return k93_parse_name_table(r, name_offset, name_length, info, err_buf, err_buf_size);
}

k93_sfnt_status_t k93_sfnt_validate_memory(const uint8_t *data,
                                           size_t len,
                                           k93_sfnt_info_t *out_info,
                                           char *err_buf,
                                           size_t err_buf_size) {
    if (!data && len > 0) {
        k93_set_err(err_buf, err_buf_size, "Invalid NULL font buffer.");
        return K93_SFNT_ERR_INVALID_ARG;
    }

    k93_sfnt_reader_t reader;
    reader.is_file = false;
    reader.fp = NULL;
    reader.mem = data;
    reader.total_len = (uint64_t)len;
    return k93_sfnt_validate_reader(&reader, out_info, err_buf, err_buf_size);
}

k93_sfnt_status_t k93_sfnt_validate_file(const char *file_path,
                                         k93_sfnt_info_t *out_info,
                                         char *err_buf,
                                         size_t err_buf_size) {
    if (!file_path || file_path[0] == '\0') {
        k93_set_err(err_buf, err_buf_size, "Invalid font file path.");
        return K93_SFNT_ERR_INVALID_ARG;
    }

    FILE *fp = fopen(file_path, "rb");
    if (!fp) {
        k93_set_err(err_buf, err_buf_size, "Unable to open font file.");
        return K93_SFNT_ERR_IO;
    }

    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        k93_set_err(err_buf, err_buf_size, "Unable to determine font file size.");
        return K93_SFNT_ERR_IO;
    }

    long sz = ftell(fp);
    if (sz < 0) {
        fclose(fp);
        k93_set_err(err_buf, err_buf_size, "Unable to determine font file size.");
        return K93_SFNT_ERR_IO;
    }

    k93_sfnt_reader_t reader;
    reader.is_file = true;
    reader.fp = fp;
    reader.mem = NULL;
    reader.total_len = (uint64_t)sz;

    k93_sfnt_status_t status = k93_sfnt_validate_reader(&reader, out_info, err_buf, err_buf_size);
    fclose(fp);
    return status;
}

const char *k93_sfnt_status_string(k93_sfnt_status_t status) {
    switch (status) {
        case K93_SFNT_OK:                return "Valid static SFNT font";
        case K93_SFNT_ERR_INVALID_ARG:   return "Invalid argument";
        case K93_SFNT_ERR_IO:            return "Font file I/O error";
        case K93_SFNT_ERR_TRUNCATED:     return "Truncated or out-of-bounds SFNT file";
        case K93_SFNT_ERR_UNSUPPORTED:   return "Unsupported font format (expected static .ttf or .otf)";
        case K93_SFNT_ERR_WOFF:          return "WOFF web fonts are not supported; upload static .ttf or .otf";
        case K93_SFNT_ERR_WOFF2:         return "WOFF2 web fonts are not supported; upload static .ttf or .otf";
        case K93_SFNT_ERR_VARIABLE_FONT: return "Variable fonts (fvar table) are not supported on iOS 8";
        case K93_SFNT_ERR_CORRUPT:       return "Corrupt SFNT table structure";
        case K93_SFNT_ERR_MISSING_NAME:  return "Missing required SFNT 'name' table or family name";
    }
    return "Unknown font validation error";
}

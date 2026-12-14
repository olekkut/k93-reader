#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93SFNTValidator.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void put_be16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)((v >> 8) & 0xFFu);
    p[1] = (uint8_t)(v & 0xFFu);
}

static void put_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)((v >> 24) & 0xFFu);
    p[1] = (uint8_t)((v >> 16) & 0xFFu);
    p[2] = (uint8_t)((v >> 8) & 0xFFu);
    p[3] = (uint8_t)(v & 0xFFu);
}

/*
 * Builds a minimal SFNT 'name' table with up to 3 records (nameID 1, 2, 6).
 * When use_utf16be is non-zero, writes Platform 3 / Encoding 1 / Lang 0x0409 UTF-16BE.
 * Otherwise writes Platform 1 / Encoding 0 / Lang 0 MacRoman.
 */
static size_t build_name_table(uint8_t *dst,
                               size_t cap,
                               const char *family,
                               const char *style,
                               const char *postscript,
                               int use_utf16be) {
    const char *vals[3] = { family, style, postscript };
    uint16_t ids[3] = { 1u, 2u, 6u };
    uint16_t rec_count = 0;
    for (int i = 0; i < 3; i++) {
        if (vals[i] != NULL && vals[i][0] != '\0') {
            rec_count++;
        }
    }

    size_t hdr_size = 6u + (size_t)rec_count * 12u;
    CHECK(hdr_size <= cap, "name table header exceeds buffer");

    put_be16(dst + 0, 0u);          /* format 0 */
    put_be16(dst + 2, rec_count);   /* count */
    put_be16(dst + 4, (uint16_t)hdr_size); /* stringOffset */

    size_t str_cursor = 0;
    uint16_t rec_idx = 0;
    for (int i = 0; i < 3; i++) {
        if (vals[i] == NULL || vals[i][0] == '\0') {
            continue;
        }
        size_t slen = strlen(vals[i]);
        size_t enc_len = use_utf16be ? (slen * 2u) : slen;
        CHECK(hdr_size + str_cursor + enc_len <= cap, "name table strings exceed buffer");

        uint8_t *rec = dst + 6u + (size_t)rec_idx * 12u;
        put_be16(rec + 0, use_utf16be ? 3u : 1u);       /* platformID */
        put_be16(rec + 2, use_utf16be ? 1u : 0u);       /* encodingID */
        put_be16(rec + 4, use_utf16be ? 0x0409u : 0u);  /* languageID */
        put_be16(rec + 6, ids[i]);                      /* nameID */
        put_be16(rec + 8, (uint16_t)enc_len);           /* length */
        put_be16(rec + 10, (uint16_t)str_cursor);       /* offset */

        uint8_t *str_dst = dst + hdr_size + str_cursor;
        if (use_utf16be) {
            for (size_t j = 0; j < slen; j++) {
                put_be16(str_dst + j * 2u, (uint8_t)vals[i][j]);
            }
        } else {
            memcpy(str_dst, vals[i], slen);
        }
        str_cursor += enc_len;
        rec_idx++;
    }

    return hdr_size + str_cursor;
}

typedef struct {
    uint32_t tag;
    const uint8_t *data;
    size_t len;
} synth_table_t;

static size_t build_sfnt(uint8_t *dst,
                         size_t cap,
                         uint32_t sfnt_ver,
                         const synth_table_t *tables,
                         uint16_t num_tables) {
    size_t dir_size = 12u + (size_t)num_tables * 16u;
    CHECK(dir_size <= cap, "sfnt dir exceeds buffer");

    put_be32(dst + 0, sfnt_ver);
    put_be16(dst + 4, num_tables);
    put_be16(dst + 6, 0u);
    put_be16(dst + 8, 0u);
    put_be16(dst + 10, 0u);

    size_t offset = dir_size;
    for (uint16_t i = 0; i < num_tables; i++) {
        size_t padded = (tables[i].len + 3u) & ~(size_t)3u;
        CHECK(offset + padded <= cap, "sfnt body exceeds buffer");

        uint8_t *entry = dst + 12u + (size_t)i * 16u;
        put_be32(entry + 0, tables[i].tag);
        put_be32(entry + 4, 0u); /* checksum */
        put_be32(entry + 8, (uint32_t)offset);
        put_be32(entry + 12, (uint32_t)tables[i].len);

        memset(dst + offset, 0, padded);
        if (tables[i].data && tables[i].len > 0) {
            memcpy(dst + offset, tables[i].data, tables[i].len);
        }
        offset += padded;
    }
    return offset;
}

static void test_synthetic_fonts(void) {
    uint8_t name_buf[512];
    uint8_t font_buf[2048];
    uint8_t dummy_head[54];
    memset(dummy_head, 0, sizeof(dummy_head));
    uint8_t dummy_fvar[32];
    memset(dummy_fvar, 0, sizeof(dummy_fvar));

    k93_sfnt_info_t info;
    char err[256];

    /* 1. Valid synthetic static TTF (0x00010000 + Platform 3 UTF-16BE name table) */
    size_t name_len = build_name_table(name_buf, sizeof(name_buf),
                                       "BookSerif", "Bold Italic", "BookSerif-BoldItalic", 1);
    synth_table_t ttf_tables[2] = {
        { 0x68656164u /* 'head' */, dummy_head, sizeof(dummy_head) },
        { 0x6E616D65u /* 'name' */, name_buf, name_len },
    };
    size_t ttf_len = build_sfnt(font_buf, sizeof(font_buf), K93_SFNT_VERSION_TRUETYPE, ttf_tables, 2u);
    k93_sfnt_status_t st = k93_sfnt_validate_memory(font_buf, ttf_len, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_OK, "valid static TTF must pass");
    CHECK(info.sfnt_version == K93_SFNT_VERSION_TRUETYPE, "TTF sfnt_version mismatch");
    CHECK(!info.is_opentype_cff, "TTF must not be marked CFF");
    CHECK(!info.has_fvar && info.has_name_table, "TTF flags mismatch");
    CHECK(strcmp(info.family_name, "BookSerif") == 0, "TTF family_name mismatch");
    CHECK(strcmp(info.style_name, "Bold Italic") == 0, "TTF style_name mismatch");
    CHECK(strcmp(info.postscript_name, "BookSerif-BoldItalic") == 0, "TTF postscript_name mismatch");

    /* 2. Valid synthetic static OTF ('OTTO' + Platform 1 MacRoman fallback) */
    name_len = build_name_table(name_buf, sizeof(name_buf),
                                "QuietSans", "Regular", "QuietSans-Regular", 0);
    synth_table_t otf_tables[2] = {
        { 0x43464620u /* 'CFF ' */, dummy_head, 32 },
        { 0x6E616D65u /* 'name' */, name_buf, name_len },
    };
    size_t otf_len = build_sfnt(font_buf, sizeof(font_buf), K93_SFNT_VERSION_OTTO, otf_tables, 2u);
    st = k93_sfnt_validate_memory(font_buf, otf_len, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_OK, "valid static OTF must pass");
    CHECK(info.sfnt_version == K93_SFNT_VERSION_OTTO, "OTF sfnt_version mismatch");
    CHECK(info.is_opentype_cff, "OTF must be marked CFF");
    CHECK(strcmp(info.family_name, "QuietSans") == 0, "OTF family_name mismatch");
    CHECK(strcmp(info.style_name, "Regular") == 0, "OTF style_name mismatch");
    CHECK(strcmp(info.postscript_name, "QuietSans-Regular") == 0, "OTF postscript_name mismatch");

    /* 3. Valid Apple 'true' header without explicit postscript name -> synthesized PS name */
    name_len = build_name_table(name_buf, sizeof(name_buf),
                                "Apple Serif", "Italic", NULL, 1);
    synth_table_t true_tables[1] = {
        { 0x6E616D65u /* 'name' */, name_buf, name_len },
    };
    size_t true_len = build_sfnt(font_buf, sizeof(font_buf), K93_SFNT_VERSION_TRUE, true_tables, 1u);
    st = k93_sfnt_validate_memory(font_buf, true_len, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_OK, "valid 'true' SFNT must pass");
    CHECK(strcmp(info.family_name, "Apple Serif") == 0, "'true' family_name mismatch");
    CHECK(strcmp(info.postscript_name, "AppleSerif-Italic") == 0, "synthesized postscript_name mismatch");

    /* 4. Variable TTF containing 'fvar' table -> MUST reject! */
    name_len = build_name_table(name_buf, sizeof(name_buf),
                                "VarFont", "Regular", "VarFont-Regular", 1);
    synth_table_t var_tables[3] = {
        { 0x66766172u /* 'fvar' */, dummy_fvar, sizeof(dummy_fvar) },
        { 0x68656164u /* 'head' */, dummy_head, sizeof(dummy_head) },
        { 0x6E616D65u /* 'name' */, name_buf, name_len },
    };
    size_t var_len = build_sfnt(font_buf, sizeof(font_buf), K93_SFNT_VERSION_TRUETYPE, var_tables, 3u);
    st = k93_sfnt_validate_memory(font_buf, var_len, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_VARIABLE_FONT, "variable TTF with fvar MUST be rejected");
    CHECK(info.has_fvar, "info.has_fvar must be true on variable font");
    CHECK(strstr(err, "fvar") != NULL || strstr(err, "Variable") != NULL,
          "variable font rejection must provide clear diagnostic message");

    /* 5. WOFF ('wOFF') -> MUST reject! */
    const uint8_t woff_hdr[16] = { 'w', 'O', 'F', 'F', 0, 1, 0, 0, 0, 0, 0, 64, 0, 1, 0, 0 };
    st = k93_sfnt_validate_memory(woff_hdr, sizeof(woff_hdr), &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_WOFF, "WOFF must be rejected with K93_SFNT_ERR_WOFF");

    /* 6. WOFF2 ('wOF2') -> MUST reject! */
    const uint8_t wof2_hdr[16] = { 'w', 'O', 'F', '2', 0, 1, 0, 0, 0, 0, 0, 64, 0, 1, 0, 0 };
    st = k93_sfnt_validate_memory(wof2_hdr, sizeof(wof2_hdr), &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_WOFF2, "WOFF2 must be rejected with K93_SFNT_ERR_WOFF2");

    /* 7. TrueType Collection ('ttcf') -> MUST reject! */
    const uint8_t ttcf_hdr[16] = { 't', 't', 'c', 'f', 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 16 };
    st = k93_sfnt_validate_memory(ttcf_hdr, sizeof(ttcf_hdr), &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_UNSUPPORTED, "TTC collection must be rejected");

    /* 8. Truncated & corrupt headers -> MUST reject! */
    st = k93_sfnt_validate_memory(font_buf, 0u, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_TRUNCATED, "empty buffer must be rejected as truncated");

    st = k93_sfnt_validate_memory(font_buf, 8u, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_TRUNCATED, "8-byte SFNT header must be rejected as truncated");

    /* Truncate valid TTF right inside table directory */
    ttf_len = build_sfnt(font_buf, sizeof(font_buf), K93_SFNT_VERSION_TRUETYPE, ttf_tables, 2u);
    st = k93_sfnt_validate_memory(font_buf, 20u, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_TRUNCATED, "truncated table directory must be rejected");

    /* Truncate valid TTF right inside table body */
    st = k93_sfnt_validate_memory(font_buf, ttf_len - 10u, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_TRUNCATED, "out-of-bounds table body must be rejected");

    /* Zero tables -> corrupt */
    uint8_t zero_tables[12];
    put_be32(zero_tables, K93_SFNT_VERSION_TRUETYPE);
    put_be16(zero_tables + 4, 0u);
    memset(zero_tables + 6, 0, 6);
    st = k93_sfnt_validate_memory(zero_tables, sizeof(zero_tables), &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_CORRUPT, "num_tables==0 must be rejected as corrupt");

    /* Missing 'name' table */
    synth_table_t no_name_tables[1] = {
        { 0x68656164u /* 'head' */, dummy_head, sizeof(dummy_head) },
    };
    size_t no_name_len = build_sfnt(font_buf, sizeof(font_buf), K93_SFNT_VERSION_TRUETYPE, no_name_tables, 1u);
    st = k93_sfnt_validate_memory(font_buf, no_name_len, &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_MISSING_NAME, "SFNT without 'name' table must be rejected");

    /* Corrupt garbage magic */
    const uint8_t garbage[16] = { 'G', 'A', 'R', 'B', 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 };
    st = k93_sfnt_validate_memory(garbage, sizeof(garbage), &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_UNSUPPORTED, "garbage magic must be rejected");

    /* Non-existent file path */
    st = k93_sfnt_validate_file("/tmp/k93_definitely_nonexistent_font_file.ttf", &info, err, sizeof(err));
    CHECK(st == K93_SFNT_ERR_IO, "missing file must return K93_SFNT_ERR_IO");
}

int main(int argc, char **argv) {
    test_synthetic_fonts();

    int real_checked = 0;
    for (int i = 1; i < argc; i++) {
        k93_sfnt_info_t info;
        char err[256] = {0};
        k93_sfnt_status_t st = k93_sfnt_validate_file(argv[i], &info, err, sizeof(err));
        if (st != K93_SFNT_OK) {
            fprintf(stderr, "FAIL: bundled font %s rejected (%d: %s)\n", argv[i], (int)st, err);
            exit(1);
        }
        CHECK(!info.has_fvar, "bundled OFL font must not contain fvar");
        CHECK(info.has_name_table, "bundled OFL font must have name table");
        CHECK(info.family_name[0] != '\0', "bundled OFL font family_name empty");
        CHECK(info.style_name[0] != '\0', "bundled OFL font style_name empty");
        CHECK(info.postscript_name[0] != '\0', "bundled OFL font postscript_name empty");
        real_checked++;
    }
    CHECK(real_checked >= 8, "expected at least 8 bundled OFL TTF fonts passed on argv");

    printf("PASS: test_sfnt_validator (synthetic TTF/OTF/true + fvar/WOFF/WOFF2/TTC/corrupt rejections + %d real bundled OFL TTFs)\n",
           real_checked);
    return 0;
}

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93TextEncodingCore.h"
#include "K93XMLHelpers.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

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

static void test_charset_names(void) {
    CHECK(k93_codepage_from_charset_name("UTF-8") == K93CodepageUTF8, "UTF-8");
    CHECK(k93_codepage_from_charset_name(" utf8 ") == K93CodepageUTF8, "utf8");
    CHECK(k93_codepage_from_charset_name("Windows-1251") == K93CodepageWindows1251, "Windows-1251");
    CHECK(k93_codepage_from_charset_name("cp1251") == K93CodepageWindows1251, "cp1251");
    CHECK(k93_codepage_from_charset_name("KOI8-R") == K93CodepageKOI8R, "KOI8-R");
    CHECK(k93_codepage_from_charset_name("koi8_r") == K93CodepageKOI8R, "koi8_r");
    CHECK(k93_codepage_from_charset_name("windows-1250") == K93CodepageWindows1250, "windows-1250");
    CHECK(k93_codepage_from_charset_name("ISO-8859-2") == K93CodepageISO8859_2, "ISO-8859-2");
    CHECK(k93_codepage_from_charset_name("iso-8859-1") == K93CodepageISO8859_1, "iso-8859-1");
    CHECK(k93_codepage_from_charset_name("latin1") == K93CodepageISO8859_1 ||
          k93_codepage_from_charset_name("latin1") == K93CodepageWindows1252, "latin1");
    CHECK(k93_codepage_from_charset_name("bogus-999") == K93CodepageUnknown, "unknown");
}

static void test_declared_charset_extraction(void) {
    char cs[64];

    const char *xml1251 = "<?xml version=\"1.0\" encoding=\"Windows-1251\"?>\r\n<FictionBook/>";
    CHECK(k93_extract_declared_charset((const uint8_t *)xml1251, strlen(xml1251), cs, sizeof(cs)) == 1,
          "XML encoding extraction failed");
    CHECK(k93_codepage_from_charset_name(cs) == K93CodepageWindows1251, "XML encoding != 1251");

    const char *html5 = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head></html>";
    CHECK(k93_extract_declared_charset((const uint8_t *)html5, strlen(html5), cs, sizeof(cs)) == 1,
          "HTML5 meta charset extraction failed");
    CHECK(k93_codepage_from_charset_name(cs) == K93CodepageUTF8, "HTML5 charset != UTF-8");

    /* Real-world multiline HTML4 meta (content before http-equiv, matching real-world HTML4 files) */
    const char *html4_ml =
        "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">\r\n"
        "<html>\r\n<head>\r\n"
        "  <meta content=\"text/html; charset=windows-1251\"\r\n"
        " http-equiv=\"content-type\">\r\n"
        "</head><body></body></html>";
    CHECK(k93_extract_declared_charset((const uint8_t *)html4_ml, strlen(html4_ml), cs, sizeof(cs)) == 1,
          "Multiline HTML4 meta charset extraction failed");
    CHECK(k93_codepage_from_charset_name(cs) == K93CodepageWindows1251,
          "Multiline HTML4 meta charset != 1251");
}

static void test_decoding_and_heuristics(void) {
    size_t out_len = 0;

    /* 1. UTF-8 with BOM */
    const uint8_t utf8_bom[] = {0xEF, 0xBB, 0xBF, 'H', 'i', ' ', 0xD0, 0x9F, 0xD1, 0x80};
    CHECK(k93_detect_codepage(utf8_bom, sizeof(utf8_bom)) == K93CodepageUTF8, "UTF-8 BOM detect");
    char *s = k93_decode_data_to_utf8(utf8_bom, sizeof(utf8_bom), NULL, &out_len);
    CHECK(s != NULL && out_len == 7 && memcmp(s, "Hi \xD0\x9F\xD1\x80", 7) == 0, "UTF-8 BOM strip");
    free(s);

    /* 2. UTF-16LE with BOM ("OK") */
    const uint8_t utf16le[] = {0xFF, 0xFE, 'O', 0x00, 'K', 0x00, 0x1F, 0x04}; /* "OKП" */
    CHECK(k93_detect_codepage(utf16le, sizeof(utf16le)) == K93CodepageUTF16LE, "UTF-16LE BOM detect");
    s = k93_decode_data_to_utf8(utf16le, sizeof(utf16le), NULL, &out_len);
    CHECK(s != NULL && strcmp(s, "OK\xD0\x9F") == 0, "UTF-16LE decode");
    free(s);

    /* 3. UTF-16BE with BOM ("OKП") */
    const uint8_t utf16be[] = {0xFE, 0xFF, 0x00, 'O', 0x00, 'K', 0x04, 0x1F};
    CHECK(k93_detect_codepage(utf16be, sizeof(utf16be)) == K93CodepageUTF16BE, "UTF-16BE BOM detect");
    s = k93_decode_data_to_utf8(utf16be, sizeof(utf16be), NULL, &out_len);
    CHECK(s != NULL && strcmp(s, "OK\xD0\x9F") == 0, "UTF-16BE decode");
    free(s);

    /* 4. Raw Windows-1251 Russian text (no header): "Привет, мир! Это проверка русского текста на определение кодировки." */
    const uint8_t win1251_ru[] = {
        0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2, ',', ' ', 0xEC, 0xE8, 0xF0, '!', ' ',
        0xDD, 0xF2, 0xEE, ' ', 0xEF, 0xF0, 0xEE, 0xE2, 0xE5, 0xF0, 0xEA, 0xE0, ' ',
        0xF0, 0xF3, 0xF1, 0xF1, 0xEA, 0xEE, 0xE3, 0xEE, ' ',
        0xF2, 0xE5, 0xEA, 0xF1, 0xF2, 0xE0, ' ', 0xED, 0xE0, ' ',
        0xEE, 0xEF, 0xF0, 0xE5, 0xE4, 0xE5, 0xEB, 0xE5, 0xED, 0xE8, 0xE5, ' ',
        0xEA, 0xEE, 0xE4, 0xE8, 0xF0, 0xEE, 0xE2, 0xEA, 0xE8, '.'
    };
    CHECK(k93_detect_codepage(win1251_ru, sizeof(win1251_ru)) == K93CodepageWindows1251,
          "Raw Win1251 heuristic detection failed");
    CHECK(k93_looks_like_win1251(win1251_ru, sizeof(win1251_ru)) == 1,
          "k93_looks_like_win1251 should return 1");
    s = k93_decode_bytes_to_utf8(win1251_ru, sizeof(win1251_ru), K93CodepageWindows1251, &out_len);
    CHECK(s != NULL && k93_is_valid_utf8((const uint8_t *)s, out_len) == 1, "Win1251 UTF-8 valid");
    /* Check "Привет, мир!" in UTF-8 */
    CHECK(strstr(s, "\xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82, \xD0\xBC\xD0\xB8\xD1\x80!") != NULL,
          "Win1251 Russian decode mismatch");
    free(s);

    /* 5. Raw KOI8-R Russian text: "Привет, мир! Это проверка русского текста на определение кодировки." */
    const uint8_t koi8r_ru[] = {
        0xF0, 0xD2, 0xC9, 0xD7, 0xC5, 0xD4, ',', ' ', 0xCD, 0xC9, 0xD2, '!', ' ',
        0xFC, 0xD4, 0xCF, ' ', 0xD0, 0xD2, 0xCF, 0xD7, 0xC5, 0xD2, 0xCB, 0xC1, ' ',
        0xD2, 0xD5, 0xD3, 0xD3, 0xCB, 0xCF, 0xC7, 0xCF, ' ',
        0xD4, 0xC5, 0xCB, 0xD3, 0xD4, 0xC1, ' ', 0xCE, 0xC1, ' ',
        0xCF, 0xD0, 0xD2, 0xC5, 0xC4, 0xC5, 0xCC, 0xC5, 0xCE, 0xC9, 0xC5, ' ',
        0xCB, 0xCF, 0xC4, 0xC9, 0xD2, 0xCF, 0xD7, 0xCB, 0xC9, '.'
    };
    CHECK(k93_detect_codepage(koi8r_ru, sizeof(koi8r_ru)) == K93CodepageKOI8R,
          "Raw KOI8-R heuristic detection failed");
    s = k93_decode_bytes_to_utf8(koi8r_ru, sizeof(koi8r_ru), K93CodepageKOI8R, &out_len);
    CHECK(s != NULL && k93_is_valid_utf8((const uint8_t *)s, out_len) == 1, "KOI8-R UTF-8 valid");
    CHECK(strstr(s, "\xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82, \xD0\xBC\xD0\xB8\xD1\x80!") != NULL,
          "KOI8-R Russian decode mismatch");
    free(s);

    /* 6. Windows-1250 Polish pangram: "zażółć gęślą jaźń" */
    const uint8_t win1250_pl[] = {
        'z', 'a', 0xBF, 0xF3, 0xB3, 0xE6, ' ',
        'g', 0xEA, 0x9C, 'l', 0xB9, ' ',
        'j', 'a', 0x9F, 0xF1
    };
    s = k93_decode_bytes_to_utf8(win1250_pl, sizeof(win1250_pl), K93CodepageWindows1250, &out_len);
    CHECK(s != NULL && strcmp(s, "za\xC5\xBC\xC3\xB3\xC5\x82\xC4\x87 g\xC4\x99\xC5\x9Bl\xC4\x85 ja\xC5\xBA\xC5\x84") == 0,
          "Win1250 Polish decode mismatch");
    free(s);
}

static void test_file_decode(const char *path, int expected_cp) {
    size_t len = 0;
    uint8_t *raw = read_file_all(path, &len);
    CHECK(raw != NULL && len > 0, "Failed to read test file");
    int cp = k93_detect_codepage(raw, len);
    if (expected_cp != 0 && cp != expected_cp) {
        fprintf(stderr, "FAIL: %s detected cp=%d expected=%d\n", path, cp, expected_cp);
        free(raw);
        exit(1);
    }
    size_t out_len = 0;
    char *utf8 = k93_decode_data_to_utf8(raw, len, NULL, &out_len);
    CHECK(utf8 != NULL && out_len > 0, "Failed to decode file to UTF-8");
    CHECK(k93_is_valid_utf8((const uint8_t *)utf8, out_len) == 1, "Decoded file is not valid UTF-8");
    free(utf8);
    free(raw);
}

int main(int argc, char **argv) {
    test_charset_names();
    test_declared_charset_extraction();
    test_decoding_and_heuristics();

    int extra_files = 0;
    for (int i = 1; i + 1 < argc; i += 2) {
        int expected_cp = atoi(argv[i]);
        const char *path = argv[i + 1];
        test_file_decode(path, expected_cp);
        extra_files++;
    }

    printf("PASS: test_text_encoding (charset names, XML/HTML meta, BOM, Win1251/KOI8-R/Win1250 + %d files)\n",
           extra_files);
    return 0;
}

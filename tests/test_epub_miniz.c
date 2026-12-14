#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93XMLHelpers.h"
#include "miniz.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void test_xml_and_entities(void) {
    /* Named + decimal + hex entities */
    const char *src = "A &amp; B &lt;C&gt; &quot;hi&quot; &mdash; &ndash; &hellip; &copy; &#8220;x&#8221; &#x2019; &#261; &#x0105;";
    size_t out_len = 0;
    char *dec = k93_decode_html_entities_alloc(src, strlen(src), &out_len);
    CHECK(dec != NULL, "decode_html_entities_alloc failed");
    CHECK(k93_is_valid_utf8((const uint8_t *)dec, out_len) == 1, "decoded entities must be valid UTF-8");
    CHECK(strstr(dec, "A & B <C> \"hi\"") != NULL, "basic XML entities mismatch");
    CHECK(strstr(dec, "\xE2\x80\x94") != NULL, "&mdash; (U+2014) mismatch");
    CHECK(strstr(dec, "\xE2\x80\x93") != NULL, "&ndash; (U+2013) mismatch");
    CHECK(strstr(dec, "\xE2\x80\xA6") != NULL, "&hellip; (U+2026) mismatch");
    CHECK(strstr(dec, "\xC2\xA9") != NULL, "&copy; (U+00A9) mismatch");
    CHECK(strstr(dec, "\xE2\x80\x99") != NULL, "&#x2019; (U+2019) mismatch");
    CHECK(strstr(dec, "\xC4\x85 \xC4\x85") != NULL, "numeric Polish ą (&#261; / &#x0105;) mismatch");
    free(dec);

    /* Attribute extraction */
    const char *tag = "rootfile full-path=\"OEBPS/content.opf\" media-type='application/oebps-package+xml'";
    char *fp = k93_xml_find_attr_alloc(tag, strlen(tag), "full-path");
    char *mt = k93_xml_find_attr_alloc(tag, strlen(tag), "media-type");
    CHECK(fp != NULL && strcmp(fp, "OEBPS/content.opf") == 0, "full-path attr mismatch");
    CHECK(mt != NULL && strcmp(mt, "application/oebps-package+xml") == 0, "single-quoted attr mismatch");
    free(fp);
    free(mt);

    /* Regression: non-name punctuation inside tag must not infinite-loop */
    const char *weird_tag = "div ? @junk href=\"chapters/ch01.xhtml\"";
    char *wh = k93_xml_find_attr_alloc(weird_tag, strlen(weird_tag), "href");
    CHECK(wh != NULL && strcmp(wh, "chapters/ch01.xhtml") == 0,
          "attr extraction after punctuation failed");
    free(wh);

    /* Relative ZIP path resolution (with .., fragment strip, %20 decode) */
    char *p1 = k93_resolve_zip_path("OEBPS/chapters/ch02.xhtml", "../images/diagram.png");
    CHECK(p1 != NULL && strcmp(p1, "OEBPS/images/diagram.png") == 0, "parent .. zip resolve mismatch");
    free(p1);

    char *p2 = k93_resolve_zip_path("OEBPS/content.opf", "chapters/ch%2001.xhtml#sec1");
    CHECK(p2 != NULL && strcmp(p2, "OEBPS/chapters/ch 01.xhtml") == 0, "percent+fragment zip resolve mismatch");
    free(p2);

    /* Windows-1250 Polish pangram ("zażółć gęślą jaźń") -> UTF-8 */
    const uint8_t win1250_polish[] = {
        'z', 'a', 0xBF, 0xF3, 0xB3, 0xE6, ' ',
        'g', 0xEA, 0x9C, 'l', 0xB9, ' ',
        'j', 'a', 0x9F, 0xF1
    };
    CHECK(k93_is_valid_utf8(win1250_polish, sizeof(win1250_polish)) == 0,
          "raw win1250 should not validate as UTF-8");
    size_t u8_len = 0;
    char *u8 = k93_win1250_to_utf8(win1250_polish, sizeof(win1250_polish), &u8_len);
    CHECK(u8 != NULL, "win1250_to_utf8 failed");
    CHECK(k93_is_valid_utf8((const uint8_t *)u8, u8_len) == 1, "converted win1250 must be valid UTF-8");
    CHECK(strcmp(u8, "za\xC5\xBC\xC3\xB3\xC5\x82\xC4\x87 g\xC4\x99\xC5\x9Bl\xC4\x85 ja\xC5\xBA\xC5\x84") == 0,
          "win1250 Polish pangram conversion mismatch");
    free(u8);
}

static void test_sample_epub(const char *epub_path) {
    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    CHECK(mz_zip_reader_init_file(&zip, epub_path, 0) != 0, "miniz failed to open sample-guide.epub");

    /* 1. mimetype */
    size_t sz = 0;
    char *mime = (char *)mz_zip_reader_extract_file_to_heap(&zip, "mimetype", &sz, 0);
    CHECK(mime != NULL && sz == 20 && memcmp(mime, "application/epub+zip", 20) == 0,
          "EPUB mimetype mismatch");
    mz_free(mime);

    /* 2. META-INF/container.xml -> OPF path */
    char *container = (char *)mz_zip_reader_extract_file_to_heap(&zip, "META-INF/container.xml", &sz, 0);
    CHECK(container != NULL, "missing META-INF/container.xml");
    const char *rf = strstr(container, "<rootfile ");
    CHECK(rf != NULL, "missing <rootfile> in container.xml");
    const char *rf_end = strchr(rf, '>');
    CHECK(rf_end != NULL, "unterminated <rootfile> tag");
    char *opf_path = k93_xml_find_attr_alloc(rf + 1, (size_t)(rf_end - (rf + 1)), "full-path");
    CHECK(opf_path != NULL && strcmp(opf_path, "OEBPS/content.opf") == 0, "OPF full-path mismatch");
    mz_free(container);

    /* 3. OPF + NCX + nav + cover + diagram */
    char *opf = (char *)mz_zip_reader_extract_file_to_heap(&zip, opf_path, &sz, 0);
    CHECK(opf != NULL, "failed to extract OPF");
    CHECK(strstr(opf, "K93Reader Field Guide") != NULL, "OPF title missing");
    CHECK(strstr(opf, "cover-image") != NULL, "OPF cover-image property missing");
    mz_free(opf);

    char *ncx_path = k93_resolve_zip_path(opf_path, "toc.ncx");
    char *ncx = (char *)mz_zip_reader_extract_file_to_heap(&zip, ncx_path, &sz, 0);
    CHECK(ncx != NULL && strstr(ncx, "navPoint-4") != NULL, "NCX 4 chapters missing");
    mz_free(ncx);
    free(ncx_path);

    char *nav_path = k93_resolve_zip_path(opf_path, "nav.xhtml");
    char *nav = (char *)mz_zip_reader_extract_file_to_heap(&zip, nav_path, &sz, 0);
    CHECK(nav != NULL && strstr(nav, "epub:type=\"toc\"") != NULL, "EPUB3 nav.xhtml TOC missing");
    mz_free(nav);
    free(nav_path);

    const uint8_t png_sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'};
    char *cov_path = k93_resolve_zip_path(opf_path, "images/cover.png");
    uint8_t *cov = (uint8_t *)mz_zip_reader_extract_file_to_heap(&zip, cov_path, &sz, 0);
    CHECK(cov != NULL && sz > 100 && memcmp(cov, png_sig, 8) == 0, "cover PNG invalid");
    mz_free(cov);
    free(cov_path);

    /* 4. Chapter 2 inline image resolution */
    char *ch2_path = k93_resolve_zip_path(opf_path, "chapters/ch02.xhtml");
    char *ch2 = (char *)mz_zip_reader_extract_file_to_heap(&zip, ch2_path, &sz, 0);
    CHECK(ch2 != NULL && strstr(ch2, "../images/diagram.png") != NULL, "ch02 inline image ref missing");
    char *diag_path = k93_resolve_zip_path(ch2_path, "../images/diagram.png");
    uint8_t *diag = (uint8_t *)mz_zip_reader_extract_file_to_heap(&zip, diag_path, &sz, 0);
    CHECK(diag != NULL && sz > 100 && memcmp(diag, png_sig, 8) == 0, "inline diagram PNG invalid");
    mz_free(diag);
    mz_free(ch2);
    free(diag_path);
    free(ch2_path);

    /* 5. Chapter 3 Polish UTF-8 + HTML entities */
    char *ch3_path = k93_resolve_zip_path(opf_path, "chapters/ch03.xhtml");
    char *ch3 = (char *)mz_zip_reader_extract_file_to_heap(&zip, ch3_path, &sz, 0);
    CHECK(ch3 != NULL, "ch03 missing");
    CHECK(k93_is_valid_utf8((const uint8_t *)ch3, sz) == 1, "ch03 must be valid UTF-8");
    size_t dec_len = 0;
    char *ch3_dec = k93_decode_html_entities_alloc(ch3, sz, &dec_len);
    CHECK(ch3_dec != NULL, "ch03 entity decode failed");
    CHECK(strstr(ch3_dec, "za\xC5\xBC\xC3\xB3\xC5\x82\xC4\x87 g\xC4\x99\xC5\x9Bl\xC4\x85 ja\xC5\xBA\xC5\x84") != NULL,
          "Polish lowercase pangram missing in ch03");
    CHECK(strstr(ch3_dec, "\xE2\x80\x94") != NULL, "decoded em-dash missing in ch03");
    CHECK(strstr(ch3_dec, "\xC2\xA9 2026") != NULL, "decoded copyright missing in ch03");
    free(ch3_dec);
    mz_free(ch3);
    free(ch3_path);

    free(opf_path);
    mz_zip_reader_end(&zip);
}

int main(int argc, char **argv) {
    const char *epub_path = (argc >= 2)
        ? argv[1]
        : "build/sample-books/sample-guide.epub";

    test_xml_and_entities();
    test_sample_epub(epub_path);
    printf("PASS: test_epub_miniz (miniz + XML/entities/Win1250 + sample-guide.epub full check)\n");
    return 0;
}

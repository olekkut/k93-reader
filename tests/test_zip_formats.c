#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93TextEncodingCore.h"
#include "K93XMLHelpers.h"
#include "miniz.h"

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

static void check_fb2_raw(const uint8_t *data, size_t len, const char *label) {
    size_t u8_len = 0;
    char *utf8 = k93_decode_data_to_utf8(data, len, NULL, &u8_len);
    CHECK(utf8 != NULL && u8_len > 100, label);
    CHECK(k93_is_valid_utf8((const uint8_t *)utf8, u8_len) == 1, "FB2 decoded UTF-8 invalid");
    CHECK(strstr(utf8, "<FictionBook") != NULL, "FB2 missing <FictionBook>");
    CHECK(strstr(utf8, "<book-title>") != NULL, "FB2 missing <book-title>");
    CHECK(strstr(utf8, "<body") != NULL, "FB2 missing <body>");
    free(utf8);
}

static void test_fb2_file(const char *path) {
    size_t len = 0;
    uint8_t *raw = read_file_all(path, &len);
    CHECK(raw != NULL && len > 0, "Failed to read FB2 file");
    check_fb2_raw(raw, len, "FB2 file decode failed");
    free(raw);
}

static void test_fb2_zip(const char *path) {
    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    CHECK(mz_zip_reader_init_file(&zip, path, 0) != 0, "miniz failed to open .fb2.zip");
    mz_uint count = mz_zip_reader_get_num_files(&zip);
    int found = 0;
    for (mz_uint i = 0; i < count; i++) {
        mz_zip_archive_file_stat st;
        if (!mz_zip_reader_file_stat(&zip, i, &st)) continue;
        size_t nlen = strlen(st.m_filename);
        if (nlen >= 4 && strcmp(st.m_filename + nlen - 4, ".fb2") == 0) {
            size_t sz = 0;
            uint8_t *buf = (uint8_t *)mz_zip_reader_extract_to_heap(&zip, i, &sz, 0);
            CHECK(buf != NULL && sz > 100, "Failed to extract .fb2 from .fb2.zip");
            check_fb2_raw(buf, sz, "FB2.ZIP inner decode failed");
            mz_free(buf);
            found = 1;
            break;
        }
    }
    CHECK(found == 1, "No .fb2 entry found inside .fb2.zip");
    mz_zip_reader_end(&zip);
}

static void test_docx_file(const char *path) {
    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    CHECK(mz_zip_reader_init_file(&zip, path, 0) != 0, "miniz failed to open .docx");

    size_t doc_sz = 0;
    char *doc_xml = (char *)mz_zip_reader_extract_file_to_heap(&zip, "word/document.xml", &doc_sz, 0);
    CHECK(doc_xml != NULL && doc_sz > 200, "Missing word/document.xml in DOCX");
    CHECK(k93_is_valid_utf8((const uint8_t *)doc_xml, doc_sz) == 1, "DOCX word/document.xml invalid UTF-8");
    CHECK(strstr(doc_xml, "<w:body") != NULL && strstr(doc_xml, "<w:t") != NULL,
          "DOCX word/document.xml missing w:body/w:t");
    mz_free(doc_xml);

    size_t core_sz = 0;
    char *core_xml = (char *)mz_zip_reader_extract_file_to_heap(&zip, "docProps/core.xml", &core_sz, 0);
    if (core_xml) {
        CHECK(k93_is_valid_utf8((const uint8_t *)core_xml, core_sz) == 1, "DOCX core.xml invalid UTF-8");
        mz_free(core_xml);
    }

    mz_zip_reader_end(&zip);
}

static void test_epub_file(const char *path) {
    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    CHECK(mz_zip_reader_init_file(&zip, path, 0) != 0, "miniz failed to open EPUB");

    size_t csz = 0;
    char *container = (char *)mz_zip_reader_extract_file_to_heap(&zip, "META-INF/container.xml", &csz, 0);
    CHECK(container != NULL && csz > 20, "EPUB missing META-INF/container.xml");
    const char *rf = strstr(container, "<rootfile ");
    if (!rf) rf = strstr(container, "<rootfile\t");
    if (!rf) rf = strstr(container, "<rootfile\n");
    if (!rf) rf = strstr(container, "<rootfile\r");
    CHECK(rf != NULL, "EPUB container missing <rootfile>");
    const char *rf_end = strchr(rf, '>');
    CHECK(rf_end != NULL, "EPUB container unterminated rootfile");
    char *opf_path = k93_xml_find_attr_alloc(rf + 1, (size_t)(rf_end - (rf + 1)), "full-path");
    CHECK(opf_path != NULL && opf_path[0] != '\0', "EPUB missing full-path attribute");
    mz_free(container);

    size_t opf_sz = 0;
    char *opf = (char *)mz_zip_reader_extract_file_to_heap(&zip, opf_path, &opf_sz, 0);
    CHECK(opf != NULL && opf_sz > 100, "EPUB failed to extract OPF at nested path");
    CHECK(k93_is_valid_utf8((const uint8_t *)opf, opf_sz) == 1, "EPUB OPF invalid UTF-8");

    /* Verify at least one XHTML/HTML manifest href resolves cleanly inside the ZIP */
    const char *scan = opf;
    int resolved_html = 0;
    while ((scan = strstr(scan, "<item ")) != NULL) {
        const char *end = strchr(scan, '>');
        if (!end) break;
        char *href = k93_xml_find_attr_alloc(scan + 1, (size_t)(end - (scan + 1)), "href");
        char *mt = k93_xml_find_attr_alloc(scan + 1, (size_t)(end - (scan + 1)), "media-type");
        if (href && mt && strstr(mt, "html") != NULL) {
            char *full = k93_resolve_zip_path(opf_path, href);
            CHECK(full != NULL, "EPUB href resolve failed");
            size_t ch_sz = 0;
            char *ch = (char *)mz_zip_reader_extract_file_to_heap(&zip, full, &ch_sz, 0);
            CHECK(ch != NULL && ch_sz > 10, "EPUB manifest HTML entry missing in ZIP");
            mz_free(ch);
            free(full);
            resolved_html++;
            free(href);
            free(mt);
            break;
        }
        free(href);
        free(mt);
        scan = end + 1;
    }
    CHECK(resolved_html >= 1, "EPUB had no resolvable HTML manifest item");

    mz_free(opf);
    free(opf_path);
    mz_zip_reader_end(&zip);
}

static void test_html_file(const char *path) {
    size_t len = 0;
    uint8_t *raw = read_file_all(path, &len);
    CHECK(raw != NULL && len > 0, "Failed to read HTML file");
    size_t u8_len = 0;
    char *utf8 = k93_decode_data_to_utf8(raw, len, NULL, &u8_len);
    CHECK(utf8 != NULL && u8_len > 50, "HTML decode failed");
    CHECK(k93_is_valid_utf8((const uint8_t *)utf8, u8_len) == 1, "Decoded HTML invalid UTF-8");
    size_t dec_len = 0;
    char *dec = k93_decode_html_entities_alloc(utf8, u8_len, &dec_len);
    CHECK(dec != NULL && k93_is_valid_utf8((const uint8_t *)dec, dec_len) == 1, "HTML entity decode invalid UTF-8");
    free(dec);
    free(utf8);
    free(raw);
}

int main(int argc, char **argv) {
    int n_fb2 = 0, n_fb2z = 0, n_docx = 0, n_epub = 0, n_html = 0;
    for (int i = 1; i + 1 < argc; i += 2) {
        const char *kind = argv[i];
        const char *path = argv[i + 1];
        if (strcmp(kind, "fb2") == 0) { test_fb2_file(path); n_fb2++; }
        else if (strcmp(kind, "fb2zip") == 0) { test_fb2_zip(path); n_fb2z++; }
        else if (strcmp(kind, "docx") == 0) { test_docx_file(path); n_docx++; }
        else if (strcmp(kind, "epub") == 0) { test_epub_file(path); n_epub++; }
        else if (strcmp(kind, "html") == 0) { test_html_file(path); n_html++; }
        else { CHECK(0, "Unknown test kind"); }
    }
    printf("PASS: test_zip_formats (fb2=%d fb2.zip=%d docx=%d epub=%d html=%d)\n",
           n_fb2, n_fb2z, n_docx, n_epub, n_html);
    return 0;
}

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>

#include "K93RTFCore.h"
#include "K93XMLHelpers.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

typedef struct {
    size_t count;
    size_t total_utf8;
    size_t bold_spans;
    size_t italic_spans;
    size_t headings;
    int saw_title;
    int saw_cyrillic;
    int saw_u1046;
    int saw_neg_unicode_end;
    int saw_bad_fallback;
    int saw_pict_leak;
    int saw_after_pict;
} rtf_collect_t;

static void synth_cb(const k93_rtf_paragraph_t *para, void *user_data) {
    rtf_collect_t *c = (rtf_collect_t *)user_data;
    CHECK(para != NULL && para->utf8_text != NULL, "NULL paragraph callback");
    CHECK(k93_is_valid_utf8((const uint8_t *)para->utf8_text, para->utf8_len) == 1,
          "RTF paragraph is not valid UTF-8");
    c->count++;
    c->total_utf8 += para->utf8_len;
    if (para->heading_level > 0) c->headings++;
    for (size_t i = 0; i < para->span_count; i++) {
        if (para->spans[i].style_mask & K93_RTF_STYLE_BOLD) c->bold_spans++;
        if (para->spans[i].style_mask & K93_RTF_STYLE_ITALIC) c->italic_spans++;
    }
    if (strstr(para->utf8_text, "\xD0\xA1\xD0\xB8\xD0\xBD\xD1\x82\xD0\xB5\xD1\x82\xD0\xB8\xD1\x87\xD0\xB5\xD1\x81\xD0\xBA\xD0\xB8\xD0\xB9 RTF"))
        c->saw_title = 1;
    if (strstr(para->utf8_text, "\xD0\x9F\xD1\x80\xD0\xB8\xD0\xB2\xD0\xB5\xD1\x82, \xD0\xBC\xD0\xB8\xD1\x80!"))
        c->saw_cyrillic = 1;
    /* U+0416 'Ж' = D0 96 */
    if (strstr(para->utf8_text, "\xD0\x96"))
        c->saw_u1046 = 1;
    /* U+FF21 (65536 - 223 = 65313) = EF BC A1, followed by END (with AB skipped by \uc2!) */
    if (strstr(para->utf8_text, "\xEF\xBC\xA1" "END"))
        c->saw_neg_unicode_end = 1;
    if (strstr(para->utf8_text, "ABEND"))
        c->saw_bad_fallback = 1;
    if (strstr(para->utf8_text, "DEADBEEF"))
        c->saw_pict_leak = 1;
    if (strstr(para->utf8_text, "\xD0\x92\xD1\x82\xD0\xBE\xD1\x80\xD0\xBE\xD0\xB9 \xD0\xB0\xD0\xB1\xD0\xB7\xD0\xB0\xD1\x86"))
        c->saw_after_pict = 1;
}

typedef struct {
    size_t count;
    size_t total_utf8;
    size_t cyrillic_bytes;
} real_rtf_stats_t;

static void real_cb(const k93_rtf_paragraph_t *para, void *user_data) {
    real_rtf_stats_t *st = (real_rtf_stats_t *)user_data;
    CHECK(k93_is_valid_utf8((const uint8_t *)para->utf8_text, para->utf8_len) == 1,
          "Real RTF paragraph is not valid UTF-8");
    st->count++;
    st->total_utf8 += para->utf8_len;
    for (size_t i = 0; i + 1 < para->utf8_len; i++) {
        uint8_t b0 = (uint8_t)para->utf8_text[i];
        uint8_t b1 = (uint8_t)para->utf8_text[i + 1];
        if ((b0 == 0xD0 || b0 == 0xD1) && (b1 >= 0x80 && b1 <= 0xBF)) {
            st->cyrillic_bytes += 2;
            i++;
        }
    }
}

static void test_synth_rtf(const char *path) {
    rtf_collect_t col;
    memset(&col, 0, sizeof(col));
    k93_rtf_metadata_t meta;
    memset(&meta, 0, sizeof(meta));

    CHECK(k93_rtf_parse_file(path, synth_cb, &col, 0, &meta) == 0, "Synthetic RTF parse failed");
    CHECK(meta.codepage == 1251, "Expected codepage 1251");
    CHECK(strstr(meta.title, "RTF") != NULL, "Expected \\info \\title");
    CHECK(strstr(meta.author, "\xD0\x90\xD0\xB2\xD1\x82\xD0\xBE\xD1\x80") != NULL, "Expected \\info \\author");
    CHECK(meta.skipped_picts >= 1, "Expected >=1 skipped \\pict");
    CHECK(col.saw_title == 1, "Missing title paragraph");
    CHECK(col.saw_cyrillic == 1, "Missing Cyrillic Win1251 body");
    CHECK(col.saw_u1046 == 1, "Missing \\u1046 U+0416");
    CHECK(col.saw_neg_unicode_end == 1, "Missing negative \\u-223 + \\uc2 skip -> END");
    CHECK(col.saw_bad_fallback == 0, "\\uc2 fallback chars 'AB' leaked into output!");
    CHECK(col.saw_pict_leak == 0, "\\pict hex blob leaked into output!");
    CHECK(col.saw_after_pict == 1, "Paragraph after 2.5MB \\pict missing");
    CHECK(col.bold_spans >= 1 && col.italic_spans >= 1, "Expected bold and italic spans");

    /* Metadata-only early stop test */
    k93_rtf_metadata_t meta2;
    memset(&meta2, 0, sizeof(meta2));
    CHECK(k93_rtf_parse_file(path, NULL, NULL, 1, &meta2) == 0, "Metadata-only RTF parse failed");
    CHECK(meta2.bytes_read < meta.bytes_read, "Metadata-only should stop early before 2.5MB pict");
    CHECK(strstr(meta2.title, "RTF") != NULL, "Metadata-only title mismatch");
}

static void test_real_rtf(const char *path) {
    real_rtf_stats_t st;
    memset(&st, 0, sizeof(st));
    k93_rtf_metadata_t meta;
    memset(&meta, 0, sizeof(meta));

    CHECK(k93_rtf_parse_file(path, real_cb, &st, 0, &meta) == 0, "Real RTF parse failed");
    CHECK(st.count > 50, "Real RTF emitted too few paragraphs");
    CHECK(st.total_utf8 > 20000, "Real RTF emitted too little text");
    CHECK(st.cyrillic_bytes > 10000, "Real Russian RTF missing Cyrillic characters");

    struct rusage ru;
    getrusage(RUSAGE_SELF, &ru);
    double peak_mb = (double)ru.ru_maxrss / 1024.0; /* Linux ru_maxrss is in KB */
    printf("  real RTF OK: in=%zuB cp=%d paras=%zu utf8=%zuB picts_skipped=%zu peak_rss=%.2fMB\n",
           meta.bytes_read, meta.codepage, st.count, st.total_utf8, meta.skipped_picts, peak_mb);
    CHECK(peak_mb < 30.0, "Streaming RTF exceeded 30 MB host RSS budget!");
}

int main(int argc, char **argv) {
    CHECK(argc >= 2, "Usage: test_rtf_core <synth.rtf> [real.rtf ...]");
    test_synth_rtf(argv[1]);

    int real_count = 0;
    for (int i = 2; i < argc; i++) {
        test_real_rtf(argv[i]);
        real_count++;
    }
    printf("PASS: test_rtf_core (Win1251 + \\uN/\\uc2 + 2.5MB \\pict skip + metadata_only + %d real RTFs)\n",
           real_count);
    return 0;
}

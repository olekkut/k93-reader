#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93CenterHTML.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void check_no_cdn(const char *asset, const char *label) {
    static const char *const kForbidden[] = {
        "fonts.googleapis.com",
        "fonts.gstatic.com",
        "cdnjs.cloudflare.com",
        "cdn.jsdelivr.net",
        "unpkg.com",
        "bootstrapcdn.com",
        "ajax.googleapis.com",
        "<script src=\"http",
        "<script src='http",
        "<link rel=\"stylesheet\" href=\"http",
        "<link rel='stylesheet' href='http",
    };
    for (size_t i = 0; i < sizeof(kForbidden) / sizeof(kForbidden[0]); i++) {
        if (strstr(asset, kForbidden[i]) != NULL) {
            fprintf(stderr, "FAIL: External CDN reference '%s' found in %s\n",
                    kForbidden[i], label);
            exit(1);
        }
    }
}

static void check_no_box_shadow(const char *asset, const char *label) {
    if (strstr(asset, "box-shadow") != NULL || strstr(asset, "BOX-SHADOW") != NULL) {
        fprintf(stderr, "FAIL: Forbidden CSS 'box-shadow' found in %s\n", label);
        exit(1);
    }
}

static void check_no_slop(const char *asset, const char *label) {
    static const char *const kForbiddenSlop[] = {
        "\xE2\x80\x94", /* U+2014 EM DASH */
        "\xE2\x80\x93", /* U+2013 EN DASH */
        "\xE2\x80\xA2", /* U+2022 BULLET */
        "\xE2\x97\x8F", /* U+25CF BLACK CIRCLE */
        "\xC2\xB7",     /* U+00B7 MIDDLE DOT */
        "&mdash;",
        "&ndash;",
        "&bull;",
        "&middot;",
        "&#8212;",
        "&#8211;",
        "&#8226;",
    };
    for (size_t i = 0; i < sizeof(kForbiddenSlop) / sizeof(kForbiddenSlop[0]); i++) {
        if (strstr(asset, kForbiddenSlop[i]) != NULL) {
            fprintf(stderr, "FAIL: Forbidden AI slop sequence #%zu found in %s\n",
                    i, label);
            exit(1);
        }
    }
}

static int has_any(const char *a, const char *b, const char *c, const char *needle) {
    return ((a && strstr(a, needle) != NULL) ||
            (b && strstr(b, needle) != NULL) ||
            (c && strstr(c, needle) != NULL));
}

int main(void) {
    size_t full_len = 0;
    const char *full = k93_center_full_html(&full_len);
    CHECK(full != NULL && full_len > 1000, "k93_center_full_html returned empty");
    CHECK(strlen(full) == full_len, "k93_center_full_html length mismatch");
    check_no_cdn(full, "k93_center_full_html");
    check_no_box_shadow(full, "k93_center_full_html");
    check_no_slop(full, "k93_center_full_html");

    size_t js_len = 0;
    const char *js = k93_center_js(&js_len);
    CHECK(js != NULL && js_len > 1000, "k93_center_js returned empty");
    CHECK(strlen(js) == js_len, "k93_center_js length mismatch");
    check_no_cdn(js, "k93_center_js");
    check_no_box_shadow(js, "k93_center_js");
    check_no_slop(js, "k93_center_js");

    size_t reader_len = 0;
    const char *reader_js = k93_center_reader_js(&reader_len);
    CHECK(reader_js != NULL && reader_len > 1000, "k93_center_reader_js returned empty");
    CHECK(strlen(reader_js) == reader_len, "k93_center_reader_js length mismatch");
    CHECK(reader_len <= 40 * 1024, "k93_center_reader_js exceeds 40 KB budget");
    check_no_cdn(reader_js, "k93_center_reader_js");
    check_no_box_shadow(reader_js, "k93_center_reader_js");
    check_no_slop(reader_js, "k93_center_reader_js");

    size_t simple_len = 0;
    const char *simple = k93_center_simple_html(&simple_len);
    CHECK(simple != NULL && simple_len > 200, "k93_center_simple_html returned empty");
    CHECK(strlen(simple) == simple_len, "k93_center_simple_html length mismatch");
    CHECK(simple_len < 16 * 1024, "k93_center_simple_html exceeds 16 KB budget");
    check_no_cdn(simple, "k93_center_simple_html");
    check_no_box_shadow(simple, "k93_center_simple_html");
    check_no_slop(simple, "k93_center_simple_html");

    size_t combined_len = full_len + js_len;
    CHECK(combined_len <= 80 * 1024, "combined kK93CenterFullHTML + kK93CenterJS exceeds 80 KB budget");

    /* v1.0.0 Web Server Rebrand markers */
    CHECK(strstr(full, "K93Reader Web Server") != NULL, "k93_center_full_html missing K93Reader Web Server title");
    CHECK(strstr(full, "K93 Web Server") != NULL, "k93_center_full_html missing K93 Web Server heading");
    CHECK(strstr(full, "K93Reader Control Center") == NULL, "k93_center_full_html still has legacy Control Center title");
    CHECK(strstr(full, "/k93center.js") != NULL, "k93_center_full_html missing /k93center.js script reference");
    CHECK(strstr(simple, "K93Reader Simple Upload") != NULL, "k93_center_simple_html missing K93Reader Simple Upload title");
    CHECK(strstr(full, "Local KOReader OPDS URL") != NULL, "k93_center_full_html missing Local KOReader OPDS URL label");
    CHECK(strstr(full, "Local KOReader kosync URL") != NULL, "k93_center_full_html missing Local KOReader kosync URL label");
    CHECK(strstr(full, "K93Reader v1.1.0") != NULL, "k93_center_full_html missing v1.1.0 version label");

    /* v1.0.0 Certificates & Future-Proofing card */
    CHECK(strstr(full, "Certificates &amp; Future-Proofing") != NULL, "missing Certificates & Future-Proofing card");
    CHECK(strstr(js, "/api/certs") != NULL, "missing /api/certs endpoint hook");
    CHECK(strstr(js, "/api/certs/upload") != NULL, "missing /api/certs/upload endpoint hook");
    CHECK(strstr(js, "/api/certs/refresh-mozilla") != NULL, "missing /api/certs/refresh-mozilla endpoint hook");
    CHECK(strstr(js, "/api/certs/reset") != NULL, "missing /api/certs/reset endpoint hook");
    CHECK(strstr(js, "/api/koreader-local") != NULL, "missing /api/koreader-local toggle hook");

    /* v1.0.0 Built-in Browser Reader markers & XSS/CSS escaping guards */
    CHECK(strstr(js, "/k93reader.js") != NULL, "missing lazy /k93reader.js loader");
    CHECK(strstr(js, "oRd(") != NULL, "missing Read book action button handler");
    CHECK(strstr(js, "function eq(") != NULL, "missing quote-safe URL encoder eq()");
    CHECK(strstr(reader_js, "reader-meta") != NULL, "reader_js missing reader-meta endpoint");
    CHECK(strstr(reader_js, "/chapter/") != NULL, "reader_js missing /chapter/ streaming endpoint");
    CHECK(strstr(reader_js, "/cbz-page/") != NULL, "reader_js missing /cbz-page/ comic endpoint");
    CHECK(strstr(reader_js, "/djvu-page/") != NULL, "reader_js missing /djvu-page/ viewer endpoint");
    CHECK(strstr(reader_js, "/drawings") != NULL, "reader_js missing /drawings Vector Ink endpoint");
    CHECK(strstr(reader_js, "/api/fonts/") != NULL, "reader_js missing /api/fonts/ custom font endpoint");
    CHECK(strstr(reader_js, "@font-face") != NULL, "reader_js missing dynamic @font-face injection");
    CHECK(strstr(reader_js, "/progress") != NULL, "reader_js missing live progress sync endpoint");
    CHECK(strstr(reader_js, "/bookmarks") != NULL, "reader_js missing live bookmarks endpoint");
    CHECK(strstr(reader_js, "/annotations") != NULL, "reader_js missing live annotations endpoint");
    CHECK(strstr(reader_js, "sFontCss") != NULL, "reader_js missing CSS font-family sanitizer");
    CHECK(strstr(reader_js, "sCol") != NULL, "reader_js missing CSS color sanitizer");
    CHECK(strstr(reader_js, "sFontUrl") != NULL, "reader_js missing CSS font URL sanitizer");
    CHECK(strstr(reader_js, "K93ReaderApp") != NULL, "reader_js missing window.K93ReaderApp export");

    /* Preserved contract markers across v0.5.0 - v0.9.0 */
    CHECK(has_any(full, js, reader_js, ".fb2.zip"), "Web Server missing .fb2.zip contract marker");
    CHECK(has_any(full, js, reader_js, "DjVu"), "Web Server missing DjVu contract marker");
    CHECK(has_any(full, js, reader_js, "X-K93-CSRF"), "Web Server missing X-K93-CSRF header");
    CHECK(has_any(full, js, reader_js, "localStorage"), "Web Server missing localStorage theme persistence");
    CHECK(has_any(full, js, reader_js, "/api/dicts"), "Web Server missing /api/dicts endpoint hook");
    CHECK(has_any(full, js, reader_js, "/api/stats"), "Web Server missing /api/stats endpoint hook");
    CHECK(has_any(full, js, reader_js, "/api/books/batch"), "Web Server missing /api/books/batch endpoint hook");
    CHECK(has_any(full, js, reader_js, "webkitGetAsEntry"), "Web Server missing webkitGetAsEntry folder drop support");
    CHECK(strstr(full, "data:image/svg+xml") != NULL, "k93_center_full_html missing inline SVG favicon (data:image/svg+xml)");
    CHECK(has_any(full, js, reader_js, "/api/collections"), "Web Server missing /api/collections endpoint hook");
    CHECK(has_any(full, js, reader_js, "/api/dicts/wikdict"), "Web Server missing /api/dicts/wikdict endpoint hook");
    CHECK(has_any(full, js, reader_js, "/api/stats/reset"), "Web Server missing /api/stats/reset endpoint hook");

    printf("PASS: test_center_html (full=%zu B, js=%zu B, full+js=%zu B / %.2f KB <= 80 KB, reader_js=%zu B / %.2f KB, simple=%zu B, 0 CDNs, 0 box-shadow, 0 slop, v1.1.0 Web Server + Browser Reader + Certs markers present)\n",
           full_len, js_len, combined_len, (double)combined_len / 1024.0,
           reader_len, (double)reader_len / 1024.0, simple_len);
    return 0;
}

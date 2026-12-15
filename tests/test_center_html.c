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

static int has_either(const char *a, const char *b, const char *needle) {
    return (strstr(a, needle) != NULL || strstr(b, needle) != NULL);
}

int main(void) {
    size_t full_len = 0;
    const char *full = k93_center_full_html(&full_len);
    CHECK(full != NULL && full_len > 1000, "k93_center_full_html returned empty");
    CHECK(strlen(full) == full_len, "k93_center_full_html length mismatch");
    check_no_cdn(full, "k93_center_full_html");
    check_no_box_shadow(full, "k93_center_full_html");

    size_t js_len = 0;
    const char *js = k93_center_js(&js_len);
    CHECK(js != NULL && js_len > 1000, "k93_center_js returned empty");
    CHECK(strlen(js) == js_len, "k93_center_js length mismatch");
    check_no_cdn(js, "k93_center_js");
    check_no_box_shadow(js, "k93_center_js");

    size_t simple_len = 0;
    const char *simple = k93_center_simple_html(&simple_len);
    CHECK(simple != NULL && simple_len > 200, "k93_center_simple_html returned empty");
    CHECK(strlen(simple) == simple_len, "k93_center_simple_html length mismatch");
    CHECK(simple_len < 16 * 1024, "k93_center_simple_html exceeds 16 KB budget");
    check_no_cdn(simple, "k93_center_simple_html");
    check_no_box_shadow(simple, "k93_center_simple_html");

    size_t combined_len = full_len + js_len;
    CHECK(combined_len <= 80 * 1024, "combined kK93CenterFullHTML + kK93CenterJS exceeds 80 KB budget");

    /* Required contract markers across v0.5.0 - v0.8.0 */
    CHECK(strstr(full, "K93Reader Control Center") != NULL, "k93_center_full_html missing K93Reader Control Center title");
    CHECK(strstr(full, "/k93center.js") != NULL, "k93_center_full_html missing /k93center.js script reference");
    CHECK(strstr(simple, "K93Reader Simple Upload") != NULL, "k93_center_simple_html missing K93Reader Simple Upload title");
    CHECK(has_either(full, js, ".fb2.zip"), "K93Center missing .fb2.zip contract marker");
    CHECK(has_either(full, js, "DjVu"), "K93Center missing DjVu contract marker");
    CHECK(has_either(full, js, "X-K93-CSRF"), "K93Center missing X-K93-CSRF header");
    CHECK(has_either(full, js, "localStorage"), "K93Center missing localStorage theme persistence");

    /* v0.7.0 required API hooks */
    CHECK(has_either(full, js, "/api/dicts"), "K93Center missing /api/dicts endpoint hook");
    CHECK(has_either(full, js, "/api/stats"), "K93Center missing /api/stats endpoint hook");
    CHECK(has_either(full, js, "/api/books/batch"), "K93Center missing /api/books/batch endpoint hook");

    /* v0.8.0 required markers & endpoints */
    CHECK(has_either(full, js, "webkitGetAsEntry"), "K93Center missing webkitGetAsEntry folder drop support");
    CHECK(strstr(full, "data:image/svg+xml") != NULL, "k93_center_full_html missing inline SVG favicon (data:image/svg+xml)");
    CHECK(has_either(full, js, "/api/collections"), "K93Center missing /api/collections endpoint hook");
    CHECK(has_either(full, js, "/api/dicts/wikdict"), "K93Center missing /api/dicts/wikdict endpoint hook");
    CHECK(has_either(full, js, "/api/stats/reset"), "K93Center missing /api/stats/reset endpoint hook");

    printf("PASS: test_center_html (full=%zu B, js=%zu B, full+js=%zu B / %.2f KB <= 80 KB, simple=%zu B, 0 external CDNs, 0 box-shadow, v0.8.0 markers present)\n",
           full_len, js_len, combined_len, (double)combined_len / 1024.0, simple_len);
    return 0;
}

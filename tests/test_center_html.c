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

static void check_no_cdn(const char *html, const char *label) {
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
        if (strstr(html, kForbidden[i]) != NULL) {
            fprintf(stderr, "FAIL: External CDN reference '%s' found in %s\n",
                    kForbidden[i], label);
            exit(1);
        }
    }
}

int main(void) {
    size_t full_len = 0;
    const char *full = k93_center_full_html(&full_len);
    CHECK(full != NULL && full_len > 1000, "k93_center_full_html returned empty");
    CHECK(strlen(full) == full_len, "k93_center_full_html length mismatch");
    CHECK(full_len < 45 * 1024, "k93_center_full_html exceeds 45 KB budget");
    check_no_cdn(full, "k93_center_full_html");

    size_t simple_len = 0;
    const char *simple = k93_center_simple_html(&simple_len);
    CHECK(simple != NULL && simple_len > 200, "k93_center_simple_html returned empty");
    CHECK(strlen(simple) == simple_len, "k93_center_simple_html length mismatch");
    CHECK(simple_len < 16 * 1024, "k93_center_simple_html exceeds 16 KB budget");
    CHECK(full_len + simple_len < 45 * 1024, "combined K93CenterHTML assets exceed 45 KB budget");
    check_no_cdn(simple, "k93_center_simple_html");

    /* v0.5.0 required UI hooks */
    CHECK(strstr(full, "X-K93-CSRF") != NULL, "k93_center_full_html missing X-K93-CSRF header");
    CHECK(strstr(full, "localStorage") != NULL, "k93_center_full_html missing localStorage theme persistence");

    printf("PASS: test_center_html (full=%zu B / %.2f KB < 45 KB, simple=%zu B / %.2f KB, 0 external CDNs, X-K93-CSRF + theme persistence present)\n",
           full_len, (double)full_len / 1024.0,
           simple_len, (double)simple_len / 1024.0);
    return 0;
}

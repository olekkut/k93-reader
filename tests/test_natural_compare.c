#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93NaturalCompare.h"
#include "miniz.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static int cmp_str_ptr_ci(const void *a, const void *b) {
    const char *sa = *(const char *const *)a;
    const char *sb = *(const char *const *)b;
    return k93_natural_compare_ci(sa, sb);
}

static void test_basic_natural_order(void) {
    CHECK(k93_natural_compare("page2.jpg", "page10.jpg") < 0, "page2 < page10");
    CHECK(k93_natural_compare("page10.jpg", "page2.jpg") > 0, "page10 > page2");
    CHECK(k93_natural_compare("page2.jpg", "page2.jpg") == 0, "page2 == page2");
    CHECK(k93_natural_compare("page1.png", "page2.png") < 0, "page1 < page2");
    CHECK(k93_natural_compare("page9.png", "page10.png") < 0, "page9 < page10");
    CHECK(k93_natural_compare("ch2_p10.png", "ch10_p2.png") < 0, "ch2_p10 < ch10_p2");
    CHECK(k93_natural_compare("ch2_p2.png", "ch2_p10.png") < 0, "ch2_p2 < ch2_p10");

    /* Case insensitivity (primary order is case-insensitive, with deterministic tie-breaker) */
    CHECK(k93_natural_compare_ci("Page2.JPG", "page10.jpg") < 0, "CI Page2 < page10");
    CHECK(k93_natural_compare_ci("page04.png", "PAGE05.PNG") < 0, "CI page04 < PAGE05");
    CHECK(k93_natural_compare_ci("PAGE05.PNG", "page06.png") < 0, "CI PAGE05 < page06");
    CHECK(k93_natural_compare_ci("page05.png", "page05.png") == 0, "CI identical strings == 0");
    CHECK(k93_natural_compare_ci("PAGE05.PNG", "page05.png") ==
          -k93_natural_compare_ci("page05.png", "PAGE05.PNG"),
          "CI tie-break must be antisymmetric");

    /* Very long digit sequences (larger than uint64_t max) must not overflow */
    CHECK(k93_natural_compare("img_9999999999999999999999999.png",
                              "img_10000000000000000000000000.png") < 0,
          "arbitrary precision digit comparison");

    /* Leading-zero strict weak ordering antisymmetry */
    int c1 = k93_natural_compare("page01.png", "page1.png");
    int c2 = k93_natural_compare("page1.png", "page01.png");
    CHECK((c1 < 0 && c2 > 0) || (c1 > 0 && c2 < 0) || (c1 == 0 && c2 == 0),
          "antisymmetry for leading zeroes");
    CHECK(c1 != 0, "leading-zero tie-breaker should distinguish page01 vs page1");
}

static void test_cbz_image_filter(void) {
    CHECK(k93_is_cbz_image_filename("page1.png") == 1, "png allowed");
    CHECK(k93_is_cbz_image_filename("dir/Page12.JPG") == 1, "uppercase JPG allowed");
    CHECK(k93_is_cbz_image_filename("scan.jpeg") == 1, "jpeg allowed");
    CHECK(k93_is_cbz_image_filename("anim.gif") == 1, "gif allowed");
    CHECK(k93_is_cbz_image_filename("panel.webp") == 1, "webp allowed");
    CHECK(k93_is_cbz_image_filename("__MACOSX/page1.png") == 0, "__MACOSX rejected");
    CHECK(k93_is_cbz_image_filename("._page1.png") == 0, "dot-underscore rejected");
    CHECK(k93_is_cbz_image_filename("folder/._page2.jpg") == 0, "nested dot-underscore rejected");
    CHECK(k93_is_cbz_image_filename("ComicInfo.xml") == 0, "xml rejected");
    CHECK(k93_is_cbz_image_filename("thumbs.db") == 0, "thumbs.db rejected");
    CHECK(k93_is_cbz_image_filename("dir/") == 0, "directory entry rejected");
}

static void test_sample_cbz_archive(const char *cbz_path) {
    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    CHECK(mz_zip_reader_init_file(&zip, cbz_path, 0) != 0, "miniz failed to open sample-comic.cbz");

    mz_uint num = mz_zip_reader_get_num_files(&zip);
    CHECK(num == 12, "sample-comic.cbz must contain 12 entries");

    char *names[32];
    size_t count = 0;
    for (mz_uint i = 0; i < num; i++) {
        mz_zip_archive_file_stat st;
        CHECK(mz_zip_reader_file_stat(&zip, i, &st) != 0, "file_stat failed");
        if (k93_is_cbz_image_filename(st.m_filename)) {
            names[count] = (char *)malloc(strlen(st.m_filename) + 1);
            assert(names[count] != NULL);
            strcpy(names[count], st.m_filename);
            count++;
        }
    }
    CHECK(count == 12, "all 12 comic pages must pass image filter");

    /* Confirm archive order was actually scrambled */
    CHECK(strcmp(names[0], "page1.png") != 0, "expected scrambled input order");

    qsort(names, count, sizeof(char *), cmp_str_ptr_ci);
    for (size_t i = 0; i < count; i++) {
        char expected[32];
        snprintf(expected, sizeof(expected), "page%zu.png", i + 1);
        CHECK(strcmp(names[i], expected) == 0, "sorted CBZ page order mismatch");

        /* Also verify miniz extracts valid PNG bytes */
        size_t sz = 0;
        uint8_t *png = (uint8_t *)mz_zip_reader_extract_file_to_heap(&zip, names[i], &sz, 0);
        CHECK(png != NULL && sz > 64, "failed to extract CBZ PNG");
        const uint8_t sig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'};
        CHECK(memcmp(png, sig, 8) == 0, "invalid PNG signature in CBZ");
        mz_free(png);
        free(names[i]);
    }
    mz_zip_reader_end(&zip);
}

int main(int argc, char **argv) {
    CHECK(argc >= 2, "Usage: test_natural_compare <sample-comic.cbz>");
    const char *cbz_path = argv[1];

    test_basic_natural_order();
    test_cbz_image_filter();
    test_sample_cbz_archive(cbz_path);
    printf("PASS: test_natural_compare (edge cases, CBZ filter, and 12-page sample-comic.cbz sort)\n");
    return 0;
}

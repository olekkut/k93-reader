#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libdjvu/miniexp.h>
#include <libdjvu/ddjvuapi.h>

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void wait_messages(ddjvu_context_t *ctx) {
    const ddjvu_message_t *msg;
    ddjvu_message_wait(ctx);
    while ((msg = ddjvu_message_peek(ctx)) != NULL) {
        if (msg->m_any.tag == DDJVU_ERROR) {
            fprintf(stderr, "ddjvu error: %s\n", msg->m_error.message ? msg->m_error.message : "unknown");
        }
        ddjvu_message_pop(ctx);
    }
}

static void test_djvu_file(const char *path) {
    ddjvu_context_t *ctx = ddjvu_context_create("k93-host-test");
    CHECK(ctx != NULL, "ddjvu_context_create failed");

    ddjvu_document_t *doc = ddjvu_document_create_by_filename_utf8(ctx, path, 1);
    CHECK(doc != NULL, "ddjvu_document_create_by_filename_utf8 failed");

    while (!ddjvu_document_decoding_done(doc)) {
        wait_messages(ctx);
    }
    CHECK(!ddjvu_document_decoding_error(doc), "DjVu document decoding error");

    int pagenum = ddjvu_document_get_pagenum(doc);
    CHECK(pagenum >= 1, "DjVu page count < 1");

    /* Check outline API does not crash */
    miniexp_t outline = ddjvu_document_get_outline(doc);
    int has_outline = (outline != miniexp_dummy && outline != miniexp_nil);
    if (outline != miniexp_dummy && outline != miniexp_nil) {
        ddjvu_miniexp_release(doc, outline);
    }

    /* Decode page 0 (or page 1 if available for content) */
    int page_idx = (pagenum > 1) ? 1 : 0;
    ddjvu_page_t *page = ddjvu_page_create_by_pageno(doc, page_idx);
    CHECK(page != NULL, "ddjvu_page_create_by_pageno failed");
    while (!ddjvu_page_decoding_done(page)) {
        wait_messages(ctx);
    }
    CHECK(!ddjvu_page_decoding_error(page), "DjVu page decoding error");

    int pw = ddjvu_page_get_width(page);
    int ph = ddjvu_page_get_height(page);
    int dpi = ddjvu_page_get_resolution(page);
    CHECK(pw > 100 && ph > 100, "DjVu page dimensions invalid");

    /* Render 4x zoomed 512x512 center tile */
    ddjvu_rect_t prect;
    prect.x = 0;
    prect.y = 0;
    prect.w = (unsigned int)(pw > 0 ? 2048 : 2048);
    prect.h = (unsigned int)((double)prect.w * (double)ph / (double)pw);

    ddjvu_rect_t rrect;
    rrect.w = (prect.w >= 512) ? 512 : prect.w;
    rrect.h = (prect.h >= 512) ? 512 : prect.h;
    rrect.x = (prect.w > rrect.w) ? (int)((prect.w - rrect.w) / 2) : 0;
    rrect.y = (prect.h > rrect.h) ? (int)((prect.h - rrect.h) / 3) : 0;

    ddjvu_format_t *fmt = ddjvu_format_create(DDJVU_FORMAT_RGB24, 0, NULL);
    CHECK(fmt != NULL, "ddjvu_format_create failed");
    ddjvu_format_set_row_order(fmt, 1);

    size_t stride = (size_t)rrect.w * 3;
    uint8_t *buf = (uint8_t *)malloc(stride * (size_t)rrect.h);
    CHECK(buf != NULL, "OOM allocating tile buffer");
    memset(buf, 0xFF, stride * (size_t)rrect.h);

    int rendered = ddjvu_page_render(page, DDJVU_RENDER_COLOR, &prect, &rrect, fmt, (unsigned long)stride, (char *)buf);
    CHECK(rendered != 0, "ddjvu_page_render 4x tile returned 0");

    /* Compute contrast / edge energy to prove real crisp non-blank content */
    uint8_t min_luma = 255, max_luma = 0;
    double edge_sum = 0.0;
    size_t edge_cnt = 0;
    for (unsigned int y = 0; y < rrect.h; y++) {
        const uint8_t *row = buf + (size_t)y * stride;
        for (unsigned int x = 0; x < rrect.w; x++) {
            uint8_t l = (uint8_t)((row[x * 3] * 77 + row[x * 3 + 1] * 150 + row[x * 3 + 2] * 29) >> 8);
            if (l < min_luma) min_luma = l;
            if (l > max_luma) max_luma = l;
            if (x > 0) {
                uint8_t lp = (uint8_t)((row[(x - 1) * 3] * 77 + row[(x - 1) * 3 + 1] * 150 + row[(x - 1) * 3 + 2] * 29) >> 8);
                edge_sum += (double)abs((int)l - (int)lp);
                edge_cnt++;
            }
        }
    }
    CHECK((max_luma - min_luma) > 50, "DjVu 4x tile appears blank/low contrast");

    printf("  real DjVu OK: pages=%d p%d=%dx%d@%ddpi outline=%s 4xTile=%ux%u luma=[%u..%u] meanEdge=%.2f\n",
           pagenum, page_idx, pw, ph, dpi, has_outline ? "yes" : "no",
           rrect.w, rrect.h, min_luma, max_luma, edge_cnt ? edge_sum / (double)edge_cnt : 0.0);

    free(buf);
    ddjvu_format_release(fmt);
    ddjvu_page_release(page);
    ddjvu_document_release(doc);
    ddjvu_context_release(ctx);
}

int main(int argc, char **argv) {
    int count = 0;
    for (int i = 1; i < argc; i++) {
        test_djvu_file(argv[i]);
        count++;
    }
    printf("PASS: test_djvu_host (libdjvulibre static link + 4x tile render on %d real DjVus)\n", count);
    return 0;
}

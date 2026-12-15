#include <math.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93ArticleFlow.h"
#include "K93PDFCropMath.h"
#include "K93SQLiteSchema.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

#define NEAR(a, b) (fabs((a) - (b)) < 1e-4)

static void exec_ok(sqlite3 *db, const char *sql) {
    char *zerr = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &zerr);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "SQL ERROR (%d): %s\nSQL: %s\n", rc, zerr ? zerr : sqlite3_errmsg(db), sql);
        if (zerr) sqlite3_free(zerr);
        exit(1);
    }
}

static void test_normalization_clamping_and_equality(void) {
    K93NormRect empty = { 0.0, 0.0, 0.0, 0.0 };
    CHECK(!k93_crop_norm_rect_is_valid(empty), "empty rect must not be valid");
    CHECK(k93_crop_norm_rect_equal(empty, (K93NormRect){ 0.0, 0.0, -1.0, 0.0 }),
          "two empty rects should compare equal");

    /* Tight 4-edge manual crop */
    K93NormRect tight = { 0.14, 0.11, 0.72, 0.78 };
    CHECK(k93_crop_norm_rect_is_valid(tight), "tight crop must be valid");
    K93NormRect clamped = k93_norm_rect_clamp(tight);
    CHECK(k93_crop_norm_rect_equal(tight, clamped), "valid tight crop must survive clamp unchanged");

    char fmt[64] = {0};
    size_t flen = k93_norm_rect_format(clamped, fmt, sizeof(fmt));
    CHECK(flen > 0 && strcmp(fmt, "0.1400,0.1100,0.7200,0.7800") == 0,
          "tight crop serialization mismatch");

    K93NormRect parsed = {0};
    CHECK(k93_norm_rect_parse(fmt, &parsed), "tight crop parse failed");
    CHECK(k93_crop_norm_rect_equal(tight, parsed), "tight crop format/parse round-trip mismatch");

    /* Out-of-range drag clamping */
    K93NormRect neg = k93_norm_rect_clamp((K93NormRect){ -0.15, -0.05, 0.80, 0.90 });
    CHECK(NEAR(neg.x, 0.0) && NEAR(neg.y, 0.0) && NEAR(neg.w, 0.65) && NEAR(neg.h, 0.85),
          "negative drag edges must clamp cleanly");

    K93NormRect over = k93_norm_rect_clamp((K93NormRect){ 0.35, 0.25, 0.90, 0.95 });
    CHECK(NEAR(over.x, 0.35) && NEAR(over.y, 0.25) &&
          NEAR(over.x + over.w, 1.0) && NEAR(over.y + over.h, 1.0),
          "overflow drag edges must clamp to 1.0");

    /* Sub-minimum drag enforces K93_NORM_RECT_MIN_DIM inside [0, 1] */
    K93NormRect tiny = k93_norm_rect_clamp((K93NormRect){ 0.98, 0.97, 0.01, 0.01 });
    CHECK(tiny.w >= K93_NORM_RECT_MIN_DIM - 1e-6 && tiny.h >= K93_NORM_RECT_MIN_DIM - 1e-6,
          "tiny manual crop must enforce minimum dimension");
    CHECK(tiny.x >= 0.0 && tiny.y >= 0.0 &&
          tiny.x + tiny.w <= 1.0 + 1e-6 && tiny.y + tiny.h <= 1.0 + 1e-6,
          "tiny manual crop must stay inside [0, 1]");

    /* NaN / zero-area fall back safely to full page */
    K93NormRect bad1 = k93_norm_rect_clamp((K93NormRect){ NAN, 0.1, 0.5, 0.5 });
    CHECK(NEAR(bad1.x, 0.0) && NEAR(bad1.y, 0.0) && NEAR(bad1.w, 1.0) && NEAR(bad1.h, 1.0),
          "NaN crop must fall back to full page");
    K93NormRect bad2 = k93_norm_rect_clamp((K93NormRect){ 0.1, 0.1, 0.0, 0.5 });
    CHECK(NEAR(bad2.x, 0.0) && NEAR(bad2.y, 0.0) && NEAR(bad2.w, 1.0) && NEAR(bad2.h, 1.0),
          "zero-width crop must fall back to full page");
}

static void test_apply_target_and_resolution(void) {
    int mode = K93_CROP_MODE_AUTO_CROP;
    K93NormRect odd = { 0.0, 0.0, 0.0, 0.0 };
    K93NormRect even = { 0.0, 0.0, 0.0, 0.0 };

    /* 1. Apply Both (All) -> mode becomes MANUAL, both odd and even updated identically */
    K93NormRect bothPick = { 0.15, 0.12, 0.70, 0.76 };
    k93_crop_apply_target(K93_CROP_TARGET_BOTH, bothPick, &mode, &odd, &even);
    CHECK(mode == K93_CROP_MODE_MANUAL, "Apply Both must switch cropMode to MANUAL");
    CHECK(k93_crop_norm_rect_equal(odd, bothPick) && k93_crop_norm_rect_equal(even, bothPick),
          "Apply Both must populate both oddNorm and evenNorm");

    /* 2. Apply Odd -> mode becomes MANUAL_ODDEVEN, odd updated, even preserved */
    K93NormRect oddPick = { 0.18, 0.10, 0.72, 0.80 };
    k93_crop_apply_target(K93_CROP_TARGET_ODD, oddPick, &mode, &odd, &even);
    CHECK(mode == K93_CROP_MODE_MANUAL_ODDEVEN, "Apply Odd must switch cropMode to MANUAL_ODDEVEN");
    CHECK(k93_crop_norm_rect_equal(odd, oddPick), "Apply Odd must update oddNorm");
    CHECK(k93_crop_norm_rect_equal(even, bothPick), "Apply Odd must preserve existing evenNorm");

    /* 3. Apply Even -> stays MANUAL_ODDEVEN, even updated, odd preserved */
    K93NormRect evenPick = { 0.08, 0.10, 0.72, 0.80 };
    k93_crop_apply_target(K93_CROP_TARGET_EVEN, evenPick, &mode, &odd, &even);
    CHECK(mode == K93_CROP_MODE_MANUAL_ODDEVEN, "Apply Even must keep MANUAL_ODDEVEN");
    CHECK(k93_crop_norm_rect_equal(odd, oddPick), "Apply Even must preserve oddNorm");
    CHECK(k93_crop_norm_rect_equal(even, evenPick), "Apply Even must update evenNorm");

    /* 4. Resolve PDF bottom-left upright coordinates (topLeftOrigin = 0) */
    K93CropRectD pdfMedia = { 10.0, 20.0, 612.0, 792.0 };
    K93CropRectD rOddPDF = k93_crop_resolve_manual_rect(0, mode, odd, even, pdfMedia, 0);
    K93CropRectD rEvenPDF = k93_crop_resolve_manual_rect(1, mode, odd, even, pdfMedia, 0);
    K93CropRectD rOdd2PDF = k93_crop_resolve_manual_rect(2, mode, odd, even, pdfMedia, 0);

    CHECK(NEAR(rOddPDF.x, 10.0 + 0.18 * 612.0), "PDF odd page X mismatch");
    CHECK(NEAR(rOddPDF.y, 20.0 + (1.0 - 0.10 - 0.80) * 792.0), "PDF odd page Y (bottom-left) mismatch");
    CHECK(NEAR(rOddPDF.w, 0.72 * 612.0) && NEAR(rOddPDF.h, 0.80 * 792.0), "PDF odd page size mismatch");
    CHECK(NEAR(rEvenPDF.x, 10.0 + 0.08 * 612.0), "PDF even page X mismatch");
    CHECK(NEAR(rOdd2PDF.x, rOddPDF.x) && NEAR(rOdd2PDF.y, rOddPDF.y), "PDF page 2 (1-based p.3) must match odd crop");

    /* 5. Resolve DjVu top-left pixel coordinates (topLeftOrigin = 1) */
    K93CropRectD djvuPage = { 0.0, 0.0, 1600.0, 2200.0 };
    K93CropRectD rOddDjVu = k93_crop_resolve_manual_rect(0, mode, odd, even, djvuPage, 1);
    CHECK(NEAR(rOddDjVu.x, 0.18 * 1600.0) && NEAR(rOddDjVu.y, 0.10 * 2200.0) &&
          NEAR(rOddDjVu.w, 0.72 * 1600.0) && NEAR(rOddDjVu.h, 0.80 * 2200.0),
          "DjVu top-left crop projection mismatch");

    /* 6. Non-manual mode returns fullPageBox */
    K93CropRectD rAuto = k93_crop_resolve_manual_rect(0, K93_CROP_MODE_AUTO_CROP, odd, even, pdfMedia, 0);
    CHECK(NEAR(rAuto.x, pdfMedia.x) && NEAR(rAuto.w, pdfMedia.w) && NEAR(rAuto.h, pdfMedia.h),
          "non-manual mode must return fullPageBox");

    /* 7. Viewport sizing and upscaling draw scale (> 1.0x regression test!) */
    /* Tight crop on a 612x792 page -> 244.8 x 316.8 pt displayed on 768x960 iPad viewport */
    K93CropRectD tightPDF = { 183.6, 237.6, 244.8, 316.8 };
    double targetW = 0.0, targetH = 0.0;
    k93_crop_compute_target_size(tightPDF, 768.0, 960.0, K93_CROP_MODE_MANUAL, &targetW, &targetH);
    CHECK(targetW > 700.0 && targetH > 900.0 && targetW <= 768.0 + 1e-4 && targetH <= 960.0 + 1e-4,
          "manual crop target size must fill iPad viewport while preserving aspect ratio");

    double sx = 0.0, sy = 0.0;
    k93_crop_compute_draw_scale(tightPDF, targetW, targetH, &sx, &sy);
    CHECK(sx > 2.5 && sy > 2.5 && fabs(sx - sy) < 0.02,
          "tight manual crop draw scale must upscale > 1.0x (never capped at 1.0x!)");
}

static void test_sqlite_odd_even_both_persistence(void) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(":memory:", &db) == SQLITE_OK && db != NULL, "sqlite3_open failed");

    char err[256] = {0};
    CHECK(k93_db_apply_migrations(db, err, sizeof(err)) == SQLITE_OK, "v6 migration failed");

    exec_ok(db,
            "INSERT INTO books(id, path, filename, title, author, format) "
            "VALUES(10, '/var/mobile/Documents/K93Reader/manual-crop.pdf', 'manual-crop.pdf', "
            "'Manual Crop Regression', 'Test Author', 2);");

    /* 1. Apply Both (All) manual tight crop and persist to book_settings */
    int mode = K93_CROP_MODE_AUTO_CROP;
    K93NormRect odd = {0}, even = {0};
    K93NormRect bothPick = { 0.1250, 0.1000, 0.7500, 0.8000 };
    k93_crop_apply_target(K93_CROP_TARGET_BOTH, bothPick, &mode, &odd, &even);

    char oddStr[64] = {0}, evenStr[64] = {0};
    CHECK(k93_norm_rect_format(odd, oddStr, sizeof(oddStr)) > 0, "format odd failed");
    CHECK(k93_norm_rect_format(even, evenStr, sizeof(evenStr)) > 0, "format even failed");

    const char *upsert_sql =
        "INSERT OR REPLACE INTO book_settings(book_id, pdf_crop_mode, crop_mode, odd_crop, even_crop, updated_at) "
        "VALUES(?1, ?2, ?2, ?3, ?4, 1781524800.0);";
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, upsert_sql, -1, &stmt, NULL) == SQLITE_OK, "prepare upsert failed");
    sqlite3_bind_int64(stmt, 1, 10);
    sqlite3_bind_int(stmt, 2, mode);
    sqlite3_bind_text(stmt, 3, oddStr, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, evenStr, -1, SQLITE_TRANSIENT);
    CHECK(sqlite3_step(stmt) == SQLITE_DONE, "save Both manual crop failed");
    sqlite3_finalize(stmt);

    /* Re-read from SQLite and verify Both persists identically */
    stmt = NULL;
    CHECK(sqlite3_prepare_v2(db,
                             "SELECT pdf_crop_mode, crop_mode, odd_crop, even_crop "
                             "FROM book_settings WHERE book_id = 10;",
                             -1, &stmt, NULL) == SQLITE_OK,
          "prepare select Both failed");
    CHECK(sqlite3_step(stmt) == SQLITE_ROW, "expected book_settings row for Both");
    int pdf_mode = sqlite3_column_int(stmt, 0);
    int crop_mode = sqlite3_column_int(stmt, 1);
    K93NormRect dbOdd = {0}, dbEven = {0};
    CHECK(pdf_mode == K93_CROP_MODE_MANUAL && crop_mode == K93_CROP_MODE_MANUAL,
          "Both crop must persist mode=MANUAL in both pdf_crop_mode and crop_mode");
    CHECK(k93_norm_rect_parse((const char *)sqlite3_column_text(stmt, 2), &dbOdd), "parse db odd_crop failed");
    CHECK(k93_norm_rect_parse((const char *)sqlite3_column_text(stmt, 3), &dbEven), "parse db even_crop failed");
    CHECK(k93_crop_norm_rect_equal(dbOdd, bothPick) && k93_crop_norm_rect_equal(dbEven, bothPick),
          "persisted Both crop rects reverted or altered");
    sqlite3_finalize(stmt);

    /* 2. Apply Odd/Even separately and persist */
    K93NormRect oddPick = { 0.1600, 0.0800, 0.7600, 0.8200 };
    K93NormRect evenPick = { 0.0800, 0.0800, 0.7600, 0.8200 };
    k93_crop_apply_target(K93_CROP_TARGET_ODD, oddPick, &mode, &odd, &even);
    k93_crop_apply_target(K93_CROP_TARGET_EVEN, evenPick, &mode, &odd, &even);
    CHECK(k93_norm_rect_format(odd, oddStr, sizeof(oddStr)) > 0, "format odd2 failed");
    CHECK(k93_norm_rect_format(even, evenStr, sizeof(evenStr)) > 0, "format even2 failed");

    stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, upsert_sql, -1, &stmt, NULL) == SQLITE_OK, "prepare upsert OddEven failed");
    sqlite3_bind_int64(stmt, 1, 10);
    sqlite3_bind_int(stmt, 2, mode);
    sqlite3_bind_text(stmt, 3, oddStr, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, evenStr, -1, SQLITE_TRANSIENT);
    CHECK(sqlite3_step(stmt) == SQLITE_DONE, "save OddEven failed");
    sqlite3_finalize(stmt);

    stmt = NULL;
    CHECK(sqlite3_prepare_v2(db,
                             "SELECT pdf_crop_mode, crop_mode, odd_crop, even_crop "
                             "FROM book_settings WHERE book_id = 10;",
                             -1, &stmt, NULL) == SQLITE_OK,
          "prepare select OddEven failed");
    CHECK(sqlite3_step(stmt) == SQLITE_ROW, "expected book_settings row for OddEven");
    pdf_mode = sqlite3_column_int(stmt, 0);
    crop_mode = sqlite3_column_int(stmt, 1);
    CHECK(pdf_mode == K93_CROP_MODE_MANUAL_ODDEVEN && crop_mode == K93_CROP_MODE_MANUAL_ODDEVEN,
          "OddEven crop must persist mode=MANUAL_ODDEVEN");
    CHECK(k93_norm_rect_parse((const char *)sqlite3_column_text(stmt, 2), &dbOdd), "parse db odd2 failed");
    CHECK(k93_norm_rect_parse((const char *)sqlite3_column_text(stmt, 3), &dbEven), "parse db even2 failed");
    CHECK(k93_crop_norm_rect_equal(dbOdd, oddPick) && k93_crop_norm_rect_equal(dbEven, evenPick),
          "persisted OddEven rects mismatch");

    /* Verify Article Flow stays strictly inside persisted odd crop */
    K93ArticleFlowPlan plan;
    size_t n = k93_article_flow_compute_default(dbOdd, K93ArticleFlowTwoColumn, K93ArticleFlowLTR, &plan);
    CHECK(n == 4, "Article Flow over manual crop expected 4 rects");
    for (size_t i = 0; i < n; i++) {
        CHECK(plan.rects[i].x >= dbOdd.x - 1e-6 &&
              plan.rects[i].y >= dbOdd.y - 1e-6 &&
              plan.rects[i].x + plan.rects[i].w <= dbOdd.x + dbOdd.w + 1e-6 &&
              plan.rects[i].y + plan.rects[i].h <= dbOdd.y + dbOdd.h + 1e-6,
              "Article Flow rect escaped manual crop box");
    }

    sqlite3_finalize(stmt);
    sqlite3_close(db);
}

int main(void) {
    test_normalization_clamping_and_equality();
    test_apply_target_and_resolution();
    test_sqlite_odd_even_both_persistence();

    printf("PASS: test_pdf_crop_regression (K93PDFCropMath Odd/Even/Both apply, clamping, PDF/DjVu resolution, >1x draw scale, SQLite persistence & ArticleFlow)\n");
    return 0;
}

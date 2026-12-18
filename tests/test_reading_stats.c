#include <math.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93SQLiteSchema.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void exec_ok(sqlite3 *db, const char *sql) {
    char *zerr = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &zerr);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "SQL ERROR (%d): %s\nSQL: %s\n", rc, zerr ? zerr : sqlite3_errmsg(db), sql);
        if (zerr) sqlite3_free(zerr);
        exit(1);
    }
}

static int query_int(sqlite3 *db, const char *sql) {
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "sqlite3_prepare_v2 failed");
    CHECK(sqlite3_step(stmt) == SQLITE_ROW, "expected row from query_int");
    int val = sqlite3_column_int(stmt, 0);
    sqlite3_finalize(stmt);
    return val;
}

static void test_dwell_cap_and_ring_debounce(sqlite3 *db) {
    /* Verify ring buffer stays < 4 KB RAM */
    CHECK(sizeof(K93PageStatRing) < 4096U, "K93PageStatRing must stay < 4 KB RAM");

    /* 1. Dwell clamping */
    CHECK(k93_stat_clamp_dwell(-10) == 0, "negative dwell must clamp to 0");
    CHECK(k93_stat_clamp_dwell(0) == 0, "0s rapid flip must clamp to 0");
    CHECK(k93_stat_clamp_dwell(1) == 1, "1s dwell must be accepted");
    CHECK(k93_stat_clamp_dwell(42) == 42, "42s dwell must pass through");
    CHECK(k93_stat_clamp_dwell(120) == 120, "120s dwell must pass through");
    CHECK(k93_stat_clamp_dwell(121) == 120, "121s dwell must cap at 120s");
    CHECK(k93_stat_clamp_dwell(7200) == 120, "2-hour idle dwell must cap at 120s");

    /* 2. 50-turn debounced batch flush + rapid flip filtering + 120s dwell cap */
    K93PageStatRing ring;
    k93_stat_ring_init(&ring);
    CHECK(ring.count == 0 && ring.active == 0, "ring init must zero state");

    int64_t ts = 1781524800LL; /* 2026-06-15 12:00:00 UTC */
    int should_flush = k93_stat_ring_begin_page(&ring, 1, 1, 300, ts);
    CHECK(should_flush == 0 && ring.count == 0 && ring.active == 1, "first page start should not record yet");

    /* Rapid < 1s page flip at same timestamp must be ignored */
    should_flush = k93_stat_ring_begin_page(&ring, 1, 2, 300, ts);
    CHECK(should_flush == 0 && ring.count == 0, "0s rapid page flip must not enqueue entry");

    /* Page 2 held for 500s -> must be capped to 120s when turning to page 3 */
    ts += 500;
    should_flush = k93_stat_ring_begin_page(&ring, 1, 3, 300, ts);
    CHECK(should_flush == 0 && ring.count == 1, "page 2 dwell should enqueue 1 entry");
    CHECK(ring.entries[0].duration_s == 120, "500s dwell must be capped at 120s");
    CHECK(ring.entries[0].page == 2, "entry 0 page mismatch");

    /* Perform 48 more valid turns (total 49 buffered) -> threshold (50) not yet hit */
    for (int i = 0; i < 48; i++) {
        ts += 15;
        should_flush = k93_stat_ring_begin_page(&ring, 1, 4 + i, 300, ts);
        CHECK(should_flush == 0, "should not request flush before 50 turns");
    }
    CHECK(ring.count == 49, "expected 49 buffered turns before threshold");

    /* 50th completed turn -> must signal flush == 1 */
    ts += 15;
    should_flush = k93_stat_ring_begin_page(&ring, 1, 52, 300, ts);
    CHECK(should_flush == 1 && ring.count == 50, "50th turn must trigger flush threshold");

    /* Flush buffered 50 turns without ending active page 52 */
    char err[256] = {0};
    int rc = k93_stat_ring_flush_to_db(&ring, db, ts, 0, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "flush_to_db error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "50-turn batch flush to SQLite failed");
    CHECK(ring.count == 0 && ring.active == 1, "flush(end_active=0) must clear buffer and keep active page");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_stat_data WHERE book_id=1;") == 50,
          "expected 50 rows flushed to page_stat_data");
    /* 120s + 49 * 15s = 855s */
    CHECK(query_int(db, "SELECT SUM(duration_s) FROM page_stat_data WHERE book_id=1;") == 855,
          "flushed duration sum mismatch (expected 120 + 49*15 = 855s)");

    /* Close reader (end_active=1) after 30s on page 52 */
    ts += 30;
    rc = k93_stat_ring_flush_to_db(&ring, db, ts, 1, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "reader close flush failed");
    CHECK(ring.count == 0 && ring.active == 0, "flush(end_active=1) must clear active page");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_stat_data WHERE book_id=1;") == 51,
          "expected 51 rows after reader close flush");
    CHECK(query_int(db, "SELECT SUM(duration_s) FROM page_stat_data WHERE book_id=1;") == 885,
          "expected 885s total after reader close flush");

    /* Verify ring capacity safety when recording > 64 entries without flush */
    k93_stat_ring_init(&ring);
    for (int i = 0; i < 80; i++) {
        k93_stat_ring_record_entry(&ring, 1, i + 1, ts + i * 10, 10, 300);
    }
    CHECK(ring.count <= K93_STATS_RING_CAPACITY, "ring buffer must never exceed capacity 64");

    exec_ok(db, "DELETE FROM page_stat_data;");
}

static void test_90day_streaks_aggregates_and_top_books(sqlite3 *db) {
    /* Insert 9 books (2 marked finished) to test top-8 cap & books_finished */
    for (int i = 1; i <= 9; i++) {
        char sql[512];
        int status = (i <= 2) ? 2 : 1; /* books 1 & 2 finished */
        snprintf(sql, sizeof(sql),
                 "INSERT OR REPLACE INTO books(id, path, filename, title, author, format, reading_status) "
                 "VALUES(%d, '/var/mobile/Documents/K93Reader/stat-b%d.epub', 'stat-b%d.epub', "
                 "'Stat Book %d', 'Author %d', 1, %d);",
                 i, i, i, i, i, status);
        exec_ok(db, sql);
    }

    const int64_t day_sec = 86400LL;
    const int64_t now_ts = 1781524800LL; /* 2026-06-15 12:00:00 UTC */

    K93PageStatEntry batch[32];
    size_t n = 0;

    /* Current 3-day streak: today (0d), yesterday (-1d), 2 days ago (-2d) */
    /* Today: book 1 = 120s + 60s = 180s (3.0 min, 2 pages), book 2 = 60s (1.0 min, 1 page) => today = 240s */
    batch[n++] = (K93PageStatEntry){ 1, 1, now_ts - 600, 120, 200 };
    batch[n++] = (K93PageStatEntry){ 1, 2, now_ts - 400,  60, 200 };
    batch[n++] = (K93PageStatEntry){ 2, 1, now_ts - 200,  60, 150 };
    /* Yesterday (-1d): book 1 = 120s, book 3 = 60s => 180s */
    batch[n++] = (K93PageStatEntry){ 1, 3, now_ts - 1 * day_sec, 120, 200 };
    batch[n++] = (K93PageStatEntry){ 3, 1, now_ts - 1 * day_sec + 180, 60, 100 };
    /* 2 days ago (-2d): book 2 = 120s => 120s */
    batch[n++] = (K93PageStatEntry){ 2, 2, now_ts - 2 * day_sec, 120, 150 };

    /* 5 days ago (-5d, still within last 7 days, creates gap at -3d/-4d): book 4 = 120s */
    batch[n++] = (K93PageStatEntry){ 4, 1, now_ts - 5 * day_sec, 120, 100 };

    /* Older 5-day streak: -20d, -19d, -18d, -17d, -16d (outside 7d, inside 90d) */
    batch[n++] = (K93PageStatEntry){ 1, 10, now_ts - 20 * day_sec, 120, 200 };
    batch[n++] = (K93PageStatEntry){ 5,  1, now_ts - 19 * day_sec, 110, 100 };
    batch[n++] = (K93PageStatEntry){ 6,  1, now_ts - 18 * day_sec, 100, 100 };
    batch[n++] = (K93PageStatEntry){ 7,  1, now_ts - 17 * day_sec,  90, 100 };
    batch[n++] = (K93PageStatEntry){ 8,  1, now_ts - 16 * day_sec,  80, 100 };

    /* 9th book with smallest time (30s) inside 90d so top_books cap (8) drops book 9 */
    batch[n++] = (K93PageStatEntry){ 9,  1, now_ts - 30 * day_sec,  30, 100 };

    /* Entry 100 days ago (outside 90d window, counted in total_seconds) */
    batch[n++] = (K93PageStatEntry){ 1, 99, now_ts - 100 * day_sec, 120, 200 };

    char err[256] = {0};
    int rc = k93_db_insert_page_stats(db, batch, n, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "insert_page_stats error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "batch insert page_stat_data failed");

    K93ReadingStatsSummaryC sum;
    memset(&sum, 0, sizeof(sum));
    rc = k93_db_query_reading_stats(db, now_ts, &sum, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "query_reading_stats error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "k93_db_query_reading_stats failed");

    /* Today: 240s = 4.0 min */
    CHECK(sum.today_seconds == 240, "today_seconds mismatch (expected 240)");
    CHECK(fabs(sum.today_minutes - 4.0) < 0.05, "today_minutes mismatch (expected 4.0)");

    /* Last 7 days (0d, -1d, -2d, -5d): 240 + 180 + 120 + 120 = 660s = 11.0 min */
    CHECK(sum.last7_days_seconds == 660, "last7_days_seconds mismatch (expected 660)");
    CHECK(fabs(sum.last7_days_minutes - 11.0) < 0.05, "last7_days_minutes mismatch (expected 11.0)");

    /* Total all-time: 660 + (120+110+100+90+80) + 30 + 120 = 1310s */
    CHECK(sum.total_seconds == 1310, "total_seconds mismatch (expected 1310)");
    CHECK(fabs(sum.total_minutes - (1310.0 / 60.0)) < 0.05, "total_minutes mismatch");

    /* Streaks */
    CHECK(sum.current_streak_days == 3, "current_streak_days mismatch (expected 3)");
    CHECK(sum.longest_streak_days == 5, "longest_streak_days mismatch (expected 5)");

    /* Finished books */
    CHECK(sum.books_finished == 2, "books_finished mismatch (expected 2)");

    /* Daily buckets: 10 distinct active days within 90d window (-30d, -20..-16d, -5d, -2d, -1d, 0d) */
    CHECK(sum.daily_count == 10, "daily_count within 90-day window mismatch (expected 10)");
    CHECK(strcmp(sum.daily[sum.daily_count - 1].date_iso, "2026-06-15") == 0,
          "last daily bucket should be today 2026-06-15");
    CHECK(sum.daily[sum.daily_count - 1].total_seconds == 240 && sum.daily[sum.daily_count - 1].pages == 3,
          "today bucket seconds/pages mismatch");
    for (size_t i = 1; i < sum.daily_count; i++) {
        CHECK(strcmp(sum.daily[i - 1].date_iso, sum.daily[i].date_iso) < 0,
              "daily buckets must be sorted ascending by date_iso");
    }

    /* Top books: capped at 8, ordered DESC by total_seconds; book 1 is #1 (540s), book 2 is #2 (180s) */
    CHECK(sum.top_book_count == K93_STATS_MAX_TOP_BOOKS, "top_book_count must be capped at 8");
    CHECK(sum.top_books[0].book_id == 1 && sum.top_books[0].total_seconds == 540,
          "top_books[0] must be book 1 with 540s");
    CHECK(sum.top_books[1].book_id == 2 && sum.top_books[1].total_seconds == 180,
          "top_books[1] must be book 2 with 180s");
    for (size_t i = 1; i < sum.top_book_count; i++) {
        CHECK(sum.top_books[i - 1].total_seconds >= sum.top_books[i].total_seconds,
              "top_books must be sorted descending");
    }
}

static void test_custom_opds_and_paired_audio(sqlite3 *db) {
    /* custom_opds_feeds CRUD */
    exec_ok(db,
            "INSERT INTO custom_opds_feeds(title, url, added_at) "
            "VALUES('Home Calibre', 'http://192.168.1.5:8080/opds', 1781524800),"
            "      ('Standard Ebooks', 'https://standardebooks.org/feeds/opds', 1781524900);");
    CHECK(query_int(db, "SELECT COUNT(*) FROM custom_opds_feeds;") == 2,
          "custom_opds_feeds expected 2 rows");
    exec_ok(db, "DELETE FROM custom_opds_feeds WHERE url='http://192.168.1.5:8080/opds';");
    CHECK(query_int(db, "SELECT COUNT(*) FROM custom_opds_feeds;") == 1,
          "custom_opds_feeds delete failed");

    /* paired_audio_book_id persistence */
    exec_ok(db,
            "INSERT OR REPLACE INTO books(id, path, filename, title, author, format) "
            "VALUES(90, '/var/mobile/Documents/K93Reader/pair.m4b', 'pair.m4b', 'Paired Audio', 'Narrator', 12);");
    exec_ok(db, "INSERT OR REPLACE INTO book_settings(book_id, paired_audio_book_id) VALUES(1, 90);");
    CHECK(query_int(db, "SELECT paired_audio_book_id FROM book_settings WHERE book_id=1;") == 90,
          "paired_audio_book_id save failed");
    exec_ok(db, "UPDATE book_settings SET paired_audio_book_id=0 WHERE book_id=1;");
    CHECK(query_int(db, "SELECT paired_audio_book_id FROM book_settings WHERE book_id=1;") == 0,
          "paired_audio_book_id unpair failed");
}

static void test_selective_stats_reset_and_daily_delete(sqlite3 *db) {
    char err[256] = {0};
    const int64_t now_ts = 1781524800LL; /* 2026-06-15 12:00:00 UTC */

    /* 1. Daily history query (ordered DESC, respects limit) */
    K93DailyStatBucket hist[5];
    size_t hist_count = 0;
    int rc = k93_db_query_daily_reading_stats(db, 5, hist, &hist_count, err, sizeof(err));
    CHECK(rc == SQLITE_OK && hist_count == 5, "daily history query with limit=5 failed");
    CHECK(strcmp(hist[0].date_iso, "2026-06-15") == 0 && hist[0].total_seconds == 240,
          "daily history[0] should be newest day 2026-06-15 (240s)");
    for (size_t i = 1; i < hist_count; i++) {
        CHECK(strcmp(hist[i - 1].date_iso, hist[i].date_iso) > 0,
              "daily history must be sorted descending by date_iso");
    }

    /* 2. Reject invalid ISO dates cleanly */
    int del_rows = -1;
    CHECK(k93_db_delete_reading_stats_for_iso_date(db, NULL, &del_rows, err, sizeof(err)) != SQLITE_OK,
          "NULL iso_date must fail");
    CHECK(k93_db_delete_reading_stats_for_iso_date(db, "", &del_rows, err, sizeof(err)) != SQLITE_OK,
          "empty iso_date must fail");
    CHECK(k93_db_delete_reading_stats_for_iso_date(db, "2026/06/15", &del_rows, err, sizeof(err)) != SQLITE_OK,
          "slash-separated date must fail");
    CHECK(k93_db_delete_reading_stats_for_iso_date(db, "2026-13-01", &del_rows, err, sizeof(err)) != SQLITE_OK,
          "month 13 iso_date must fail");
    CHECK(k93_db_delete_reading_stats_for_iso_date(db, "2026-06-32", &del_rows, err, sizeof(err)) != SQLITE_OK,
          "day 32 iso_date must fail");

    /* 3. Delete single calendar day (today 2026-06-15 has 3 rows, 240s) */
    int before_total_rows = query_int(db, "SELECT COUNT(*) FROM page_stat_data;");
    del_rows = 0;
    rc = k93_db_delete_reading_stats_for_iso_date(db, "2026-06-15", &del_rows, err, sizeof(err));
    CHECK(rc == SQLITE_OK && del_rows == 3, "deleteReadingStatsForISODate('2026-06-15') should delete 3 rows");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_stat_data;") == before_total_rows - 3,
          "row count after single-day delete mismatch");

    K93ReadingStatsSummaryC after_day;
    CHECK(k93_db_query_reading_stats(db, now_ts, &after_day, err, sizeof(err)) == SQLITE_OK,
          "summary query after single-day delete failed");
    CHECK(after_day.today_seconds == 0, "today_seconds must be 0 after deleting 2026-06-15");
    CHECK(after_day.total_seconds == 1310 - 240, "total_seconds after single-day delete mismatch");
    /* Yesterday (-1d) and -2d remain -> current streak drops from 3 to 2 */
    CHECK(after_day.current_streak_days == 2, "current_streak_days after deleting today should be 2");

    /* 4. Selective per-book stats reset (book 1 has remaining rows on -1d, -20d, -100d = 3 rows, 360s) */
    int b1_before = query_int(db, "SELECT COUNT(*) FROM page_stat_data WHERE book_id=1;");
    int other_before = query_int(db, "SELECT COUNT(*) FROM page_stat_data WHERE book_id!=1;");
    CHECK(b1_before == 3 && other_before > 0, "unexpected row counts before book 1 stats reset");

    rc = k93_db_reset_reading_stats_for_book(db, 1, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "k93_db_reset_reading_stats_for_book(1) failed");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_stat_data WHERE book_id=1;") == 0,
          "book 1 stats should be 0 after resetReadingStatsForBookId:1");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_stat_data WHERE book_id!=1;") == other_before,
          "resetting book 1 stats must not touch other books");
    CHECK(query_int(db, "SELECT COUNT(*) FROM books WHERE id=1;") == 1,
          "resetting book 1 stats must not delete the book row");

    /* 5. Reset ALL reading stats */
    rc = k93_db_reset_all_reading_stats(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "k93_db_reset_all_reading_stats failed");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_stat_data;") == 0,
          "page_stat_data must be empty after resetAllReadingStats");
    CHECK(query_int(db, "SELECT COUNT(*) FROM books;") >= 9,
          "resetAllReadingStats must preserve books table");

    K93ReadingStatsSummaryC after_all;
    CHECK(k93_db_query_reading_stats(db, now_ts, &after_all, err, sizeof(err)) == SQLITE_OK,
          "summary query after resetAllReadingStats failed");
    CHECK(after_all.total_seconds == 0 && after_all.today_seconds == 0 &&
          after_all.current_streak_days == 0 && after_all.longest_streak_days == 0 &&
          after_all.daily_count == 0 && after_all.top_book_count == 0,
          "summary must be all zeros after resetAllReadingStats");
}

int main(void) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(":memory:", &db) == SQLITE_OK && db != NULL, "sqlite3_open(:memory:) failed");

    char err[256] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "Migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK && k93_db_get_schema_version(db) == K93_DB_SCHEMA_VERSION, "fresh migration to latest schema failed");

    exec_ok(db,
            "INSERT INTO books(id, path, filename, title, author, format) "
            "VALUES(1, '/var/mobile/Documents/K93Reader/b1.epub', 'b1.epub', 'Book 1', 'Author 1', 1);");

    test_dwell_cap_and_ring_debounce(db);
    test_90day_streaks_aggregates_and_top_books(db);
    test_custom_opds_and_paired_audio(db);
    test_selective_stats_reset_and_daily_delete(db);

    sqlite3_close(db);
    printf("PASS: test_reading_stats (v6 schema + 120s dwell cap + 50-turn ring flush + 90-day streaks/daily/top8 + custom_opds_feeds + paired_audio_book_id + selective day/book/all stats reset)\n");
    return 0;
}

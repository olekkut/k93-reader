#ifndef K93_SQLITE_SCHEMA_H
#define K93_SQLITE_SCHEMA_H

#include <sqlite3.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_DB_SCHEMA_VERSION 6

/* Zero-Cloud Reading Telemetry constants (KOReader-compatible) */
#define K93_STATS_RING_CAPACITY     64
#define K93_STATS_FLUSH_THRESHOLD   50
#define K93_STATS_MIN_DWELL_SEC      1
#define K93_STATS_MAX_DWELL_SEC    120
#define K93_STATS_MAX_DAILY_BUCKETS 90
#define K93_STATS_MAX_TOP_BOOKS      8

typedef struct K93PageStatEntry {
    int64_t book_id;
    int32_t page;
    int64_t start_ts;
    int32_t duration_s;
    int32_t total_pages;
} K93PageStatEntry;

/* In-memory ring buffer for debounced reading telemetry (< 4 KB RAM). */
typedef struct K93PageStatRing {
    K93PageStatEntry entries[K93_STATS_RING_CAPACITY];
    size_t count;
    int active;
    int64_t active_book_id;
    int32_t active_page;
    int32_t active_total_pages;
    int64_t active_start_ts;
} K93PageStatRing;

typedef struct K93DailyStatBucket {
    char date_iso[16];     /* "YYYY-MM-DD" (UTC) */
    int32_t total_seconds;
    double minutes;
    int32_t pages;
} K93DailyStatBucket;

typedef struct K93TopBookStat {
    int64_t book_id;
    char title[256];
    char author[128];
    int32_t total_seconds;
    double minutes;
    int32_t pages;
} K93TopBookStat;

typedef struct K93ReadingStatsSummaryC {
    double today_minutes;
    double last7_days_minutes;
    double total_minutes;
    int32_t today_seconds;
    int32_t last7_days_seconds;
    int64_t total_seconds;
    int32_t current_streak_days;
    int32_t longest_streak_days;
    int32_t books_finished;
    size_t daily_count;
    K93DailyStatBucket daily[K93_STATS_MAX_DAILY_BUCKETS];
    size_t top_book_count;
    K93TopBookStat top_books[K93_STATS_MAX_TOP_BOOKS];
} K93ReadingStatsSummaryC;

/*
 * Deterministic UTF-8 normalizer for SQLite 3.8.5 FTS4 (tokenize=simple)
 * and prefix matching across ASCII, Latin, Polish, German, and Cyrillic.
 * - Lowercases ASCII, Latin-1/Extended-A/B, and Cyrillic (U+0400..U+045F).
 * - Strips Latin diacritics (including Polish a/c/e/n/o/s/z and Western accents).
 * - Explicitly folds Polish l-stroke (U+0141/U+0142) -> 'l',
 *   Cyrillic yo (U+0401/U+0451) -> 'e' (U+0435), German sharp-s (U+00DF/U+1E9E) -> "ss".
 * - Maps punctuation and runs of whitespace to a single ASCII space, trimming edges.
 * Writes a NUL-terminated UTF-8 string into out_buf (when out_cap > 0) and
 * returns the number of bytes written (excluding NUL).
 */
size_t k93_fold_utf8(const char *src, char *out_buf, size_t out_cap);

/*
 * Converts a raw user search query into a SQLite FTS4 simple-tokenizer prefix
 * MATCH expression (e.g., folded space-separated tokens each suffixed with '*').
 * Returns bytes written (excluding NUL), or 0 if no searchable tokens exist.
 */
size_t k93_fts4_build_prefix_query(const char *raw_query, char *out_buf, size_t out_cap);

/*
 * Returns current PRAGMA user_version (0 on a brand-new database), or -1 on error.
 */
int k93_db_get_schema_version(sqlite3 *db);

/*
 * Configures pragmas (foreign_keys = ON, cache_size = -1024, temp_store = FILE,
 * busy_timeout = 5000, WAL mode when supported) and runs all incremental schema
 * migrations up to K93_DB_SCHEMA_VERSION.
 * Returns 0 on success, non-zero SQLite error code on failure.
 */
int k93_db_apply_migrations(sqlite3 *db, char *err_buf, size_t err_cap);

/*
 * Performs an atomic hot SQLite backup from an open source connection to dest_path
 * using sqlite3_backup_init / sqlite3_backup_step(b, 64) / sqlite3_backup_finish.
 * Compatible with SQLite 3.8.5 and WAL mode.
 * Returns SQLITE_OK (0) on success, non-zero SQLite error code on failure.
 */
int k93_db_backup_file(sqlite3 *src_db, const char *dest_path, char *err_buf, size_t err_cap);

/*
 * Validates that sqlite_path is a readable SQLite database passing
 * PRAGMA integrity_check == "ok" and containing the core books table.
 * Returns SQLITE_OK (0) on success, non-zero SQLite error code on failure.
 */
int k93_db_verify_integrity(const char *sqlite_path, char *err_buf, size_t err_cap);

/*
 * Zero-Cloud Reading Telemetry C99 helpers (host-testable, shared with ObjC layer).
 */
void k93_stat_ring_init(K93PageStatRing *ring);

/*
 * Clamps page dwell duration in seconds: returns 0 if < K93_STATS_MIN_DWELL_SEC (1s),
 * caps at K93_STATS_MAX_DWELL_SEC (120s), otherwise returns (int)elapsed_sec.
 */
int k93_stat_clamp_dwell(int64_t elapsed_sec);

/*
 * Appends a completed page stat entry to the ring buffer after dwell clamping.
 * Returns 1 if ring->count >= K93_STATS_FLUSH_THRESHOLD (50), else 0.
 */
int k93_stat_ring_record_entry(K93PageStatRing *ring,
                               int64_t book_id,
                               int32_t page,
                               int64_t start_ts,
                               int64_t elapsed_sec,
                               int32_t total_pages);

/*
 * Finalizes any currently active page at now_ts and starts tracking a new page.
 * Returns 1 if ring->count >= K93_STATS_FLUSH_THRESHOLD (50), else 0.
 */
int k93_stat_ring_begin_page(K93PageStatRing *ring,
                             int64_t book_id,
                             int32_t page,
                             int32_t total_pages,
                             int64_t now_ts);

/*
 * Finalizes any currently active page at now_ts without starting a new page.
 */
void k93_stat_ring_end_page(K93PageStatRing *ring, int64_t now_ts);

/*
 * Inserts count K93PageStatEntry rows into page_stat_data in a single SQLite transaction.
 * Returns SQLITE_OK (0) on success, non-zero SQLite error code on failure.
 */
int k93_db_insert_page_stats(sqlite3 *db,
                             const K93PageStatEntry *entries,
                             size_t count,
                             char *err_buf,
                             size_t err_cap);

/*
 * Optionally ends the active page (when end_active != 0), flushes all buffered entries
 * to page_stat_data in one SQLite transaction, and clears ring->count on success.
 * Returns SQLITE_OK (0) on success, non-zero SQLite error code on failure.
 */
int k93_stat_ring_flush_to_db(K93PageStatRing *ring,
                              sqlite3 *db,
                              int64_t now_ts,
                              int end_active,
                              char *err_buf,
                              size_t err_cap);

/*
 * Queries 90-day reading stats aggregates (today, last 7 days, total, current & longest
 * streaks, finished books, up to 90 daily ISO buckets, and top 8 books by minutes).
 * Pass now_ts <= 0 to use current wall-clock UTC time.
 * Returns SQLITE_OK (0) on success, non-zero SQLite error code on failure.
 */
int k93_db_query_reading_stats(sqlite3 *db,
                               int64_t now_ts,
                               K93ReadingStatsSummaryC *out_summary,
                               char *err_buf,
                               size_t err_cap);

/*
 * Selective reading telemetry deletion & daily history helpers (v0.8.0).
 * iso_date must be strict "YYYY-MM-DD" (UTC).
 * Returns SQLITE_OK (0) on success, SQLITE_MISUSE on invalid arguments/format,
 * or non-zero SQLite error code on failure.
 */
int k93_db_reset_all_reading_stats(sqlite3 *db, char *err_buf, size_t err_cap);
int k93_db_reset_reading_stats_for_book(sqlite3 *db,
                                        int64_t book_id,
                                        char *err_buf,
                                        size_t err_cap);
int k93_db_delete_reading_stats_for_iso_date(sqlite3 *db,
                                             const char *iso_date,
                                             int *out_deleted_rows,
                                             char *err_buf,
                                             size_t err_cap);
int k93_db_query_daily_reading_stats(sqlite3 *db,
                                     size_t limit,
                                     K93DailyStatBucket *out_buckets,
                                     size_t *out_count,
                                     char *err_buf,
                                     size_t err_cap);

#ifdef __cplusplus
}
#endif

#endif /* K93_SQLITE_SCHEMA_H */

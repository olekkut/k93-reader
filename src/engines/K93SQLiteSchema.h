#ifndef K93_SQLITE_SCHEMA_H
#define K93_SQLITE_SCHEMA_H

#include <sqlite3.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_DB_SCHEMA_VERSION 5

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

#ifdef __cplusplus
}
#endif

#endif /* K93_SQLITE_SCHEMA_H */

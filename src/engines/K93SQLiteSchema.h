#ifndef K93_SQLITE_SCHEMA_H
#define K93_SQLITE_SCHEMA_H

#include <sqlite3.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_DB_SCHEMA_VERSION 4

/*
 * Returns current PRAGMA user_version (0 on a brand-new database), or -1 on error.
 */
int k93_db_get_schema_version(sqlite3 *db);

/*
 * Configures pragmas (foreign_keys = ON, cache_size = -1024, busy_timeout = 5000,
 * WAL mode when supported) and runs all incremental schema migrations up to
 * K93_DB_SCHEMA_VERSION.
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

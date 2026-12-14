#ifndef K93_SQLITE_SCHEMA_H
#define K93_SQLITE_SCHEMA_H

#include <sqlite3.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_DB_SCHEMA_VERSION 2

/*
 * Returns current PRAGMA user_version (0 on a brand-new database), or -1 on error.
 */
int k93_db_get_schema_version(sqlite3 *db);

/*
 * Configures pragmas (foreign_keys = ON, busy_timeout = 5000, WAL mode when supported)
 * and runs all incremental schema migrations up to K93_DB_SCHEMA_VERSION.
 * Returns 0 on success, non-zero SQLite error code on failure.
 */
int k93_db_apply_migrations(sqlite3 *db, char *err_buf, size_t err_cap);

#ifdef __cplusplus
}
#endif

#endif /* K93_SQLITE_SCHEMA_H */

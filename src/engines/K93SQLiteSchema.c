#include "K93SQLiteSchema.h"

#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

static void k93_set_err(char *err_buf, size_t err_cap, const char *msg) {
    if (err_buf != NULL && err_cap > 0) {
        snprintf(err_buf, err_cap, "%s", msg ? msg : "unknown sqlite error");
    }
}

static int k93_exec_sql(sqlite3 *db, const char *sql, char *err_buf, size_t err_cap) {
    char *zerr = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &zerr);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, zerr ? zerr : sqlite3_errmsg(db));
        if (zerr) {
            sqlite3_free(zerr);
        }
    }
    return rc;
}

static int k93_table_has_column(sqlite3 *db, const char *table_name, const char *col_name) {
    char sql[128];
    snprintf(sql, sizeof(sql), "PRAGMA table_info(%s);", table_name);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return 0;
    }
    int found = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char *name = sqlite3_column_text(stmt, 1);
        if (name != NULL && strcmp((const char *)name, col_name) == 0) {
            found = 1;
            break;
        }
    }
    sqlite3_finalize(stmt);
    return found;
}

int k93_db_get_schema_version(sqlite3 *db) {
    if (db == NULL) {
        return -1;
    }
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        return -1;
    }
    int version = -1;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        version = sqlite3_column_int(stmt, 0);
    }
    sqlite3_finalize(stmt);
    return version;
}

static const char *k93_migration_v1_sql =
    "CREATE TABLE IF NOT EXISTS schema_meta ("
    "  key TEXT PRIMARY KEY,"
    "  value TEXT NOT NULL"
    ");"
    "CREATE TABLE IF NOT EXISTS books ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  path TEXT NOT NULL UNIQUE,"
    "  filename TEXT NOT NULL,"
    "  title TEXT NOT NULL,"
    "  author TEXT NOT NULL DEFAULT '',"
    "  language TEXT NOT NULL DEFAULT '',"
    "  format INTEGER NOT NULL DEFAULT 0,"
    "  file_size INTEGER NOT NULL DEFAULT 0,"
    "  file_mtime REAL NOT NULL DEFAULT 0,"
    "  partial_md5 TEXT NOT NULL DEFAULT '',"
    "  cover_path TEXT NOT NULL DEFAULT '',"
    "  total_pages INTEGER NOT NULL DEFAULT 0,"
    "  current_page INTEGER NOT NULL DEFAULT 0,"
    "  current_chapter INTEGER NOT NULL DEFAULT 0,"
    "  char_offset INTEGER NOT NULL DEFAULT 0,"
    "  progress REAL NOT NULL DEFAULT 0.0,"
    "  last_opened REAL NOT NULL DEFAULT 0,"
    "  added_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_books_last_opened ON books(last_opened DESC);"
    "CREATE INDEX IF NOT EXISTS idx_books_title ON books(title COLLATE NOCASE);"
    "CREATE TABLE IF NOT EXISTS bookmarks ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  page_index INTEGER NOT NULL DEFAULT 0,"
    "  chapter_index INTEGER NOT NULL DEFAULT 0,"
    "  char_offset INTEGER NOT NULL DEFAULT 0,"
    "  label TEXT NOT NULL DEFAULT '',"
    "  excerpt TEXT NOT NULL DEFAULT '',"
    "  created_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_bookmarks_book ON bookmarks(book_id, created_at DESC);"
    "CREATE TABLE IF NOT EXISTS highlights ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  chapter_index INTEGER NOT NULL DEFAULT 0,"
    "  char_offset INTEGER NOT NULL DEFAULT 0,"
    "  char_length INTEGER NOT NULL DEFAULT 0,"
    "  page_index INTEGER NOT NULL DEFAULT 0,"
    "  selected_text TEXT NOT NULL DEFAULT '',"
    "  note TEXT NOT NULL DEFAULT '',"
    "  color_hex TEXT NOT NULL DEFAULT '#FFE58F',"
    "  created_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_highlights_book ON highlights(book_id, chapter_index, char_offset);"
    "CREATE TABLE IF NOT EXISTS book_settings ("
    "  book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,"
    "  theme_mode INTEGER NOT NULL DEFAULT 0,"
    "  font_family TEXT NOT NULL DEFAULT 'Georgia',"
    "  font_size REAL NOT NULL DEFAULT 19.0,"
    "  line_height REAL NOT NULL DEFAULT 1.45,"
    "  margin_h REAL NOT NULL DEFAULT 44.0,"
    "  margin_v REAL NOT NULL DEFAULT 36.0,"
    "  text_alignment INTEGER NOT NULL DEFAULT 1,"
    "  pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
    "  reading_direction INTEGER NOT NULL DEFAULT 0,"
    "  two_page_spread INTEGER NOT NULL DEFAULT 0,"
    "  show_footer INTEGER NOT NULL DEFAULT 1,"
    "  updated_at REAL NOT NULL DEFAULT 0"
    ");"
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '1');"
    "PRAGMA user_version = 1;";

static const char *k93_migration_v2_sql =
    "CREATE TABLE IF NOT EXISTS chapter_cache ("
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  file_mtime REAL NOT NULL,"
    "  file_size INTEGER NOT NULL,"
    "  font_key TEXT NOT NULL,"
    "  viewport_key TEXT NOT NULL,"
    "  chapter_page_counts_json TEXT NOT NULL DEFAULT '[]',"
    "  total_pages INTEGER NOT NULL DEFAULT 0,"
    "  toc_json TEXT NOT NULL DEFAULT '[]',"
    "  updated_at REAL NOT NULL DEFAULT 0,"
    "  PRIMARY KEY (book_id, file_mtime, file_size, font_key, viewport_key)"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_chapter_cache_book ON chapter_cache(book_id);"
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '2');"
    "PRAGMA user_version = 2;";

static const char *k93_migration_v3_tables_sql =
    "CREATE TABLE IF NOT EXISTS dictionary_cache ("
    "  word TEXT NOT NULL,"
    "  lang TEXT NOT NULL,"
    "  phonetic TEXT NOT NULL DEFAULT '',"
    "  definitions_json TEXT NOT NULL DEFAULT '[]',"
    "  source TEXT NOT NULL DEFAULT '',"
    "  updated_at REAL NOT NULL DEFAULT 0,"
    "  PRIMARY KEY (word, lang)"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_dictionary_cache_updated ON dictionary_cache(updated_at DESC);";

static const char *k93_migration_v3_finalize_sql =
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '3');"
    "PRAGMA user_version = 3;";

static const char *k93_migration_v4_tables_sql =
    "CREATE TABLE IF NOT EXISTS audio_notes ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  timestamp_sec REAL NOT NULL DEFAULT 0.0,"
    "  chapter_index INTEGER NOT NULL DEFAULT 0,"
    "  chapter_title TEXT NOT NULL DEFAULT '',"
    "  note TEXT NOT NULL DEFAULT '',"
    "  created_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_audio_notes_book ON audio_notes(book_id, timestamp_sec ASC);";

static const char *k93_migration_v4_finalize_sql =
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '4');"
    "PRAGMA user_version = 4;";

int k93_db_apply_migrations(sqlite3 *db, char *err_buf, size_t err_cap) {
    if (db == NULL) {
        k93_set_err(err_buf, err_cap, "db handle is NULL");
        return SQLITE_MISUSE;
    }

    int rc = k93_exec_sql(db, "PRAGMA foreign_keys = ON;", err_buf, err_cap);
    if (rc != SQLITE_OK) return rc;

    /* Enforce 1 MB SQLite page cache cap on every connection for 512 MB iPad 2 */
    rc = k93_exec_sql(db, "PRAGMA cache_size = -1024;", err_buf, err_cap);
    if (rc != SQLITE_OK) return rc;

    sqlite3_busy_timeout(db, 5000);

    /* Best-effort WAL mode; ignore failure on read-only or in-memory DBs */
    (void)sqlite3_exec(db, "PRAGMA journal_mode = WAL;", NULL, NULL, NULL);

    int version = k93_db_get_schema_version(db);
    if (version < 0) {
        k93_set_err(err_buf, err_cap, "failed to read PRAGMA user_version");
        return SQLITE_ERROR;
    }

    if (version < 1) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v1_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 2) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v2_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 3) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v3_tables_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        if (!k93_table_has_column(db, "books", "duration_sec")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE books ADD COLUMN duration_sec REAL NOT NULL DEFAULT 0.0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        if (!k93_table_has_column(db, "books", "last_position_sec")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE books ADD COLUMN last_position_sec REAL NOT NULL DEFAULT 0.0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        rc = k93_exec_sql(db, k93_migration_v3_finalize_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 4) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v4_tables_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        if (!k93_table_has_column(db, "books", "playback_rate")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE books ADD COLUMN playback_rate REAL NOT NULL DEFAULT 1.0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        if (!k93_table_has_column(db, "bookmarks", "timestamp_sec")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE bookmarks ADD COLUMN timestamp_sec REAL NOT NULL DEFAULT -1.0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        if (!k93_table_has_column(db, "book_settings", "column_mode")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE book_settings ADD COLUMN column_mode INTEGER NOT NULL DEFAULT 0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        rc = k93_exec_sql(db, k93_migration_v4_finalize_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    return SQLITE_OK;
}

int k93_db_backup_file(sqlite3 *src_db, const char *dest_path, char *err_buf, size_t err_cap) {
    if (src_db == NULL || dest_path == NULL || dest_path[0] == '\0') {
        k93_set_err(err_buf, err_cap, "invalid arguments to k93_db_backup_file");
        return SQLITE_MISUSE;
    }

    /* Remove any stale destination file or WAL/SHM sidecars before writing snapshot */
    (void)unlink(dest_path);
    size_t dlen = strlen(dest_path);
    if (dlen < 960) {
        char sidecar[1024];
        snprintf(sidecar, sizeof(sidecar), "%s-wal", dest_path);
        (void)unlink(sidecar);
        snprintf(sidecar, sizeof(sidecar), "%s-shm", dest_path);
        (void)unlink(sidecar);
    }

    sqlite3 *dst_db = NULL;
    int rc = sqlite3_open_v2(dest_path, &dst_db,
                             SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL);
    if (rc != SQLITE_OK || dst_db == NULL) {
        k93_set_err(err_buf, err_cap, dst_db ? sqlite3_errmsg(dst_db) : "failed to open backup destination");
        if (dst_db != NULL) {
            sqlite3_close(dst_db);
        }
        return (rc != SQLITE_OK) ? rc : SQLITE_CANTOPEN;
    }

    (void)sqlite3_exec(dst_db, "PRAGMA cache_size = -1024;", NULL, NULL, NULL);
    sqlite3_busy_timeout(dst_db, 5000);

    sqlite3_backup *bk = sqlite3_backup_init(dst_db, "main", src_db, "main");
    if (bk == NULL) {
        int err_code = sqlite3_errcode(dst_db);
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(dst_db));
        sqlite3_close(dst_db);
        (void)unlink(dest_path);
        return (err_code != SQLITE_OK) ? err_code : SQLITE_ERROR;
    }

    int busy_retries = 0;
    do {
        rc = sqlite3_backup_step(bk, 64);
        if (rc == SQLITE_BUSY || rc == SQLITE_LOCKED) {
            if (++busy_retries > 200) {
                break;
            }
            sqlite3_sleep(5);
        } else {
            busy_retries = 0;
        }
    } while (rc == SQLITE_OK || rc == SQLITE_BUSY || rc == SQLITE_LOCKED);

    int finish_rc = sqlite3_backup_finish(bk);
    if (rc != SQLITE_DONE) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(dst_db));
        sqlite3_close(dst_db);
        (void)unlink(dest_path);
        return (rc != SQLITE_OK) ? rc : SQLITE_ERROR;
    }
    if (finish_rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(dst_db));
        sqlite3_close(dst_db);
        (void)unlink(dest_path);
        return finish_rc;
    }

    /*
     * Switch snapshot journal_mode to DELETE before closing so WAL header bytes
     * copied from a live WAL source DB do not leave a standalone snapshot requiring
     * -shm creation when opened SQLITE_OPEN_READONLY on SQLite 3.8.5.
     */
    (void)sqlite3_exec(dst_db, "PRAGMA journal_mode = DELETE;", NULL, NULL, NULL);
    sqlite3_close(dst_db);

    if (dlen < 960) {
        char sidecar[1024];
        snprintf(sidecar, sizeof(sidecar), "%s-wal", dest_path);
        (void)unlink(sidecar);
        snprintf(sidecar, sizeof(sidecar), "%s-shm", dest_path);
        (void)unlink(sidecar);
    }
    return SQLITE_OK;
}

int k93_db_verify_integrity(const char *sqlite_path, char *err_buf, size_t err_cap) {
    if (sqlite_path == NULL || sqlite_path[0] == '\0') {
        k93_set_err(err_buf, err_cap, "sqlite_path is empty");
        return SQLITE_MISUSE;
    }

    sqlite3 *db = NULL;
    int used_rw_fallback = 0;
    int rc = sqlite3_open_v2(sqlite_path, &db, SQLITE_OPEN_READONLY, NULL);
    if (rc != SQLITE_OK || db == NULL) {
        if (db != NULL) {
            sqlite3_close(db);
            db = NULL;
        }
        rc = sqlite3_open_v2(sqlite_path, &db, SQLITE_OPEN_READWRITE, NULL);
        if (rc != SQLITE_OK || db == NULL) {
            k93_set_err(err_buf, err_cap, db ? sqlite3_errmsg(db) : "failed to open sqlite file");
            if (db != NULL) {
                sqlite3_close(db);
            }
            return (rc != SQLITE_OK) ? rc : SQLITE_CANTOPEN;
        }
        used_rw_fallback = 1;
    }

    (void)sqlite3_exec(db, "PRAGMA cache_size = -1024;", NULL, NULL, NULL);

    sqlite3_stmt *stmt = NULL;
    rc = sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, NULL);
    if (rc != SQLITE_OK && !used_rw_fallback &&
        (rc == SQLITE_CANTOPEN || rc == 8 /* SQLITE_READONLY */ || rc == 10 /* SQLITE_IOERR */)) {
        /*
         * SQLite 3.8.5 returns SQLITE_CANTOPEN when reading a WAL-header DB opened
         * SQLITE_OPEN_READONLY without an existing -shm file. Retry read-write
         * without creating new files so external WAL backups still validate cleanly.
         */
        sqlite3_close(db);
        db = NULL;
        rc = sqlite3_open_v2(sqlite_path, &db, SQLITE_OPEN_READWRITE, NULL);
        if (rc != SQLITE_OK || db == NULL) {
            k93_set_err(err_buf, err_cap, db ? sqlite3_errmsg(db) : "failed to reopen sqlite file");
            if (db != NULL) {
                sqlite3_close(db);
            }
            return (rc != SQLITE_OK) ? rc : SQLITE_CANTOPEN;
        }
        used_rw_fallback = 1;
        (void)sqlite3_exec(db, "PRAGMA cache_size = -1024;", NULL, NULL, NULL);
        rc = sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, NULL);
    }

    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        sqlite3_close(db);
        return rc;
    }

    int integrity_ok = 0;
    int row_count = 0;
    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        const unsigned char *txt = sqlite3_column_text(stmt, 0);
        row_count++;
        if (row_count == 1 && txt != NULL && strcasecmp((const char *)txt, "ok") == 0) {
            integrity_ok = 1;
        } else {
            integrity_ok = 0;
            k93_set_err(err_buf, err_cap, txt ? (const char *)txt : "integrity_check failed");
            break;
        }
    }
    sqlite3_finalize(stmt);

    if (!integrity_ok || row_count != 1) {
        if (err_buf && err_cap > 0 && err_buf[0] == '\0') {
            k93_set_err(err_buf, err_cap, "PRAGMA integrity_check did not return ok");
        }
        sqlite3_close(db);
        return SQLITE_CORRUPT;
    }

    int has_books = 0;
    rc = sqlite3_prepare_v2(db,
                            "SELECT name FROM sqlite_master WHERE type='table' AND name='books';",
                            -1, &stmt, NULL);
    if (rc == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            has_books = 1;
        }
        sqlite3_finalize(stmt);
    }

    if (used_rw_fallback) {
        (void)sqlite3_exec(db, "PRAGMA journal_mode = DELETE;", NULL, NULL, NULL);
    }
    sqlite3_close(db);

    if (used_rw_fallback && strlen(sqlite_path) < 960) {
        char sidecar[1024];
        snprintf(sidecar, sizeof(sidecar), "%s-wal", sqlite_path);
        (void)unlink(sidecar);
        snprintf(sidecar, sizeof(sidecar), "%s-shm", sqlite_path);
        (void)unlink(sidecar);
    }

    if (!has_books) {
        k93_set_err(err_buf, err_cap, "database missing core books table");
        return SQLITE_ERROR;
    }
    return SQLITE_OK;
}

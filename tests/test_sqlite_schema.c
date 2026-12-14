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

static int query_int(sqlite3 *db, const char *sql) {
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "sqlite3_prepare_v2 failed");
    CHECK(sqlite3_step(stmt) == SQLITE_ROW, "expected row from query_int");
    int val = sqlite3_column_int(stmt, 0);
    sqlite3_finalize(stmt);
    return val;
}

static void query_text(sqlite3 *db, const char *sql, char *buf, size_t cap) {
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "sqlite3_prepare_v2 failed");
    CHECK(sqlite3_step(stmt) == SQLITE_ROW, "expected row from query_text");
    const unsigned char *txt = sqlite3_column_text(stmt, 0);
    snprintf(buf, cap, "%s", txt ? (const char *)txt : "");
    sqlite3_finalize(stmt);
}

static void exec_ok(sqlite3 *db, const char *sql) {
    char *zerr = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &zerr);
    if (rc != SQLITE_OK) {
        fprintf(stderr, "SQL ERROR (%d): %s\nSQL: %s\n", rc, zerr ? zerr : sqlite3_errmsg(db), sql);
        if (zerr) sqlite3_free(zerr);
        exit(1);
    }
}

static void test_chapter_cache_crud_and_cascade(sqlite3 *db) {
    /* Insert a parent book if not present */
    exec_ok(db,
            "INSERT OR IGNORE INTO books(id, path, filename, title, author, format, file_size, file_mtime) "
            "VALUES(100, '/var/mobile/Documents/K93Reader/cache-test.rtf', 'cache-test.rtf', "
            "'Cache Test Book', 'Tester', 6, 10553030, 1734000000.5);");

    /* Upsert cache entry */
    exec_ok(db,
            "INSERT OR REPLACE INTO chapter_cache("
            "book_id, file_mtime, file_size, font_key, viewport_key, "
            "chapter_page_counts_json, total_pages, toc_json, updated_at) "
            "VALUES(100, 1734000000.5, 10553030, 'Georgia|19.0|1.45|44|36|1', '768x960', "
            "'[12,18,24]', 54, '[{\"title\":\"Ch 1\",\"chapter\":0}]', 1734000100.0);");

    CHECK(query_int(db, "SELECT total_pages FROM chapter_cache WHERE book_id=100 AND font_key='Georgia|19.0|1.45|44|36|1';") == 54,
          "chapter_cache lookup total_pages mismatch");

    /* Upsert same PK updates total_pages without duplicating row */
    exec_ok(db,
            "INSERT OR REPLACE INTO chapter_cache("
            "book_id, file_mtime, file_size, font_key, viewport_key, "
            "chapter_page_counts_json, total_pages, toc_json, updated_at) "
            "VALUES(100, 1734000000.5, 10553030, 'Georgia|19.0|1.45|44|36|1', '768x960', "
            "'[14,20,26]', 60, '[{\"title\":\"Ch 1\",\"chapter\":0}]', 1734000200.0);");

    CHECK(query_int(db, "SELECT COUNT(*) FROM chapter_cache WHERE book_id=100;") == 1,
          "chapter_cache upsert should replace existing PK row");
    CHECK(query_int(db, "SELECT total_pages FROM chapter_cache WHERE book_id=100;") == 60,
          "chapter_cache updated total_pages mismatch");

    /* Second viewport creates distinct entry */
    exec_ok(db,
            "INSERT OR REPLACE INTO chapter_cache("
            "book_id, file_mtime, file_size, font_key, viewport_key, "
            "chapter_page_counts_json, total_pages, toc_json, updated_at) "
            "VALUES(100, 1734000000.5, 10553030, 'Georgia|19.0|1.45|44|36|1', '1024x704', "
            "'[10,15,20]', 45, '[]', 1734000250.0);");
    CHECK(query_int(db, "SELECT COUNT(*) FROM chapter_cache WHERE book_id=100;") == 2,
          "chapter_cache should allow distinct viewport_key rows");

    /* Deleting parent book must CASCADE delete chapter_cache entries */
    exec_ok(db, "DELETE FROM books WHERE id=100;");
    CHECK(query_int(db, "SELECT COUNT(*) FROM chapter_cache WHERE book_id=100;") == 0,
          "ON DELETE CASCADE failed for chapter_cache");
}

static void test_fresh_v0_to_v2(const char *db_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open failed");

    CHECK(K93_DB_SCHEMA_VERSION == 2, "K93_DB_SCHEMA_VERSION must be 2 in v0.3.0");
    CHECK(k93_db_get_schema_version(db) == 0, "fresh DB schema version must be 0");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "Migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "first v0 -> v2 migration failed");
    CHECK(k93_db_get_schema_version(db) == 2, "schema version after fresh migration must be 2");

    /* Idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent migration failed");
    CHECK(k93_db_get_schema_version(db) == 2, "schema version changed on idempotent migration");

    char meta_ver[32] = {0};
    query_text(db, "SELECT value FROM schema_meta WHERE key='schema_version';", meta_ver, sizeof(meta_ver));
    CHECK(strcmp(meta_ver, "2") == 0, "schema_meta schema_version must be '2'");

    test_chapter_cache_crud_and_cascade(db);

    sqlite3_close(db);
}

static void test_upgrade_v1_to_v2(const char *db_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open (v1->v2) failed");

    /* Construct an authentic v0.2.0 schema v1 database with existing user data */
    exec_ok(db,
            "PRAGMA foreign_keys = ON;"
            "CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);"
            "CREATE TABLE books ("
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
            "CREATE TABLE bookmarks ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  page_index INTEGER NOT NULL DEFAULT 0,"
            "  chapter_index INTEGER NOT NULL DEFAULT 0,"
            "  char_offset INTEGER NOT NULL DEFAULT 0,"
            "  label TEXT NOT NULL DEFAULT '',"
            "  excerpt TEXT NOT NULL DEFAULT '',"
            "  created_at REAL NOT NULL DEFAULT 0"
            ");"
            "CREATE TABLE highlights ("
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
            "CREATE TABLE book_settings ("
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
            "INSERT INTO schema_meta(key, value) VALUES('schema_version', '1');"
            "INSERT INTO books(id, path, filename, title, author, format, file_size, file_mtime, total_pages, current_page, current_chapter, progress) "
            "  VALUES(1, '/var/mobile/Documents/K93Reader/existing.epub', 'existing.epub', 'Legacy Book', 'Author A', 1, 98765, 1730000000.0, 120, 42, 5, 0.35);"
            "INSERT INTO bookmarks(book_id, page_index, chapter_index, label, excerpt) "
            "  VALUES(1, 42, 5, 'Chapter 5 Bookmark', 'Important passage');"
            "INSERT INTO highlights(book_id, chapter_index, char_offset, char_length, page_index, selected_text, note) "
            "  VALUES(1, 5, 120, 24, 42, 'Highlighted sentence here', 'My note');"
            "INSERT INTO book_settings(book_id, theme_mode, font_family, font_size) "
            "  VALUES(1, 3, 'Palatino', 21.5);"
            "PRAGMA user_version = 1;");

    CHECK(k93_db_get_schema_version(db) == 1, "pre-upgrade DB must be schema v1");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "v1 -> v2 migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "v1 -> v2 migration failed");
    CHECK(k93_db_get_schema_version(db) == 2, "upgraded DB must be schema v2");

    /* Verify all pre-existing v1 rows survived intact */
    char title[128] = {0};
    char bm_label[128] = {0};
    char hl_note[128] = {0};
    char font[64] = {0};
    query_text(db, "SELECT title FROM books WHERE id=1;", title, sizeof(title));
    query_text(db, "SELECT label FROM bookmarks WHERE book_id=1;", bm_label, sizeof(bm_label));
    query_text(db, "SELECT note FROM highlights WHERE book_id=1;", hl_note, sizeof(hl_note));
    query_text(db, "SELECT font_family FROM book_settings WHERE book_id=1;", font, sizeof(font));

    CHECK(strcmp(title, "Legacy Book") == 0, "v1 book title lost during v1->v2 migration");
    CHECK(query_int(db, "SELECT current_page FROM books WHERE id=1;") == 42, "v1 book progress lost");
    CHECK(strcmp(bm_label, "Chapter 5 Bookmark") == 0, "v1 bookmark lost during v1->v2 migration");
    CHECK(strcmp(hl_note, "My note") == 0, "v1 highlight lost during v1->v2 migration");
    CHECK(strcmp(font, "Palatino") == 0, "v1 book_settings lost during v1->v2 migration");

    /* Verify chapter_cache works for the migrated book and for new books */
    exec_ok(db,
            "INSERT OR REPLACE INTO chapter_cache("
            "book_id, file_mtime, file_size, font_key, viewport_key, "
            "chapter_page_counts_json, total_pages, toc_json, updated_at) "
            "VALUES(1, 1730000000.0, 98765, 'Palatino|21.5|1.45|44|36|1', '768x960', "
            "'[10,20,30]', 60, '[]', 1734000300.0);");
    CHECK(query_int(db, "SELECT total_pages FROM chapter_cache WHERE book_id=1;") == 60,
          "chapter_cache lookup on migrated v1 book failed");

    test_chapter_cache_crud_and_cascade(db);

    sqlite3_close(db);
}

int main(int argc, char **argv) {
    const char *fresh_db = (argc >= 2) ? argv[1] : ":memory:";
    const char *upgrade_db = (argc >= 3) ? argv[2] : ":memory:";

    test_fresh_v0_to_v2(fresh_db);
    test_upgrade_v1_to_v2(upgrade_db);

    printf("PASS: test_sqlite_schema (v0->v2 + v1->v2 preservation + chapter_cache CRUD/cascade + idempotency)\n");
    return 0;
}

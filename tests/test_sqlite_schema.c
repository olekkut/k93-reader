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

static int query_int(sqlite3 *db, const char *sql) {
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "sqlite3_prepare_v2 failed");
    CHECK(sqlite3_step(stmt) == SQLITE_ROW, "expected row from query_int");
    int val = sqlite3_column_int(stmt, 0);
    sqlite3_finalize(stmt);
    return val;
}

static double query_double(sqlite3 *db, const char *sql) {
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "sqlite3_prepare_v2 failed");
    CHECK(sqlite3_step(stmt) == SQLITE_ROW, "expected row from query_double");
    double val = sqlite3_column_double(stmt, 0);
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

static void test_audiobook_columns_and_dictionary_cache_crud(sqlite3 *db) {
    /* 1. Verify books.duration_sec and books.last_position_sec columns */
    exec_ok(db,
            "INSERT OR REPLACE INTO books("
            "id, path, filename, title, author, format, file_size, file_mtime, duration_sec, last_position_sec, progress) "
            "VALUES(200, '/var/mobile/Documents/K93Reader/sample-audio.m4b', 'sample-audio.m4b', "
            "'Sample Audiobook', 'Narrator', 12, 258695559, 1734000500.0, 21450.5, 1234.25, 0.0575);");

    double dur = query_double(db, "SELECT duration_sec FROM books WHERE id=200;");
    double pos = query_double(db, "SELECT last_position_sec FROM books WHERE id=200;");
    CHECK(fabs(dur - 21450.5) < 0.01, "books.duration_sec readback mismatch");
    CHECK(fabs(pos - 1234.25) < 0.01, "books.last_position_sec readback mismatch");

    exec_ok(db, "UPDATE books SET last_position_sec=3600.75, progress=0.1678 WHERE id=200;");
    pos = query_double(db, "SELECT last_position_sec FROM books WHERE id=200;");
    CHECK(fabs(pos - 3600.75) < 0.01, "books.last_position_sec update mismatch");

    /* Verify default 0.0 when inserting a regular ebook without explicit duration/position */
    exec_ok(db,
            "INSERT OR REPLACE INTO books(id, path, filename, title, author, format) "
            "VALUES(201, '/var/mobile/Documents/K93Reader/default-cols.epub', 'default-cols.epub', "
            "'Default Cols', 'Author', 1);");
    CHECK(fabs(query_double(db, "SELECT duration_sec FROM books WHERE id=201;")) < 0.001,
          "books.duration_sec default must be 0");
    CHECK(fabs(query_double(db, "SELECT last_position_sec FROM books WHERE id=201;")) < 0.001,
          "books.last_position_sec default must be 0");

    exec_ok(db, "DELETE FROM books WHERE id IN (200, 201);");

    /* 2. Verify dictionary_cache CRUD (PK = (word, lang)) */
    exec_ok(db, "DELETE FROM dictionary_cache;");
    exec_ok(db,
            "INSERT OR REPLACE INTO dictionary_cache("
            "word, lang, phonetic, definitions_json, source, updated_at) "
            "VALUES('ephemeral', 'en', '/i-fem-er-al/', "
            "'[{\"partOfSpeech\":\"adjective\",\"definitions\":[\"Lasting for a very short time.\"]}]', "
            "'dictionaryapi.dev', 1734100000.0);");

    CHECK(query_int(db, "SELECT COUNT(*) FROM dictionary_cache;") == 1,
          "dictionary_cache insert count mismatch");

    char phonetic[64] = {0};
    char source[64] = {0};
    char defs[256] = {0};
    query_text(db, "SELECT phonetic FROM dictionary_cache WHERE word='ephemeral' AND lang='en';",
               phonetic, sizeof(phonetic));
    query_text(db, "SELECT source FROM dictionary_cache WHERE word='ephemeral' AND lang='en';",
               source, sizeof(source));
    query_text(db, "SELECT definitions_json FROM dictionary_cache WHERE word='ephemeral' AND lang='en';",
               defs, sizeof(defs));
    CHECK(strcmp(phonetic, "/i-fem-er-al/") == 0, "dictionary_cache phonetic mismatch");
    CHECK(strcmp(source, "dictionaryapi.dev") == 0, "dictionary_cache source mismatch");
    CHECK(strstr(defs, "Lasting for a very short time.") != NULL, "dictionary_cache definitions_json mismatch");

    /* Upsert same (word, lang) replaces without duplicating */
    exec_ok(db,
            "INSERT OR REPLACE INTO dictionary_cache("
            "word, lang, phonetic, definitions_json, source, updated_at) "
            "VALUES('ephemeral', 'en', '/i-fem-er-al/', "
            "'[{\"partOfSpeech\":\"adjective\",\"definitions\":[\"Short-lived.\"]}]', "
            "'wiktionary.org', 1734100500.0);");
    CHECK(query_int(db, "SELECT COUNT(*) FROM dictionary_cache WHERE word='ephemeral' AND lang='en';") == 1,
          "dictionary_cache PK (word, lang) upsert must replace existing row");
    query_text(db, "SELECT source FROM dictionary_cache WHERE word='ephemeral' AND lang='en';",
               source, sizeof(source));
    CHECK(strcmp(source, "wiktionary.org") == 0, "dictionary_cache updated source mismatch");

    /* Distinct lang for same word + UTF-8 Cyrillic & Polish entries */
    exec_ok(db,
            "INSERT OR REPLACE INTO dictionary_cache("
            "word, lang, phonetic, definitions_json, source, updated_at) "
            "VALUES('ephemeral', 'pl', '', '[{\"partOfSpeech\":\"noun\",\"definitions\":[\"efemeryczny\"]}]', "
            "'wiktionary.org', 1734100600.0);");
    exec_ok(db,
            "INSERT OR REPLACE INTO dictionary_cache("
            "word, lang, phonetic, definitions_json, source, updated_at) "
            "VALUES('\xd0\xba\xd0\xbd\xd0\xb8\xd0\xb3\xd0\xb0', 'ru', '', "
            "'[{\"partOfSpeech\":\"noun\",\"definitions\":[\"printed work\"]}]', "
            "'wiktionary.org', 1734100700.0);");
    CHECK(query_int(db, "SELECT COUNT(*) FROM dictionary_cache;") == 3,
          "dictionary_cache multilingual row count mismatch");

    /* Delete single row & clear */
    exec_ok(db, "DELETE FROM dictionary_cache WHERE word='ephemeral' AND lang='en';");
    CHECK(query_int(db, "SELECT COUNT(*) FROM dictionary_cache;") == 2,
          "dictionary_cache delete single entry failed");

    exec_ok(db, "DELETE FROM dictionary_cache;");
    CHECK(query_int(db, "SELECT COUNT(*) FROM dictionary_cache;") == 0,
          "dictionary_cache clear failed");
}

static void test_v4_audio_notes_playback_rate_and_backup(sqlite3 *db, const char *backup_path, const char *corrupt_path) {
    /* 1. Verify PRAGMA cache_size == -1024 */
    CHECK(query_int(db, "PRAGMA cache_size;") == -1024,
          "PRAGMA cache_size must be -1024 (1 MB cap)");

    /* 2. Verify books.playback_rate, bookmarks.timestamp_sec, book_settings.column_mode, audio_notes CRUD + CASCADE */
    exec_ok(db,
            "INSERT OR REPLACE INTO books("
            "id, path, filename, title, author, format, file_size, file_mtime, duration_sec, last_position_sec, playback_rate) "
            "VALUES(300, '/var/mobile/Documents/K93Reader/v4-audio.m4b', 'v4-audio.m4b', "
            "'V4 Audio Book', 'Voice Actor', 12, 50000000, 1735000000.0, 18000.0, 420.5, 1.35);");
    CHECK(fabs(query_double(db, "SELECT playback_rate FROM books WHERE id=300;") - 1.35) < 0.001,
          "books.playback_rate readback mismatch");

    exec_ok(db,
            "INSERT OR REPLACE INTO books(id, path, filename, title, author, format) "
            "VALUES(301, '/var/mobile/Documents/K93Reader/v4-default.epub', 'v4-default.epub', "
            "'V4 Default Book', 'Author', 1);");
    CHECK(fabs(query_double(db, "SELECT playback_rate FROM books WHERE id=301;") - 1.0) < 0.001,
          "books.playback_rate default must be 1.0");

    exec_ok(db,
            "INSERT INTO bookmarks(book_id, page_index, chapter_index, label, excerpt, timestamp_sec) "
            "VALUES(300, 0, 2, 'Sleep timer start', 'Chapter 3', 420.5);");
    CHECK(fabs(query_double(db, "SELECT timestamp_sec FROM bookmarks WHERE book_id=300;") - 420.5) < 0.001,
          "bookmarks.timestamp_sec readback mismatch");

    exec_ok(db,
            "INSERT INTO bookmarks(book_id, page_index, label) VALUES(301, 5, 'Text BM');");
    CHECK(fabs(query_double(db, "SELECT timestamp_sec FROM bookmarks WHERE book_id=301;") - (-1.0)) < 0.001,
          "bookmarks.timestamp_sec default must be -1.0");

    exec_ok(db,
            "INSERT OR REPLACE INTO book_settings(book_id, theme_mode, font_family, font_size, column_mode) "
            "VALUES(301, 4, 'Literata', 19.0, 2);");
    CHECK(query_int(db, "SELECT column_mode FROM book_settings WHERE book_id=301;") == 2,
          "book_settings.column_mode readback mismatch");

    exec_ok(db,
            "INSERT INTO audio_notes(book_id, timestamp_sec, chapter_index, chapter_title, note, created_at) "
            "VALUES(300, 425.0, 2, 'Chapter 3', 'Great quote at 07:05', 1735000100.0);");
    CHECK(query_int(db, "SELECT COUNT(*) FROM audio_notes WHERE book_id=300;") == 1,
          "audio_notes insert failed");
    char anote[128] = {0};
    query_text(db, "SELECT note FROM audio_notes WHERE book_id=300;", anote, sizeof(anote));
    CHECK(strcmp(anote, "Great quote at 07:05") == 0, "audio_notes text mismatch");

    /* 3. Verify atomic sqlite3_backup hot snapshot & integrity check while DB is open in WAL mode */
    if (backup_path != NULL && backup_path[0] != '\0') {
        char berr[256] = {0};
        int brc = k93_db_backup_file(db, backup_path, berr, sizeof(berr));
        if (brc != SQLITE_OK) {
            fprintf(stderr, "k93_db_backup_file error (%d): %s\n", brc, berr);
        }
        CHECK(brc == SQLITE_OK, "k93_db_backup_file failed");

        berr[0] = '\0';
        int vrc = k93_db_verify_integrity(backup_path, berr, sizeof(berr));
        if (vrc != SQLITE_OK) {
            fprintf(stderr, "k93_db_verify_integrity error (%d): %s\n", vrc, berr);
        }
        CHECK(vrc == SQLITE_OK, "k93_db_verify_integrity failed on valid hot snapshot");

        sqlite3 *snap = NULL;
        CHECK(sqlite3_open(backup_path, &snap) == SQLITE_OK && snap != NULL, "failed to open hot snapshot");
        CHECK(query_int(snap, "SELECT COUNT(*) FROM audio_notes WHERE book_id=300;") == 1,
              "hot snapshot missing audio_notes row");
        CHECK(fabs(query_double(snap, "SELECT playback_rate FROM books WHERE id=300;") - 1.35) < 0.001,
              "hot snapshot missing playback_rate");
        sqlite3_close(snap);
    }

    /* 4. Verify k93_db_verify_integrity rejects a corrupt file */
    if (corrupt_path != NULL && corrupt_path[0] != '\0') {
        FILE *fp = fopen(corrupt_path, "wb");
        CHECK(fp != NULL, "failed to create corrupt test file");
        const char *garbage = "NOT A VALID SQLITE DATABASE FILE 1234567890";
        fwrite(garbage, 1, strlen(garbage), fp);
        fclose(fp);

        char cerr[256] = {0};
        int crc = k93_db_verify_integrity(corrupt_path, cerr, sizeof(cerr));
        CHECK(crc != SQLITE_OK, "k93_db_verify_integrity MUST reject corrupt file");
    }

    /* 5. Verify ON DELETE CASCADE cleans audio_notes */
    exec_ok(db, "DELETE FROM books WHERE id IN (300, 301);");
    CHECK(query_int(db, "SELECT COUNT(*) FROM audio_notes WHERE book_id=300;") == 0,
          "ON DELETE CASCADE failed for audio_notes");
}

static void test_fresh_v0_to_v4(const char *db_path, const char *backup_path, const char *corrupt_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open failed");

    CHECK(K93_DB_SCHEMA_VERSION == 4, "K93_DB_SCHEMA_VERSION must be 4 in v0.5.0");
    CHECK(k93_db_get_schema_version(db) == 0, "fresh DB schema version must be 0");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "Migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "first v0 -> v4 migration failed");
    CHECK(k93_db_get_schema_version(db) == 4, "schema version after fresh migration must be 4");

    /* Idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v4 migration failed");
    CHECK(k93_db_get_schema_version(db) == 4, "schema version changed on idempotent migration");

    char meta_ver[32] = {0};
    query_text(db, "SELECT value FROM schema_meta WHERE key='schema_version';", meta_ver, sizeof(meta_ver));
    CHECK(strcmp(meta_ver, "4") == 0, "schema_meta schema_version must be '4'");

    test_chapter_cache_crud_and_cascade(db);
    test_audiobook_columns_and_dictionary_cache_crud(db);
    test_v4_audio_notes_playback_rate_and_backup(db, backup_path, corrupt_path);

    sqlite3_close(db);
}

static void test_upgrade_v1_to_v3(const char *db_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open (v1->v3) failed");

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
        fprintf(stderr, "v1 -> v3 migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "v1 -> v4 migration failed");
    CHECK(k93_db_get_schema_version(db) == 4, "upgraded DB must be schema v4");

    /* Verify all pre-existing v1 rows survived intact */
    char title[128] = {0};
    char bm_label[128] = {0};
    char hl_note[128] = {0};
    char font[64] = {0};
    query_text(db, "SELECT title FROM books WHERE id=1;", title, sizeof(title));
    query_text(db, "SELECT label FROM bookmarks WHERE book_id=1;", bm_label, sizeof(bm_label));
    query_text(db, "SELECT note FROM highlights WHERE book_id=1;", hl_note, sizeof(hl_note));
    query_text(db, "SELECT font_family FROM book_settings WHERE book_id=1;", font, sizeof(font));

    CHECK(strcmp(title, "Legacy Book") == 0, "v1 book title lost during v1->v3 migration");
    CHECK(query_int(db, "SELECT current_page FROM books WHERE id=1;") == 42, "v1 book progress lost");
    CHECK(fabs(query_double(db, "SELECT duration_sec FROM books WHERE id=1;")) < 0.001,
          "migrated v1 book duration_sec must default to 0");
    CHECK(fabs(query_double(db, "SELECT last_position_sec FROM books WHERE id=1;")) < 0.001,
          "migrated v1 book last_position_sec must default to 0");
    CHECK(strcmp(bm_label, "Chapter 5 Bookmark") == 0, "v1 bookmark lost during v1->v3 migration");
    CHECK(strcmp(hl_note, "My note") == 0, "v1 highlight lost during v1->v3 migration");
    CHECK(strcmp(font, "Palatino") == 0, "v1 book_settings lost during v1->v3 migration");

    test_chapter_cache_crud_and_cascade(db);
    test_audiobook_columns_and_dictionary_cache_crud(db);
    test_v4_audio_notes_playback_rate_and_backup(db, NULL, NULL);

    sqlite3_close(db);
}

static void test_upgrade_v2_to_v3(const char *db_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open (v2->v3) failed");

    /* Construct an authentic v0.3.0 schema v2 database (with chapter_cache, without v3 columns/table) */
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
            "CREATE TABLE chapter_cache ("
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
            "INSERT INTO schema_meta(key, value) VALUES('schema_version', '2');"
            "INSERT INTO books(id, path, filename, title, author, format, file_size, file_mtime, total_pages, current_page, current_chapter, progress) "
            "  VALUES(1, '/var/mobile/Documents/K93Reader/v2-book.fb2', 'v2-book.fb2', 'V2 Classic', 'Author V2', 7, 543210, 1732000000.0, 240, 88, 9, 0.366);"
            "INSERT INTO bookmarks(book_id, page_index, chapter_index, label, excerpt) "
            "  VALUES(1, 88, 9, 'V2 Bookmark', 'Preserved across v2->v3');"
            "INSERT INTO highlights(book_id, chapter_index, char_offset, char_length, page_index, selected_text, note) "
            "  VALUES(1, 9, 250, 18, 88, 'V2 quote', 'V2 note');"
            "INSERT INTO book_settings(book_id, theme_mode, font_family, font_size) "
            "  VALUES(1, 1, 'Georgia', 20.0);"
            "INSERT INTO chapter_cache(book_id, file_mtime, file_size, font_key, viewport_key, chapter_page_counts_json, total_pages, toc_json, updated_at) "
            "  VALUES(1, 1732000000.0, 543210, 'Georgia|20.0|1.45|44|36|1', '768x960', '[20,30,40]', 90, '[]', 1732000100.0);"
            "PRAGMA user_version = 2;");

    CHECK(k93_db_get_schema_version(db) == 2, "pre-upgrade DB must be schema v2");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "v2 -> v3 migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "v2 -> v4 migration failed");
    CHECK(k93_db_get_schema_version(db) == 4, "upgraded v2 DB must be schema v4");

    /* Re-run migration to confirm safe ALTER TABLE idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v2 -> v4 re-migration failed");
    CHECK(k93_db_get_schema_version(db) == 4, "schema version changed on idempotent re-migration");

    char meta_ver[32] = {0};
    char title[128] = {0};
    char bm_label[128] = {0};
    char hl_note[128] = {0};
    query_text(db, "SELECT value FROM schema_meta WHERE key='schema_version';", meta_ver, sizeof(meta_ver));
    query_text(db, "SELECT title FROM books WHERE id=1;", title, sizeof(title));
    query_text(db, "SELECT label FROM bookmarks WHERE book_id=1;", bm_label, sizeof(bm_label));
    query_text(db, "SELECT note FROM highlights WHERE book_id=1;", hl_note, sizeof(hl_note));

    CHECK(strcmp(meta_ver, "4") == 0, "schema_meta must be '4' after v2->v4");
    CHECK(strcmp(title, "V2 Classic") == 0, "v2 book title lost during v2->v3 migration");
    CHECK(query_int(db, "SELECT current_page FROM books WHERE id=1;") == 88, "v2 book progress lost");
    CHECK(strcmp(bm_label, "V2 Bookmark") == 0, "v2 bookmark lost during v2->v3 migration");
    CHECK(strcmp(hl_note, "V2 note") == 0, "v2 highlight lost during v2->v3 migration");
    CHECK(query_int(db, "SELECT total_pages FROM chapter_cache WHERE book_id=1;") == 90,
          "v2 chapter_cache lost during v2->v3 migration");
    CHECK(fabs(query_double(db, "SELECT duration_sec FROM books WHERE id=1;")) < 0.001,
          "migrated v2 book duration_sec must default to 0");
    CHECK(fabs(query_double(db, "SELECT last_position_sec FROM books WHERE id=1;")) < 0.001,
          "migrated v2 book last_position_sec must default to 0");

    /* Update duration_sec & last_position_sec on migrated v2 row */
    exec_ok(db, "UPDATE books SET duration_sec=7200.0, last_position_sec=645.5 WHERE id=1;");
    CHECK(fabs(query_double(db, "SELECT duration_sec FROM books WHERE id=1;") - 7200.0) < 0.01,
          "failed to update duration_sec on migrated v2 row");
    CHECK(fabs(query_double(db, "SELECT last_position_sec FROM books WHERE id=1;") - 645.5) < 0.01,
          "failed to update last_position_sec on migrated v2 row");

    test_chapter_cache_crud_and_cascade(db);
    test_audiobook_columns_and_dictionary_cache_crud(db);
    test_v4_audio_notes_playback_rate_and_backup(db, NULL, NULL);

    sqlite3_close(db);
}

static void test_upgrade_v3_to_v4(const char *db_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open (v3->v4) failed");

    /* Construct an authentic v0.4.0 schema v3 database with user books, bookmarks, highlights, dict cache */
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
            "  added_at REAL NOT NULL DEFAULT 0,"
            "  duration_sec REAL NOT NULL DEFAULT 0.0,"
            "  last_position_sec REAL NOT NULL DEFAULT 0.0"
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
            "CREATE TABLE chapter_cache ("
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
            "CREATE TABLE dictionary_cache ("
            "  word TEXT NOT NULL,"
            "  lang TEXT NOT NULL,"
            "  phonetic TEXT NOT NULL DEFAULT '',"
            "  definitions_json TEXT NOT NULL DEFAULT '[]',"
            "  source TEXT NOT NULL DEFAULT '',"
            "  updated_at REAL NOT NULL DEFAULT 0,"
            "  PRIMARY KEY (word, lang)"
            ");"
            "INSERT INTO schema_meta(key, value) VALUES('schema_version', '3');"
            "INSERT INTO books(id, path, filename, title, author, format, duration_sec, last_position_sec, progress) "
            "  VALUES(1, '/var/mobile/Documents/K93Reader/v3-audio.m4b', 'v3-audio.m4b', 'V3 Audiobook', 'Narrator', 12, 23886.0, 912.5, 0.038);"
            "INSERT INTO bookmarks(book_id, page_index, chapter_index, label, excerpt) "
            "  VALUES(1, 0, 2, 'V3 Spot', 'Preserved across v3->v4');"
            "INSERT INTO dictionary_cache(word, lang, phonetic, definitions_json, source, updated_at) "
            "  VALUES('book', 'en', '/bvk/', '[]', 'dictionaryapi.dev', 1734200000.0);"
            "PRAGMA user_version = 3;");

    CHECK(k93_db_get_schema_version(db) == 3, "pre-upgrade DB must be schema v3");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "v3 -> v4 migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "v3 -> v4 migration failed");
    CHECK(k93_db_get_schema_version(db) == 4, "upgraded v3 DB must be schema v4");

    /* Confirm idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v3 -> v4 re-migration failed");
    CHECK(k93_db_get_schema_version(db) == 4, "schema version changed on v3->v4 re-migration");

    /* Confirm v3 data survived intact and v4 defaults populated */
    char title[128] = {0};
    query_text(db, "SELECT title FROM books WHERE id=1;", title, sizeof(title));
    CHECK(strcmp(title, "V3 Audiobook") == 0, "v3 book title lost");
    CHECK(fabs(query_double(db, "SELECT duration_sec FROM books WHERE id=1;") - 23886.0) < 0.01, "v3 duration lost");
    CHECK(fabs(query_double(db, "SELECT last_position_sec FROM books WHERE id=1;") - 912.5) < 0.01, "v3 position lost");
    CHECK(fabs(query_double(db, "SELECT playback_rate FROM books WHERE id=1;") - 1.0) < 0.001, "v4 default playback_rate must be 1.0");
    CHECK(fabs(query_double(db, "SELECT timestamp_sec FROM bookmarks WHERE book_id=1;") - (-1.0)) < 0.001, "v4 default timestamp_sec must be -1.0");
    CHECK(query_int(db, "SELECT COUNT(*) FROM dictionary_cache WHERE word='book';") == 1, "v3 dictionary_cache lost");

    test_v4_audio_notes_playback_rate_and_backup(db, NULL, NULL);
    sqlite3_close(db);
}

int main(int argc, char **argv) {
    const char *fresh_db = (argc >= 2) ? argv[1] : ":memory:";
    const char *upgrade_v1_db = (argc >= 3) ? argv[2] : ":memory:";
    const char *upgrade_v2_db = (argc >= 4) ? argv[3] : ":memory:";
    const char *upgrade_v3_db = (argc >= 5) ? argv[4] : ":memory:";
    const char *backup_db = (argc >= 6) ? argv[5] : NULL;
    const char *corrupt_db = (argc >= 7) ? argv[6] : NULL;

    test_fresh_v0_to_v4(fresh_db, backup_db, corrupt_db);
    test_upgrade_v1_to_v3(upgrade_v1_db);
    test_upgrade_v2_to_v3(upgrade_v2_db);
    test_upgrade_v3_to_v4(upgrade_v3_db);

    printf("PASS: test_sqlite_schema (v0/v1/v2/v3->v4 preservation + cache_size=-1024 + playback_rate + audio_notes + sqlite3_backup hot snapshot + integrity rejection)\n");
    return 0;
}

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

static void test_v5_collections_fonts_pdf_and_fts(sqlite3 *db) {
    /* 1. Verify v5 books columns (series_name, series_index, reading_status, tags, folder_relpath) */
    exec_ok(db,
            "INSERT OR REPLACE INTO books("
            "id, path, filename, title, author, format, series_name, series_index, reading_status, tags, folder_relpath) "
            "VALUES(400, '/var/mobile/Documents/K93Reader/SciFi/dune-1.epub', 'dune-1.epub', "
            "'G\xc5\x82\xc3\xb3wna Ksi\xc4\x99ga', 'Author V5', 1, 'Kroniki', 1.5, 1, 'scifi,classic', 'SciFi');");

    char sname[64] = {0};
    char tags[64] = {0};
    char fpath[64] = {0};
    query_text(db, "SELECT series_name FROM books WHERE id=400;", sname, sizeof(sname));
    query_text(db, "SELECT tags FROM books WHERE id=400;", tags, sizeof(tags));
    query_text(db, "SELECT folder_relpath FROM books WHERE id=400;", fpath, sizeof(fpath));
    CHECK(strcmp(sname, "Kroniki") == 0, "books.series_name mismatch");
    CHECK(fabs(query_double(db, "SELECT series_index FROM books WHERE id=400;") - 1.5) < 0.001, "books.series_index mismatch");
    CHECK(query_int(db, "SELECT reading_status FROM books WHERE id=400;") == 1, "books.reading_status mismatch");
    CHECK(strcmp(tags, "scifi,classic") == 0, "books.tags mismatch");
    CHECK(strcmp(fpath, "SciFi") == 0, "books.folder_relpath mismatch");

    /* 2. Verify collections & book_collections CRUD + CASCADE */
    exec_ok(db, "INSERT OR REPLACE INTO collections(id, name, created_at) VALUES(10, 'Academic Papers', 1736000000.0);");
    exec_ok(db, "INSERT OR REPLACE INTO book_collections(book_id, collection_id) VALUES(400, 10);");
    CHECK(query_int(db, "SELECT COUNT(*) FROM book_collections WHERE book_id=400 AND collection_id=10;") == 1,
          "book_collections insert failed");

    /* 3. Verify custom_fonts CRUD */
    exec_ok(db,
            "INSERT OR REPLACE INTO custom_fonts("
            "family_name, style_name, postscript_name, file_path, file_size, added_at) "
            "VALUES('BookSerif', 'Regular', 'BookSerif-Regular', '/var/mobile/Documents/K93Reader/.fonts/BookSerif.ttf', 128000, 1736000100.0);");
    CHECK(query_int(db, "SELECT file_size FROM custom_fonts WHERE postscript_name='BookSerif-Regular';") == 128000,
          "custom_fonts readback mismatch");

    /* 4. Verify book_settings PDF study columns */
    exec_ok(db,
            "INSERT OR REPLACE INTO book_settings("
            "book_id, theme_mode, font_family, font_size, column_mode, "
            "crop_mode, odd_crop, even_crop, article_flow, zoom_lock, scan_contrast, scan_white_clip, ink_boldness) "
            "VALUES(400, 2, 'Literata', 19.0, 0, 6, '0.05,0.06,0.90,0.88', '0.06,0.06,0.88,0.88', 1, 1, 1.45, 225, 2);");
    char oddc[64] = {0};
    char evenc[64] = {0};
    query_text(db, "SELECT odd_crop FROM book_settings WHERE book_id=400;", oddc, sizeof(oddc));
    query_text(db, "SELECT even_crop FROM book_settings WHERE book_id=400;", evenc, sizeof(evenc));
    CHECK(query_int(db, "SELECT crop_mode FROM book_settings WHERE book_id=400;") == 6, "book_settings.crop_mode mismatch");
    CHECK(strcmp(oddc, "0.05,0.06,0.90,0.88") == 0, "book_settings.odd_crop mismatch");
    CHECK(strcmp(evenc, "0.06,0.06,0.88,0.88") == 0, "book_settings.even_crop mismatch");
    CHECK(query_int(db, "SELECT article_flow FROM book_settings WHERE book_id=400;") == 1, "book_settings.article_flow mismatch");
    CHECK(query_int(db, "SELECT zoom_lock FROM book_settings WHERE book_id=400;") == 1, "book_settings.zoom_lock mismatch");
    CHECK(fabs(query_double(db, "SELECT scan_contrast FROM book_settings WHERE book_id=400;") - 1.45) < 0.001, "book_settings.scan_contrast mismatch");
    CHECK(query_int(db, "SELECT scan_white_clip FROM book_settings WHERE book_id=400;") == 225, "book_settings.scan_white_clip mismatch");
    CHECK(query_int(db, "SELECT ink_boldness FROM book_settings WHERE book_id=400;") == 2, "book_settings.ink_boldness mismatch");

    /* 5. Verify library_fts & active_book_fts FTS4 virtual tables */
    char folded[256];
    k93_fold_utf8("G\xc5\x82\xc3\xb3wna \xc5\x81\xc3\xb3\x64\xc5\xba \xd0\x81\xd0\xbb\xd0\xba\xd0\xb0", folded, sizeof(folded));
    sqlite3_stmt *ins = NULL;
    CHECK(sqlite3_prepare_v2(db, "INSERT INTO library_fts(entity_type, book_id, folded_text) VALUES('book', 400, ?);", -1, &ins, NULL) == SQLITE_OK,
          "prepare library_fts insert failed");
    sqlite3_bind_text(ins, 1, folded, -1, SQLITE_TRANSIENT);
    CHECK(sqlite3_step(ins) == SQLITE_DONE, "insert library_fts failed");
    sqlite3_finalize(ins);

    CHECK(query_int(db, "SELECT COUNT(*) FROM library_fts WHERE folded_text MATCH 'glow*';") >= 1,
          "library_fts Polish prefix MATCH failed");
    CHECK(query_int(db, "SELECT COUNT(*) FROM library_fts WHERE folded_text MATCH '\xd0\xb5\xd0\xbb\xd0\xba*';") >= 1,
          "library_fts Cyrillic prefix MATCH failed");

    exec_ok(db, "DELETE FROM active_book_fts;");
    exec_ok(db, "INSERT INTO active_book_fts(chapter_idx, folded_body) VALUES(0, 'glowna lodz strasse');");
    CHECK(query_int(db, "SELECT chapter_idx FROM active_book_fts WHERE folded_body MATCH 'stras*';") == 0,
          "active_book_fts MATCH failed");
    exec_ok(db, "DELETE FROM active_book_fts;");
    CHECK(query_int(db, "SELECT COUNT(*) FROM active_book_fts;") == 0, "active_book_fts purge failed");

    /* 6. Verify CASCADE cleanup on books & collections & clean up temporary rows */
    exec_ok(db, "DELETE FROM books WHERE id=400;");
    CHECK(query_int(db, "SELECT COUNT(*) FROM book_collections WHERE book_id=400;") == 0,
          "ON DELETE CASCADE failed for book_collections");
    exec_ok(db, "DELETE FROM collections WHERE id=10;");
    exec_ok(db, "DELETE FROM custom_fonts WHERE postscript_name='BookSerif-Regular';");
    exec_ok(db, "DELETE FROM library_fts WHERE book_id=400;");
}

static void test_v6_telemetry_opds_and_typography(sqlite3 *db) {
    /* 1. Verify v6 book_settings typography & paired_audio_book_id columns + defaults */
    exec_ok(db,
            "INSERT OR REPLACE INTO books(id, path, filename, title, author, format, reading_status) "
            "VALUES(500, '/var/mobile/Documents/K93Reader/v6-ebook.epub', 'v6-ebook.epub', 'V6 Ebook', 'Author V6', 1, 1);");
    exec_ok(db,
            "INSERT OR REPLACE INTO books(id, path, filename, title, author, format) "
            "VALUES(501, '/var/mobile/Documents/K93Reader/v6-audio.m4b', 'v6-audio.m4b', 'V6 Audio', 'Narrator V6', 12);");

    exec_ok(db, "INSERT OR REPLACE INTO book_settings(book_id, theme_mode) VALUES(500, 0);");
    CHECK(query_int(db, "SELECT hyphenation_enabled FROM book_settings WHERE book_id=500;") == 1,
          "book_settings.hyphenation_enabled default must be 1");
    CHECK(query_int(db, "SELECT override_publisher_styles FROM book_settings WHERE book_id=500;") == 0,
          "book_settings.override_publisher_styles default must be 0");
    CHECK(fabs(query_double(db, "SELECT paragraph_spacing FROM book_settings WHERE book_id=500;") - 0.4) < 0.001,
          "book_settings.paragraph_spacing default must be 0.4");
    CHECK(fabs(query_double(db, "SELECT first_line_indent FROM book_settings WHERE book_id=500;") - 0.0) < 0.001,
          "book_settings.first_line_indent default must be 0.0");
    CHECK(query_int(db, "SELECT paired_audio_book_id FROM book_settings WHERE book_id=500;") == 0,
          "book_settings.paired_audio_book_id default must be 0");

    exec_ok(db,
            "UPDATE book_settings SET hyphenation_enabled=0, override_publisher_styles=1, "
            "paragraph_spacing=0.85, first_line_indent=24.0, paired_audio_book_id=501 WHERE book_id=500;");
    CHECK(query_int(db, "SELECT hyphenation_enabled FROM book_settings WHERE book_id=500;") == 0,
          "book_settings.hyphenation_enabled update mismatch");
    CHECK(query_int(db, "SELECT override_publisher_styles FROM book_settings WHERE book_id=500;") == 1,
          "book_settings.override_publisher_styles update mismatch");
    CHECK(fabs(query_double(db, "SELECT paragraph_spacing FROM book_settings WHERE book_id=500;") - 0.85) < 0.001,
          "book_settings.paragraph_spacing update mismatch");
    CHECK(fabs(query_double(db, "SELECT first_line_indent FROM book_settings WHERE book_id=500;") - 24.0) < 0.001,
          "book_settings.first_line_indent update mismatch");
    CHECK(query_int(db, "SELECT paired_audio_book_id FROM book_settings WHERE book_id=500;") == 501,
          "book_settings.paired_audio_book_id update mismatch");

    /* 2. Verify page_stat_data table & indexes */
    exec_ok(db,
            "INSERT INTO page_stat_data(book_id, page, start_ts, duration_s, total_pages) "
            "VALUES(500, 1, 1781524800, 45, 220), (500, 2, 1781524860, 120, 220);");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_stat_data WHERE book_id=500;") == 2,
          "page_stat_data insert count mismatch");
    CHECK(query_int(db, "SELECT SUM(duration_s) FROM page_stat_data WHERE book_id=500;") == 165,
          "page_stat_data duration sum mismatch");
    CHECK(query_int(db, "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND tbl_name='page_stat_data';") >= 2,
          "page_stat_data must have at least 2 indexes (start_ts, book_id+start_ts)");

    /* 3. Verify custom_opds_feeds CRUD & UNIQUE(url) */
    exec_ok(db,
            "INSERT INTO custom_opds_feeds(title, url, added_at) "
            "VALUES('My Calibre', 'https://books.example.org/opds', 1781524800);");
    char feed_title[64] = {0};
    query_text(db, "SELECT title FROM custom_opds_feeds WHERE url='https://books.example.org/opds';",
               feed_title, sizeof(feed_title));
    CHECK(strcmp(feed_title, "My Calibre") == 0, "custom_opds_feeds title mismatch");
    int dup_rc = sqlite3_exec(db,
                              "INSERT INTO custom_opds_feeds(title, url, added_at) "
                              "VALUES('Dup', 'https://books.example.org/opds', 1781524900);",
                              NULL, NULL, NULL);
    CHECK(dup_rc != SQLITE_OK, "custom_opds_feeds.url UNIQUE constraint must reject duplicates");

    /* Cleanup temporary v6 test rows */
    exec_ok(db, "DELETE FROM page_stat_data WHERE book_id=500;");
    exec_ok(db, "DELETE FROM custom_opds_feeds WHERE url='https://books.example.org/opds';");
    exec_ok(db, "DELETE FROM books WHERE id IN (500, 501);");
}

static void test_v7_page_drawings(sqlite3 *db) {
    /* 1. Verify page_drawings table and (book_id, page_index) index exist */
    CHECK(query_int(db, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='page_drawings';") == 1,
          "page_drawings table missing in v7");
    CHECK(query_int(db, "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name='idx_page_drawings_book_page';") == 1,
          "idx_page_drawings_book_page index missing in v7");

    exec_ok(db,
            "INSERT OR REPLACE INTO books(id, path, filename, title, author, format) "
            "VALUES(700, '/var/mobile/Documents/K93Reader/v7-ink.pdf', 'v7-ink.pdf', 'V7 Ink PDF', 'Author V7', 2);");

    /* Valid 2-point K93INK01 BLOB (20 bytes): magic + LE u32 count=2 + 2*(LE u16 x, y) */
    const char *blob_hex = "4B3933494E4B3031020000000020004000C000A0";

    /* Stroke 1: Pen (0xFF1565C0 = 4279592384) on page 0 */
    exec_ok(db,
            "INSERT INTO page_drawings("
            "  book_id, page_index, tool, color_argb, width_norm, "
            "  bbox_min_x, bbox_min_y, bbox_max_x, bbox_max_y, points_blob, created_at, updated_at"
            ") VALUES(700, 0, 0, 4279592384, 0.0042, 0.125, 0.250, 0.750, 0.625, "
            "X'4B3933494E4B3031020000000020004000C000A0', 1785000000.0, 1785000000.0);");
    int id1 = query_int(db, "SELECT last_insert_rowid();");

    /* Stroke 2: Highlighter on page 0 */
    exec_ok(db,
            "INSERT INTO page_drawings("
            "  book_id, page_index, tool, color_argb, width_norm, "
            "  bbox_min_x, bbox_min_y, bbox_max_x, bbox_max_y, points_blob, created_at, updated_at"
            ") VALUES(700, 0, 1, 4292905472, 0.022, 0.10, 0.20, 0.80, 0.30, "
            "X'4B3933494E4B3031020000000020004000C000A0', 1785000005.0, 1785000005.0);");

    /* Stroke 3: Pen on page 1 */
    exec_ok(db,
            "INSERT INTO page_drawings("
            "  book_id, page_index, tool, color_argb, width_norm, "
            "  bbox_min_x, bbox_min_y, bbox_max_x, bbox_max_y, points_blob, created_at, updated_at"
            ") VALUES(700, 1, 0, 4279966493, 0.0022, 0.05, 0.05, 0.95, 0.95, "
            "X'4B3933494E4B3031020000000020004000C000A0', 1785000010.0, 1785000010.0);");

    CHECK(query_int(db, "SELECT COUNT(*) FROM page_drawings WHERE book_id=700 AND page_index=0;") == 2,
          "page 0 drawings count mismatch");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_drawings WHERE book_id=700;") == 3,
          "book drawings count mismatch");

    /* Readback exact uint32 ARGB + BLOB type/length/bytes */
    sqlite3_stmt *sel = NULL;
    CHECK(sqlite3_prepare_v2(db,
                             "SELECT tool, color_argb, width_norm, bbox_min_x, bbox_max_y, "
                             "       typeof(points_blob), length(points_blob), hex(points_blob) "
                             "FROM page_drawings WHERE id=?;",
                             -1, &sel, NULL) == SQLITE_OK,
          "prepare page_drawings select failed");
    sqlite3_bind_int(sel, 1, id1);
    CHECK(sqlite3_step(sel) == SQLITE_ROW, "expected row for pen stroke");
    CHECK(sqlite3_column_int(sel, 0) == 0, "tool readback mismatch");
    CHECK((uint32_t)(uint64_t)sqlite3_column_int64(sel, 1) == 0xFF1565C0U, "color_argb uint32 readback mismatch");
    CHECK(fabs(sqlite3_column_double(sel, 2) - 0.0042) < 1e-6, "width_norm readback mismatch");
    CHECK(fabs(sqlite3_column_double(sel, 3) - 0.125) < 1e-6, "bbox_min_x readback mismatch");
    CHECK(fabs(sqlite3_column_double(sel, 4) - 0.625) < 1e-6, "bbox_max_y readback mismatch");
    const unsigned char *btype = sqlite3_column_text(sel, 5);
    int blen = sqlite3_column_int(sel, 6);
    const unsigned char *bhex = sqlite3_column_text(sel, 7);
    CHECK(btype != NULL && strcmp((const char *)btype, "blob") == 0, "points_blob must have BLOB affinity");
    CHECK(blen == 20, "points_blob byte length mismatch");
    CHECK(bhex != NULL && strcmp((const char *)bhex, blob_hex) == 0, "points_blob hex readback mismatch");
    sqlite3_finalize(sel);

    /* Delete page 0 drawings; page 1 drawing must remain */
    exec_ok(db, "DELETE FROM page_drawings WHERE book_id=700 AND page_index=0;");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_drawings WHERE book_id=700;") == 1,
          "clear page 0 drawings failed");

    /* ON DELETE CASCADE when deleting parent book */
    exec_ok(db, "DELETE FROM books WHERE id=700;");
    CHECK(query_int(db, "SELECT COUNT(*) FROM page_drawings WHERE book_id=700;") == 0,
          "ON DELETE CASCADE failed for page_drawings");
}

static void test_fresh_v0_to_v7(const char *db_path, const char *backup_path, const char *corrupt_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open failed");

    CHECK(K93_DB_SCHEMA_VERSION == 7, "K93_DB_SCHEMA_VERSION must be 7 in v1.0.0");
    CHECK(k93_db_get_schema_version(db) == 0, "fresh DB schema version must be 0");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "Migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "first v0 -> v7 migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "schema version after fresh migration must be 7");

    /* Idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v7 migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "schema version changed on idempotent migration");

    char meta_ver[32] = {0};
    query_text(db, "SELECT value FROM schema_meta WHERE key='schema_version';", meta_ver, sizeof(meta_ver));
    CHECK(strcmp(meta_ver, "7") == 0, "schema_meta schema_version must be '7'");

    test_chapter_cache_crud_and_cascade(db);
    test_audiobook_columns_and_dictionary_cache_crud(db);
    test_v4_audio_notes_playback_rate_and_backup(db, backup_path, corrupt_path);
    test_v5_collections_fonts_pdf_and_fts(db);
    test_v6_telemetry_opds_and_typography(db);
    test_v7_page_drawings(db);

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
    CHECK(rc == SQLITE_OK, "v1 -> v7 migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "upgraded DB must be schema v7");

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
    test_v5_collections_fonts_pdf_and_fts(db);
    test_v6_telemetry_opds_and_typography(db);
    test_v7_page_drawings(db);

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
    CHECK(rc == SQLITE_OK, "v2 -> v7 migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "upgraded v2 DB must be schema v7");

    /* Re-run migration to confirm safe ALTER TABLE idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v2 -> v7 re-migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "schema version changed on idempotent re-migration");

    char meta_ver[32] = {0};
    char title[128] = {0};
    char bm_label[128] = {0};
    char hl_note[128] = {0};
    query_text(db, "SELECT value FROM schema_meta WHERE key='schema_version';", meta_ver, sizeof(meta_ver));
    query_text(db, "SELECT title FROM books WHERE id=1;", title, sizeof(title));
    query_text(db, "SELECT label FROM bookmarks WHERE book_id=1;", bm_label, sizeof(bm_label));
    query_text(db, "SELECT note FROM highlights WHERE book_id=1;", hl_note, sizeof(hl_note));

    CHECK(strcmp(meta_ver, "7") == 0, "schema_meta must be '7' after v2->v7");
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
    test_v5_collections_fonts_pdf_and_fts(db);
    test_v6_telemetry_opds_and_typography(db);
    test_v7_page_drawings(db);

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
    CHECK(rc == SQLITE_OK, "v3 -> v7 migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "upgraded v3 DB must be schema v7");

    /* Confirm idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v3 -> v7 re-migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "schema version changed on v3->v7 re-migration");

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
    test_v5_collections_fonts_pdf_and_fts(db);
    test_v6_telemetry_opds_and_typography(db);
    test_v7_page_drawings(db);
    sqlite3_close(db);
}

static void test_upgrade_v4_to_v5(const char *db_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open (v4->v5) failed");

    /* Construct an authentic v0.5.0 schema v4 database with Polish/Cyrillic titles, highlights & audio_notes */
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
            "  last_position_sec REAL NOT NULL DEFAULT 0.0,"
            "  playback_rate REAL NOT NULL DEFAULT 1.0"
            ");"
            "CREATE TABLE bookmarks ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  page_index INTEGER NOT NULL DEFAULT 0,"
            "  chapter_index INTEGER NOT NULL DEFAULT 0,"
            "  char_offset INTEGER NOT NULL DEFAULT 0,"
            "  label TEXT NOT NULL DEFAULT '',"
            "  excerpt TEXT NOT NULL DEFAULT '',"
            "  created_at REAL NOT NULL DEFAULT 0,"
            "  timestamp_sec REAL NOT NULL DEFAULT -1.0"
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
            "  font_family TEXT NOT NULL DEFAULT 'Literata',"
            "  font_size REAL NOT NULL DEFAULT 19.0,"
            "  line_height REAL NOT NULL DEFAULT 1.45,"
            "  margin_h REAL NOT NULL DEFAULT 44.0,"
            "  margin_v REAL NOT NULL DEFAULT 36.0,"
            "  text_alignment INTEGER NOT NULL DEFAULT 1,"
            "  pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
            "  reading_direction INTEGER NOT NULL DEFAULT 0,"
            "  two_page_spread INTEGER NOT NULL DEFAULT 0,"
            "  show_footer INTEGER NOT NULL DEFAULT 1,"
            "  updated_at REAL NOT NULL DEFAULT 0,"
            "  column_mode INTEGER NOT NULL DEFAULT 0"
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
            "CREATE TABLE audio_notes ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  timestamp_sec REAL NOT NULL DEFAULT 0.0,"
            "  chapter_index INTEGER NOT NULL DEFAULT 0,"
            "  chapter_title TEXT NOT NULL DEFAULT '',"
            "  note TEXT NOT NULL DEFAULT '',"
            "  created_at REAL NOT NULL DEFAULT 0"
            ");"
            "INSERT INTO schema_meta(key, value) VALUES('schema_version', '4');"
            "INSERT INTO books(id, path, filename, title, author, format, progress, playback_rate) "
            "  VALUES(1, '/var/mobile/Documents/K93Reader/v4-pl.epub', 'v4-pl.epub', 'G\xc5\x82\xc3\xb3wna \xc5\x81\xc3\xb3\x64\xc5\xba', 'Autor PL', 1, 0.5, 1.0);"
            "INSERT INTO books(id, path, filename, title, author, format, duration_sec, last_position_sec, playback_rate) "
            "  VALUES(2, '/var/mobile/Documents/K93Reader/v4-ru.m4b', 'v4-ru.m4b', '\xd0\x81\xd0\xbb\xd0\xba\xd0\xb0 \xd0\xb8 \xd0\x81\xd0\xb6\xd0\xb8\xd0\xba', 'Narrator RU', 12, 3600.0, 120.0, 1.25);"
            "INSERT INTO highlights(book_id, page_index, selected_text, note) "
            "  VALUES(1, 14, 'Berliner Stra\xc3\x9f" "e', 'v4 preserved note');"
            "INSERT INTO audio_notes(book_id, timestamp_sec, chapter_index, chapter_title, note) "
            "  VALUES(2, 120.0, 1, 'Ch 1', 'v4 preserved audio note');"
            "INSERT INTO book_settings(book_id, theme_mode, font_family, font_size, pdf_crop_mode, column_mode) "
            "  VALUES(1, 2, 'Literata', 20.0, 4, 2);"
            "PRAGMA user_version = 4;");

    CHECK(k93_db_get_schema_version(db) == 4, "pre-upgrade DB must be schema v4");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "v4 -> v5 migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "v4 -> v7 migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "upgraded v4 DB must be schema v7");

    /* Confirm idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v4 -> v7 re-migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "schema version changed on v4->v7 re-migration");

    /* Confirm v4 rows preserved intact + v5 FTS4 backfill populated library_fts automatically */
    CHECK(query_int(db, "SELECT COUNT(*) FROM books;") == 2, "v4 books row count lost");
    CHECK(fabs(query_double(db, "SELECT playback_rate FROM books WHERE id=2;") - 1.25) < 0.001, "v4 playback_rate lost");
    CHECK(query_int(db, "SELECT column_mode FROM book_settings WHERE book_id=1;") == 2, "v4 column_mode lost");
    CHECK(query_int(db, "SELECT COUNT(*) FROM audio_notes WHERE book_id=2;") == 1, "v4 audio_notes lost");
    CHECK(query_int(db, "SELECT COUNT(*) FROM library_fts WHERE folded_text MATCH 'glow*';") >= 1,
          "v4->v6 migration must backfill Polish books into library_fts");
    CHECK(query_int(db, "SELECT COUNT(*) FROM library_fts WHERE folded_text MATCH '\xd0\xb5\xd0\xbb\xd0\xba*';") >= 1,
          "v4->v6 migration must backfill Cyrillic books into library_fts");
    CHECK(query_int(db, "SELECT COUNT(*) FROM library_fts WHERE folded_text MATCH 'stras*';") >= 1,
          "v4->v6 migration must backfill highlights into library_fts");

    test_v5_collections_fonts_pdf_and_fts(db);
    test_v6_telemetry_opds_and_typography(db);
    test_v7_page_drawings(db);
    sqlite3_close(db);
}

static void test_upgrade_v5_to_v6(const char *db_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open (v5->v6) failed");

    /* Construct an authentic v0.6.0 schema v5 database */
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
            "  last_position_sec REAL NOT NULL DEFAULT 0.0,"
            "  playback_rate REAL NOT NULL DEFAULT 1.0,"
            "  series_name TEXT NOT NULL DEFAULT '',"
            "  series_index REAL NOT NULL DEFAULT 0.0,"
            "  reading_status INTEGER NOT NULL DEFAULT 0,"
            "  tags TEXT NOT NULL DEFAULT '',"
            "  folder_relpath TEXT NOT NULL DEFAULT ''"
            ");"
            "CREATE TABLE bookmarks ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  page_index INTEGER NOT NULL DEFAULT 0,"
            "  chapter_index INTEGER NOT NULL DEFAULT 0,"
            "  char_offset INTEGER NOT NULL DEFAULT 0,"
            "  label TEXT NOT NULL DEFAULT '',"
            "  excerpt TEXT NOT NULL DEFAULT '',"
            "  created_at REAL NOT NULL DEFAULT 0,"
            "  timestamp_sec REAL NOT NULL DEFAULT -1.0"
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
            "  font_family TEXT NOT NULL DEFAULT 'Literata',"
            "  font_size REAL NOT NULL DEFAULT 19.0,"
            "  line_height REAL NOT NULL DEFAULT 1.45,"
            "  margin_h REAL NOT NULL DEFAULT 44.0,"
            "  margin_v REAL NOT NULL DEFAULT 36.0,"
            "  text_alignment INTEGER NOT NULL DEFAULT 1,"
            "  pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
            "  reading_direction INTEGER NOT NULL DEFAULT 0,"
            "  two_page_spread INTEGER NOT NULL DEFAULT 0,"
            "  show_footer INTEGER NOT NULL DEFAULT 1,"
            "  updated_at REAL NOT NULL DEFAULT 0,"
            "  column_mode INTEGER NOT NULL DEFAULT 0,"
            "  crop_mode INTEGER NOT NULL DEFAULT 3,"
            "  odd_crop TEXT NOT NULL DEFAULT '',"
            "  even_crop TEXT NOT NULL DEFAULT '',"
            "  article_flow INTEGER NOT NULL DEFAULT 0,"
            "  zoom_lock INTEGER NOT NULL DEFAULT 0,"
            "  scan_contrast REAL NOT NULL DEFAULT 1.0,"
            "  scan_white_clip INTEGER NOT NULL DEFAULT 255,"
            "  ink_boldness INTEGER NOT NULL DEFAULT 0"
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
            "CREATE TABLE audio_notes ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  timestamp_sec REAL NOT NULL DEFAULT 0.0,"
            "  chapter_index INTEGER NOT NULL DEFAULT 0,"
            "  chapter_title TEXT NOT NULL DEFAULT '',"
            "  note TEXT NOT NULL DEFAULT '',"
            "  created_at REAL NOT NULL DEFAULT 0"
            ");"
            "CREATE TABLE collections ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  name TEXT NOT NULL UNIQUE,"
            "  created_at REAL NOT NULL DEFAULT 0"
            ");"
            "CREATE TABLE book_collections ("
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,"
            "  PRIMARY KEY (book_id, collection_id)"
            ");"
            "CREATE TABLE custom_fonts ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  family_name TEXT NOT NULL,"
            "  style_name TEXT NOT NULL DEFAULT 'Regular',"
            "  postscript_name TEXT NOT NULL UNIQUE,"
            "  file_path TEXT NOT NULL UNIQUE,"
            "  file_size INTEGER NOT NULL DEFAULT 0,"
            "  added_at REAL NOT NULL DEFAULT 0"
            ");"
            "CREATE VIRTUAL TABLE library_fts USING fts4(entity_type, book_id, folded_text, tokenize=simple);"
            "CREATE VIRTUAL TABLE active_book_fts USING fts4(chapter_idx, folded_body, tokenize=simple);"
            "INSERT INTO schema_meta(key, value) VALUES('schema_version', '5');"
            "INSERT INTO books(id, path, filename, title, author, format, series_name, series_index, reading_status) "
            "  VALUES(1, '/var/mobile/Documents/K93Reader/v5-book.epub', 'v5-book.epub', 'V5 Novel', 'Author V5', 1, 'Trilogy', 1.0, 2);"
            "INSERT INTO book_settings(book_id, theme_mode, font_family, font_size, article_flow, scan_contrast) "
            "  VALUES(1, 1, 'Literata', 20.0, 1, 1.3);"
            "INSERT INTO collections(id, name, created_at) VALUES(1, 'Favorites', 1740000000.0);"
            "INSERT INTO book_collections(book_id, collection_id) VALUES(1, 1);"
            "PRAGMA user_version = 5;");

    CHECK(k93_db_get_schema_version(db) == 5, "pre-upgrade DB must be schema v5");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "v5 -> v6 migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "v5 -> v7 migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "upgraded v5 DB must be schema v7");

    /* Confirm idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v5 -> v7 re-migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "schema version changed on v5->v7 re-migration");

    /* Confirm v5 rows survived intact and v6 defaults populated on existing book_settings */
    CHECK(query_int(db, "SELECT reading_status FROM books WHERE id=1;") == 2, "v5 book reading_status lost");
    CHECK(query_int(db, "SELECT article_flow FROM book_settings WHERE book_id=1;") == 1, "v5 book_settings.article_flow lost");
    CHECK(query_int(db, "SELECT hyphenation_enabled FROM book_settings WHERE book_id=1;") == 1,
          "migrated v5 book_settings.hyphenation_enabled must default to 1");
    CHECK(query_int(db, "SELECT override_publisher_styles FROM book_settings WHERE book_id=1;") == 0,
          "migrated v5 book_settings.override_publisher_styles must default to 0");
    CHECK(fabs(query_double(db, "SELECT paragraph_spacing FROM book_settings WHERE book_id=1;") - 0.4) < 0.001,
          "migrated v5 book_settings.paragraph_spacing must default to 0.4");
    CHECK(fabs(query_double(db, "SELECT first_line_indent FROM book_settings WHERE book_id=1;") - 0.0) < 0.001,
          "migrated v5 book_settings.first_line_indent must default to 0.0");
    CHECK(query_int(db, "SELECT paired_audio_book_id FROM book_settings WHERE book_id=1;") == 0,
          "migrated v5 book_settings.paired_audio_book_id must default to 0");
    CHECK(query_int(db, "SELECT COUNT(*) FROM book_collections WHERE book_id=1;") == 1, "v5 book_collections lost");

    test_v6_telemetry_opds_and_typography(db);
    test_v7_page_drawings(db);
    sqlite3_close(db);
}

static void test_upgrade_v6_to_v7(const char *db_path) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open (v6->v7) failed");

    /* Construct an authentic v0.9.0 schema v6 database */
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
            "  last_position_sec REAL NOT NULL DEFAULT 0.0,"
            "  playback_rate REAL NOT NULL DEFAULT 1.0,"
            "  series_name TEXT NOT NULL DEFAULT '',"
            "  series_index REAL NOT NULL DEFAULT 0.0,"
            "  reading_status INTEGER NOT NULL DEFAULT 0,"
            "  tags TEXT NOT NULL DEFAULT '',"
            "  folder_relpath TEXT NOT NULL DEFAULT ''"
            ");"
            "CREATE TABLE bookmarks ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  page_index INTEGER NOT NULL DEFAULT 0,"
            "  chapter_index INTEGER NOT NULL DEFAULT 0,"
            "  char_offset INTEGER NOT NULL DEFAULT 0,"
            "  label TEXT NOT NULL DEFAULT '',"
            "  excerpt TEXT NOT NULL DEFAULT '',"
            "  created_at REAL NOT NULL DEFAULT 0,"
            "  timestamp_sec REAL NOT NULL DEFAULT -1.0"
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
            "  font_family TEXT NOT NULL DEFAULT 'Literata',"
            "  font_size REAL NOT NULL DEFAULT 19.0,"
            "  line_height REAL NOT NULL DEFAULT 1.45,"
            "  margin_h REAL NOT NULL DEFAULT 44.0,"
            "  margin_v REAL NOT NULL DEFAULT 36.0,"
            "  text_alignment INTEGER NOT NULL DEFAULT 1,"
            "  pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
            "  reading_direction INTEGER NOT NULL DEFAULT 0,"
            "  two_page_spread INTEGER NOT NULL DEFAULT 0,"
            "  show_footer INTEGER NOT NULL DEFAULT 1,"
            "  updated_at REAL NOT NULL DEFAULT 0,"
            "  column_mode INTEGER NOT NULL DEFAULT 0,"
            "  crop_mode INTEGER NOT NULL DEFAULT 3,"
            "  odd_crop TEXT NOT NULL DEFAULT '',"
            "  even_crop TEXT NOT NULL DEFAULT '',"
            "  article_flow INTEGER NOT NULL DEFAULT 0,"
            "  zoom_lock INTEGER NOT NULL DEFAULT 0,"
            "  scan_contrast REAL NOT NULL DEFAULT 1.0,"
            "  scan_white_clip INTEGER NOT NULL DEFAULT 255,"
            "  ink_boldness INTEGER NOT NULL DEFAULT 0,"
            "  hyphenation_enabled INTEGER NOT NULL DEFAULT 1,"
            "  override_publisher_styles INTEGER NOT NULL DEFAULT 0,"
            "  paragraph_spacing REAL NOT NULL DEFAULT 0.4,"
            "  first_line_indent REAL NOT NULL DEFAULT 0.0,"
            "  paired_audio_book_id INTEGER NOT NULL DEFAULT 0"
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
            "CREATE TABLE audio_notes ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  timestamp_sec REAL NOT NULL DEFAULT 0.0,"
            "  chapter_index INTEGER NOT NULL DEFAULT 0,"
            "  chapter_title TEXT NOT NULL DEFAULT '',"
            "  note TEXT NOT NULL DEFAULT '',"
            "  created_at REAL NOT NULL DEFAULT 0"
            ");"
            "CREATE TABLE collections ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  name TEXT NOT NULL UNIQUE,"
            "  created_at REAL NOT NULL DEFAULT 0"
            ");"
            "CREATE TABLE book_collections ("
            "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
            "  collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,"
            "  PRIMARY KEY (book_id, collection_id)"
            ");"
            "CREATE TABLE custom_fonts ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  family_name TEXT NOT NULL,"
            "  style_name TEXT NOT NULL DEFAULT 'Regular',"
            "  postscript_name TEXT NOT NULL UNIQUE,"
            "  file_path TEXT NOT NULL UNIQUE,"
            "  file_size INTEGER NOT NULL DEFAULT 0,"
            "  added_at REAL NOT NULL DEFAULT 0"
            ");"
            "CREATE VIRTUAL TABLE library_fts USING fts4(entity_type, book_id, folded_text, tokenize=simple);"
            "CREATE VIRTUAL TABLE active_book_fts USING fts4(chapter_idx, folded_body, tokenize=simple);"
            "CREATE TABLE page_stat_data ("
            "  book_id INTEGER NOT NULL,"
            "  page INTEGER NOT NULL,"
            "  start_ts INTEGER NOT NULL,"
            "  duration_s INTEGER NOT NULL,"
            "  total_pages INTEGER NOT NULL DEFAULT 0"
            ");"
            "CREATE INDEX idx_page_stat_start_ts ON page_stat_data(start_ts);"
            "CREATE INDEX idx_page_stat_book_ts ON page_stat_data(book_id, start_ts);"
            "CREATE TABLE custom_opds_feeds ("
            "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
            "  title TEXT NOT NULL,"
            "  url TEXT NOT NULL UNIQUE,"
            "  added_at INTEGER NOT NULL"
            ");"
            "INSERT INTO schema_meta(key, value) VALUES('schema_version', '6');"
            "INSERT INTO books(id, path, filename, title, author, format, partial_md5, progress, reading_status) "
            "  VALUES(1, '/var/mobile/Documents/K93Reader/v6-study.pdf', 'v6-study.pdf', 'V6 Study PDF', 'Author V6', 2, 'deadbeef0123456789abcdef01234567', 0.42, 1);"
            "INSERT INTO page_stat_data(book_id, page, start_ts, duration_s, total_pages) "
            "  VALUES(1, 10, 1781524800, 90, 200);"
            "INSERT INTO custom_opds_feeds(title, url, added_at) "
            "  VALUES('Standard Ebooks', 'https://standardebooks.org/feeds/atom/all', 1781524800);"
            "PRAGMA user_version = 6;");

    CHECK(k93_db_get_schema_version(db) == 6, "pre-upgrade DB must be schema v6");

    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "v6 -> v7 migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "v6 -> v7 migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "upgraded v6 DB must be schema v7");

    /* Confirm idempotency */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "idempotent v6 -> v7 re-migration failed");
    CHECK(k93_db_get_schema_version(db) == 7, "schema version changed on v6->v7 re-migration");

    /* Confirm v6 rows survived intact */
    char title[128] = {0};
    query_text(db, "SELECT title FROM books WHERE id=1;", title, sizeof(title));
    CHECK(strcmp(title, "V6 Study PDF") == 0, "v6 book lost during v6->v7 migration");
    CHECK(query_int(db, "SELECT SUM(duration_s) FROM page_stat_data WHERE book_id=1;") == 90,
          "v6 page_stat_data lost during v6->v7 migration");
    CHECK(query_int(db, "SELECT COUNT(*) FROM custom_opds_feeds;") == 1,
          "v6 custom_opds_feeds lost during v6->v7 migration");

    test_v7_page_drawings(db);
    sqlite3_close(db);
}

int main(int argc, char **argv) {
    const char *fresh_db = (argc >= 2) ? argv[1] : ":memory:";
    const char *upgrade_v1_db = (argc >= 3) ? argv[2] : ":memory:";
    const char *upgrade_v2_db = (argc >= 4) ? argv[3] : ":memory:";
    const char *upgrade_v3_db = (argc >= 5) ? argv[4] : ":memory:";
    const char *upgrade_v4_db = (argc >= 6) ? argv[5] : ":memory:";
    const char *upgrade_v5_db = (argc >= 7) ? argv[6] : ":memory:";
    const char *backup_db = (argc >= 8) ? argv[7] : NULL;
    const char *corrupt_db = (argc >= 9) ? argv[8] : NULL;
    const char *upgrade_v6_db = (argc >= 10) ? argv[9] : ":memory:";

    test_fresh_v0_to_v7(fresh_db, backup_db, corrupt_db);
    test_upgrade_v1_to_v3(upgrade_v1_db);
    test_upgrade_v2_to_v3(upgrade_v2_db);
    test_upgrade_v3_to_v4(upgrade_v3_db);
    test_upgrade_v4_to_v5(upgrade_v4_db);
    test_upgrade_v5_to_v6(upgrade_v5_db);
    test_upgrade_v6_to_v7(upgrade_v6_db);

    printf("PASS: test_sqlite_schema (v0/v1/v2/v3/v4/v5/v6->v7 preservation + page_drawings + page_stat_data + custom_opds_feeds + typography/pairing + FTS4 + sqlite3_backup)\n");
    return 0;
}

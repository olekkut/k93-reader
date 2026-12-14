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

static void check_fold(const char *input, const char *expected, const char *label) {
    char out[512];
    memset(out, 0x5A, sizeof(out));
    size_t n = k93_fold_utf8(input, out, sizeof(out));
    if (strcmp(out, expected) != 0 || n != strlen(expected)) {
        fprintf(stderr, "FAIL [%s]: k93_fold_utf8(\"%s\") -> \"%s\" (len=%zu), expected \"%s\" (len=%zu)\n",
                label, input ? input : "(null)", out, n, expected, strlen(expected));
        exit(1);
    }
}

static int fts_count_matches(sqlite3 *db, const char *sql, const char *match_expr) {
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "sqlite3_prepare_v2 failed");
    CHECK(sqlite3_bind_text(stmt, 1, match_expr, -1, SQLITE_TRANSIENT) == SQLITE_OK, "bind failed");
    int count = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        count++;
    }
    sqlite3_finalize(stmt);
    return count;
}

static int fts_first_int(sqlite3 *db, const char *sql, const char *match_expr) {
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "sqlite3_prepare_v2 failed");
    CHECK(sqlite3_bind_text(stmt, 1, match_expr, -1, SQLITE_TRANSIENT) == SQLITE_OK, "bind failed");
    int val = -1;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        val = sqlite3_column_int(stmt, 0);
    }
    sqlite3_finalize(stmt);
    return val;
}

static void insert_library_fts(sqlite3 *db, const char *entity_type, int book_id, const char *raw_text) {
    char folded[512];
    k93_fold_utf8(raw_text, folded, sizeof(folded));
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db,
                             "INSERT INTO library_fts(entity_type, book_id, folded_text) VALUES(?, ?, ?);",
                             -1, &stmt, NULL) == SQLITE_OK,
          "prepare insert library_fts failed");
    sqlite3_bind_text(stmt, 1, entity_type, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 2, book_id);
    sqlite3_bind_text(stmt, 3, folded, -1, SQLITE_TRANSIENT);
    CHECK(sqlite3_step(stmt) == SQLITE_DONE, "insert library_fts failed");
    sqlite3_finalize(stmt);
}

static void insert_active_book_fts(sqlite3 *db, int chapter_idx, const char *raw_body) {
    char folded[1024];
    k93_fold_utf8(raw_body, folded, sizeof(folded));
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db,
                             "INSERT INTO active_book_fts(chapter_idx, folded_body) VALUES(?, ?);",
                             -1, &stmt, NULL) == SQLITE_OK,
          "prepare insert active_book_fts failed");
    sqlite3_bind_int(stmt, 1, chapter_idx);
    sqlite3_bind_text(stmt, 2, folded, -1, SQLITE_TRANSIENT);
    CHECK(sqlite3_step(stmt) == SQLITE_DONE, "insert active_book_fts failed");
    sqlite3_finalize(stmt);
}

int main(void) {
    /* 1. Polish folding (including l-stroke U+0141/U+0142 -> l) */
    check_fold("G\xc5\x82\xc3\xb3wna \xc5\x81\xc3\xb3\x64\xc5\xba \xc5\xb9\x64\xc5\xba\x62\xc5\x82o",
               "glowna lodz zdzblo", "Polish Glowna Lodz Zdzblo");
    check_fold("Za\xc5\xbc\xc3\xb3\xc5\x82\xc4\x87 g\xc4\x99\xc5\x9bl\xc4\x85 ja\xc5\xba\xc5\x84",
               "zazolc gesla jazn", "Polish pangram lower");
    check_fold("ZA\xc5\xbb\xc3\x93\xc5\x81\xc4\x86 G\xc4\x98\xc5\x9aL\xc4\x84 JA\xc5\xb9\xc5\x83",
               "zazolc gesla jazn", "Polish pangram upper");

    /* 2. Cyrillic folding (including Yo U+0401/U+0451 -> ye U+0435) */
    check_fold("\xd0\x81\xd0\xbb\xd0\xba\xd0\xb0 \xd0\xb8 \xd0\x81\xd0\xb6\xd0\xb8\xd0\xba",
               "\xd0\xb5\xd0\xbb\xd0\xba\xd0\xb0 \xd0\xb8 \xd0\xb5\xd0\xb6\xd0\xb8\xd0\xba",
               "Cyrillic Yolka i Yozhik");
    check_fold("\xd0\x9f\xd0\xa0\xd0\x98\xd0\x92\xd0\x95\xd0\xa2, \xd1\x91\xd0\xb6!",
               "\xd0\xbf\xd1\x80\xd0\xb8\xd0\xb2\xd0\xb5\xd1\x82 \xd0\xb5\xd0\xb6",
               "Cyrillic upper + lowercase yo + punctuation");

    /* 3. German sharp-s and Western diacritics */
    check_fold("Stra\xc3\x9f" "e", "strasse", "German Strasse");
    check_fold("\xc3\x9c" "bung, \xc3\x84pfel & \xc3\x96l; Caf\xc3\xa9 na\xc3\xafve",
               "ubung apfel ol cafe naive", "German & French accents");

    /* 4. Whitespace/punctuation normalization & edge cases */
    check_fold("  Hello,   WORLD!!  (2026)  ", "hello world 2026", "ASCII punctuation & trim");
    check_fold("", "", "Empty string");
    check_fold(NULL, "", "NULL string");
    check_fold("   ---...!!!   ", "", "Punctuation only");

    /* Small buffer safety check */
    char tiny[6];
    memset(tiny, 0x7F, sizeof(tiny));
    size_t tiny_n = k93_fold_utf8("G\xc5\x82\xc3\xb3wna \xc5\x81\xc3\xb3\x64\xc5\xba", tiny, sizeof(tiny));
    CHECK(tiny_n < sizeof(tiny), "small buffer must not overflow");
    CHECK(tiny[tiny_n] == '\0', "small buffer must be NUL-terminated");
    CHECK(strcmp(tiny, "glown") == 0, "small buffer prefix mismatch");

    /* 5. Prefix query builder */
    char qbuf[256];
    size_t qn = k93_fts4_build_prefix_query("G\xc5\x82\xc3\xb3w \xc5\x81\xc3\xb3" "d", qbuf, sizeof(qbuf));
    CHECK(qn > 0 && strcmp(qbuf, "glow* lod*") == 0, "Polish prefix query mismatch");

    qn = k93_fts4_build_prefix_query("\xd0\x81\xd0\xbb\xd0\xba", qbuf, sizeof(qbuf));
    CHECK(qn > 0 && strcmp(qbuf, "\xd0\xb5\xd0\xbb\xd0\xba*") == 0, "Cyrillic prefix query mismatch");

    qn = k93_fts4_build_prefix_query("   ...   ", qbuf, sizeof(qbuf));
    CHECK(qn == 0 && qbuf[0] == '\0', "punctuation-only prefix query must return 0");

    /* 6. Real SQLite FTS4 MATCH queries against library_fts & active_book_fts */
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(":memory:", &db) == SQLITE_OK && db != NULL, "sqlite3_open :memory: failed");
    char err[256] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "Migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "k93_db_apply_migrations failed");
    CHECK(k93_db_get_schema_version(db) == K93_DB_SCHEMA_VERSION, "schema version mismatch");

    insert_library_fts(db, "book", 101, "G\xc5\x82\xc3\xb3wna \xc5\x81\xc3\xb3\x64\xc5\xba \xc5\xb9\x64\xc5\xba\x62\xc5\x82o");
    insert_library_fts(db, "book", 102, "\xd0\x81\xd0\xbb\xd0\xba\xd0\xb0 \xd0\xb8 \xd0\x81\xd0\xb6\xd0\xb8\xd0\xba");
    insert_library_fts(db, "book", 103, "Berliner Stra\xc3\x9f" "e 42");
    insert_library_fts(db, "highlight", 101, "Za\xc5\xbc\xc3\xb3\xc5\x82\xc4\x87 g\xc4\x99\xc5\x9bl\xc4\x85 ja\xc5\xba\xc5\x84");

    /* Polish ASCII prefix matches accented Polish title */
    k93_fts4_build_prefix_query("glow", qbuf, sizeof(qbuf));
    CHECK(fts_count_matches(db, "SELECT book_id FROM library_fts WHERE folded_text MATCH ?;", qbuf) == 1,
          "library_fts Polish 'glow*' match count");
    CHECK(fts_first_int(db, "SELECT book_id FROM library_fts WHERE folded_text MATCH ?;", qbuf) == 101,
          "library_fts Polish 'glow*' book_id");

    /* Polish accented query matches folded highlight */
    k93_fts4_build_prefix_query("g\xc4\x99\xc5\x9bl", qbuf, sizeof(qbuf));
    CHECK(fts_count_matches(db, "SELECT book_id FROM library_fts WHERE folded_text MATCH ?;", qbuf) == 1,
          "library_fts Polish highlight match count");

    /* Cyrillic ye-prefix matches Yo title */
    k93_fts4_build_prefix_query("\xd0\xb5\xd0\xbb\xd0\xba", qbuf, sizeof(qbuf));
    CHECK(fts_count_matches(db, "SELECT book_id FROM library_fts WHERE folded_text MATCH ?;", qbuf) == 1,
          "library_fts Cyrillic 'yelk*' match count");
    CHECK(fts_first_int(db, "SELECT book_id FROM library_fts WHERE folded_text MATCH ?;", qbuf) == 102,
          "library_fts Cyrillic 'yelk*' book_id");

    /* Cyrillic uppercase Yo query matches folded title */
    k93_fts4_build_prefix_query("\xd0\x81\xd0\xb6\xd0\xb8", qbuf, sizeof(qbuf));
    CHECK(fts_first_int(db, "SELECT book_id FROM library_fts WHERE folded_text MATCH ?;", qbuf) == 102,
          "library_fts Cyrillic 'Yozhi*' book_id");

    /* German ss query matches sharp-s title */
    k93_fts4_build_prefix_query("stras", qbuf, sizeof(qbuf));
    CHECK(fts_first_int(db, "SELECT book_id FROM library_fts WHERE folded_text MATCH ?;", qbuf) == 103,
          "library_fts German 'stras*' book_id");

    /* Non-matching query returns 0 */
    k93_fts4_build_prefix_query("nonexistent", qbuf, sizeof(qbuf));
    CHECK(fts_count_matches(db, "SELECT book_id FROM library_fts WHERE folded_text MATCH ?;", qbuf) == 0,
          "library_fts non-matching query must return 0");

    /* 7. Ephemeral active_book_fts indexing, MATCH, and purge */
    insert_active_book_fts(db, 0, "Chapter One: G\xc5\x82\xc3\xb3wna ulica w \xc5\x81odzi.");
    insert_active_book_fts(db, 1, "Chapter Two: \xd0\x81\xd0\xbb\xd0\xba\xd0\xb0 \xd1\x81\xd1\x82\xd0\xbe\xd0\xb8\xd1\x82 \xd0\xb2 \xd0\xbb\xd0\xb5\xd1\x81\xd1\x83.");
    insert_active_book_fts(db, 2, "Chapter Three: Gro\xc3\x9f" "e Stra\xc3\x9f" "e.");

    k93_fts4_build_prefix_query("lodz", qbuf, sizeof(qbuf));
    CHECK(fts_first_int(db, "SELECT chapter_idx FROM active_book_fts WHERE folded_body MATCH ?;", qbuf) == 0,
          "active_book_fts Polish chapter_idx mismatch");

    k93_fts4_build_prefix_query("\xd0\xb5\xd0\xbb\xd0\xba", qbuf, sizeof(qbuf));
    CHECK(fts_first_int(db, "SELECT chapter_idx FROM active_book_fts WHERE folded_body MATCH ?;", qbuf) == 1,
          "active_book_fts Cyrillic chapter_idx mismatch");

    k93_fts4_build_prefix_query("grosse stras", qbuf, sizeof(qbuf));
    CHECK(fts_first_int(db, "SELECT chapter_idx FROM active_book_fts WHERE folded_body MATCH ?;", qbuf) == 2,
          "active_book_fts German chapter_idx mismatch");

    /* Purge active_book_fts and verify empty */
    CHECK(sqlite3_exec(db, "DELETE FROM active_book_fts;", NULL, NULL, NULL) == SQLITE_OK,
          "purge active_book_fts failed");
    k93_fts4_build_prefix_query("lodz", qbuf, sizeof(qbuf));
    CHECK(fts_count_matches(db, "SELECT chapter_idx FROM active_book_fts WHERE folded_body MATCH ?;", qbuf) == 0,
          "active_book_fts must be empty after purge");

    sqlite3_close(db);

    printf("PASS: test_fts4_fold (k93_fold_utf8 Polish/Cyrillic/German + prefix query + SQLite FTS4 library_fts & active_book_fts MATCH)\n");
    return 0;
}

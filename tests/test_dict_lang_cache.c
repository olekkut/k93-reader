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
    int v = sqlite3_column_int(stmt, 0);
    sqlite3_finalize(stmt);
    return v;
}

static void upsert_dict_entry(sqlite3 *db,
                              const char *word,
                              const char *lang,
                              const char *phonetic,
                              const char *defs_json,
                              const char *source,
                              double updated_at) {
    const char *sql =
        "INSERT OR REPLACE INTO dictionary_cache(word, lang, phonetic, definitions_json, source, updated_at) "
        "VALUES(?1, ?2, ?3, ?4, ?5, ?6);";
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "prepare upsert dictionary_cache failed");
    sqlite3_bind_text(stmt, 1, word, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, lang, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, phonetic, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, defs_json, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, source, -1, SQLITE_TRANSIENT);
    sqlite3_bind_double(stmt, 6, updated_at);
    CHECK(sqlite3_step(stmt) == SQLITE_DONE, "step upsert dictionary_cache failed");
    sqlite3_finalize(stmt);
}

static int fetch_dict_entry(sqlite3 *db,
                            const char *word,
                            const char *lang,
                            char *out_source,
                            size_t source_cap,
                            char *out_defs,
                            size_t defs_cap) {
    const char *sql =
        "SELECT source, definitions_json FROM dictionary_cache WHERE word = ?1 AND lang = ?2 LIMIT 1;";
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK, "prepare select dictionary_cache failed");
    sqlite3_bind_text(stmt, 1, word, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, lang, -1, SQLITE_TRANSIENT);

    int found = 0;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char *s = sqlite3_column_text(stmt, 0);
        const unsigned char *d = sqlite3_column_text(stmt, 1);
        snprintf(out_source, source_cap, "%s", s ? (const char *)s : "");
        snprintf(out_defs, defs_cap, "%s", d ? (const char *)d : "");
        found = 1;
    }
    sqlite3_finalize(stmt);
    return found;
}

static void verify_composite_primary_key(sqlite3 *db) {
    sqlite3_stmt *stmt = NULL;
    CHECK(sqlite3_prepare_v2(db, "PRAGMA table_info(dictionary_cache);", -1, &stmt, NULL) == SQLITE_OK,
          "PRAGMA table_info(dictionary_cache) failed");
    int word_pk = 0;
    int lang_pk = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const char *name = (const char *)sqlite3_column_text(stmt, 1);
        int pk = sqlite3_column_int(stmt, 5);
        if (name && strcmp(name, "word") == 0) word_pk = pk;
        if (name && strcmp(name, "lang") == 0) lang_pk = pk;
    }
    sqlite3_finalize(stmt);
    CHECK(word_pk > 0 && lang_pk > 0 && word_pk != lang_pk,
          "dictionary_cache must have composite PRIMARY KEY (word, lang)");
}

static void test_separate_en_pl_ru_keys(sqlite3 *db) {
    /* Same ASCII word queried across EN, PL, and RU tabs must occupy 3 isolated rows */
    const char *w = "stajemy";
    upsert_dict_entry(db, w, "en", "",
                      "[{\"partOfSpeech\":\"verb\",\"definitions\":[\"English Wiktionary gloss\"]}]",
                      "en.wiktionary.org", 1781524801.0);
    upsert_dict_entry(db, w, "pl", "",
                      "[{\"partOfSpeech\":\"czasownik\",\"definitions\":[\"zatrzymywa\xc4\x87 si\xc4\x99, przyjmowa\xc4\x87 postaw\xc4\x99 stoj\xc4\x85""c\xc4\x85\"]}]",
                      "pl.wiktionary.org", 1781524802.0);
    upsert_dict_entry(db, w, "ru", "",
                      "[{\"partOfSpeech\":\"\xd0\xb3\xd0\xbb\xd0\xb0\xd0\xb3\xd0\xbe\xd0\xbb\",\"definitions\":[\"\xd1\x80\xd1\x83\xd1\x81\xd1\x81\xd0\xba\xd0\xbe\xd0\xb5 \xd0\xbe\xd0\xbf\xd1\x80\xd0\xb5\xd0\xb4\xd0\xb5\xd0\xbb\xd0\xb5\xd0\xbd\xd0\xb8\xd0\xb5\"]}]",
                      "ru.wiktionary.org", 1781524803.0);

    CHECK(query_int(db, "SELECT COUNT(*) FROM dictionary_cache WHERE word='stajemy';") == 3,
          "expected 3 separate (word, lang) rows for en/pl/ru");

    char src[128] = {0}, defs[512] = {0};

    CHECK(fetch_dict_entry(db, w, "en", src, sizeof(src), defs, sizeof(defs)) == 1, "missing en row");
    CHECK(strcmp(src, "en.wiktionary.org") == 0 && strstr(defs, "English Wiktionary") != NULL,
          "en row corrupted by pl/ru insert");

    CHECK(fetch_dict_entry(db, w, "pl", src, sizeof(src), defs, sizeof(defs)) == 1, "missing pl row");
    CHECK(strcmp(src, "pl.wiktionary.org") == 0 && strstr(defs, "czasownik") != NULL,
          "pl row must hold Polish definition, not English echo");

    CHECK(fetch_dict_entry(db, w, "ru", src, sizeof(src), defs, sizeof(defs)) == 1, "missing ru row");
    CHECK(strcmp(src, "ru.wiktionary.org") == 0 && strstr(defs, "\xd0\xb3\xd0\xbb\xd0\xb0\xd0\xb3\xd0\xbe\xd0\xbb") != NULL,
          "ru row must hold Russian definition, not en/pl echo");

    /* Overwriting (word, 'en') must not touch 'pl' or 'ru' */
    upsert_dict_entry(db, w, "en", "/test/",
                      "[{\"partOfSpeech\":\"noun\",\"definitions\":[\"Updated EN entry\"]}]",
                      "dictionaryapi.dev", 1781524900.0);
    CHECK(query_int(db, "SELECT COUNT(*) FROM dictionary_cache WHERE word='stajemy';") == 3,
          "replacing (word, 'en') must keep count at 3");
    CHECK(fetch_dict_entry(db, w, "en", src, sizeof(src), defs, sizeof(defs)) == 1 &&
          strcmp(src, "dictionaryapi.dev") == 0,
          "en row update failed");
    CHECK(fetch_dict_entry(db, w, "pl", src, sizeof(src), defs, sizeof(defs)) == 1 &&
          strcmp(src, "pl.wiktionary.org") == 0,
          "en update clobbered pl row");
    CHECK(fetch_dict_entry(db, w, "ru", src, sizeof(src), defs, sizeof(defs)) == 1 &&
          strcmp(src, "ru.wiktionary.org") == 0,
          "en update clobbered ru row");

    /* Deleting (word, 'pl') removes ONLY 'pl' */
    sqlite3_stmt *del = NULL;
    CHECK(sqlite3_prepare_v2(db, "DELETE FROM dictionary_cache WHERE word = ?1 AND lang = ?2;", -1, &del, NULL) == SQLITE_OK,
          "prepare delete pl failed");
    sqlite3_bind_text(del, 1, w, -1, SQLITE_STATIC);
    sqlite3_bind_text(del, 2, "pl", -1, SQLITE_STATIC);
    CHECK(sqlite3_step(del) == SQLITE_DONE, "delete pl failed");
    sqlite3_finalize(del);

    CHECK(fetch_dict_entry(db, w, "pl", src, sizeof(src), defs, sizeof(defs)) == 0,
          "deleted pl row should no longer exist");
    CHECK(fetch_dict_entry(db, w, "en", src, sizeof(src), defs, sizeof(defs)) == 1,
          "deleting pl row must not delete en row");
    CHECK(fetch_dict_entry(db, w, "ru", src, sizeof(src), defs, sizeof(defs)) == 1,
          "deleting pl row must not delete ru row");

    /* UTF-8 Polish and Cyrillic words cached independently across languages */
    const char *pl_word = "ksi\xc4\x85\xc5\xbcka";
    const char *ru_word = "\xd0\xba\xd0\xbd\xd0\xb8\xd0\xb3\xd0\xb0";
    upsert_dict_entry(db, pl_word, "pl", "", "[{\"partOfSpeech\":\"rzeczownik\",\"definitions\":[\"dokument pi\xc5\x9bmienniczy\"]}]",
                      "pl.wiktionary.org", 1781525000.0);
    upsert_dict_entry(db, pl_word, "en", "", "[{\"partOfSpeech\":\"noun\",\"definitions\":[\"book (Polish)\"]}]",
                      "en.wiktionary.org", 1781525001.0);
    upsert_dict_entry(db, ru_word, "ru", "", "[{\"partOfSpeech\":\"\xd1\x81\xd1\x83\xd1\x89\xd0\xb5\xd1\x81\xd1\x82\xd0\xb2\xd0\xb8\xd1\x82\xd0\xb5\xd0\xbb\xd1\x8c\xd0\xbd\xd0\xbe\xd0\xb5\",\"definitions\":[\"\xd0\xbe\xd0\xb4\xd0\xb8\xd0\xbd \xd0\xb8\xd0\xb7 \xd0\xb2\xd0\xb8\xd0\xb4\xd0\xbe\xd0\xb2 \xd0\xbf\xd0\xb5\xd1\x87\xd0\xb0\xd1\x82\xd0\xbd\xd0\xbe\xd0\xb9 \xd0\xbf\xd1\x80\xd0\xbe\xd0\xb4\xd1\x83\xd0\xba\xd1\x86\xd0\xb8\xd0\xb8\"]}]",
                      "ru.wiktionary.org", 1781525002.0);
    upsert_dict_entry(db, ru_word, "en", "", "[{\"partOfSpeech\":\"noun\",\"definitions\":[\"book (Russian)\"]}]",
                      "en.wiktionary.org", 1781525003.0);

    CHECK(fetch_dict_entry(db, pl_word, "pl", src, sizeof(src), defs, sizeof(defs)) == 1 &&
          strcmp(src, "pl.wiktionary.org") == 0,
          "Polish UTF-8 word pl lookup mismatch");
    CHECK(fetch_dict_entry(db, pl_word, "en", src, sizeof(src), defs, sizeof(defs)) == 1 &&
          strcmp(src, "en.wiktionary.org") == 0,
          "Polish UTF-8 word en lookup mismatch");
    CHECK(fetch_dict_entry(db, ru_word, "ru", src, sizeof(src), defs, sizeof(defs)) == 1 &&
          strcmp(src, "ru.wiktionary.org") == 0,
          "Cyrillic UTF-8 word ru lookup mismatch");
    CHECK(fetch_dict_entry(db, ru_word, "en", src, sizeof(src), defs, sizeof(defs)) == 1 &&
          strcmp(src, "en.wiktionary.org") == 0,
          "Cyrillic UTF-8 word en lookup mismatch");
    CHECK(fetch_dict_entry(db, ru_word, "pl", src, sizeof(src), defs, sizeof(defs)) == 0,
          "uncached (ru_word, 'pl') must return cache miss");
}

int main(void) {
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(":memory:", &db) == SQLITE_OK && db != NULL, "sqlite3_open(:memory:) failed");

    char err[256] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "Migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK && k93_db_get_schema_version(db) == K93_DB_SCHEMA_VERSION, "migration to latest schema failed");

    verify_composite_primary_key(db);
    test_separate_en_pl_ru_keys(db);

    sqlite3_close(db);
    printf("PASS: test_dict_lang_cache (composite (word, lang) PK + isolated en/pl/ru ASCII & UTF-8 entries + non-colliding replace/delete)\n");
    return 0;
}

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

int main(int argc, char **argv) {
    const char *db_path = (argc >= 2) ? argv[1] : ":memory:";
    sqlite3 *db = NULL;
    CHECK(sqlite3_open(db_path, &db) == SQLITE_OK && db != NULL, "sqlite3_open failed");

    /* Fresh DB must start at schema version 0 */
    int v0 = k93_db_get_schema_version(db);
    CHECK(v0 == 0, "fresh DB schema version must be 0");

    /* First migration pass */
    char err[512] = {0};
    int rc = k93_db_apply_migrations(db, err, sizeof(err));
    if (rc != SQLITE_OK) {
        fprintf(stderr, "Migration error (%d): %s\n", rc, err);
    }
    CHECK(rc == SQLITE_OK, "first migration failed");

    int v1 = k93_db_get_schema_version(db);
    CHECK(v1 == K93_DB_SCHEMA_VERSION, "schema version after migration mismatch");

    /* Second migration pass (idempotency) */
    err[0] = '\0';
    rc = k93_db_apply_migrations(db, err, sizeof(err));
    CHECK(rc == SQLITE_OK, "second (idempotent) migration failed");
    CHECK(k93_db_get_schema_version(db) == K93_DB_SCHEMA_VERSION,
          "schema version changed on idempotent migration");

    sqlite3_close(db);
    printf("PASS: test_sqlite_schema (v0 -> v%d + idempotency on %s)\n", v1, db_path);
    return 0;
}

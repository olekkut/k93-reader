#ifndef K93_KOREADER_SERVER_H
#define K93_KOREADER_SERVER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * K93KOReaderServer - Pure C99 Local KOReader OPDS 1.2 & kosync Protocol Engine.
 * Zero Apple/UIKit/Foundation dependencies; compiles standalone with -std=c99 -Wall -Wextra -Werror.
 *
 * Enables a Kindle (or any device running KOReader) on the same LAN to:
 *   1. Browse and download books from the iPad library via OPDS 1.2 Atom XML
 *      (/opds, /opds/all, /opds/search?q={searchTerms}).
 *   2. Sync reading progress bi-directionally over LAN via KOReader's kosync REST API
 *      (POST /users/create, GET /users/auth, PUT /syncs/progress, GET /syncs/progress/{document}).
 */

#define K93_KOSYNC_MAX_USERS       64u
#define K93_KOSYNC_MAX_RECORDS   1024u
#define K93_KOSYNC_MAX_USER_LEN    64u
#define K93_KOSYNC_MAX_KEY_LEN     64u
#define K93_KOSYNC_MAX_DOC_LEN    128u
#define K93_KOSYNC_MAX_PROG_LEN   256u
#define K93_KOSYNC_MAX_DEV_LEN     64u
#define K93_KOSYNC_MAX_DEVID_LEN   64u

#define K93_OPDS_MIME_NAV  "application/atom+xml; profile=opds-catalog; kind=navigation; charset=utf-8"
#define K93_OPDS_MIME_ACQ  "application/atom+xml; profile=opds-catalog; kind=acquisition; charset=utf-8"
#define K93_OPDS_MIME_OS   "application/opensearchdescription+xml; charset=utf-8"

/* === Local OPDS 1.2 Feed Generator === */

typedef struct {
    int64_t id;
    const char *title;
    const char *author;
    const char *format;       /* e.g. "EPUB", "PDF", "DJVU", "CBZ", "FB2", "MOBI", "TXT", "MD", "HTML", "RTF", "DOCX", "M4B", "MP3" */
    const char *language;     /* optional ISO language code, e.g. "en" */
    const char *series_name;  /* optional */
    double series_index;      /* 0.0 if unset */
    const char *summary;      /* optional description/metadata line */
    int64_t file_size;
    double updated_epoch;     /* Unix epoch seconds (UTC) */
    bool has_cover;           /* emits /api/books/{id}/cover image & thumbnail links when true */
} K93KOReaderOPDSBook;

/* Maps a book format string (case-insensitive) to its OPDS acquisition MIME type. */
const char *k93_koreader_mime_for_format(const char *format);

/*
 * Builds an OPDS 1.2 Atom XML root navigation catalog containing links to:
 *   - /opds (self & start)
 *   - /opds/all (subsection acquisition catalog)
 *   - /opds/search?q={searchTerms} (search link)
 * `base_url` may be NULL or "" for relative hrefs ("/opds/all"), or "http://host:port" for absolute URLs.
 * Caller must free() the returned heap-allocated string.
 */
char *k93_koreader_build_opds_root(const char *base_url,
                                   const char *library_title,
                                   size_t total_book_count,
                                   double updated_epoch,
                                   size_t *out_len);

/*
 * Builds an OPDS 1.2 Atom XML acquisition feed listing `books[0..book_count)`.
 * Properly XML-escapes all metadata and emits:
 *   - cover thumbnail links (/api/books/{id}/cover) when book->has_cover is true
 *   - direct acquisition download link (/api/books/{id}/file) with format MIME type & byte length
 * Caller must free() the returned heap-allocated string.
 */
char *k93_koreader_build_opds_books(const char *base_url,
                                    const char *feed_id,
                                    const char *feed_title,
                                    const char *self_href,
                                    const K93KOReaderOPDSBook *books,
                                    size_t book_count,
                                    double updated_epoch,
                                    size_t *out_len);

/*
 * Builds an OpenSearch description XML document pointing at /opds/search?q={searchTerms}.
 * Caller must free() the returned heap-allocated string.
 */
char *k93_koreader_build_opds_opensearch(const char *base_url,
                                         const char *short_name,
                                         size_t *out_len);

/* === Local kosync Protocol Engine === */

typedef struct {
    char username[K93_KOSYNC_MAX_USER_LEN];
    char password_md5[K93_KOSYNC_MAX_KEY_LEN]; /* 32-char lowercase hex MD5 */
} K93KoSyncUser;

typedef struct {
    char document[K93_KOSYNC_MAX_DOC_LEN];     /* partial_md5 lowercase hex */
    char progress[K93_KOSYNC_MAX_PROG_LEN];    /* XPointer or page number string */
    double percentage;                         /* clamped 0.0 .. 1.0 */
    char device[K93_KOSYNC_MAX_DEV_LEN];
    char device_id[K93_KOSYNC_MAX_DEVID_LEN];
    int64_t timestamp;                         /* Unix epoch seconds */
    char username[K93_KOSYNC_MAX_USER_LEN];
} K93KoSyncProgressRecord;

/*
 * Host bridge callbacks connecting K93KoSyncEngine to K93Database's `books` table
 * (matching on `partial_md5`) and optional user persistence. All callbacks are optional (may be NULL).
 */
typedef struct {
    void *user_ctx;
    /* Look up local book reading progress by `document_md5` (partial_md5).
     * Return true and populate *out_record if a matching book exists in the library. */
    bool (*lookup_book_progress)(void *user_ctx,
                                 const char *document_md5,
                                 K93KoSyncProgressRecord *out_record);
    /* Apply incoming remote reading progress to the local library book matching record->document.
     * Return true if a matching book was updated. */
    bool (*update_book_progress)(void *user_ctx,
                                 const K93KoSyncProgressRecord *record);
    /* Notified when POST /users/create registers a new user so host can persist credentials. */
    void (*on_user_created)(void *user_ctx,
                            const char *username,
                            const char *password_md5);
} K93KoSyncCallbacks;

/*
 * Dynamic in-memory state for local kosync users and cached progress records.
 * Callers sharing an instance across threads must synchronize access externally.
 */
typedef struct {
    K93KoSyncUser *users;
    size_t user_count;
    size_t user_cap;
    K93KoSyncProgressRecord *records;
    size_t record_count;
    size_t record_cap;
} K93KoSyncEngine;

typedef struct {
    int status_code;          /* HTTP status code: 200, 201, 400, 401, 404, 405, 409, 500 */
    char *body;               /* Heap-allocated JSON string (release via k93_kosync_response_free) */
    size_t body_len;
    const char *content_type; /* "application/json; charset=utf-8" */
} K93KoSyncHTTPResponse;

/* Lifecycle */
void k93_kosync_engine_init(K93KoSyncEngine *engine);
void k93_kosync_engine_free(K93KoSyncEngine *engine);

/* Password hashing & MD5 validation helpers (self-contained RFC 1321 MD5). */
bool k93_kosync_is_valid_md5_hex(const char *s);
void k93_kosync_hash_password(const char *plain_password, char out_md5_hex[33]);

/* User & auth management (uses constant-time hex comparison). */
bool k93_kosync_engine_add_user(K93KoSyncEngine *engine,
                                const char *username,
                                const char *password_md5);
bool k93_kosync_engine_add_user_plain(K93KoSyncEngine *engine,
                                      const char *username,
                                      const char *plain_password);
bool k93_kosync_engine_verify_auth(const K93KoSyncEngine *engine,
                                   const char *auth_user,
                                   const char *auth_key);

/* Looks up a stored progress record by (username, document_md5). */
bool k93_kosync_engine_get_record(const K93KoSyncEngine *engine,
                                  const char *username,
                                  const char *document_md5,
                                  K93KoSyncProgressRecord *out_record);

/* Merges two progress records, selecting the newer timestamp (or higher percentage on tie). */
void k93_kosync_merge_progress(const K93KoSyncProgressRecord *a,
                               const K93KoSyncProgressRecord *b,
                               K93KoSyncProgressRecord *out);

/* Pure C99 JSON parsing and formatting helpers for kosync payloads. */
bool k93_kosync_parse_user_json(const char *json,
                                size_t len,
                                char *out_user,
                                size_t user_cap,
                                char *out_pass,
                                size_t pass_cap);
bool k93_kosync_parse_progress_json(const char *json,
                                    size_t len,
                                    K93KoSyncProgressRecord *out_rec);
char *k93_kosync_format_progress_json(const K93KoSyncProgressRecord *rec,
                                      size_t *out_len);

/*
 * Dispatches KOReader kosync REST routes:
 *   - POST /users/create
 *   - GET  /users/auth
 *   - PUT  /syncs/progress
 *   - GET  /syncs/progress/{document}
 * Returns true if `path` matched a kosync endpoint (populating `out_resp`), false otherwise.
 * Caller must always free `out_resp` with k93_kosync_response_free() when true is returned.
 */
bool k93_kosync_handle_request(K93KoSyncEngine *engine,
                               const char *method,
                               const char *path,
                               const char *auth_user,
                               const char *auth_key,
                               const char *req_body,
                               size_t req_body_len,
                               int64_t now_epoch,
                               const K93KoSyncCallbacks *callbacks,
                               K93KoSyncHTTPResponse *out_resp);

void k93_kosync_response_free(K93KoSyncHTTPResponse *resp);

#ifdef __cplusplus
}
#endif

#endif /* K93_KOREADER_SERVER_H */

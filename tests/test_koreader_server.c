#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93KOReaderServer.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

typedef struct {
    bool has_book;
    char book_md5[64];
    double book_percentage;
    char book_progress[128];
    int64_t book_timestamp;
    int update_calls;
    int user_created_calls;
    char last_created_user[64];
} mock_db_t;

static bool mock_lookup_progress(void *ctx, const char *doc_md5, K93KoSyncProgressRecord *out) {
    mock_db_t *db = (mock_db_t *)ctx;
    if (!db || !db->has_book || !doc_md5 || !out) return false;
    if (strcmp(db->book_md5, doc_md5) != 0) return false;
    memset(out, 0, sizeof(*out));
    snprintf(out->document, sizeof(out->document), "%s", db->book_md5);
    snprintf(out->progress, sizeof(out->progress), "%s", db->book_progress);
    out->percentage = db->book_percentage;
    snprintf(out->device, sizeof(out->device), "K93Reader-iPad2");
    snprintf(out->device_id, sizeof(out->device_id), "ipad2-local");
    out->timestamp = db->book_timestamp;
    return true;
}

static bool mock_update_progress(void *ctx, const K93KoSyncProgressRecord *rec) {
    mock_db_t *db = (mock_db_t *)ctx;
    if (!db || !db->has_book || !rec) return false;
    if (strcmp(db->book_md5, rec->document) != 0) return false;
    db->book_percentage = rec->percentage;
    snprintf(db->book_progress, sizeof(db->book_progress), "%s", rec->progress);
    db->book_timestamp = rec->timestamp;
    db->update_calls++;
    return true;
}

static void mock_user_created(void *ctx, const char *username, const char *password_md5) {
    mock_db_t *db = (mock_db_t *)ctx;
    CHECK(username != NULL && password_md5 != NULL, "on_user_created args NULL");
    db->user_created_calls++;
    snprintf(db->last_created_user, sizeof(db->last_created_user), "%s", username);
}

static void test_opds_feeds(void) {
    /* 1. MIME mapping */
    CHECK(strcmp(k93_koreader_mime_for_format("EPUB"), "application/epub+zip") == 0, "EPUB MIME mismatch");
    CHECK(strcmp(k93_koreader_mime_for_format("pdf"), "application/pdf") == 0, "PDF MIME mismatch");
    CHECK(strcmp(k93_koreader_mime_for_format("DjVu"), "image/vnd.djvu") == 0, "DjVu MIME mismatch");
    CHECK(strcmp(k93_koreader_mime_for_format("CBZ"), "application/vnd.comicbook+zip") == 0, "CBZ MIME mismatch");
    CHECK(strcmp(k93_koreader_mime_for_format("fb2"), "application/x-fictionbook+xml") == 0, "FB2 MIME mismatch");
    CHECK(strcmp(k93_koreader_mime_for_format("mobi"), "application/x-mobipocket-ebook") == 0, "MOBI MIME mismatch");
    CHECK(strcmp(k93_koreader_mime_for_format("M4B"), "audio/mp4") == 0, "M4B MIME mismatch");
    CHECK(strcmp(k93_koreader_mime_for_format("mp3"), "audio/mpeg") == 0, "MP3 MIME mismatch");
    CHECK(strcmp(k93_koreader_mime_for_format("unknown"), "application/octet-stream") == 0, "fallback MIME mismatch");

    /* 2. OPDS Root Catalog (relative & absolute URLs + XML escaping) */
    size_t root_len = 0u;
    char *root_xml = k93_koreader_build_opds_root("", "Olek & Friends <iPad>", 29u, 1735000000.0, &root_len);
    CHECK(root_xml != NULL && root_len > 200u, "OPDS root XML generation failed");
    CHECK(strncmp(root_xml, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>", 38u) == 0, "missing XML decl");
    CHECK(strstr(root_xml, "<title>Olek &amp; Friends &lt;iPad&gt;</title>") != NULL, "root title XML escaping failed");
    CHECK(strstr(root_xml, "href=\"/opds\"") != NULL, "missing /opds link");
    CHECK(strstr(root_xml, "href=\"/opds/all\"") != NULL, "missing /opds/all link");
    CHECK(strstr(root_xml, "href=\"/opds/search?q={searchTerms}\"") != NULL, "missing /opds/search template link");
    CHECK(strstr(root_xml, "29 books") != NULL, "missing total book count");
    CHECK(strstr(root_xml, "2024-12-24T") != NULL, "missing formatted UTC timestamp");
    free(root_xml);

    char *abs_root = k93_koreader_build_opds_root("http://192.168.1.42:8080/", NULL, 1u, 0.0, NULL);
    CHECK(abs_root != NULL, "abs OPDS root failed");
    CHECK(strstr(abs_root, "href=\"http://192.168.1.42:8080/opds/all\"") != NULL, "trailing slash normalization failed");
    CHECK(strstr(abs_root, "1 book") != NULL, "singular book wording failed");
    free(abs_root);

    /* 3. OPDS Books Acquisition Feed */
    K93KOReaderOPDSBook books[2];
    memset(books, 0, sizeof(books));

    books[0].id = 42;
    books[0].title = "War & Peace: \"Volume 1\" <Draft>";
    books[0].author = "Leo 'Tolstoy' & Co.";
    books[0].format = "EPUB";
    books[0].language = "en";
    books[0].series_name = "Russian Classics";
    books[0].series_index = 1.0;
    books[0].file_size = 1234567;
    books[0].updated_epoch = 1735086400.0;
    books[0].has_cover = true;

    books[1].id = 99;
    books[1].title = "Linear Algebra\x07Notes";
    books[1].author = "A. Mathematician";
    books[1].format = "PDF";
    books[1].file_size = 884000;
    books[1].updated_epoch = 1735000000.0;
    books[1].has_cover = false;

    size_t feed_len = 0u;
    char *feed_xml = k93_koreader_build_opds_books("http://192.168.1.42:8080",
                                                   "urn:k93reader:opds:all",
                                                   "All Books",
                                                   "/opds/all",
                                                   books,
                                                   2u,
                                                   1735086400.0,
                                                   &feed_len);
    CHECK(feed_xml != NULL && feed_len > 400u, "OPDS books XML generation failed");
    CHECK(strstr(feed_xml, "<title>War &amp; Peace: &quot;Volume 1&quot; &lt;Draft&gt;</title>") != NULL,
          "book title XML escaping failed");
    CHECK(strstr(feed_xml, "<author><name>Leo &apos;Tolstoy&apos; &amp; Co.</name></author>") != NULL,
          "book author XML escaping failed");
    CHECK(strstr(feed_xml, "<dc:language>en</dc:language>") != NULL, "dc:language missing");
    CHECK(strstr(feed_xml, "rel=\"http://opds-spec.org/image/thumbnail\" href=\"http://192.168.1.42:8080/api/books/42/cover\"") != NULL,
          "book 42 cover thumbnail link missing");
    CHECK(strstr(feed_xml, "rel=\"http://opds-spec.org/acquisition\" href=\"http://192.168.1.42:8080/api/books/42/file\" type=\"application/epub+zip\" length=\"1234567\"") != NULL,
          "book 42 acquisition download link missing");
    CHECK(strstr(feed_xml, "/api/books/99/cover") == NULL, "book 99 has_cover=false should omit cover link");
    CHECK(strstr(feed_xml, "href=\"http://192.168.1.42:8080/api/books/99/file\" type=\"application/pdf\" length=\"884000\"") != NULL,
          "book 99 PDF acquisition link missing");
    /* Verify illegal XML control char 0x07 was sanitized to space */
    CHECK(memchr(feed_xml, 0x07, feed_len) == NULL, "illegal XML control byte leaked into OPDS XML");
    CHECK(strstr(feed_xml, "<title>Linear Algebra Notes</title>") != NULL, "control char sanitization mismatch");
    free(feed_xml);

    /* 4. OpenSearch XML */
    size_t os_len = 0u;
    char *os_xml = k93_koreader_build_opds_opensearch("", "K93Reader", &os_len);
    CHECK(os_xml != NULL && os_len > 100u, "OpenSearch XML generation failed");
    CHECK(strstr(os_xml, "template=\"/opds/search?q={searchTerms}\"") != NULL, "OpenSearch template missing");
    free(os_xml);
}

static void test_md5_and_json_helpers(void) {
    char hex[33];
    k93_kosync_hash_password("", hex);
    CHECK(strcmp(hex, "d41d8cd98f00b204e9800998ecf8427e") == 0, "MD5('') RFC 1321 mismatch");

    k93_kosync_hash_password("abc", hex);
    CHECK(strcmp(hex, "900150983cd24fb0d6963f7d28e17f72") == 0, "MD5('abc') RFC 1321 mismatch");

    k93_kosync_hash_password("message digest", hex);
    CHECK(strcmp(hex, "f96b697d7cb7938d525a2f31aaf161d0") == 0, "MD5('message digest') RFC 1321 mismatch");

    CHECK(k93_kosync_is_valid_md5_hex(hex), "valid MD5 hex rejected");
    CHECK(k93_kosync_is_valid_md5_hex("F96B697D7CB7938D525A2F31AAF161D0"), "uppercase MD5 hex rejected");
    CHECK(!k93_kosync_is_valid_md5_hex("short"), "short string accepted as MD5");
    CHECK(!k93_kosync_is_valid_md5_hex("g96b697d7cb7938d525a2f31aaf161d0"), "non-hex accepted as MD5");

    /* Progress JSON parsing with numeric progress (PDF/DjVu style) and extra nested fields */
    const char *pdf_json =
        "{\"extra\":{\"nested\":[1,2,true,null]},\"document\":\"AABBCCDDEEFF00112233445566778899\","
        "\"progress\":42,\"percentage\":0.425,\"device\":\"Kindle\\u0020PW\",\"device_id\":\"k-1\"}";
    K93KoSyncProgressRecord rec;
    CHECK(k93_kosync_parse_progress_json(pdf_json, strlen(pdf_json), &rec), "progress JSON parse failed");
    CHECK(strcmp(rec.document, "aabbccddeeff00112233445566778899") == 0, "document lowercase normalization failed");
    CHECK(strcmp(rec.progress, "42") == 0, "numeric progress coercion failed");
    CHECK(fabs(rec.percentage - 0.425) < 1e-6, "percentage parse mismatch");
    CHECK(strcmp(rec.device, "Kindle PW") == 0, "unicode escape decode failed");
}

static void test_kosync_protocol_roundtrip(void) {
    K93KoSyncEngine engine;
    k93_kosync_engine_init(&engine);

    mock_db_t db;
    memset(&db, 0, sizeof(db));
    db.has_book = true;
    snprintf(db.book_md5, sizeof(db.book_md5), "0123456789abcdef0123456789abcdef");
    db.book_percentage = 0.10;
    snprintf(db.book_progress, sizeof(db.book_progress), "page:10");
    db.book_timestamp = 500;

    K93KoSyncCallbacks cbs;
    cbs.user_ctx = &db;
    cbs.lookup_book_progress = mock_lookup_progress;
    cbs.update_book_progress = mock_update_progress;
    cbs.on_user_created = mock_user_created;

    char pass_md5[33];
    k93_kosync_hash_password("secret-pass", pass_md5);

    K93KoSyncHTTPResponse resp;

    /* 0. Unrelated path returns false */
    CHECK(!k93_kosync_handle_request(&engine, "GET", "/api/books", NULL, NULL, NULL, 0u, 1000, &cbs, &resp),
          "non-kosync path must not match");

    /* 1. POST /users/create */
    char create_body[256];
    snprintf(create_body, sizeof(create_body), "{\"username\":\"reader\",\"password\":\"%s\"}", pass_md5);
    CHECK(k93_kosync_handle_request(&engine, "POST", "/users/create", NULL, NULL,
                                    create_body, strlen(create_body), 1000, &cbs, &resp),
          "POST /users/create route match failed");
    CHECK(resp.status_code == 201, "POST /users/create must return 201");
    CHECK(strstr(resp.body, "\"username\":\"reader\"") != NULL, "201 body missing username");
    CHECK(db.user_created_calls == 1 && strcmp(db.last_created_user, "reader") == 0, "on_user_created not fired");
    k93_kosync_response_free(&resp);

    /* Duplicate user creation returns 409 */
    CHECK(k93_kosync_handle_request(&engine, "POST", "/users/create", NULL, NULL,
                                    create_body, strlen(create_body), 1001, &cbs, &resp),
          "duplicate /users/create match failed");
    CHECK(resp.status_code == 409, "duplicate user must return 409");
    k93_kosync_response_free(&resp);

    /* Malformed /users/create returns 400 */
    CHECK(k93_kosync_handle_request(&engine, "POST", "/users/create", NULL, NULL,
                                    "{}", 2u, 1001, &cbs, &resp),
          "empty /users/create match failed");
    CHECK(resp.status_code == 400, "empty /users/create must return 400");
    k93_kosync_response_free(&resp);

    /* Wrong HTTP method on /users/create returns 405 */
    CHECK(k93_kosync_handle_request(&engine, "GET", "/users/create", NULL, NULL, NULL, 0u, 1001, &cbs, &resp),
          "GET /users/create match failed");
    CHECK(resp.status_code == 405, "GET /users/create must return 405");
    k93_kosync_response_free(&resp);

    /* 2. GET /users/auth (valid, uppercase hex valid, wrong key 401) */
    CHECK(k93_kosync_handle_request(&engine, "GET", "/users/auth", "reader", pass_md5, NULL, 0u, 1002, &cbs, &resp),
          "GET /users/auth match failed");
    CHECK(resp.status_code == 200 && strstr(resp.body, "\"authorized\":\"OK\"") != NULL,
          "valid GET /users/auth must return 200 OK");
    k93_kosync_response_free(&resp);

    char upper_md5[33];
    for (int i = 0; i < 32; i++) {
        upper_md5[i] = (pass_md5[i] >= 'a' && pass_md5[i] <= 'f') ? (char)(pass_md5[i] - 32) : pass_md5[i];
    }
    upper_md5[32] = '\0';
    CHECK(k93_kosync_handle_request(&engine, "GET", "/users/auth", "reader", upper_md5, NULL, 0u, 1002, &cbs, &resp),
          "uppercase auth match failed");
    CHECK(resp.status_code == 200, "uppercase hex MD5 key must authenticate");
    k93_kosync_response_free(&resp);

    CHECK(k93_kosync_handle_request(&engine, "GET", "/users/auth", "reader", "00000000000000000000000000000000",
                                    NULL, 0u, 1002, &cbs, &resp),
          "bad auth match failed");
    CHECK(resp.status_code == 401, "wrong x-auth-key must return 401");
    k93_kosync_response_free(&resp);

    /* 3. PUT /syncs/progress (Kindle -> iPad DB sync) */
    const char *put_body =
        "{\"document\":\"0123456789abcdef0123456789abcdef\","
        "\"progress\":\"/body/DocFragment[4]/body/p[9]/text().0\","
        "\"percentage\":0.35,"
        "\"device\":\"Kindle-Voyage\","
        "\"device_id\":\"kv-42\"}";
    CHECK(k93_kosync_handle_request(&engine, "PUT", "/syncs/progress", "reader", pass_md5,
                                    put_body, strlen(put_body), 1000, &cbs, &resp),
          "PUT /syncs/progress match failed");
    CHECK(resp.status_code == 200, "PUT /syncs/progress must return 200");
    CHECK(strstr(resp.body, "\"document\":\"0123456789abcdef0123456789abcdef\"") != NULL, "PUT response missing doc");
    CHECK(strstr(resp.body, "\"timestamp\":1000") != NULL, "PUT response missing timestamp");
    CHECK(db.update_calls == 1 && fabs(db.book_percentage - 0.35) < 1e-6, "Kindle progress did not bridge to iPad DB");
    k93_kosync_response_free(&resp);

    /* Path traversal document rejected with 400 */
    const char *evil_put = "{\"document\":\"../etc/passwd\",\"progress\":\"1\",\"percentage\":0.5}";
    CHECK(k93_kosync_handle_request(&engine, "PUT", "/syncs/progress", "reader", pass_md5,
                                    evil_put, strlen(evil_put), 1005, &cbs, &resp),
          "evil PUT match failed");
    CHECK(resp.status_code == 400, "path traversal document in PUT must return 400");
    k93_kosync_response_free(&resp);

    /* 4. GET /syncs/progress/{doc} returns Kindle's synced state */
    CHECK(k93_kosync_handle_request(&engine, "GET", "/syncs/progress/0123456789abcdef0123456789abcdef",
                                    "reader", pass_md5, NULL, 0u, 1500, &cbs, &resp),
          "GET /syncs/progress/{doc} match failed");
    CHECK(resp.status_code == 200, "GET progress must return 200");
    CHECK(strstr(resp.body, "\"percentage\":0.350000") != NULL, "GET progress percentage mismatch");
    CHECK(strstr(resp.body, "\"device\":\"Kindle-Voyage\"") != NULL, "GET progress device mismatch");
    k93_kosync_response_free(&resp);

    /* 5. Bi-directional: iPad advances to 72% at t=2000; Kindle pulls and receives iPad's newer 72%! */
    db.book_percentage = 0.72;
    snprintf(db.book_progress, sizeof(db.book_progress), "page:72");
    db.book_timestamp = 2000;

    CHECK(k93_kosync_handle_request(&engine, "GET", "/syncs/progress/0123456789abcdef0123456789abcdef",
                                    "reader", pass_md5, NULL, 0u, 2001, &cbs, &resp),
          "GET merged iPad progress failed");
    CHECK(resp.status_code == 200, "GET merged progress must return 200");
    CHECK(strstr(resp.body, "\"percentage\":0.720000") != NULL, "Kindle did not receive newer iPad progress");
    CHECK(strstr(resp.body, "\"device\":\"K93Reader-iPad2\"") != NULL, "merged device should be K93Reader-iPad2");
    k93_kosync_response_free(&resp);

    /* 6. Unsynced unknown document returns 200 {} */
    CHECK(k93_kosync_handle_request(&engine, "GET", "/syncs/progress/ffffffffffffffffffffffffffffffff",
                                    "reader", pass_md5, NULL, 0u, 2002, &cbs, &resp),
          "GET unknown doc match failed");
    CHECK(resp.status_code == 200 && strcmp(resp.body, "{}") == 0, "unknown doc must return 200 {}");
    k93_kosync_response_free(&resp);

    /* 7. Invalid document path traversal on GET returns 400 */
    CHECK(k93_kosync_handle_request(&engine, "GET", "/syncs/progress/..%2fsecret",
                                    "reader", pass_md5, NULL, 0u, 2003, &cbs, &resp),
          "bad GET doc match failed");
    CHECK(resp.status_code == 400, "malformed GET document must return 400");
    k93_kosync_response_free(&resp);

    /* 8. JSON security regressions: NUL smuggling (\u0000), unpaired surrogate, extreme timestamp */
    const char *nul_put = "{\"document\":\"0123456789abcdef0123456789abcdef\",\"progress\":\"p\\u0000evil\",\"percentage\":0.5}";
    CHECK(k93_kosync_handle_request(&engine, "PUT", "/syncs/progress", "reader", pass_md5,
                                    nul_put, strlen(nul_put), 2004, &cbs, &resp),
          "NUL PUT route match failed");
    CHECK(resp.status_code == 400, "\\u0000 in JSON must be rejected with 400");
    k93_kosync_response_free(&resp);

    const char *surr_put = "{\"document\":\"0123456789abcdef0123456789abcdef\",\"progress\":\"\\uD800\",\"percentage\":0.5}";
    CHECK(k93_kosync_handle_request(&engine, "PUT", "/syncs/progress", "reader", pass_md5,
                                    surr_put, strlen(surr_put), 2005, &cbs, &resp),
          "unpaired surrogate PUT route match failed");
    CHECK(resp.status_code == 400, "unpaired UTF-16 surrogate must be rejected with 400");
    k93_kosync_response_free(&resp);

    const char *huge_ts_put = "{\"document\":\"0123456789abcdef0123456789abcdef\",\"progress\":\"ok\",\"percentage\":0.5,\"timestamp\":1e30}";
    CHECK(k93_kosync_handle_request(&engine, "PUT", "/syncs/progress", "reader", pass_md5,
                                    huge_ts_put, strlen(huge_ts_put), 2006, &cbs, &resp),
          "huge timestamp PUT route match failed");
    CHECK(resp.status_code == 400, "out-of-range timestamp must be rejected with 400 without UB");
    k93_kosync_response_free(&resp);

    k93_kosync_engine_free(&engine);
}

int main(void) {
    test_opds_feeds();
    test_md5_and_json_helpers();
    test_kosync_protocol_roundtrip();
    printf("PASS: test_koreader_server (OPDS 1.2 root/books/OpenSearch + XML escaping + RFC 1321 MD5 + bi-directional kosync REST)\n");
    return 0;
}

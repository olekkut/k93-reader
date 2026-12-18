#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93CenterSecurity.h"
#include "K93ExportFormatter.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void test_host_allowlist(void) {
    /* Allowed on port 8080 */
    CHECK(k93_sec_validate_host("192.168.1.42:8080", "192.168.1.42", 8080), "en0:8080 must be allowed");
    CHECK(k93_sec_validate_host("127.0.0.1:8080", "192.168.1.42", 8080), "127.0.0.1:8080 must be allowed");
    CHECK(k93_sec_validate_host("localhost:8080", "192.168.1.42", 8080), "localhost:8080 must be allowed");
    CHECK(k93_sec_validate_host("LOCALHOST:8080", "192.168.1.42", 8080), "LOCALHOST:8080 must be allowed");
    CHECK(k93_sec_validate_host("ipad.local:8080", "192.168.1.42", 8080), "*.local:8080 must be allowed");
    CHECK(k93_sec_validate_host("my-ipad-2.local:8080", "192.168.1.42", 8080), "hyphenated .local must be allowed");

    /* Bare host allowed ONLY on port 80 */
    CHECK(k93_sec_validate_host("192.168.1.42", "192.168.1.42", 80), "bare en0 on port 80 allowed");
    CHECK(k93_sec_validate_host("127.0.0.1", "192.168.1.42", 80), "bare 127.0.0.1 on port 80 allowed");
    CHECK(k93_sec_validate_host("localhost", "192.168.1.42", 80), "bare localhost on port 80 allowed");
    CHECK(k93_sec_validate_host("ipad.local", "192.168.1.42", 80), "bare .local on port 80 allowed");

    /* Blocked: DNS rebinding, wrong port, missing port on non-80, malformed, userinfo/path smuggling */
    CHECK(!k93_sec_validate_host("evil.example.com:8080", "192.168.1.42", 8080), "external host must be blocked");
    CHECK(!k93_sec_validate_host("192.168.1.99:8080", "192.168.1.42", 8080), "non-en0 IP must be blocked");
    CHECK(!k93_sec_validate_host("127.0.0.1:9999", "192.168.1.42", 8080), "wrong port must be blocked");
    CHECK(!k93_sec_validate_host("127.0.0.1", "192.168.1.42", 8080), "bare host on port 8080 must be blocked");
    CHECK(!k93_sec_validate_host("ipad.local.evil.com:8080", "192.168.1.42", 8080), "suffix spoof must be blocked");
    CHECK(!k93_sec_validate_host(".local:8080", "192.168.1.42", 8080), "leading dot .local must be blocked");
    CHECK(!k93_sec_validate_host("127.0.0.1:08080", "192.168.1.42", 8080), "leading zero port must be blocked");
    CHECK(!k93_sec_validate_host("127.0.0.1:8080@evil.com", "192.168.1.42", 8080), "userinfo smuggling must be blocked");
    CHECK(!k93_sec_validate_host("127.0.0.1:8080/..", "192.168.1.42", 8080), "slash in Host must be blocked");
    CHECK(!k93_sec_validate_host("localhost:8080\r\nX-Injected: 1", "192.168.1.42", 8080), "CRLF in Host must be blocked");
    CHECK(!k93_sec_validate_host("", "192.168.1.42", 8080), "empty host must be blocked");
    CHECK(!k93_sec_validate_host(NULL, "192.168.1.42", 8080), "NULL host must be blocked");
}

static void test_csrf_and_origin(void) {
    /* Safe methods pass without CSRF header */
    CHECK(k93_sec_check_csrf("GET", NULL, NULL, "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_OK,
          "GET without CSRF header must pass");
    CHECK(k93_sec_check_csrf("HEAD", NULL, NULL, "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_OK,
          "HEAD without CSRF header must pass");

    /* Mutating methods require X-K93-CSRF: 1 */
    CHECK(k93_sec_check_csrf("POST", NULL, NULL, "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_ERR_MISSING_HEADER,
          "POST without CSRF header must fail");
    CHECK(k93_sec_check_csrf("PUT", "0", NULL, "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_ERR_MISSING_HEADER,
          "PUT with bad CSRF value must fail");
    CHECK(k93_sec_check_csrf("PATCH", "", NULL, "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_ERR_MISSING_HEADER,
          "PATCH without CSRF value must fail");
    CHECK(k93_sec_check_csrf("DELETE", "1", NULL, "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_OK,
          "DELETE with X-K93-CSRF: 1 and no Origin must pass");

    /* Origin mismatch rejected even with X-K93-CSRF: 1 */
    CHECK(k93_sec_check_csrf("POST", "1", "http://evil.example.com", "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_ERR_ORIGIN_MISMATCH,
          "mismatched Origin must fail");
    CHECK(k93_sec_check_csrf("PUT", "1", "http://127.0.0.1:9999", "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_ERR_ORIGIN_MISMATCH,
          "wrong port Origin must fail");
    CHECK(k93_sec_check_csrf("POST", "1", "null", "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_ERR_ORIGIN_MISMATCH,
          "null Origin must fail");
    CHECK(k93_sec_check_csrf("POST", "1", "javascript://127.0.0.1:8080", "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_ERR_ORIGIN_MISMATCH,
          "non-http Origin scheme must fail");
    CHECK(k93_sec_check_csrf("POST", "1", "http://127.0.0.1:8080/evil", "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_ERR_ORIGIN_MISMATCH,
          "Origin with path must fail");
    CHECK(k93_sec_check_csrf("POST", "1", "http://127.0.0.1:8080", "127.0.0.1:8080", "192.168.1.42", 8080) == K93_CSRF_OK,
          "matching Origin must pass");
    CHECK(k93_sec_check_csrf("POST", "1", "http://192.168.1.42:8080", "192.168.1.42:8080", "192.168.1.42", 8080) == K93_CSRF_OK,
          "matching en0 Origin must pass");
}

static void test_pin_rate_limiter_and_tokens(void) {
    k93_rate_limiter_t rl;
    k93_rate_limiter_init(&rl);
    int retry = 0;

    for (int i = 0; i < 5; i++) {
        CHECK(k93_rate_limiter_allow(&rl, 1000.0 + i, &retry), "first 5 attempts must be allowed");
        CHECK(k93_rate_limiter_record_failure(&rl, 1000.0 + i) == (size_t)(i + 1), "failure count mismatch");
    }

    /* 6th attempt within 60s window must be blocked */
    CHECK(!k93_rate_limiter_allow(&rl, 1010.0, &retry), "6th attempt within 60s must be rate-limited");
    CHECK(retry >= 49 && retry <= 51, "retry_after_sec out of expected range");

    /* Once oldest failure ages past 60s, attempt is allowed again */
    CHECK(k93_rate_limiter_allow(&rl, 1061.0, &retry), "attempt after 60s window expiry must be allowed");

    /* Reset clears all failures */
    k93_rate_limiter_reset(&rl);
    CHECK(k93_rate_limiter_allow(&rl, 1010.0, &retry), "reset must clear rate limiter");

    /* Token hex formatting & constant-time compare */
    const uint8_t raw[16] = {
        0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef,
        0xfe, 0xdc, 0xba, 0x98, 0x76, 0x54, 0x32, 0x10
    };
    char hex[33];
    k93_sec_format_token_hex(raw, hex);
    CHECK(strcmp(hex, "0123456789abcdeffedcba9876543210") == 0, "128-bit hex token mismatch");
    CHECK(k93_sec_const_time_eq("4291", "4291"), "const_time_eq equal failed");
    CHECK(!k93_sec_const_time_eq("4291", "4292"), "const_time_eq unequal failed");
    CHECK(!k93_sec_const_time_eq("4291", "429"), "const_time_eq length mismatch failed");
}

static void test_obsidian_readwise_and_drawings_exports(void) {
    char iso[16] = {0};
    CHECK(k93_export_format_iso_date(1735000000.0, iso) == 10, "ISO date len must be 10");
    CHECK(strcmp(iso, "2024-12-24") == 0, "ISO date value mismatch");

    char fname[128] = {0};
    CHECK(k93_export_obsidian_filename("A Book: Part 1 / Draft", fname, sizeof(fname)) > 3,
          "obsidian filename failed");
    CHECK(strstr(fname, ".md") != NULL && strchr(fname, '/') == NULL && strchr(fname, ':') == NULL,
          "obsidian filename must be sanitized .md");

    /* Path traversal attempts in book title must never produce path separators or '..' */
    char trav_fname[128] = {0};
    CHECK(k93_export_obsidian_filename("../../etc/passwd", trav_fname, sizeof(trav_fname)) > 3,
          "traversal obsidian filename sanitization failed");
    CHECK(strchr(trav_fname, '/') == NULL && strchr(trav_fname, '\\') == NULL &&
          strstr(trav_fname, "..") == NULL,
          "obsidian filename must strip traversal sequences");

    k93_export_entry_t entries[2];
    memset(entries, 0, sizeof(entries));

    entries[0].book_title = "Design: A Field Guide";
    entries[0].book_author = "Ada, Lovelace";
    entries[0].book_format = "EPUB";
    entries[0].quote = "Clarity beats \"ornament\", always.";
    entries[0].note = "Key principle: line 1\nline 2";
    entries[0].location = "Page 42";
    entries[0].color = "#F5E18C";
    entries[0].url = "";
    entries[0].created_at = 1735000000.0;
    entries[0].is_audio_note = false;

    entries[1].book_title = "Design: A Field Guide";
    entries[1].book_author = "Ada, Lovelace";
    entries[1].book_format = "M4B";
    entries[1].quote = "Chapter 3";
    entries[1].note = "Timestamp audio reflection";
    entries[1].location = "00:12:25";
    entries[1].color = "Audio";
    entries[1].url = "";
    entries[1].created_at = 1735086400.0;
    entries[1].is_audio_note = true;

    size_t md_len = 0;
    char *md = k93_export_format_obsidian_md("Design: A Field Guide",
                                             "Ada, Lovelace",
                                             "EPUB",
                                             1735086400.0,
                                             entries,
                                             2,
                                             &md_len);
    CHECK(md != NULL && md_len > 50, "obsidian md generation failed");
    /* YAML frontmatter strictly on line 1 */
    CHECK(strncmp(md, "---\n", 4) == 0, "YAML frontmatter must start strictly on line 1");
    const char *fm_end = strstr(md + 4, "\n---\n");
    CHECK(fm_end != NULL, "YAML frontmatter closing --- missing");
    /* Space-indented YAML, zero tabs in frontmatter, zero '#' in tags */
    for (const char *p = md + 4; p < fm_end; p++) {
        CHECK(*p != '\t', "YAML frontmatter must use spaces, never tabs");
    }
    const char *tags_pos = strstr(md, "tags:\n");
    CHECK(tags_pos != NULL && tags_pos < fm_end, "YAML tags: block missing");
    for (const char *p = tags_pos; p < fm_end; p++) {
        CHECK(*p != '#', "YAML tags: must NOT contain '#' prefix");
    }
    /* Title containing colon must be quoted in YAML */
    CHECK(strstr(md, "title: \"Design: A Field Guide\"") != NULL, "YAML colon title must be quoted");
    CHECK(strstr(md, "2024-12-24") != NULL, "ISO YYYY-MM-DD date missing in Obsidian md");
    CHECK(strstr(md, "> Clarity beats") != NULL, "quote blockquote missing");
    CHECK(strstr(md, "- Location: Page 42") != NULL, "Location line missing");
    CHECK(strstr(md, "- Location: 00:12:25") != NULL, "Audio timestamp Location missing");
    CHECK(strstr(md, "- Color: #F5E18C") != NULL, "Color line missing");
    CHECK(strstr(md, "- Note:") != NULL, "Note line missing");
    free(md);

    size_t csv_len = 0;
    char *csv = k93_export_format_readwise_csv(entries, 2, &csv_len);
    CHECK(csv != NULL && csv_len > 50, "readwise csv generation failed");
    CHECK(strncmp(csv, "Highlight,Title,Author,URL,Note,Location,Date\r\n", 47) == 0,
          "Readwise CSV exact RFC 4180 header mismatch");
    /* Quotes inside highlight must be RFC 4180 doubled */
    CHECK(strstr(csv, "\"Clarity beats \"\"ornament\"\", always.\"") != NULL,
          "RFC 4180 doubled-quote escaping failed");
    CHECK(strstr(csv, "\"Ada, Lovelace\"") != NULL, "RFC 4180 comma quoting failed");
    CHECK(strstr(csv, "00:12:25,2024-12-25\r\n") != NULL, "Readwise CSV audio row / ISO date mismatch");
    free(csv);

    /* v1.0.0 Vector Ink page_drawings JSON & study backup export */
    const uint8_t sample_blob[20] = {
        'K', '9', '3', 'I', 'N', 'K', '0', '1',
        2, 0, 0, 0,
        0x00, 0x20, 0x00, 0x40,
        0x00, 0x80, 0x00, 0xA0
    };
    char b64[64] = {0};
    size_t b64_len = k93_export_base64_encode(sample_blob, sizeof(sample_blob), b64, sizeof(b64));
    CHECK(b64_len > 16, "base64 encode failed");
    uint8_t dec_blob[32] = {0};
    size_t dec_len = 0;
    CHECK(k93_export_base64_decode(b64, b64_len, dec_blob, sizeof(dec_blob), &dec_len), "base64 decode failed");
    CHECK(dec_len == sizeof(sample_blob) && memcmp(dec_blob, sample_blob, sizeof(sample_blob)) == 0,
          "base64 round-trip mismatch");

    k93_export_drawing_t drw;
    memset(&drw, 0, sizeof(drw));
    drw.id = 77;
    drw.book_id = 12;
    drw.book_title = "Linear Algebra \"Notes\"";
    drw.book_file_name = "linalg.pdf";
    drw.page_index = 4;
    drw.tool = 1;
    drw.color_argb = 0xFF2463A6u;
    drw.width_norm = 0.005;
    drw.bbox_min_x = 0.125;
    drw.bbox_min_y = 0.25;
    drw.bbox_max_x = 0.5;
    drw.bbox_max_y = 0.625;
    drw.points_blob = sample_blob;
    drw.points_blob_len = sizeof(sample_blob);
    drw.created_at = 1735000000.0;
    drw.updated_at = 1735086400.0;

    size_t dj_len = 0;
    char *dj = k93_export_format_drawings_json(&drw, 1, 1735086400.0, &dj_len);
    CHECK(dj != NULL && dj_len > 60, "drawings JSON export failed");
    CHECK(strstr(dj, "\"schemaVersion\":7") != NULL, "drawings JSON missing schemaVersion 7");
    CHECK(strstr(dj, "\"page_drawings\":[") != NULL, "drawings JSON missing page_drawings array");
    CHECK(strstr(dj, b64) != NULL, "drawings JSON missing base64 points_blob");
    CHECK(strstr(dj, "Linear Algebra \\\"Notes\\\"") != NULL, "drawings JSON failed to escape quotes");
    free(dj);

    size_t sb_len = 0;
    char *sb = k93_export_format_study_backup_json(1735086400.0, entries, 2, &drw, 1, &sb_len);
    CHECK(sb != NULL && sb_len > 100, "study backup JSON export failed");
    CHECK(strstr(sb, "\"count\":2") != NULL, "study backup JSON missing entry count");
    CHECK(strstr(sb, "\"drawingCount\":1") != NULL, "study backup JSON missing drawingCount");
    CHECK(strstr(sb, "\"items\":[") != NULL && strstr(sb, "\"page_drawings\":[") != NULL,
          "study backup JSON missing items or page_drawings");
    free(sb);

    /* Non-finite / extreme float & NULL blob_len consistency regressions */
    {
        double nan_val = strtod("nan", NULL);
        k93_export_drawing_t edge_drw = drw;
        edge_drw.width_norm = nan_val;
        edge_drw.bbox_max_x = 1e300;
        edge_drw.created_at = 1e300;
        edge_drw.points_blob = NULL;
        edge_drw.points_blob_len = 1234;
        size_t ej_len = 0;
        char *ej = k93_export_format_drawings_json(&edge_drw, 1, 1e300, &ej_len);
        CHECK(ej != NULL && ej_len > 40, "edge drawings JSON export failed");
        CHECK(strstr(ej, "nan") == NULL && strstr(ej, "NaN") == NULL && strstr(ej, "inf") == NULL,
              "drawings JSON must never emit NaN/Inf");
        CHECK(strstr(ej, "\"points_blob_len\":0") != NULL,
              "NULL points_blob must emit points_blob_len:0");
        free(ej);

        char iso_nan[16] = {0};
        k93_export_format_iso_date(nan_val, iso_nan);
        CHECK(iso_nan[0] == '\0', "NaN ISO date must return empty string");
        k93_export_format_iso_date(1e30, iso_nan);
        CHECK(iso_nan[0] == '\0', "out-of-range ISO date must return empty string");
    }
}

int main(void) {
    test_host_allowlist();
    test_csrf_and_origin();
    test_pin_rate_limiter_and_tokens();
    test_obsidian_readwise_and_drawings_exports();
    printf("PASS: test_center_security_exports (Host allowlist + CSRF/Origin smuggling + 5/60s PIN rate-limiter + 128-bit token + Obsidian YAML + RFC 4180 Readwise CSV + v7 Vector Ink JSON exports)\n");
    return 0;
}

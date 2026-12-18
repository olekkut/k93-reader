#ifndef K93_MULTIPART_PARSER_H
#define K93_MULTIPART_PARSER_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#define K93_MULTIPART_MAX_BOUNDARY   256
#define K93_MULTIPART_MAX_FILENAME   256
#define K93_MULTIPART_MAX_PATH       1024
#define K93_MULTIPART_CHUNK_SIZE     65536

typedef enum {
    K93_MP_OK = 0,
    K93_MP_DONE = 1,
    K93_MP_ERR_INVALID_ARG = -1,
    K93_MP_ERR_ALLOC = -2,
    K93_MP_ERR_HEADER_TOO_LARGE = -3,
    K93_MP_ERR_MALFORMED = -4,
    K93_MP_ERR_IO = -5,
    K93_MP_ERR_BAD_FILENAME = -6
} k93_mp_status_t;

typedef struct k93_multipart_parser k93_multipart_parser_t;

/* Optional streaming callbacks for custom handling / unit testing.
 * Return 0 to continue, non-zero to abort with K93_MP_ERR_IO. */
typedef int (*k93_mp_file_begin_cb)(const char *field_name,
                                    const char *sanitized_filename,
                                    const char *content_type,
                                    void *user_data);
typedef int (*k93_mp_file_data_cb)(const uint8_t *data,
                                   size_t len,
                                   void *user_data);
typedef int (*k93_mp_file_end_cb)(const char *sanitized_filename,
                                  const char *saved_path,
                                  uint64_t total_bytes,
                                  void *user_data);

typedef struct {
    k93_mp_file_begin_cb on_file_begin;
    k93_mp_file_data_cb  on_file_data;
    k93_mp_file_end_cb   on_file_end;
    void                *user_data;
} k93_mp_callbacks_t;

/*
 * Reader file-streaming multipart parser functions use the `k93r_multipart_*` prefix
 * on the 3 symbols whose names overlap with K93ApplianceKit's buffer-only K93HTTPParser.h.
 */
/* Extract boundary parameter from a Content-Type header value
 * (e.g. "multipart/form-data; boundary=----WebKitFormBoundaryXYZ").
 * Returns 0 on success, negative on error. */
int k93r_multipart_extract_boundary(const char *content_type,
                                    char *out_boundary,
                                    size_t out_size);

/* Sanitize a user-supplied filename to prevent path traversal and invalid
 * filesystem characters while preserving valid UTF-8 characters.
 * Returns 0 on success, negative on error. */
int k93_multipart_sanitize_filename(const char *raw_name,
                                    char *out_name,
                                    size_t out_size);

/* Create a streaming multipart parser.
 * If dest_dir is non-NULL, uploaded file parts are streamed directly to disk
 * inside dest_dir in <= 64 KB chunks using a temporary file renamed atomically
 * on clean completion.
 * If callbacks is non-NULL, callbacks are also invoked (can be used with
 * dest_dir == NULL for pure callback streaming). */
k93_multipart_parser_t *k93_multipart_create(const char *boundary,
                                             const char *dest_dir,
                                             const k93_mp_callbacks_t *callbacks);

/* Feed an arbitrary chunk of request body bytes into the parser.
 * Returns K93_MP_OK (need more data), K93_MP_DONE (final boundary reached),
 * or a negative k93_mp_status_t error code. */
k93_mp_status_t k93r_multipart_feed(k93_multipart_parser_t *parser,
                                    const uint8_t *data,
                                    size_t len);

/* Finalize parsing after EOF on input stream.
 * Returns K93_MP_DONE if the closing boundary was seen cleanly, or
 * K93_MP_ERR_MALFORMED if truncated (and removes any incomplete temp file). */
k93_mp_status_t k93r_multipart_finish(k93_multipart_parser_t *parser);

/* Query summary of the most recently completed uploaded file. */
size_t k93_multipart_files_completed(const k93_multipart_parser_t *parser);
const char *k93_multipart_last_filename(const k93_multipart_parser_t *parser);
const char *k93_multipart_last_saved_path(const k93_multipart_parser_t *parser);
uint64_t k93_multipart_last_file_bytes(const k93_multipart_parser_t *parser);

/* Destroy parser, closing and unlinking any incomplete temporary file. */
void k93_multipart_destroy(k93_multipart_parser_t *parser);

#ifdef __cplusplus
}
#endif

#endif /* K93_MULTIPART_PARSER_H */

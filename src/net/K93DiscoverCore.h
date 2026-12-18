#ifndef K93_DISCOVER_CORE_H
#define K93_DISCOVER_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * K93DiscoverCore - Pure C99 Multi-Source Catalog, OpenSearch & Magic-Byte Engine
 *
 * Zero Apple/UIKit/Foundation dependencies; compiles cleanly under
 * `-std=c99 -Wall -Wextra -Werror` on Linux x86_64 and ARMv7 iOS.
 *
 * Supported catalog formats:
 *   1. OPDS 1.2 / Atom XML (Standard Ebooks, Gutenberg OPDS, ManyBooks,
 *      Wolne Lektury, Kiwix, Calibre, COPS, Kavita, Komga, local KOReader OPDS)
 *   2. OPDS 2.0 JSON (Open Library OPDS 2.0, Readium WebPub feeds)
 *   3. Gutendex JSON (Project Gutenberg API)
 *   4. Internet Archive Search JSON (advancedsearch.php + metadata files)
 *   5. LibriVox Audiobooks JSON (audiobooks API + Archive cover extraction)
 *   6. OpenStax Textbooks JSON (Wagtail CMS v2 pages API)
 *   7. Wikisource OpenSearch JSON (multi-language + ws-export EPUB URLs)
 */

typedef enum {
    K93_DISCOVER_FMT_AUTO            = 0,
    K93_DISCOVER_FMT_OPDS1_XML       = 1,
    K93_DISCOVER_FMT_OPDS2_JSON      = 2,
    K93_DISCOVER_FMT_GUTENDEX_JSON   = 3,
    K93_DISCOVER_FMT_ARCHIVE_JSON    = 4,
    K93_DISCOVER_FMT_LIBRIVOX_JSON   = 5,
    K93_DISCOVER_FMT_OPENSTAX_JSON   = 6,
    K93_DISCOVER_FMT_WIKISOURCE_JSON = 7
} K93DiscoverSourceFormat;

typedef enum {
    K93_DL_VALID               = 0,
    K93_DL_ERR_EMPTY           = -1,
    K93_DL_ERR_TOO_SMALL       = -2,
    K93_DL_ERR_HTML_ERROR_PAGE = -3,
    K93_DL_ERR_XML_ERROR_PAGE  = -4,
    K93_DL_ERR_MAGIC_MISMATCH  = -5
} K93DiscoverDownloadStatus;

typedef struct {
    char *href;
    char *rel;
    char *mime_type;
    char *format;     /* Uppercase short badge: EPUB, PDF, MP3, M4B, DJVU, CBZ, FB2, MOBI, ZIP */
    char *title;
    int is_acquisition;
    int is_navigation;
} K93DiscoverLink;

typedef struct {
    char *title;
    char *author;
    char *summary;
    char *cover_url;
    char *download_url;
    char *format;          /* Primary uppercase format badge or "" for navigation */
    char *language;
    char *duration;        /* Optional audiobook total time string (e.g. "12:34:56") */
    char *identifier;      /* Optional upstream item identifier */
    char *navigation_url;  /* Target feed URL when is_navigation != 0 */
    int is_navigation;     /* 1 = catalog section / folder, 0 = downloadable publication */
    K93DiscoverLink *links;
    size_t link_count;
    size_t link_cap;
} K93DiscoverEntry;

typedef struct {
    char *title;
    char *base_url;
    char *next_page_url;
    char *search_template_url;
    K93DiscoverSourceFormat detected_format;
    K93DiscoverEntry *entries;
    size_t entry_count;
    size_t entry_cap;
    int total_results;     /* -1 when unknown */
} K93DiscoverFeed;

/* Initialize and release a K93DiscoverFeed (safe on zeroed structs). */
void k93_discover_feed_init(K93DiscoverFeed *feed);
void k93_discover_feed_free(K93DiscoverFeed *feed);

/* Auto-detect feed format from payload content and optional base URL. */
K93DiscoverSourceFormat k93_discover_detect_format(const char *data,
                                                   size_t len,
                                                   const char *base_url);

/* Unified parser entrypoint. Pass K93_DISCOVER_FMT_AUTO to auto-detect.
 * Returns 0 on success, negative error code on invalid input or parse error. */
int k93_discover_parse_feed(const char *data,
                            size_t len,
                            const char *base_url,
                            K93DiscoverSourceFormat format_hint,
                            K93DiscoverFeed *out_feed);

/* Direct per-format parsers (return 0 on success, negative on error). */
int k93_discover_parse_opds1_xml(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed);
int k93_discover_parse_opds2_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed);
int k93_discover_parse_gutendex_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed);
int k93_discover_parse_archive_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed);
int k93_discover_parse_librivox_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed);
int k93_discover_parse_openstax_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed);
int k93_discover_parse_wikisource_json(const char *data, size_t len, const char *base_url, K93DiscoverFeed *out_feed);

/* Parse an OpenSearch description XML document and extract the best <Url template="..."/>.
 * Prefers Atom/OPDS templates over HTML templates. Returns 0 on success, -1 if not found. */
int k93_discover_parse_opensearch_xml(const char *xml,
                                      size_t len,
                                      const char *base_url,
                                      char *out_template,
                                      size_t out_cap);

/* Parse Internet Archive /metadata/{id}/files JSON to pick the best direct EPUB/PDF/DjVu/MP3/M4B file URL.
 * Returns 0 on success, -1 if no supported file found. */
int k93_discover_parse_archive_files_json(const char *json,
                                          size_t len,
                                          const char *identifier,
                                          char *out_url,
                                          size_t out_url_cap,
                                          char *out_format,
                                          size_t out_fmt_cap);

/* Parse a LibriVox/podcast RSS XML feed and extract the first audio <enclosure url="..."/>.
 * Returns 0 on success, -1 if none found. */
int k93_discover_parse_rss_first_audio(const char *xml,
                                       size_t len,
                                       char *out_url,
                                       size_t out_cap);

/* URL helpers: RFC 3986 relative resolution, percent-encoding, and search template expansion.
 * Supports {searchTerms}, {q}, and RFC 6570 OPDS 2.0 templates like {?query,language,...}.
 * Return 0 on success, -1 on buffer overflow or invalid arguments. */
int k93_discover_resolve_url(const char *base_url,
                             const char *href,
                             char *out_url,
                             size_t out_cap);
int k93_discover_url_encode(const char *src, char *dst, size_t dst_cap);
int k93_discover_expand_search_url(const char *template_url,
                                   const char *query,
                                   char *out_url,
                                   size_t out_cap);

/*
 * Magic-Byte Payload Validator:
 * Inspects the leading bytes (typically first 16..512 bytes) of a downloaded file
 * against the expected format extension (e.g. "epub", "pdf", "cbz", "zip", "djvu",
 * "mp3", "m4b", "fb2", "rtf", "mobi", "docx").
 * Explicitly detects HTML (<!DOCTYPE, <html, ...) and XML (<?xml, <error, ...)
 * error pages so corrupt web pages can never be saved as ebooks.
 */
K93DiscoverDownloadStatus k93_discover_validate_download_bytes(const uint8_t *bytes,
                                                               size_t len,
                                                               const char *expected_ext,
                                                               char *out_reason,
                                                               size_t reason_cap);

const char *k93_discover_download_status_string(K93DiscoverDownloadStatus status);

#ifdef __cplusplus
}
#endif

#endif /* K93_DISCOVER_CORE_H */

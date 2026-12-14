#ifndef K93_XML_HELPERS_H
#define K93_XML_HELPERS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Decodes HTML/XML named entities (&amp;, &lt;, &gt;, &quot;, &apos;, &nbsp;, &mdash;,
 * &ndash;, &hellip;, typographic quotes, common Latin/Polish entities) as well as
 * decimal (&#123;) and hexadecimal (&#x1F4;) numeric character references into UTF-8.
 * Returns number of bytes written (excluding NUL terminator). Always NUL-terminates if dst_cap > 0.
 */
size_t k93_decode_html_entities(const char *src, size_t src_len, char *dst, size_t dst_cap);

/* Heap-allocating variant. Caller frees returned string with free(). */
char *k93_decode_html_entities_alloc(const char *src, size_t src_len, size_t *out_len);

/* Returns 1 if src[0..src_len) is valid UTF-8, 0 otherwise. */
int k93_is_valid_utf8(const uint8_t *src, size_t src_len);

/*
 * Converts Windows-1250 (Central/Eastern European, incl. Polish) bytes to UTF-8.
 * Caller frees returned string with free().
 */
char *k93_win1250_to_utf8(const uint8_t *src, size_t src_len, size_t *out_len);

/*
 * Extracts the decoded attribute value for attr_name from an XML/HTML start tag body
 * (e.g., `item id="ch1" href="text/ch1.xhtml"`). Supports single and double quotes.
 * Caller frees returned string with free(), or NULL if not found.
 */
char *k93_xml_find_attr_alloc(const char *tag_text, size_t tag_len, const char *attr_name);

/*
 * Resolves a relative href against a ZIP entry path (e.g., base="OEBPS/content.opf",
 * href="Text/ch1.xhtml#sec1" -> "OEBPS/Text/ch1.xhtml"), normalizing `..`, `.`,
 * stripping `#fragment`, and percent-decoding `%XX`.
 * Caller frees returned string with free().
 */
char *k93_resolve_zip_path(const char *base_file_path, const char *relative_href);

/* Encodes a single Unicode codepoint into UTF-8 (1..4 bytes). Returns bytes written. */
size_t k93_encode_utf8_codepoint(uint32_t cp, char out[4]);

#ifdef __cplusplus
}
#endif

#endif /* K93_XML_HELPERS_H */

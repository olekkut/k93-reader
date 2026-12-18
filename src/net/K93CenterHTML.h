#ifndef K93_CENTER_HTML_H
#define K93_CENTER_HTML_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Returns self-contained K93Reader Web Server HTML shell (served at /).
 * Combined with k93_center_js(), core dashboard assets stay <= 80 KB with
 * zero external CDNs and zero box-shadow rules. */
const char *k93_center_full_html(size_t *out_len);

/* Returns modular K93Reader Web Server dashboard JavaScript (served at /k93center.js). */
const char *k93_center_js(size_t *out_len);

/* Returns on-demand Browser Reader JavaScript (served at /k93reader.js) supporting
 * reflowable books, PDF/DjVu with Vector Ink Sketch Pad, CBZ comics, and audiobooks. */
const char *k93_center_reader_js(size_t *out_len);

/* Returns stripped minimal Simple Upload HTML (drag-and-drop upload and file list only). */
const char *k93_center_simple_html(size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* K93_CENTER_HTML_H */

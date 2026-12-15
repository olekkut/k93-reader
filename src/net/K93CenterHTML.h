#ifndef K93_CENTER_HTML_H
#define K93_CENTER_HTML_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Returns self-contained K93Reader Control Center HTML shell (served at /).
 * Combined with k93_center_js() and k93_center_simple_html(), total assets stay
 * well under 80 KB with zero external CDNs. */
const char *k93_center_full_html(size_t *out_len);

/* Returns modular K93Reader Control Center client JavaScript (served at /k93center.js). */
const char *k93_center_js(size_t *out_len);

/* Returns stripped minimal Simple Upload HTML (drag-and-drop upload and file list only). */
const char *k93_center_simple_html(size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* K93_CENTER_HTML_H */

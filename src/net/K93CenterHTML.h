#ifndef K93_CENTER_HTML_H
#define K93_CENTER_HTML_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Returns self-contained K93Reader Control Center HTML (< 40 KB, zero external CDNs).
 * Supports Full Control (with optional 4-digit PIN gate) and Read-Only modes. */
const char *k93_center_full_html(size_t *out_len);

/* Returns stripped minimal Simple Upload HTML (drag-and-drop upload and file list only). */
const char *k93_center_simple_html(size_t *out_len);

#ifdef __cplusplus
}
#endif

#endif /* K93_CENTER_HTML_H */

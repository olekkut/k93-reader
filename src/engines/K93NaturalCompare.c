#include "K93NaturalCompare.h"

#include <ctype.h>
#include <stddef.h>
#include <string.h>

static int k93_is_ascii_digit(unsigned char c) {
    return (c >= '0' && c <= '9');
}

static unsigned char k93_ascii_lower(unsigned char c) {
    return (c >= 'A' && c <= 'Z') ? (unsigned char)(c - 'A' + 'a') : c;
}

static int k93_natural_compare_impl(const char *a, const char *b, int case_insensitive) {
    if (a == b) {
        return 0;
    }
    if (a == NULL) {
        return -1;
    }
    if (b == NULL) {
        return 1;
    }

    const unsigned char *pa = (const unsigned char *)a;
    const unsigned char *pb = (const unsigned char *)b;
    int tie_break = 0;

    while (*pa != '\0' && *pb != '\0') {
        if (k93_is_ascii_digit(*pa) && k93_is_ascii_digit(*pb)) {
            const unsigned char *za_start = pa;
            const unsigned char *zb_start = pb;

            while (*pa == '0') {
                pa++;
            }
            while (*pb == '0') {
                pb++;
            }

            size_t lead_a = (size_t)(pa - za_start);
            size_t lead_b = (size_t)(pb - zb_start);

            const unsigned char *sa = pa;
            const unsigned char *sb = pb;
            while (k93_is_ascii_digit(*pa)) {
                pa++;
            }
            while (k93_is_ascii_digit(*pb)) {
                pb++;
            }

            size_t len_a = (size_t)(pa - sa);
            size_t len_b = (size_t)(pb - sb);

            if (len_a != len_b) {
                return (len_a < len_b) ? -1 : 1;
            }
            if (len_a > 0) {
                int cmp = memcmp(sa, sb, len_a);
                if (cmp != 0) {
                    return (cmp < 0) ? -1 : 1;
                }
            }
            if (tie_break == 0 && lead_a != lead_b) {
                tie_break = (lead_a < lead_b) ? -1 : 1;
            }
        } else {
            unsigned char ca = case_insensitive ? k93_ascii_lower(*pa) : *pa;
            unsigned char cb = case_insensitive ? k93_ascii_lower(*pb) : *pb;
            if (ca != cb) {
                return (ca < cb) ? -1 : 1;
            }
            if (tie_break == 0 && *pa != *pb) {
                tie_break = (*pa < *pb) ? -1 : 1;
            }
            pa++;
            pb++;
        }
    }

    if (*pa != '\0') {
        return 1;
    }
    if (*pb != '\0') {
        return -1;
    }
    return tie_break;
}

int k93_natural_compare(const char *a, const char *b) {
    return k93_natural_compare_impl(a, b, 0);
}

int k93_natural_compare_ci(const char *a, const char *b) {
    return k93_natural_compare_impl(a, b, 1);
}

static int k93_strcasecmp_ascii(const char *a, const char *b) {
    while (*a && *b) {
        unsigned char ca = k93_ascii_lower((unsigned char)*a);
        unsigned char cb = k93_ascii_lower((unsigned char)*b);
        if (ca != cb) {
            return (int)ca - (int)cb;
        }
        a++;
        b++;
    }
    return (int)k93_ascii_lower((unsigned char)*a) - (int)k93_ascii_lower((unsigned char)*b);
}

int k93_is_cbz_image_filename(const char *filename) {
    if (filename == NULL || filename[0] == '\0') {
        return 0;
    }

    size_t len = strlen(filename);
    if (filename[len - 1] == '/' || filename[len - 1] == '\\') {
        return 0;
    }

    /* Skip macOS Finder metadata entries */
    if (strncmp(filename, "__MACOSX/", 9) == 0 || strstr(filename, "/__MACOSX/") != NULL) {
        return 0;
    }

    /* Locate basename */
    const char *base = filename;
    for (const char *p = filename; *p != '\0'; p++) {
        if (*p == '/' || *p == '\\') {
            base = p + 1;
        }
    }

    /* Skip dotfiles like ._page1.jpg or .DS_Store */
    if (base[0] == '.' || base[0] == '\0') {
        return 0;
    }

    const char *dot = strrchr(base, '.');
    if (dot == NULL || dot[1] == '\0') {
        return 0;
    }

    const char *ext = dot + 1;
    if (k93_strcasecmp_ascii(ext, "jpg") == 0 ||
        k93_strcasecmp_ascii(ext, "jpeg") == 0 ||
        k93_strcasecmp_ascii(ext, "png") == 0 ||
        k93_strcasecmp_ascii(ext, "gif") == 0 ||
        k93_strcasecmp_ascii(ext, "bmp") == 0 ||
        k93_strcasecmp_ascii(ext, "webp") == 0) {
        return 1;
    }

    return 0;
}

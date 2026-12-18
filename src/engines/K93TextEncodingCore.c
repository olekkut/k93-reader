#include "K93TextEncodingCore.h"
#include "K93XMLHelpers.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>

/* ============================================================================
 * Codepage 0x80..0xFF -> Unicode BMP Mapping Tables (verified against Python)
 * ============================================================================ */

static const uint16_t k93_tbl_cp1250[128] = {
    0x20AC, 0xFFFD, 0x201A, 0xFFFD, 0x201E, 0x2026, 0x2020, 0x2021,
    0xFFFD, 0x2030, 0x0160, 0x2039, 0x015A, 0x0164, 0x017D, 0x0179,
    0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0xFFFD, 0x2122, 0x0161, 0x203A, 0x015B, 0x0165, 0x017E, 0x017A,
    0x00A0, 0x02C7, 0x02D8, 0x0141, 0x00A4, 0x0104, 0x00A6, 0x00A7,
    0x00A8, 0x00A9, 0x015E, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x017B,
    0x00B0, 0x00B1, 0x02DB, 0x0142, 0x00B4, 0x00B5, 0x00B6, 0x00B7,
    0x00B8, 0x0105, 0x015F, 0x00BB, 0x013D, 0x02DD, 0x013E, 0x017C,
    0x0154, 0x00C1, 0x00C2, 0x0102, 0x00C4, 0x0139, 0x0106, 0x00C7,
    0x010C, 0x00C9, 0x0118, 0x00CB, 0x011A, 0x00CD, 0x00CE, 0x010E,
    0x0110, 0x0143, 0x0147, 0x00D3, 0x00D4, 0x0150, 0x00D6, 0x00D7,
    0x0158, 0x016E, 0x00DA, 0x0170, 0x00DC, 0x00DD, 0x0162, 0x00DF,
    0x0155, 0x00E1, 0x00E2, 0x0103, 0x00E4, 0x013A, 0x0107, 0x00E7,
    0x010D, 0x00E9, 0x0119, 0x00EB, 0x011B, 0x00ED, 0x00EE, 0x010F,
    0x0111, 0x0144, 0x0148, 0x00F3, 0x00F4, 0x0151, 0x00F6, 0x00F7,
    0x0159, 0x016F, 0x00FA, 0x0171, 0x00FC, 0x00FD, 0x0163, 0x02D9
};

static const uint16_t k93_tbl_cp1251[128] = {
    0x0402, 0x0403, 0x201A, 0x0453, 0x201E, 0x2026, 0x2020, 0x2021,
    0x20AC, 0x2030, 0x0409, 0x2039, 0x040A, 0x040C, 0x040B, 0x040F,
    0x0452, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0xFFFD, 0x2122, 0x0459, 0x203A, 0x045A, 0x045C, 0x045B, 0x045F,
    0x00A0, 0x040E, 0x045E, 0x0408, 0x00A4, 0x0490, 0x00A6, 0x00A7,
    0x0401, 0x00A9, 0x0404, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x0407,
    0x00B0, 0x00B1, 0x0406, 0x0456, 0x0491, 0x00B5, 0x00B6, 0x00B7,
    0x0451, 0x2116, 0x0454, 0x00BB, 0x0458, 0x0405, 0x0455, 0x0457,
    0x0410, 0x0411, 0x0412, 0x0413, 0x0414, 0x0415, 0x0416, 0x0417,
    0x0418, 0x0419, 0x041A, 0x041B, 0x041C, 0x041D, 0x041E, 0x041F,
    0x0420, 0x0421, 0x0422, 0x0423, 0x0424, 0x0425, 0x0426, 0x0427,
    0x0428, 0x0429, 0x042A, 0x042B, 0x042C, 0x042D, 0x042E, 0x042F,
    0x0430, 0x0431, 0x0432, 0x0433, 0x0434, 0x0435, 0x0436, 0x0437,
    0x0438, 0x0439, 0x043A, 0x043B, 0x043C, 0x043D, 0x043E, 0x043F,
    0x0440, 0x0441, 0x0442, 0x0443, 0x0444, 0x0445, 0x0446, 0x0447,
    0x0448, 0x0449, 0x044A, 0x044B, 0x044C, 0x044D, 0x044E, 0x044F
};

static const uint16_t k93_tbl_cp1252[128] = {
    0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
    0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
    0x00A0, 0x00A1, 0x00A2, 0x00A3, 0x00A4, 0x00A5, 0x00A6, 0x00A7,
    0x00A8, 0x00A9, 0x00AA, 0x00AB, 0x00AC, 0x00AD, 0x00AE, 0x00AF,
    0x00B0, 0x00B1, 0x00B2, 0x00B3, 0x00B4, 0x00B5, 0x00B6, 0x00B7,
    0x00B8, 0x00B9, 0x00BA, 0x00BB, 0x00BC, 0x00BD, 0x00BE, 0x00BF,
    0x00C0, 0x00C1, 0x00C2, 0x00C3, 0x00C4, 0x00C5, 0x00C6, 0x00C7,
    0x00C8, 0x00C9, 0x00CA, 0x00CB, 0x00CC, 0x00CD, 0x00CE, 0x00CF,
    0x00D0, 0x00D1, 0x00D2, 0x00D3, 0x00D4, 0x00D5, 0x00D6, 0x00D7,
    0x00D8, 0x00D9, 0x00DA, 0x00DB, 0x00DC, 0x00DD, 0x00DE, 0x00DF,
    0x00E0, 0x00E1, 0x00E2, 0x00E3, 0x00E4, 0x00E5, 0x00E6, 0x00E7,
    0x00E8, 0x00E9, 0x00EA, 0x00EB, 0x00EC, 0x00ED, 0x00EE, 0x00EF,
    0x00F0, 0x00F1, 0x00F2, 0x00F3, 0x00F4, 0x00F5, 0x00F6, 0x00F7,
    0x00F8, 0x00F9, 0x00FA, 0x00FB, 0x00FC, 0x00FD, 0x00FE, 0x00FF
};

static const uint16_t k93_tbl_koi8r[128] = {
    0x2500, 0x2502, 0x250C, 0x2510, 0x2514, 0x2518, 0x251C, 0x2524,
    0x252C, 0x2534, 0x253C, 0x2580, 0x2584, 0x2588, 0x258C, 0x2590,
    0x2591, 0x2592, 0x2593, 0x2320, 0x25A0, 0x2219, 0x221A, 0x2248,
    0x2264, 0x2265, 0x00A0, 0x2321, 0x00B0, 0x00B2, 0x00B7, 0x00F7,
    0x2550, 0x2551, 0x2552, 0x0451, 0x2553, 0x2554, 0x2555, 0x2556,
    0x2557, 0x2558, 0x2559, 0x255A, 0x255B, 0x255C, 0x255D, 0x255E,
    0x255F, 0x2560, 0x2561, 0x0401, 0x2562, 0x2563, 0x2564, 0x2565,
    0x2566, 0x2567, 0x2568, 0x2569, 0x256A, 0x256B, 0x256C, 0x00A9,
    0x044E, 0x0430, 0x0431, 0x0446, 0x0434, 0x0435, 0x0444, 0x0433,
    0x0445, 0x0438, 0x0439, 0x043A, 0x043B, 0x043C, 0x043D, 0x043E,
    0x043F, 0x044F, 0x0440, 0x0441, 0x0442, 0x0443, 0x0436, 0x0432,
    0x044C, 0x044B, 0x0437, 0x0448, 0x044D, 0x0449, 0x0447, 0x044A,
    0x042E, 0x0410, 0x0411, 0x0426, 0x0414, 0x0415, 0x0424, 0x0413,
    0x0425, 0x0418, 0x0419, 0x041A, 0x041B, 0x041C, 0x041D, 0x041E,
    0x041F, 0x042F, 0x0420, 0x0421, 0x0422, 0x0423, 0x0416, 0x0412,
    0x042C, 0x042B, 0x0417, 0x0428, 0x042D, 0x0429, 0x0427, 0x042A
};

static const uint16_t k93_tbl_iso8859_2[128] = {
    0x0080, 0x0081, 0x0082, 0x0083, 0x0084, 0x0085, 0x0086, 0x0087,
    0x0088, 0x0089, 0x008A, 0x008B, 0x008C, 0x008D, 0x008E, 0x008F,
    0x0090, 0x0091, 0x0092, 0x0093, 0x0094, 0x0095, 0x0096, 0x0097,
    0x0098, 0x0099, 0x009A, 0x009B, 0x009C, 0x009D, 0x009E, 0x009F,
    0x00A0, 0x0104, 0x02D8, 0x0141, 0x00A4, 0x013D, 0x015A, 0x00A7,
    0x00A8, 0x0160, 0x015E, 0x0164, 0x0179, 0x00AD, 0x017D, 0x017B,
    0x00B0, 0x0105, 0x02DB, 0x0142, 0x00B4, 0x013E, 0x015B, 0x02C7,
    0x00B8, 0x0161, 0x015F, 0x0165, 0x017A, 0x02DD, 0x017E, 0x017C,
    0x0154, 0x00C1, 0x00C2, 0x0102, 0x00C4, 0x0139, 0x0106, 0x00C7,
    0x010C, 0x00C9, 0x0118, 0x00CB, 0x011A, 0x00CD, 0x00CE, 0x010E,
    0x0110, 0x0143, 0x0147, 0x00D3, 0x00D4, 0x0150, 0x00D6, 0x00D7,
    0x0158, 0x016E, 0x00DA, 0x0170, 0x00DC, 0x00DD, 0x0162, 0x00DF,
    0x0155, 0x00E1, 0x00E2, 0x0103, 0x00E4, 0x013A, 0x0107, 0x00E7,
    0x010D, 0x00E9, 0x0119, 0x00EB, 0x011B, 0x00ED, 0x00EE, 0x010F,
    0x0111, 0x0144, 0x0148, 0x00F3, 0x00F4, 0x0151, 0x00F6, 0x00F7,
    0x0159, 0x016F, 0x00FA, 0x0171, 0x00FC, 0x00FD, 0x0163, 0x02D9
};

/* ============================================================================
 * Charset Name Normalization
 * ============================================================================ */

int k93_codepage_from_charset_name(const char *charset_name) {
    if (charset_name == NULL) return K93CodepageUnknown;

    /* Strip punctuation, whitespace, dashes, underscores and lowercase */
    char norm[64];
    size_t n = 0;
    for (const char *p = charset_name; *p != '\0' && n + 1 < sizeof(norm); p++) {
        unsigned char c = (unsigned char)*p;
        if (isalnum(c)) {
            norm[n++] = (char)tolower(c);
        }
    }
    norm[n] = '\0';
    if (n == 0) return K93CodepageUnknown;

    if (strcmp(norm, "utf8") == 0 || strcmp(norm, "cp65001") == 0 || strcmp(norm, "65001") == 0) {
        return K93CodepageUTF8;
    }
    if (strcmp(norm, "utf16le") == 0 || strcmp(norm, "ucs2le") == 0 || strcmp(norm, "utf16") == 0 ||
        strcmp(norm, "ucs2") == 0 || strcmp(norm, "1200") == 0) {
        return K93CodepageUTF16LE;
    }
    if (strcmp(norm, "utf16be") == 0 || strcmp(norm, "ucs2be") == 0 || strcmp(norm, "1201") == 0) {
        return K93CodepageUTF16BE;
    }
    if (strcmp(norm, "windows1251") == 0 || strcmp(norm, "win1251") == 0 ||
        strcmp(norm, "cp1251") == 0 || strcmp(norm, "xcp1251") == 0 ||
        strcmp(norm, "1251") == 0 || strcmp(norm, "ms1251") == 0) {
        return K93CodepageWindows1251;
    }
    if (strcmp(norm, "windows1250") == 0 || strcmp(norm, "win1250") == 0 ||
        strcmp(norm, "cp1250") == 0 || strcmp(norm, "xcp1250") == 0 ||
        strcmp(norm, "1250") == 0 || strcmp(norm, "ms1250") == 0) {
        return K93CodepageWindows1250;
    }
    if (strcmp(norm, "windows1252") == 0 || strcmp(norm, "win1252") == 0 ||
        strcmp(norm, "cp1252") == 0 || strcmp(norm, "xcp1252") == 0 ||
        strcmp(norm, "1252") == 0 || strcmp(norm, "ms1252") == 0 ||
        strcmp(norm, "ansi") == 0) {
        return K93CodepageWindows1252;
    }
    if (strcmp(norm, "koi8r") == 0 || strcmp(norm, "koi8") == 0 ||
        strcmp(norm, "cskoi8r") == 0 || strcmp(norm, "cp20866") == 0 ||
        strcmp(norm, "20866") == 0 || strcmp(norm, "koi8u") == 0) {
        return K93CodepageKOI8R;
    }
    if (strcmp(norm, "iso88591") == 0 || strcmp(norm, "latin1") == 0 ||
        strcmp(norm, "l1") == 0 || strcmp(norm, "28591") == 0 ||
        strcmp(norm, "cp819") == 0 || strcmp(norm, "ibm819") == 0) {
        return K93CodepageISO8859_1;
    }
    if (strcmp(norm, "iso88592") == 0 || strcmp(norm, "latin2") == 0 ||
        strcmp(norm, "l2") == 0 || strcmp(norm, "28592") == 0) {
        return K93CodepageISO8859_2;
    }
    if (strcmp(norm, "usascii") == 0 || strcmp(norm, "ascii") == 0) {
        return K93CodepageUTF8;
    }

    return K93CodepageUnknown;
}

/* ============================================================================
 * Declared Charset Scanner (XML <?xml ... encoding="..."?> & HTML <meta>)
 * ============================================================================ */

static int k93_strncasecmp_ascii(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        int ca = tolower((unsigned char)a[i]);
        int cb = tolower((unsigned char)b[i]);
        if (ca != cb) return ca - cb;
    }
    return 0;
}

static int k93_copy_token(const char *src, size_t len, char *out, size_t out_cap) {
    while (len > 0 && isspace((unsigned char)*src)) { src++; len--; }
    while (len > 0 && isspace((unsigned char)src[len - 1])) { len--; }
    if (len == 0 || out_cap < 2) return 0;
    if (len >= out_cap) len = out_cap - 1;
    memcpy(out, src, len);
    out[len] = '\0';
    return 1;
}

int k93_extract_declared_charset(const uint8_t *data, size_t len, char *out_name, size_t out_cap) {
    if (data == NULL || len == 0 || out_name == NULL || out_cap < 2) return 0;
    out_name[0] = '\0';

    size_t scan_len = (len > 4096U) ? 4096U : len;
    const char *s = (const char *)data;

    /* Skip UTF-8 BOM if present */
    size_t start = 0;
    if (scan_len >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF) {
        start = 3;
    }

    /* 1. Check XML declaration <?xml ... encoding="..." ?> */
    size_t i = start;
    while (i < scan_len && isspace((unsigned char)s[i])) i++;
    if (i + 5 <= scan_len && k93_strncasecmp_ascii(s + i, "<?xml", 5) == 0) {
        size_t pi_end = i + 5;
        while (pi_end + 1 < scan_len && !(s[pi_end] == '?' && s[pi_end + 1] == '>')) {
            pi_end++;
        }
        /* Search for encoding=... inside PI */
        for (size_t p = i + 5; p + 8 < pi_end; p++) {
            if (k93_strncasecmp_ascii(s + p, "encoding", 8) == 0 &&
                (p == i + 5 || isspace((unsigned char)s[p - 1]))) {
                size_t q = p + 8;
                while (q < pi_end && isspace((unsigned char)s[q])) q++;
                if (q < pi_end && s[q] == '=') {
                    q++;
                    while (q < pi_end && isspace((unsigned char)s[q])) q++;
                    if (q < pi_end && (s[q] == '"' || s[q] == '\'')) {
                        char quote = s[q++];
                        size_t vstart = q;
                        while (q < pi_end && s[q] != quote) q++;
                        if (q > vstart) {
                            return k93_copy_token(s + vstart, q - vstart, out_name, out_cap);
                        }
                    }
                }
            }
        }
    }

    /* 2. Scan for HTML <meta ...> tags */
    for (size_t pos = start; pos + 5 < scan_len; pos++) {
        if (s[pos] == '<' && k93_strncasecmp_ascii(s + pos, "<meta", 5) == 0 &&
            (isspace((unsigned char)s[pos + 5]) || s[pos + 5] == '/')) {
            size_t tag_start = pos + 1;
            size_t tag_end = tag_start;
            char in_quote = 0;
            while (tag_end < scan_len) {
                char c = s[tag_end];
                if (in_quote) {
                    if (c == in_quote) in_quote = 0;
                } else {
                    if (c == '"' || c == '\'') in_quote = c;
                    else if (c == '>') break;
                }
                tag_end++;
            }
            size_t tag_len = tag_end - tag_start;

            /* HTML5: <meta charset="..."> */
            char *cs = k93_xml_find_attr_alloc(s + tag_start, tag_len, "charset");
            if (cs != NULL) {
                int ok = k93_copy_token(cs, strlen(cs), out_name, out_cap);
                free(cs);
                if (ok) return 1;
            }

            /* HTML4: <meta http-equiv="Content-Type" content="text/html; charset=..."> */
            char *content = k93_xml_find_attr_alloc(s + tag_start, tag_len, "content");
            if (content != NULL) {
                size_t clen = strlen(content);
                for (size_t k = 0; k + 7 <= clen; k++) {
                    if (k93_strncasecmp_ascii(content + k, "charset", 7) == 0) {
                        size_t q = k + 7;
                        while (q < clen && isspace((unsigned char)content[q])) q++;
                        if (q < clen && content[q] == '=') {
                            q++;
                            while (q < clen && (isspace((unsigned char)content[q]) ||
                                                content[q] == '"' || content[q] == '\'')) {
                                q++;
                            }
                            size_t vstart = q;
                            while (q < clen && content[q] != ';' && content[q] != '"' &&
                                   content[q] != '\'' && !isspace((unsigned char)content[q])) {
                                q++;
                            }
                            if (q > vstart) {
                                int ok = k93_copy_token(content + vstart, q - vstart, out_name, out_cap);
                                free(content);
                                if (ok) return 1;
                                content = NULL;
                                break;
                            }
                        }
                    }
                }
                free(content);
            }
            pos = tag_end;
        }
    }

    return 0;
}

/* ============================================================================
 * Byte-Frequency & Context Heuristic (Win1251 vs KOI8-R vs Win1250 vs Win1252)
 * ============================================================================ */

static int k93_is_ascii_alpha(uint8_t b) {
    return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z');
}

/* Shared Windows-125x punctuation bytes that do not distinguish 1250/1251/1252 */
static int k93_is_shared_win_punct(uint8_t b) {
    switch (b) {
        case 0x80: case 0x82: case 0x84: case 0x85: case 0x86: case 0x87:
        case 0x89: case 0x8B: case 0x91: case 0x92: case 0x93: case 0x94:
        case 0x95: case 0x96: case 0x97: case 0x99: case 0x9B: case 0xA0:
        case 0xA4: case 0xA6: case 0xA7: case 0xA9: case 0xAB: case 0xAC:
        case 0xAD: case 0xAE: case 0xB0: case 0xB1: case 0xB5: case 0xB6:
        case 0xB7: case 0xBB:
            return 1;
        default:
            return 0;
    }
}

/* Russian lowercase letter weights (approximate frequency * 10, 0..109) */
static int k93_win1251_weight(uint8_t b) {
    switch (b) {
        case 0xEE: return 110; /* о */
        case 0xE5: return 85;  /* е */
        case 0xE0: return 80;  /* а */
        case 0xE8: return 74;  /* и */
        case 0xED: return 67;  /* н */
        case 0xF2: return 63;  /* т */
        case 0xF1: return 55;  /* с */
        case 0xF0: return 47;  /* р */
        case 0xE2: return 45;  /* в */
        case 0xEB: return 44;  /* л */
        case 0xEA: return 35;  /* к */
        case 0xEC: return 32;  /* м */
        case 0xE4: return 30;  /* д */
        case 0xEF: return 28;  /* п */
        case 0xF3: return 26;  /* у */
        case 0xFF: return 20;  /* я */
        case 0xFB: return 19;  /* ы */
        case 0xFC: return 17;  /* ь */
        case 0xE3: return 17;  /* г */
        case 0xE7: return 16;  /* з */
        case 0xE1: return 16;  /* б */
        case 0xF7: return 14;  /* ч */
        case 0xE9: return 12;  /* й */
        case 0xF5: return 10;  /* х */
        case 0xE6: return 9;   /* ж */
        case 0xF8: return 7;   /* ш */
        case 0xFE: return 6;   /* ю */
        case 0xF6: return 5;   /* ц */
        case 0xF9: return 4;   /* щ */
        case 0xFD: return 3;   /* э */
        case 0xF4: return 3;   /* ф */
        case 0xFA: return 2;   /* ъ */
        case 0xB8: return 15;  /* ё */
        case 0xA8: return 6;   /* Ё */
        case 0xB9: return 12;  /* № */
        default:
            if (b >= 0xC0 && b <= 0xDF) return 18; /* Uppercase А..Я */
            return -25;
    }
}

static int k93_koi8r_weight(uint8_t b) {
    switch (b) {
        case 0xCF: return 110; /* о */
        case 0xC5: return 85;  /* е */
        case 0xC1: return 80;  /* а */
        case 0xC9: return 74;  /* и */
        case 0xCE: return 67;  /* н */
        case 0xD4: return 63;  /* т */
        case 0xD3: return 55;  /* с */
        case 0xD2: return 47;  /* р */
        case 0xD7: return 45;  /* в */
        case 0xCC: return 44;  /* л */
        case 0xCB: return 35;  /* к */
        case 0xCD: return 32;  /* м */
        case 0xC4: return 30;  /* д */
        case 0xD0: return 28;  /* п */
        case 0xD5: return 26;  /* у */
        case 0xD1: return 20;  /* я */
        case 0xD9: return 19;  /* ы */
        case 0xD8: return 17;  /* ь */
        case 0xC7: return 17;  /* г */
        case 0xDA: return 16;  /* з */
        case 0xC2: return 16;  /* б */
        case 0xDE: return 14;  /* ч */
        case 0xCA: return 12;  /* й */
        case 0xC8: return 10;  /* х */
        case 0xD6: return 9;   /* ж */
        case 0xDB: return 7;   /* ш */
        case 0xC0: return 6;   /* ю */
        case 0xC3: return 5;   /* ц */
        case 0xDD: return 4;   /* щ */
        case 0xDC: return 3;   /* э */
        case 0xC6: return 3;   /* ф */
        case 0xDF: return 2;   /* ъ */
        case 0xA3: return 15;  /* ё */
        case 0xB3: return 6;   /* Ё */
        default:
            if (b >= 0xE0 && b <= 0xFF) return 18; /* Uppercase А..Я */
            return -25;
    }
}

typedef struct {
    int64_t score_1251;
    int64_t score_koi8r;
    int64_t score_1250;
    int64_t score_1252;
    size_t non_punct_high;
    size_t cyr_run_pairs;
    size_t latin_adj_high;
} K93HeuristicScores;

static void k93_score_8bit_sample(const uint8_t *data, size_t len, K93HeuristicScores *out) {
    memset(out, 0, sizeof(*out));
    size_t limit = (len > 65536U) ? 65536U : len;

    for (size_t i = 0; i < limit; i++) {
        uint8_t b = data[i];
        if (b < 0x80U) continue;
        if (k93_is_shared_win_punct(b)) continue;

        out->non_punct_high++;

        uint8_t prev = (i > 0) ? data[i - 1] : 0;
        uint8_t next = (i + 1 < limit) ? data[i + 1] : 0;
        int adj_ascii = k93_is_ascii_alpha(prev) || k93_is_ascii_alpha(next);
        int adj_high_c0 = (prev >= 0xC0U) || (next >= 0xC0U);

        if (adj_ascii) out->latin_adj_high++;
        if (b >= 0xC0U && next >= 0xC0U) out->cyr_run_pairs++;

        /* --- Windows-1251 --- */
        int w1251 = k93_win1251_weight(b);
        if (adj_ascii) w1251 -= 55;
        if (b >= 0xC0U && b <= 0xDFU && next >= 0xE0U) w1251 += 50; /* Capitalized Russian word */
        if (b >= 0xE0U && adj_high_c0) w1251 += 35;                 /* Part of Cyrillic word */
        out->score_1251 += w1251;

        /* --- KOI8-R --- */
        int wkoi = k93_koi8r_weight(b);
        if (adj_ascii) wkoi -= 55;
        if (b >= 0xE0U && next >= 0xC0U && next <= 0xDFU) wkoi += 50; /* Capitalized KOI8-R word */
        if (b >= 0xC0U && b <= 0xDFU && adj_high_c0) wkoi += 35;      /* Part of KOI8-R word */
        out->score_koi8r += wkoi;

        /* --- Windows-1250 (Polish & Central European) --- */
        int w1250 = 0;
        switch (b) {
            /* Signature Polish letters that are symbols/undefined in Win1252 */
            case 0xB9: /* ą */
            case 0xB3: /* ł */
            case 0xBF: /* ż */
            case 0x9C: /* ś */
            case 0x9F: /* ź */
            case 0xA5: /* Ą */
            case 0xA3: /* Ł */
            case 0xAF: /* Ż */
            case 0x8C: /* Ś */
            case 0x8F: /* Ź */
                w1250 = adj_ascii ? 120 : 80;
                break;
            /* Polish letters shared as Latin letters in Win1252 */
            case 0xEA: /* ę */
            case 0xE6: /* ć */
            case 0xF1: /* ń */
            case 0xF3: /* ó */
            case 0xCA: /* Ę */
            case 0xC6: /* Ć */
            case 0xD1: /* Ń */
            case 0xD3: /* Ó */
                w1250 = adj_ascii ? 55 : 25;
                break;
            /* Czech / Slovak / Hungarian / Croatian Win1250 */
            case 0xE8: case 0xEC: case 0xF8: case 0x9A: case 0x9E:
            case 0xFD: case 0xE1: case 0xE9: case 0xED: case 0xFA:
            case 0x8A: case 0x8E: case 0xC8: case 0xCC: case 0xD8:
            case 0xF5: case 0xFB: case 0xE4: case 0xF6: case 0xFC:
                w1250 = adj_ascii ? 40 : 15;
                break;
            default:
                w1250 = -20;
                break;
        }
        if (b >= 0xC0U && prev >= 0xC0U && next >= 0xC0U) {
            /* 3+ consecutive high bytes in 0xC0..0xFF strongly favors Cyrillic over Polish */
            w1250 -= 50;
        }
        out->score_1250 += w1250;

        /* --- Windows-1252 (Western European) --- */
        int w1252 = 0;
        switch (b) {
            /* Distinctive Western European letters */
            case 0xE9: /* é */
            case 0xE8: /* è */
            case 0xE0: /* à */
            case 0xE7: /* ç */
            case 0xF9: /* ù */
            case 0xE4: /* ä */
            case 0xF6: /* ö */
            case 0xFC: /* ü */
            case 0xDF: /* ß */
            case 0xE2: /* â */
            case 0xEA: /* ê */
            case 0xEE: /* î */
            case 0xF4: /* ô */
            case 0xFB: /* û */
            case 0xE1: /* á */
            case 0xED: /* í */
            case 0xF3: /* ó */
            case 0xFA: /* ú */
            case 0xF1: /* ñ */
            case 0xC0: case 0xC4: case 0xC7: case 0xC9: case 0xD6: case 0xDC:
                w1252 = adj_ascii ? 65 : 25;
                break;
            /* Symbols in Win1252 that would be Polish letters inside words in Win1250 */
            case 0xB9: case 0xB3: case 0xBF: case 0xA5: case 0xA3:
            case 0xAF: case 0x8F: case 0x8C: case 0x9F: case 0x9C:
                w1252 = adj_ascii ? -80 : -15;
                break;
            default:
                if (b >= 0xC0U) w1252 = adj_ascii ? 15 : -10;
                else w1252 = -15;
                break;
        }
        if (b >= 0xC0U && prev >= 0xC0U && next >= 0xC0U) {
            w1252 -= 50;
        }
        out->score_1252 += w1252;
    }
}

int k93_looks_like_win1251(const uint8_t *data, size_t len) {
    if (data == NULL || len == 0) return 0;
    K93HeuristicScores s;
    k93_score_8bit_sample(data, len, &s);
    if (s.non_punct_high < 6) return 0;
    return (s.score_1251 > s.score_1252 &&
            s.score_1251 > s.score_1250 &&
            s.score_1251 >= s.score_koi8r &&
            s.cyr_run_pairs * 2 >= s.non_punct_high);
}

static int k93_detect_utf16_no_bom(const uint8_t *data, size_t len) {
    if (len < 4) return K93CodepageUnknown;
    size_t limit = (len > 512U) ? 512U : (len & ~(size_t)1U);
    size_t even_nul = 0, odd_nul = 0;
    size_t pairs = limit / 2U;
    for (size_t i = 0; i < limit; i += 2) {
        if (data[i] == 0 && data[i + 1] != 0) even_nul++;
        else if (data[i + 1] == 0 && data[i] != 0) odd_nul++;
    }
    if (odd_nul * 4 >= pairs && even_nul * 8 < pairs) return K93CodepageUTF16LE;
    if (even_nul * 4 >= pairs && odd_nul * 8 < pairs) return K93CodepageUTF16BE;
    return K93CodepageUnknown;
}

int k93_detect_codepage(const uint8_t *data, size_t len) {
    if (data == NULL || len == 0) return K93CodepageUTF8;

    /* 1. BOM detection */
    if (len >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF) {
        return K93CodepageUTF8;
    }
    if (len >= 2 && data[0] == 0xFF && data[1] == 0xFE) {
        return K93CodepageUTF16LE;
    }
    if (len >= 2 && data[0] == 0xFE && data[1] == 0xFF) {
        return K93CodepageUTF16BE;
    }

    /* 2. UTF-16 without BOM */
    int utf16 = k93_detect_utf16_no_bom(data, len);
    if (utf16 != K93CodepageUnknown) {
        return utf16;
    }

    /* 3. XML / HTML declared charset */
    char declared[64];
    if (k93_extract_declared_charset(data, len, declared, sizeof(declared))) {
        int cp = k93_codepage_from_charset_name(declared);
        if (cp == K93CodepageUTF8) {
            if (k93_is_valid_utf8(data, len)) return K93CodepageUTF8;
            /* Misdeclared UTF-8 -> fall through to heuristic */
        } else if (cp == K93CodepageWindows1252 || cp == K93CodepageISO8859_1) {
            if (k93_looks_like_win1251(data, len)) return K93CodepageWindows1251;
            return cp;
        } else if (cp != K93CodepageUnknown) {
            return cp;
        }
    }

    /* 4. Valid UTF-8 (including pure ASCII) */
    if (k93_is_valid_utf8(data, len)) {
        return K93CodepageUTF8;
    }

    /* 5. Frequency & context heuristic for 8-bit encodings */
    K93HeuristicScores s;
    k93_score_8bit_sample(data, len, &s);
    if (s.non_punct_high == 0) {
        return K93CodepageWindows1252;
    }

    int best_cp = K93CodepageWindows1252;
    int64_t best_score = s.score_1252;

    if (s.score_1250 > best_score) {
        best_score = s.score_1250;
        best_cp = K93CodepageWindows1250;
    }
    if (s.score_1251 > best_score) {
        best_score = s.score_1251;
        best_cp = K93CodepageWindows1251;
    }
    if (s.score_koi8r > best_score) {
        best_score = s.score_koi8r;
        best_cp = K93CodepageKOI8R;
    }
    return best_cp;
}

/* ============================================================================
 * Byte Decoding to UTF-8
 * ============================================================================ */

static char *k93_decode_table_to_utf8(const uint8_t *bytes, size_t len,
                                      const uint16_t table[128], size_t *out_len) {
    if (len > (SIZE_MAX - 1U) / 3U) {
        if (out_len) *out_len = 0;
        return NULL;
    }
    size_t cap = len * 3U + 1U;
    char *dst = (char *)malloc(cap);
    if (dst == NULL) {
        if (out_len) *out_len = 0;
        return NULL;
    }
    size_t out = 0;
    for (size_t i = 0; i < len; i++) {
        uint8_t b = bytes[i];
        if (b < 0x80U) {
            dst[out++] = (char)b;
        } else {
            uint32_t cp = (table != NULL) ? (uint32_t)table[b - 0x80U] : (uint32_t)b;
            char u8[4];
            size_t ulen = k93_encode_utf8_codepoint(cp, u8);
            memcpy(dst + out, u8, ulen);
            out += ulen;
        }
    }
    dst[out] = '\0';
    if (out_len) *out_len = out;
    return dst;
}

static char *k93_decode_utf16_to_utf8(const uint8_t *bytes, size_t len, int big_endian, size_t *out_len) {
    /* Skip BOM if matching */
    if (len >= 2) {
        if (!big_endian && bytes[0] == 0xFF && bytes[1] == 0xFE) {
            bytes += 2; len -= 2;
        } else if (big_endian && bytes[0] == 0xFE && bytes[1] == 0xFF) {
            bytes += 2; len -= 2;
        }
    }
    size_t units = len / 2U;
    if (units > (SIZE_MAX - 4U) / 3U) {
        if (out_len) *out_len = 0;
        return NULL;
    }
    size_t cap = units * 3U + 4U;
    char *dst = (char *)malloc(cap);
    if (dst == NULL) {
        if (out_len) *out_len = 0;
        return NULL;
    }

    size_t out = 0;
    for (size_t i = 0; i < units; i++) {
        uint16_t u = big_endian
            ? (uint16_t)(((uint16_t)bytes[i * 2] << 8) | bytes[i * 2 + 1])
            : (uint16_t)(((uint16_t)bytes[i * 2 + 1] << 8) | bytes[i * 2]);
        uint32_t cp = u;
        if (u >= 0xD800U && u <= 0xDBFFU && i + 1 < units) {
            uint16_t u2 = big_endian
                ? (uint16_t)(((uint16_t)bytes[(i + 1) * 2] << 8) | bytes[(i + 1) * 2 + 1])
                : (uint16_t)(((uint16_t)bytes[(i + 1) * 2 + 1] << 8) | bytes[(i + 1) * 2]);
            if (u2 >= 0xDC00U && u2 <= 0xDFFFU) {
                cp = 0x10000U + (((uint32_t)(u - 0xD800U) << 10) | (uint32_t)(u2 - 0xDC00U));
                i++;
            } else {
                cp = 0xFFFDU;
            }
        } else if (u >= 0xDC00U && u <= 0xDFFFU) {
            cp = 0xFFFDU;
        }
        char u8[4];
        size_t ulen = k93_encode_utf8_codepoint(cp, u8);
        memcpy(dst + out, u8, ulen);
        out += ulen;
    }
    dst[out] = '\0';
    if (out_len) *out_len = out;
    return dst;
}

static char *k93_sanitize_utf8(const uint8_t *bytes, size_t len, size_t *out_len) {
    if (len >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        bytes += 3;
        len -= 3;
    }
    if (k93_is_valid_utf8(bytes, len)) {
        char *dst = (char *)malloc(len + 1U);
        if (dst == NULL) {
            if (out_len) *out_len = 0;
            return NULL;
        }
        if (len > 0) memcpy(dst, bytes, len);
        dst[len] = '\0';
        if (out_len) *out_len = len;
        return dst;
    }

    /* Lossy sanitize: replace invalid bytes with U+FFFD */
    if (len > (SIZE_MAX - 1U) / 3U) {
        if (out_len) *out_len = 0;
        return NULL;
    }
    size_t cap = len * 3U + 1U;
    char *dst = (char *)malloc(cap);
    if (dst == NULL) {
        if (out_len) *out_len = 0;
        return NULL;
    }
    size_t out = 0;
    size_t i = 0;
    while (i < len) {
        uint8_t c = bytes[i];
        if (c <= 0x7FU) {
            dst[out++] = (char)c;
            i++;
        } else if ((c & 0xE0U) == 0xC0U && i + 1 < len && (bytes[i + 1] & 0xC0U) == 0x80U) {
            uint32_t cp = ((uint32_t)(c & 0x1FU) << 6) | (uint32_t)(bytes[i + 1] & 0x3FU);
            if (cp >= 0x80U) {
                dst[out++] = (char)bytes[i];
                dst[out++] = (char)bytes[i + 1];
                i += 2;
                continue;
            }
            dst[out++] = (char)0xEF; dst[out++] = (char)0xBF; dst[out++] = (char)0xBD;
            i++;
        } else if ((c & 0xF0U) == 0xE0U && i + 2 < len &&
                   (bytes[i + 1] & 0xC0U) == 0x80U && (bytes[i + 2] & 0xC0U) == 0x80U) {
            uint32_t cp = ((uint32_t)(c & 0x0FU) << 12) |
                          ((uint32_t)(bytes[i + 1] & 0x3FU) << 6) |
                          (uint32_t)(bytes[i + 2] & 0x3FU);
            if (cp >= 0x800U && (cp < 0xD800U || cp > 0xDFFFU)) {
                dst[out++] = (char)bytes[i];
                dst[out++] = (char)bytes[i + 1];
                dst[out++] = (char)bytes[i + 2];
                i += 3;
                continue;
            }
            dst[out++] = (char)0xEF; dst[out++] = (char)0xBF; dst[out++] = (char)0xBD;
            i++;
        } else if ((c & 0xF8U) == 0xF0U && i + 3 < len &&
                   (bytes[i + 1] & 0xC0U) == 0x80U && (bytes[i + 2] & 0xC0U) == 0x80U &&
                   (bytes[i + 3] & 0xC0U) == 0x80U) {
            uint32_t cp = ((uint32_t)(c & 0x07U) << 18) |
                          ((uint32_t)(bytes[i + 1] & 0x3FU) << 12) |
                          ((uint32_t)(bytes[i + 2] & 0x3FU) << 6) |
                          (uint32_t)(bytes[i + 3] & 0x3FU);
            if (cp >= 0x10000U && cp <= 0x10FFFFU) {
                dst[out++] = (char)bytes[i];
                dst[out++] = (char)bytes[i + 1];
                dst[out++] = (char)bytes[i + 2];
                dst[out++] = (char)bytes[i + 3];
                i += 4;
                continue;
            }
            dst[out++] = (char)0xEF; dst[out++] = (char)0xBF; dst[out++] = (char)0xBD;
            i++;
        } else {
            dst[out++] = (char)0xEF; dst[out++] = (char)0xBF; dst[out++] = (char)0xBD;
            i++;
        }
    }
    dst[out] = '\0';
    if (out_len) *out_len = out;
    return dst;
}

char *k93_decode_bytes_to_utf8(const uint8_t *bytes, size_t len, int codepage, size_t *out_len) {
    if (bytes == NULL || len == 0) {
        char *empty = (char *)malloc(1);
        if (empty) empty[0] = '\0';
        if (out_len) *out_len = 0;
        return empty;
    }

    switch (codepage) {
        case K93CodepageUTF8:
            return k93_sanitize_utf8(bytes, len, out_len);
        case K93CodepageUTF16LE:
            return k93_decode_utf16_to_utf8(bytes, len, 0, out_len);
        case K93CodepageUTF16BE:
            return k93_decode_utf16_to_utf8(bytes, len, 1, out_len);
        case K93CodepageWindows1250:
            return k93_decode_table_to_utf8(bytes, len, k93_tbl_cp1250, out_len);
        case K93CodepageWindows1251:
            return k93_decode_table_to_utf8(bytes, len, k93_tbl_cp1251, out_len);
        case K93CodepageWindows1252:
            return k93_decode_table_to_utf8(bytes, len, k93_tbl_cp1252, out_len);
        case K93CodepageKOI8R:
            return k93_decode_table_to_utf8(bytes, len, k93_tbl_koi8r, out_len);
        case K93CodepageISO8859_1:
            return k93_decode_table_to_utf8(bytes, len, NULL, out_len);
        case K93CodepageISO8859_2:
            return k93_decode_table_to_utf8(bytes, len, k93_tbl_iso8859_2, out_len);
        default:
            return k93_decode_table_to_utf8(bytes, len, k93_tbl_cp1252, out_len);
    }
}

char *k93_decode_data_to_utf8(const uint8_t *data, size_t len, const char *declared_charset, size_t *out_len) {
    if (data == NULL || len == 0) {
        return k93_decode_bytes_to_utf8(data, 0, K93CodepageUTF8, out_len);
    }

    /* BOM always wins */
    if (len >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF) {
        return k93_decode_bytes_to_utf8(data, len, K93CodepageUTF8, out_len);
    }
    if (len >= 2 && data[0] == 0xFF && data[1] == 0xFE) {
        return k93_decode_bytes_to_utf8(data, len, K93CodepageUTF16LE, out_len);
    }
    if (len >= 2 && data[0] == 0xFE && data[1] == 0xFF) {
        return k93_decode_bytes_to_utf8(data, len, K93CodepageUTF16BE, out_len);
    }

    int cp = K93CodepageUnknown;
    if (declared_charset != NULL && declared_charset[0] != '\0') {
        cp = k93_codepage_from_charset_name(declared_charset);
        if (cp == K93CodepageUTF8 && !k93_is_valid_utf8(data, len)) {
            cp = K93CodepageUnknown; /* Fall back to auto-detect on misdeclared UTF-8 */
        } else if ((cp == K93CodepageWindows1252 || cp == K93CodepageISO8859_1) &&
                   k93_looks_like_win1251(data, len)) {
            cp = K93CodepageWindows1251;
        }
    }

    if (cp == K93CodepageUnknown) {
        cp = k93_detect_codepage(data, len);
    }

    return k93_decode_bytes_to_utf8(data, len, cp, out_len);
}

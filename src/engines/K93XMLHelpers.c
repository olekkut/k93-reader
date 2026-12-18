#include "K93XMLHelpers.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>

size_t k93_encode_utf8_codepoint(uint32_t cp, char out[4]) {
    if (cp <= 0x7FU) {
        out[0] = (char)cp;
        return 1;
    } else if (cp <= 0x7FFU) {
        out[0] = (char)(0xC0U | ((cp >> 6) & 0x1FU));
        out[1] = (char)(0x80U | (cp & 0x3FU));
        return 2;
    } else if (cp <= 0xFFFFU) {
        if (cp >= 0xD800U && cp <= 0xDFFFU) {
            cp = 0xFFFDU;
        }
        out[0] = (char)(0xE0U | ((cp >> 12) & 0x0FU));
        out[1] = (char)(0x80U | ((cp >> 6) & 0x3FU));
        out[2] = (char)(0x80U | (cp & 0x3FU));
        return 3;
    } else if (cp <= 0x10FFFFU) {
        out[0] = (char)(0xF0U | ((cp >> 18) & 0x07U));
        out[1] = (char)(0x80U | ((cp >> 12) & 0x3FU));
        out[2] = (char)(0x80U | ((cp >> 6) & 0x3FU));
        out[3] = (char)(0x80U | (cp & 0x3FU));
        return 4;
    }
    /* Replacement character U+FFFD */
    out[0] = (char)0xEF;
    out[1] = (char)0xBF;
    out[2] = (char)0xBD;
    return 3;
}

typedef struct {
    const char *name;
    uint32_t cp;
} k93_entity_entry;

static const k93_entity_entry k93_named_entities[] = {
    { "amp",    0x0026 }, { "lt",     0x003C }, { "gt",     0x003E },
    { "quot",   0x0022 }, { "apos",   0x0027 }, { "nbsp",   0x00A0 },
    { "iexcl",  0x00A1 }, { "cent",   0x00A2 }, { "pound",  0x00A3 },
    { "curren", 0x00A4 }, { "yen",    0x00A5 }, { "brvbar", 0x00A6 },
    { "sect",   0x00A7 }, { "uml",    0x00A8 }, { "copy",   0x00A9 },
    { "ordf",   0x00AA }, { "laquo",  0x00AB }, { "not",    0x00AC },
    { "shy",    0x00AD }, { "reg",    0x00AE }, { "deg",    0x00B0 },
    { "plusmn", 0x00B1 }, { "sup2",   0x00B2 }, { "sup3",   0x00B3 },
    { "acute",  0x00B4 }, { "micro",  0x00B5 }, { "para",   0x00B6 },
    { "middot", 0x00B7 }, { "cedil",  0x00B8 }, { "sup1",   0x00B9 },
    { "ordm",   0x00BA }, { "raquo",  0x00BB }, { "frac14", 0x00BC },
    { "frac12", 0x00BD }, { "frac34", 0x00BE }, { "iquest", 0x00BF },
    { "Agrave", 0x00C0 }, { "Aacute", 0x00C1 }, { "Acirc",  0x00C2 },
    { "Atilde", 0x00C3 }, { "Auml",   0x00C4 }, { "Aring",  0x00C5 },
    { "AElig",  0x00C6 }, { "Ccedil", 0x00C7 }, { "Egrave", 0x00C8 },
    { "Eacute", 0x00C9 }, { "Ecirc",  0x00CA }, { "Euml",   0x00CB },
    { "Igrave", 0x00CC }, { "Iacute", 0x00CD }, { "Icirc",  0x00CE },
    { "Iuml",   0x00CF }, { "Ntilde", 0x00D1 }, { "Ograve", 0x00D2 },
    { "Oacute", 0x00D3 }, { "Ocirc",  0x00D4 }, { "Otilde", 0x00D5 },
    { "Ouml",   0x00D6 }, { "times",  0x00D7 }, { "Oslash", 0x00D8 },
    { "Ugrave", 0x00D9 }, { "Uacute", 0x00DA }, { "Ucirc",  0x00DB },
    { "Uuml",   0x00DC }, { "Yacute", 0x00DD }, { "szlig",  0x00DF },
    { "agrave", 0x00E0 }, { "aacute", 0x00E1 }, { "acirc",  0x00E2 },
    { "atilde", 0x00E3 }, { "auml",   0x00E4 }, { "aring",  0x00E5 },
    { "aelig",  0x00E6 }, { "ccedil", 0x00E7 }, { "egrave", 0x00E8 },
    { "eacute", 0x00E9 }, { "ecirc",  0x00EA }, { "euml",   0x00EB },
    { "igrave", 0x00EC }, { "iacute", 0x00ED }, { "icirc",  0x00EE },
    { "iuml",   0x00EF }, { "ntilde", 0x00F1 }, { "ograve", 0x00F2 },
    { "oacute", 0x00F3 }, { "ocirc",  0x00F4 }, { "otilde", 0x00F5 },
    { "ouml",   0x00F6 }, { "divide", 0x00F7 }, { "oslash", 0x00F8 },
    { "ugrave", 0x00F9 }, { "uacute", 0x00FA }, { "ucirc",  0x00FB },
    { "uuml",   0x00FC }, { "yacute", 0x00FD }, { "yuml",   0x00FF },
    /* Polish & Central European Latin Extended-A */
    { "Aogon",  0x0104 }, { "aogon",  0x0105 },
    { "Cacute", 0x0106 }, { "cacute", 0x0107 },
    { "Eogon",  0x0118 }, { "eogon",  0x0119 },
    { "Lstrok", 0x0141 }, { "lstrok", 0x0142 },
    { "Nacute", 0x0143 }, { "nacute", 0x0144 },
    { "Sacute", 0x015A }, { "sacute", 0x015B },
    { "Zacute", 0x0179 }, { "zacute", 0x017A },
    { "Zdot",   0x017B }, { "zdot",   0x017C },
    { "OElig",  0x0152 }, { "oelig",  0x0153 },
    { "Scaron", 0x0160 }, { "scaron", 0x0161 },
    /* Typography */
    { "ensp",   0x2002 }, { "emsp",   0x2003 }, { "thinsp", 0x2009 },
    { "ndash",  0x2013 }, { "mdash",  0x2014 },
    { "lsquo",  0x2018 }, { "rsquo",  0x2019 }, { "sbquo",  0x201A },
    { "ldquo",  0x201C }, { "rdquo",  0x201D }, { "bdquo",  0x201E },
    { "dagger", 0x2020 }, { "Dagger", 0x2021 }, { "bull",   0x2022 },
    { "hellip", 0x2026 }, { "permil", 0x2030 },
    { "lsaquo", 0x2039 }, { "rsaquo", 0x203A },
    { "euro",   0x20AC }, { "trade",  0x2122 },
    { "larr",   0x2190 }, { "uarr",   0x2191 }, { "rarr",   0x2192 }, { "darr", 0x2193 },
    { "minus",  0x2212 }, { "infin",  0x221E }, { "ne",     0x2260 },
    { "le",     0x2264 }, { "ge",     0x2265 }
};

static int k93_lookup_entity(const char *name, size_t len, uint32_t *out_cp) {
    if (len == 0) {
        return 0;
    }

    if (name[0] == '#') {
        if (len < 2) {
            return 0;
        }
        uint32_t val = 0;
        if (name[1] == 'x' || name[1] == 'X') {
            if (len < 3) {
                return 0;
            }
            for (size_t i = 2; i < len; i++) {
                char c = name[i];
                uint32_t d;
                if (c >= '0' && c <= '9') {
                    d = (uint32_t)(c - '0');
                } else if (c >= 'a' && c <= 'f') {
                    d = (uint32_t)(c - 'a' + 10);
                } else if (c >= 'A' && c <= 'F') {
                    d = (uint32_t)(c - 'A' + 10);
                } else {
                    return 0;
                }
                if (val > 0x10FFFFU) {
                    return 0;
                }
                val = (val << 4) | d;
            }
        } else {
            for (size_t i = 1; i < len; i++) {
                char c = name[i];
                if (c < '0' || c > '9') {
                    return 0;
                }
                if (val > 0x10FFFFU) {
                    return 0;
                }
                val = val * 10U + (uint32_t)(c - '0');
            }
        }
        if (val == 0 || val > 0x10FFFFU) {
            return 0;
        }
        *out_cp = val;
        return 1;
    }

    size_t count = sizeof(k93_named_entities) / sizeof(k93_named_entities[0]);
    for (size_t i = 0; i < count; i++) {
        const char *en = k93_named_entities[i].name;
        if (strlen(en) == len && memcmp(en, name, len) == 0) {
            *out_cp = k93_named_entities[i].cp;
            return 1;
        }
    }
    return 0;
}

size_t k93_decode_html_entities(const char *src, size_t src_len, char *dst, size_t dst_cap) {
    if (dst == NULL || dst_cap == 0) {
        return 0;
    }
    if (src == NULL || src_len == 0) {
        dst[0] = '\0';
        return 0;
    }

    size_t out = 0;
    size_t i = 0;
    size_t max_out = dst_cap - 1U;

    while (i < src_len && out < max_out) {
        if (src[i] == '&') {
            size_t semi = i + 1;
            size_t limit = (i + 16U < src_len) ? (i + 16U) : src_len;
            while (semi < limit && src[semi] != ';' && src[semi] != '&' && src[semi] != '<') {
                semi++;
            }
            if (semi < limit && src[semi] == ';') {
                uint32_t cp = 0;
                if (k93_lookup_entity(src + i + 1, semi - (i + 1), &cp)) {
                    char utf8[4];
                    size_t ulen = k93_encode_utf8_codepoint(cp, utf8);
                    if (out + ulen <= max_out) {
                        memcpy(dst + out, utf8, ulen);
                        out += ulen;
                        i = semi + 1;
                        continue;
                    } else {
                        break;
                    }
                }
            }
        }
        dst[out++] = src[i++];
    }

    dst[out] = '\0';
    return out;
}

char *k93_decode_html_entities_alloc(const char *src, size_t src_len, size_t *out_len) {
    /* Decoded output can be at most src_len + 4 bytes (entities are >= 4 bytes, UTF-8 <= 4 bytes). */
    size_t cap = src_len + 16U;
    char *buf = (char *)malloc(cap);
    if (buf == NULL) {
        if (out_len) {
            *out_len = 0;
        }
        return NULL;
    }
    size_t n = k93_decode_html_entities(src, src_len, buf, cap);
    if (out_len) {
        *out_len = n;
    }
    return buf;
}

int k93_is_valid_utf8(const uint8_t *src, size_t src_len) {
    if (src == NULL && src_len > 0) {
        return 0;
    }
    size_t i = 0;
    while (i < src_len) {
        uint8_t c = src[i];
        if (c <= 0x7FU) {
            i++;
        } else if ((c & 0xE0U) == 0xC0U) {
            if (i + 1 >= src_len) return 0;
            uint8_t c1 = src[i + 1];
            if ((c1 & 0xC0U) != 0x80U) return 0;
            uint32_t cp = ((uint32_t)(c & 0x1FU) << 6) | (uint32_t)(c1 & 0x3FU);
            if (cp < 0x80U) return 0;
            i += 2;
        } else if ((c & 0xF0U) == 0xE0U) {
            if (i + 2 >= src_len) return 0;
            uint8_t c1 = src[i + 1], c2 = src[i + 2];
            if ((c1 & 0xC0U) != 0x80U || (c2 & 0xC0U) != 0x80U) return 0;
            uint32_t cp = ((uint32_t)(c & 0x0FU) << 12) |
                          ((uint32_t)(c1 & 0x3FU) << 6) |
                          (uint32_t)(c2 & 0x3FU);
            if (cp < 0x800U || (cp >= 0xD800U && cp <= 0xDFFFU)) return 0;
            i += 3;
        } else if ((c & 0xF8U) == 0xF0U) {
            if (i + 3 >= src_len) return 0;
            uint8_t c1 = src[i + 1], c2 = src[i + 2], c3 = src[i + 3];
            if ((c1 & 0xC0U) != 0x80U || (c2 & 0xC0U) != 0x80U || (c3 & 0xC0U) != 0x80U) return 0;
            uint32_t cp = ((uint32_t)(c & 0x07U) << 18) |
                          ((uint32_t)(c1 & 0x3FU) << 12) |
                          ((uint32_t)(c2 & 0x3FU) << 6) |
                          (uint32_t)(c3 & 0x3FU);
            if (cp < 0x10000U || cp > 0x10FFFFU) return 0;
            i += 4;
        } else {
            return 0;
        }
    }
    return 1;
}

/* Complete Windows-1250 0x80..0xFF -> Unicode mapping table */
static const uint16_t k93_win1250_table[128] = {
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

char *k93_win1250_to_utf8(const uint8_t *src, size_t src_len, size_t *out_len) {
    if ((src == NULL && src_len > 0U) || src_len > (SIZE_MAX - 1U) / 3U) {
        if (out_len) *out_len = 0;
        return NULL;
    }
    /* Worst case: every byte becomes 3 UTF-8 bytes */
    size_t cap = src_len * 3U + 1U;
    char *dst = (char *)malloc(cap);
    if (dst == NULL) {
        if (out_len) *out_len = 0;
        return NULL;
    }

    size_t out = 0;
    for (size_t i = 0; i < src_len; i++) {
        uint8_t b = src[i];
        if (b < 0x80U) {
            dst[out++] = (char)b;
        } else {
            uint32_t cp = k93_win1250_table[b - 0x80U];
            char utf8[4];
            size_t ulen = k93_encode_utf8_codepoint(cp, utf8);
            memcpy(dst + out, utf8, ulen);
            out += ulen;
        }
    }
    dst[out] = '\0';
    if (out_len) {
        *out_len = out;
    }
    return dst;
}

static int k93_is_name_char(unsigned char c) {
    return isalnum(c) || c == '-' || c == '_' || c == ':' || c == '.';
}

char *k93_xml_find_attr_alloc(const char *tag_text, size_t tag_len, const char *attr_name) {
    if (tag_text == NULL || attr_name == NULL) {
        return NULL;
    }
    size_t alen = strlen(attr_name);
    if (alen == 0 || tag_len < alen + 2U) {
        return NULL;
    }

    size_t i = 0;
    /* Skip tag name */
    while (i < tag_len && isspace((unsigned char)tag_text[i])) i++;
    while (i < tag_len && !isspace((unsigned char)tag_text[i]) && tag_text[i] != '/' && tag_text[i] != '>') i++;

    while (i < tag_len) {
        while (i < tag_len && (isspace((unsigned char)tag_text[i]) || tag_text[i] == '/')) i++;
        if (i >= tag_len || tag_text[i] == '>') break;

        size_t name_start = i;
        while (i < tag_len && k93_is_name_char((unsigned char)tag_text[i])) i++;
        size_t name_len = i - name_start;
        if (name_len == 0) {
            i++;
            continue;
        }

        while (i < tag_len && isspace((unsigned char)tag_text[i])) i++;
        if (i >= tag_len || tag_text[i] != '=') {
            continue;
        }
        i++; /* skip '=' */
        while (i < tag_len && isspace((unsigned char)tag_text[i])) i++;
        if (i >= tag_len) break;

        size_t val_start = 0;
        size_t val_len = 0;
        if (tag_text[i] == '"' || tag_text[i] == '\'') {
            char quote = tag_text[i++];
            val_start = i;
            while (i < tag_len && tag_text[i] != quote) i++;
            val_len = i - val_start;
            if (i < tag_len) i++;
        } else {
            val_start = i;
            while (i < tag_len && !isspace((unsigned char)tag_text[i]) && tag_text[i] != '>') i++;
            val_len = i - val_start;
        }

        if (name_len == alen) {
            int match = 1;
            for (size_t k = 0; k < alen; k++) {
                if (tolower((unsigned char)tag_text[name_start + k]) !=
                    tolower((unsigned char)attr_name[k])) {
                    match = 0;
                    break;
                }
            }
            if (match) {
                return k93_decode_html_entities_alloc(tag_text + val_start, val_len, NULL);
            }
        }
    }
    return NULL;
}

static int k93_hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

char *k93_resolve_zip_path(const char *base_file_path, const char *relative_href) {
    if (relative_href == NULL) {
        return NULL;
    }

    /* Strip fragment (#...) and query (?...) */
    size_t hlen = 0;
    while (relative_href[hlen] != '\0' && relative_href[hlen] != '#' && relative_href[hlen] != '?') {
        hlen++;
    }

    /* Percent-decode href */
    char *decoded = (char *)malloc(hlen + 1U);
    if (decoded == NULL) return NULL;
    size_t dlen = 0;
    for (size_t i = 0; i < hlen; i++) {
        if (relative_href[i] == '%' && i + 2U < hlen) {
            int hi = k93_hex_val(relative_href[i + 1]);
            int lo = k93_hex_val(relative_href[i + 2]);
            if (hi >= 0 && lo >= 0) {
                char dec = (char)((hi << 4) | lo);
                if (dec == '\0') {
                    free(decoded);
                    return NULL;
                }
                decoded[dlen++] = (dec == '\\') ? '/' : dec;
                i += 2;
                continue;
            }
        }
        decoded[dlen++] = (relative_href[i] == '\\') ? '/' : relative_href[i];
    }
    decoded[dlen] = '\0';

    /* Combine with base directory unless href begins with '/' */
    size_t base_dir_len = 0;
    if (base_file_path != NULL && decoded[0] != '/') {
        const char *slash = strrchr(base_file_path, '/');
        if (slash != NULL) {
            base_dir_len = (size_t)(slash - base_file_path) + 1U;
        }
    }

    char *combined = (char *)malloc(base_dir_len + dlen + 2U);
    if (combined == NULL) {
        free(decoded);
        return NULL;
    }
    if (base_dir_len > 0) {
        memcpy(combined, base_file_path, base_dir_len);
    }
    memcpy(combined + base_dir_len, decoded, dlen + 1U);
    free(decoded);

    /* Normalize path segments (collapse '.' and '..') */
    const char *segs[128];
    size_t seg_lens[128];
    size_t seg_count = 0;

    const char *p = combined;
    while (*p != '\0') {
        while (*p == '/') p++;
        if (*p == '\0') break;
        const char *start = p;
        while (*p != '\0' && *p != '/') p++;
        size_t slen = (size_t)(p - start);

        if (slen == 1 && start[0] == '.') {
            continue;
        } else if (slen == 2 && start[0] == '.' && start[1] == '.') {
            if (seg_count > 0) seg_count--;
        } else if (seg_count < 128) {
            segs[seg_count] = start;
            seg_lens[seg_count] = slen;
            seg_count++;
        }
    }

    size_t total = 0;
    for (size_t i = 0; i < seg_count; i++) {
        total += seg_lens[i] + (i > 0 ? 1U : 0U);
    }

    char *result = (char *)malloc(total + 1U);
    if (result == NULL) {
        free(combined);
        return NULL;
    }
    size_t pos = 0;
    for (size_t i = 0; i < seg_count; i++) {
        if (i > 0) result[pos++] = '/';
        memcpy(result + pos, segs[i], seg_lens[i]);
        pos += seg_lens[i];
    }
    result[pos] = '\0';

    free(combined);
    return result;
}

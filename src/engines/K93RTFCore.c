#include "K93RTFCore.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define K93_RTF_MAX_DEPTH       128
#define K93_RTF_MAX_FONTS       256
#define K93_RTF_MAX_PARA_BYTES  32768
#define K93_RTF_MAX_SPANS       1024
#define K93_RTF_CTRL_WORD_MAX   32
#define K93_RTF_META_SCAN_LIMIT 262144

/* Exact Unicode codepage tables for 0x80..0xFF */
static const uint16_t k93_cp1251_table[128] = {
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

static const uint16_t k93_cp1250_table[128] = {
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

static const uint16_t k93_cp1252_table[128] = {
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

static const uint16_t k93_koi8r_table[128] = {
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

uint32_t k93_rtf_decode_byte(uint8_t byte, int codepage) {
    if (byte < 0x80u) {
        return (uint32_t)byte;
    }
    unsigned int idx = (unsigned int)(byte - 0x80u);
    switch (codepage) {
        case 1251:  return k93_cp1251_table[idx];
        case 1250:  return k93_cp1250_table[idx];
        case 20866: return k93_koi8r_table[idx];
        case 1252:
        default:    return k93_cp1252_table[idx];
    }
}

static int k93_codepage_from_fcharset(int charset) {
    switch (charset) {
        case 204: return 1251; /* RUSSIAN_CHARSET */
        case 238: return 1250; /* EASTEUROPE_CHARSET */
        case 0:   return 1252; /* ANSI_CHARSET */
        default:  return 0;
    }
}

static size_t k93_encode_utf8(uint32_t cp, char out[4]) {
    if (cp <= 0x7Fu) {
        out[0] = (char)cp;
        return 1;
    } else if (cp <= 0x7FFu) {
        out[0] = (char)(0xC0u | (cp >> 6));
        out[1] = (char)(0x80u | (cp & 0x3Fu));
        return 2;
    } else if (cp <= 0xFFFFu) {
        out[0] = (char)(0xE0u | (cp >> 12));
        out[1] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
        out[2] = (char)(0x80u | (cp & 0x3Fu));
        return 3;
    } else if (cp <= 0x10FFFFu) {
        out[0] = (char)(0xF0u | (cp >> 18));
        out[1] = (char)(0x80u | ((cp >> 12) & 0x3Fu));
        out[2] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
        out[3] = (char)(0x80u | (cp & 0x3Fu));
        return 4;
    }
    out[0] = (char)0xEF;
    out[1] = (char)0xBF;
    out[2] = (char)0xBD;
    return 3;
}

static int k93_hex_val(uint8_t c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}

typedef enum {
    K93_DEST_BODY = 0,
    K93_DEST_SKIP = 1,
    K93_DEST_FONTTBL = 2,
    K93_DEST_INFO = 3,
    K93_DEST_INFO_TITLE = 4,
    K93_DEST_INFO_AUTHOR = 5
} k93_rtf_dest_t;

typedef enum {
    K93_LEX_NORMAL = 0,
    K93_LEX_BSLASH,
    K93_LEX_HEX1,
    K93_LEX_HEX2,
    K93_LEX_CTRL_WORD,
    K93_LEX_CTRL_PARAM,
    K93_LEX_BIN_SKIP
} k93_rtf_lex_state_t;

typedef struct {
    int            uc;
    int            font_size;      /* in half-points, default 24 (12pt) */
    int            font_num;       /* active \fN, -1 = default */
    uint8_t        style_mask;     /* K93_RTF_STYLE_* */
    uint8_t        dest;           /* k93_rtf_dest_t */
    uint8_t        just_opened;    /* 1 right after '{' before any text/dest */
} k93_rtf_group_t;

struct k93_rtf_parser {
    k93_rtf_paragraph_cb on_paragraph;
    void                *user_data;
    int                  metadata_only;
    int                  stop_early;

    /* Document-level state */
    int                  doc_codepage;      /* \ansicpgN, default 1252 */
    int                  has_explicit_cpg;
    int                  default_font;      /* \deffN */
    uint16_t             font_codepages[K93_RTF_MAX_FONTS];
    int                  fonttbl_cur_font;  /* active \fN inside \fonttbl */

    int                  seen_info;
    int                  info_closed;
    int                  seen_rtf_header;

    /* Group stack */
    k93_rtf_group_t      stack[K93_RTF_MAX_DEPTH];
    int                  depth;             /* index of current top (0..MAX_DEPTH-1) */
    int                  overflow_depth;    /* extra depth beyond MAX_DEPTH */

    /* Lexer state */
    k93_rtf_lex_state_t  lex_state;
    char                 ctrl_word[K93_RTF_CTRL_WORD_MAX];
    size_t               ctrl_len;
    int                  has_param;
    int                  param_neg;
    int32_t              param_val;
    uint8_t              hex_hi;
    size_t               bin_skip_remaining;
    int                  skip_uc_chars;
    uint16_t             pending_high_surrogate;

    /* Current paragraph accumulator (strictly bounded at ~32 KB) */
    char                 para_buf[K93_RTF_MAX_PARA_BYTES + 16];
    size_t               para_len;
    uint32_t             para_utf16_len;
    int                  para_max_fs;
    int                  para_all_bold;
    int                  para_has_nonws;
    int                  para_has_newline;
    k93_rtf_span_t       spans[K93_RTF_MAX_SPANS];
    size_t               span_count;

    /* Metadata */
    k93_rtf_metadata_t   meta;
    size_t               title_len;
    size_t               author_len;
};

static k93_rtf_group_t *k93_cur(k93_rtf_parser_t *p) {
    return &p->stack[p->depth];
}

static int k93_active_codepage(const k93_rtf_parser_t *p) {
    const k93_rtf_group_t *g = &p->stack[p->depth];
    if (p->has_explicit_cpg) {
        return p->doc_codepage;
    }
    int fnum = (g->font_num >= 0) ? g->font_num : p->default_font;
    if (fnum >= 0 && fnum < K93_RTF_MAX_FONTS && p->font_codepages[fnum] != 0) {
        return (int)p->font_codepages[fnum];
    }
    return p->doc_codepage;
}

static void k93_trim_cstr(char *s) {
    size_t len = strlen(s);
    while (len > 0 && ((unsigned char)s[len - 1] <= 0x20u)) {
        s[--len] = '\0';
    }
    size_t start = 0;
    while (start < len && ((unsigned char)s[start] <= 0x20u)) {
        start++;
    }
    if (start > 0) {
        memmove(s, s + start, len - start + 1);
    }
}

static void k93_reset_paragraph(k93_rtf_parser_t *p) {
    p->para_len = 0;
    p->para_utf16_len = 0;
    p->para_max_fs = 0;
    p->para_all_bold = 1;
    p->para_has_nonws = 0;
    p->para_has_newline = 0;
    p->span_count = 0;
    p->para_buf[0] = '\0';
}

static void k93_flush_paragraph(k93_rtf_parser_t *p) {
    if (p->para_len == 0) {
        k93_reset_paragraph(p);
        return;
    }

    /* Trim leading ASCII whitespace (keeping UTF-16 offset adjustment exact) */
    size_t start = 0;
    uint32_t lead_utf16 = 0;
    while (start < p->para_len) {
        unsigned char ch = (unsigned char)p->para_buf[start];
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            start++;
            lead_utf16++;
        } else {
            break;
        }
    }

    /* Trim trailing ASCII whitespace */
    size_t end = p->para_len;
    uint32_t trail_utf16 = 0;
    while (end > start) {
        unsigned char ch = (unsigned char)p->para_buf[end - 1];
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            end--;
            trail_utf16++;
        } else {
            break;
        }
    }

    if (end <= start) {
        k93_reset_paragraph(p);
        return;
    }

    size_t out_len = end - start;
    uint32_t out_utf16_len = (p->para_utf16_len >= lead_utf16 + trail_utf16)
        ? (p->para_utf16_len - lead_utf16 - trail_utf16)
        : 0;

    /* Adjust spans for trimmed leading/trailing whitespace */
    size_t valid_spans = 0;
    for (size_t i = 0; i < p->span_count; i++) {
        uint32_t sp_start = p->spans[i].utf16_location;
        uint32_t sp_end = sp_start + p->spans[i].utf16_length;
        if (sp_end <= lead_utf16) continue;
        uint32_t adj_start = (sp_start > lead_utf16) ? (sp_start - lead_utf16) : 0;
        uint32_t adj_end = sp_end - lead_utf16;
        if (adj_end > out_utf16_len) adj_end = out_utf16_len;
        if (adj_end <= adj_start) continue;
        p->spans[valid_spans].utf16_location = adj_start;
        p->spans[valid_spans].utf16_length = adj_end - adj_start;
        p->spans[valid_spans].style_mask = p->spans[i].style_mask;
        valid_spans++;
    }

    /* Heading heuristic based on font size (\fsN in half-points; normal = 24) */
    int heading_level = 0;
    if (!p->para_has_newline && out_utf16_len > 0 && out_utf16_len <= 140) {
        if (p->para_max_fs >= 32) {
            heading_level = 1;
        } else if (p->para_max_fs >= 28) {
            heading_level = 2;
        } else if (p->para_max_fs >= 26 && p->para_all_bold && out_utf16_len <= 90) {
            heading_level = 3;
        }
    }

    p->para_buf[end] = '\0';
    p->meta.paragraphs_emitted++;

    if (!p->metadata_only && p->on_paragraph != NULL) {
        k93_rtf_paragraph_t para;
        para.utf8_text = p->para_buf + start;
        para.utf8_len = out_len;
        para.utf16_len = out_utf16_len;
        para.heading_level = heading_level;
        para.spans = p->spans;
        para.span_count = valid_spans;
        p->on_paragraph(&para, p->user_data);
    }

    if (p->metadata_only && p->info_closed) {
        p->stop_early = 1;
    }

    k93_reset_paragraph(p);
}

static void k93_append_meta_utf8(char *dst, size_t *dst_len, size_t cap,
                                 const char *utf8, size_t n) {
    if (*dst_len + n + 1 >= cap) return;
    memcpy(dst + *dst_len, utf8, n);
    *dst_len += n;
    dst[*dst_len] = '\0';
}

static void k93_emit_codepoint(k93_rtf_parser_t *p, uint32_t cp) {
    k93_rtf_group_t *g = k93_cur(p);
    if (g->dest == K93_DEST_SKIP || g->dest == K93_DEST_FONTTBL || g->dest == K93_DEST_INFO) {
        return;
    }

    /* Handle UTF-16 surrogate pairs if emitted via \uN */
    if (cp >= 0xD800u && cp <= 0xDBFFu) {
        p->pending_high_surrogate = (uint16_t)cp;
        return;
    }
    if (cp >= 0xDC00u && cp <= 0xDFFFu) {
        if (p->pending_high_surrogate != 0) {
            uint32_t hi = (uint32_t)(p->pending_high_surrogate - 0xD800u);
            uint32_t lo = (uint32_t)(cp - 0xDC00u);
            cp = 0x10000u + ((hi << 10) | lo);
            p->pending_high_surrogate = 0;
        } else {
            cp = 0xFFFDu;
        }
    } else if (p->pending_high_surrogate != 0) {
        p->pending_high_surrogate = 0;
    }

    char utf8[4];
    size_t ulen = k93_encode_utf8(cp, utf8);

    if (g->dest == K93_DEST_INFO_TITLE) {
        if (cp != '\r' && cp != '\n') {
            k93_append_meta_utf8(p->meta.title, &p->title_len, sizeof(p->meta.title), utf8, ulen);
        }
        return;
    }
    if (g->dest == K93_DEST_INFO_AUTHOR) {
        if (cp != '\r' && cp != '\n') {
            k93_append_meta_utf8(p->meta.author, &p->author_len, sizeof(p->meta.author), utf8, ulen);
        }
        return;
    }

    /* Body text */
    if (p->metadata_only) {
        if (p->info_closed || p->meta.bytes_read > K93_RTF_META_SCAN_LIMIT) {
            p->stop_early = 1;
        }
        return;
    }

    if (p->para_len + ulen >= K93_RTF_MAX_PARA_BYTES) {
        k93_flush_paragraph(p);
    }

    uint32_t u16_units = (cp > 0xFFFFu) ? 2u : 1u;

    /* Track heading / style metrics for non-whitespace chars */
    if (cp == '\n') {
        p->para_has_newline = 1;
    } else if (cp != ' ' && cp != '\t' && cp != '\r' && cp != 0x00A0u) {
        p->para_has_nonws = 1;
        if (g->font_size > p->para_max_fs) {
            p->para_max_fs = g->font_size;
        }
        if ((g->style_mask & K93_RTF_STYLE_BOLD) == 0) {
            p->para_all_bold = 0;
        }
    }

    /* Track inline style spans (bold / italic / underline) */
    uint8_t sm = g->style_mask;
    if (sm != K93_RTF_STYLE_NONE) {
        if (p->span_count > 0) {
            k93_rtf_span_t *last = &p->spans[p->span_count - 1];
            if (last->style_mask == sm &&
                last->utf16_location + last->utf16_length == p->para_utf16_len) {
                last->utf16_length += u16_units;
            } else if (p->span_count < K93_RTF_MAX_SPANS) {
                k93_rtf_span_t *sp = &p->spans[p->span_count++];
                sp->utf16_location = p->para_utf16_len;
                sp->utf16_length = u16_units;
                sp->style_mask = sm;
            }
        } else if (p->span_count < K93_RTF_MAX_SPANS) {
            k93_rtf_span_t *sp = &p->spans[p->span_count++];
            sp->utf16_location = p->para_utf16_len;
            sp->utf16_length = u16_units;
            sp->style_mask = sm;
        }
    }

    memcpy(p->para_buf + p->para_len, utf8, ulen);
    p->para_len += ulen;
    p->para_buf[p->para_len] = '\0';
    p->para_utf16_len += u16_units;
}

static void k93_emit_raw_byte(k93_rtf_parser_t *p, uint8_t b) {
    k93_rtf_group_t *g = k93_cur(p);
    if (g->dest == K93_DEST_SKIP || g->dest == K93_DEST_FONTTBL || g->dest == K93_DEST_INFO) {
        return;
    }
    int cpg = k93_active_codepage(p);
    if (cpg == 65001 && b >= 0x80u) {
        /* Pass through UTF-8 byte directly into target buffer */
        if (g->dest == K93_DEST_INFO_TITLE) {
            char ch = (char)b;
            k93_append_meta_utf8(p->meta.title, &p->title_len, sizeof(p->meta.title), &ch, 1);
            return;
        }
        if (g->dest == K93_DEST_INFO_AUTHOR) {
            char ch = (char)b;
            k93_append_meta_utf8(p->meta.author, &p->author_len, sizeof(p->meta.author), &ch, 1);
            return;
        }
        if (!p->metadata_only) {
            int is_lead = ((b & 0xC0u) != 0x80u);
            if (is_lead && p->para_len + 4 >= K93_RTF_MAX_PARA_BYTES) {
                k93_flush_paragraph(p);
            } else if (p->para_len + 1 >= K93_RTF_MAX_PARA_BYTES) {
                k93_flush_paragraph(p);
            }
            if (is_lead) {
                uint32_t u16 = ((b & 0xF8u) == 0xF0u) ? 2u : 1u;
                p->para_has_nonws = 1;
                if (g->font_size > p->para_max_fs) {
                    p->para_max_fs = g->font_size;
                }
                if ((g->style_mask & K93_RTF_STYLE_BOLD) == 0) {
                    p->para_all_bold = 0;
                }
                uint8_t sm = g->style_mask;
                if (sm != K93_RTF_STYLE_NONE) {
                    if (p->span_count > 0) {
                        k93_rtf_span_t *last = &p->spans[p->span_count - 1];
                        if (last->style_mask == sm &&
                            last->utf16_location + last->utf16_length == p->para_utf16_len) {
                            last->utf16_length += u16;
                        } else if (p->span_count < K93_RTF_MAX_SPANS) {
                            k93_rtf_span_t *sp = &p->spans[p->span_count++];
                            sp->utf16_location = p->para_utf16_len;
                            sp->utf16_length = u16;
                            sp->style_mask = sm;
                        }
                    } else if (p->span_count < K93_RTF_MAX_SPANS) {
                        k93_rtf_span_t *sp = &p->spans[p->span_count++];
                        sp->utf16_location = p->para_utf16_len;
                        sp->utf16_length = u16;
                        sp->style_mask = sm;
                    }
                }
                p->para_utf16_len += u16;
            }
            p->para_buf[p->para_len++] = (char)b;
            p->para_buf[p->para_len] = '\0';
        }
        return;
    }
    uint32_t cp = k93_rtf_decode_byte(b, cpg);
    k93_emit_codepoint(p, cp);
}

static int k93_is_skip_destination(const char *w) {
    static const char *const kSkipDests[] = {
        "colortbl", "stylesheet", "pict", "object", "objdata", "objclass",
        "datastore", "themedata", "colorschememapping", "latentstyles",
        "header", "headerl", "headerr", "headerf",
        "footer", "footerl", "footerr", "footerf",
        "footnote", "listtable", "listoverridetable", "revtbl", "rsidtbl",
        "generator", "pgdsctbl", "mmathPr", "fldinst",
        "xe", "tc", "rxe", "bkmkstart", "bkmkend",
        "shppict", "nonshppict", "pnseclvl", "xmlnstbl", "wgrffmtfilter",
        "filetbl", "pgptbl", "blipuid", "panose", "falt",
        "fontemb", "fontfile", "datafield", "private", "docvar", "userprops",
        "operator", "company", "creatim", "revtim", "printim", "buptim",
        "doccomm", "keywords", "subject", "comment", "category", "manager",
        "fldrslt", NULL
    };
    /* Wait: fldrslt actually holds visible field result text! Do NOT skip fldrslt. */
    for (size_t i = 0; kSkipDests[i] != NULL; i++) {
        if (strcmp(kSkipDests[i], "fldrslt") == 0) continue;
        if (strcmp(w, kSkipDests[i]) == 0) {
            return 1;
        }
    }
    return 0;
}

static void k93_dispatch_control_word(k93_rtf_parser_t *p) {
    const char *w = p->ctrl_word;
    int has_param = p->has_param;
    int32_t val = p->param_neg ? -p->param_val : p->param_val;
    k93_rtf_group_t *g = k93_cur(p);

    /* \binN must ALWAYS be honored even inside skipped destinations! */
    if (strcmp(w, "bin") == 0 && has_param && val > 0) {
        p->bin_skip_remaining = (size_t)val;
        return;
    }

    /* Track font table entries in O(1) RAM so \fcharset204 etc. work when \ansicpg is absent */
    if (g->dest == K93_DEST_FONTTBL) {
        if (strcmp(w, "f") == 0 && has_param && val >= 0 && val < K93_RTF_MAX_FONTS) {
            p->fonttbl_cur_font = (int)val;
        } else if (strcmp(w, "fcharset") == 0 && has_param &&
                   p->fonttbl_cur_font >= 0 && p->fonttbl_cur_font < K93_RTF_MAX_FONTS) {
            int cpg = k93_codepage_from_fcharset((int)val);
            if (cpg != 0) {
                p->font_codepages[p->fonttbl_cur_font] = (uint16_t)cpg;
            }
        }
        return;
    }

    /* Ignore everything else inside skipped destinations */
    if (g->dest == K93_DEST_SKIP) {
        return;
    }

    /* Inside \info: recognize \title and \author sub-destinations, skip other metadata groups */
    if (g->dest == K93_DEST_INFO) {
        if (strcmp(w, "title") == 0) {
            g->dest = K93_DEST_INFO_TITLE;
            return;
        }
        if (strcmp(w, "author") == 0) {
            g->dest = K93_DEST_INFO_AUTHOR;
            return;
        }
        if (g->just_opened) {
            g->dest = K93_DEST_SKIP;
        }
        return;
    }

    /* Header & destination switches */
    if (strcmp(w, "rtf") == 0) {
        p->seen_rtf_header = 1;
        return;
    }
    if (strcmp(w, "ansicpg") == 0 && has_param && val > 0) {
        p->doc_codepage = (int)val;
        p->has_explicit_cpg = 1;
        p->meta.codepage = (int)val;
        return;
    }
    if (strcmp(w, "deff") == 0 && has_param && val >= 0 && val < K93_RTF_MAX_FONTS) {
        p->default_font = (int)val;
        return;
    }
    if (strcmp(w, "fonttbl") == 0) {
        g->dest = K93_DEST_FONTTBL;
        p->fonttbl_cur_font = -1;
        return;
    }
    if (strcmp(w, "info") == 0) {
        g->dest = K93_DEST_INFO;
        p->seen_info = 1;
        return;
    }
    if (strcmp(w, "pict") == 0) {
        g->dest = K93_DEST_SKIP;
        p->meta.skipped_picts++;
        return;
    }
    if (k93_is_skip_destination(w)) {
        g->dest = K93_DEST_SKIP;
        return;
    }

    /* Unicode escape \uN + \ucN fallback skip count */
    if (strcmp(w, "uc") == 0 && has_param) {
        g->uc = (val >= 0 && val <= 16) ? (int)val : 1;
        return;
    }
    if (strcmp(w, "u") == 0 && has_param) {
        int32_t u = val;
        if (u < 0) u += 65536;
        if (u >= 0 && u <= 0x10FFFF) {
            k93_emit_codepoint(p, (uint32_t)u);
        }
        p->skip_uc_chars = g->uc;
        return;
    }

    /* Paragraph / line / whitespace / typographic control words */
    if (strcmp(w, "par") == 0 || strcmp(w, "page") == 0) {
        if (g->dest == K93_DEST_BODY) {
            k93_flush_paragraph(p);
        }
        return;
    }
    if (strcmp(w, "line") == 0) {
        k93_emit_codepoint(p, '\n');
        return;
    }
    if (strcmp(w, "tab") == 0) {
        k93_emit_codepoint(p, '\t');
        return;
    }
    if (strcmp(w, "emdash") == 0) {
        k93_emit_codepoint(p, 0x2014u);
        return;
    }
    if (strcmp(w, "endash") == 0) {
        k93_emit_codepoint(p, 0x2013u);
        return;
    }
    if (strcmp(w, "lquote") == 0) {
        k93_emit_codepoint(p, 0x2018u);
        return;
    }
    if (strcmp(w, "rquote") == 0) {
        k93_emit_codepoint(p, 0x2019u);
        return;
    }
    if (strcmp(w, "ldblquote") == 0) {
        k93_emit_codepoint(p, 0x201Cu);
        return;
    }
    if (strcmp(w, "rdblquote") == 0) {
        k93_emit_codepoint(p, 0x201Du);
        return;
    }
    if (strcmp(w, "bullet") == 0) {
        k93_emit_codepoint(p, 0x2022u);
        return;
    }
    if (strcmp(w, "enspace") == 0 || strcmp(w, "emspace") == 0 || strcmp(w, "qmspace") == 0) {
        k93_emit_codepoint(p, ' ');
        return;
    }

    /* Character styling */
    if (strcmp(w, "plain") == 0) {
        g->style_mask = K93_RTF_STYLE_NONE;
        g->font_size = 24;
        g->font_num = p->default_font;
        return;
    }
    if (strcmp(w, "b") == 0) {
        if (has_param && val == 0) {
            g->style_mask &= (uint8_t)~K93_RTF_STYLE_BOLD;
        } else {
            g->style_mask |= K93_RTF_STYLE_BOLD;
        }
        return;
    }
    if (strcmp(w, "i") == 0) {
        if (has_param && val == 0) {
            g->style_mask &= (uint8_t)~K93_RTF_STYLE_ITALIC;
        } else {
            g->style_mask |= K93_RTF_STYLE_ITALIC;
        }
        return;
    }
    if (strcmp(w, "ul") == 0) {
        if (has_param && val == 0) {
            g->style_mask &= (uint8_t)~K93_RTF_STYLE_UNDERLINE;
        } else {
            g->style_mask |= K93_RTF_STYLE_UNDERLINE;
        }
        return;
    }
    if (strcmp(w, "ulnone") == 0) {
        g->style_mask &= (uint8_t)~K93_RTF_STYLE_UNDERLINE;
        return;
    }
    if (strcmp(w, "fs") == 0 && has_param && val > 0) {
        g->font_size = (int)val;
        return;
    }
    if (strcmp(w, "f") == 0 && has_param && val >= 0 && val < K93_RTF_MAX_FONTS) {
        g->font_num = (int)val;
        return;
    }
}

static void k93_push_group(k93_rtf_parser_t *p) {
    if (p->depth + 1 < K93_RTF_MAX_DEPTH) {
        p->stack[p->depth + 1] = p->stack[p->depth];
        p->depth++;
        p->stack[p->depth].just_opened = 1;
    } else {
        p->overflow_depth++;
    }
}

static void k93_pop_group(k93_rtf_parser_t *p) {
    p->skip_uc_chars = 0;
    if (p->overflow_depth > 0) {
        p->overflow_depth--;
        return;
    }
    if (p->depth > 0) {
        uint8_t popped_dest = p->stack[p->depth].dest;
        p->depth--;
        if (popped_dest >= K93_DEST_INFO && p->stack[p->depth].dest == K93_DEST_BODY) {
            p->info_closed = 1;
        }
    }
}

k93_rtf_parser_t *k93_rtf_parser_create(k93_rtf_paragraph_cb on_paragraph,
                                        void *user_data,
                                        int metadata_only) {
    k93_rtf_parser_t *p = (k93_rtf_parser_t *)calloc(1, sizeof(k93_rtf_parser_t));
    if (!p) return NULL;

    p->on_paragraph = on_paragraph;
    p->user_data = user_data;
    p->metadata_only = metadata_only ? 1 : 0;
    p->doc_codepage = 1252;
    p->meta.codepage = 1252;
    p->default_font = 0;
    p->fonttbl_cur_font = -1;

    p->depth = 0;
    p->stack[0].uc = 1;
    p->stack[0].font_size = 24;
    p->stack[0].font_num = 0;
    p->stack[0].style_mask = K93_RTF_STYLE_NONE;
    p->stack[0].dest = K93_DEST_BODY;
    p->stack[0].just_opened = 1;

    p->lex_state = K93_LEX_NORMAL;
    k93_reset_paragraph(p);
    return p;
}

void k93_rtf_parser_destroy(k93_rtf_parser_t *parser) {
    free(parser);
}

void k93_rtf_parser_stop(k93_rtf_parser_t *parser) {
    if (parser) {
        parser->stop_early = 1;
    }
}

int k93_rtf_parser_feed(k93_rtf_parser_t *p, const uint8_t *data, size_t len) {
    if (!p || (!data && len > 0)) return -1;

    for (size_t i = 0; i < len; i++) {
        if (p->stop_early) {
            return 1;
        }

        /* Fast-path skip for huge ignored destinations (\pict hex blobs, \object, etc.) */
        if (p->lex_state == K93_LEX_NORMAL &&
            p->bin_skip_remaining == 0 &&
            p->stack[p->depth].dest == K93_DEST_SKIP) {
            size_t start_i = i;
            while (i < len) {
                uint8_t sc = data[i];
                if (sc == '{' || sc == '}' || sc == '\\') break;
                i++;
            }
            if (i > start_i) {
                p->meta.bytes_read += (i - start_i);
                if (i >= len) break;
            }
        }

        uint8_t c = data[i];
        p->meta.bytes_read++;

        if (p->lex_state == K93_LEX_BIN_SKIP) {
            if (p->bin_skip_remaining > 0) {
                size_t avail = len - i;
                size_t skip = (p->bin_skip_remaining < avail) ? p->bin_skip_remaining : avail;
                p->bin_skip_remaining -= skip;
                p->meta.bytes_read += (skip - 1);
                i += (skip - 1);
                if (p->bin_skip_remaining == 0) {
                    p->lex_state = K93_LEX_NORMAL;
                }
                continue;
            }
            p->lex_state = K93_LEX_NORMAL;
        }

reprocess:
        switch (p->lex_state) {
            case K93_LEX_NORMAL:
                if (c == '{') {
                    k93_push_group(p);
                } else if (c == '}') {
                    k93_pop_group(p);
                } else if (c == '\\') {
                    p->lex_state = K93_LEX_BSLASH;
                } else if (c == '\r' || c == '\n') {
                    /* Bare CR/LF are ignored in RTF */
                } else {
                    k93_cur(p)->just_opened = 0;
                    if (p->skip_uc_chars > 0) {
                        p->skip_uc_chars--;
                    } else {
                        k93_emit_raw_byte(p, c);
                    }
                }
                break;

            case K93_LEX_BSLASH:
                if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
                    p->ctrl_word[0] = (char)c;
                    p->ctrl_len = 1;
                    p->has_param = 0;
                    p->param_neg = 0;
                    p->param_val = 0;
                    p->lex_state = K93_LEX_CTRL_WORD;
                } else if (c == '\'') {
                    p->lex_state = K93_LEX_HEX1;
                } else if (c == '*') {
                    /* Ignorable destination marker \* */
                    k93_cur(p)->dest = K93_DEST_SKIP;
                    p->lex_state = K93_LEX_NORMAL;
                } else if (c == '{' || c == '}' || c == '\\') {
                    k93_cur(p)->just_opened = 0;
                    if (p->skip_uc_chars > 0) {
                        p->skip_uc_chars--;
                    } else {
                        k93_emit_codepoint(p, (uint32_t)c);
                    }
                    p->lex_state = K93_LEX_NORMAL;
                } else if (c == '~') {
                    k93_cur(p)->just_opened = 0;
                    k93_emit_codepoint(p, 0x00A0u);
                    p->lex_state = K93_LEX_NORMAL;
                } else if (c == '-') {
                    k93_cur(p)->just_opened = 0;
                    k93_emit_codepoint(p, 0x00ADu);
                    p->lex_state = K93_LEX_NORMAL;
                } else if (c == '_') {
                    k93_cur(p)->just_opened = 0;
                    k93_emit_codepoint(p, 0x2011u);
                    p->lex_state = K93_LEX_NORMAL;
                } else if (c == '\r' || c == '\n') {
                    /* \<CR> or \<LF> is equivalent to \par */
                    if (k93_cur(p)->dest == K93_DEST_BODY) {
                        k93_flush_paragraph(p);
                    }
                    p->lex_state = K93_LEX_NORMAL;
                } else {
                    /* Other control symbol (e.g. \:, \|) — ignore */
                    p->lex_state = K93_LEX_NORMAL;
                }
                break;

            case K93_LEX_HEX1: {
                int hv = k93_hex_val(c);
                if (hv >= 0) {
                    p->hex_hi = (uint8_t)hv;
                    p->lex_state = K93_LEX_HEX2;
                } else {
                    p->lex_state = K93_LEX_NORMAL;
                    goto reprocess;
                }
                break;
            }

            case K93_LEX_HEX2: {
                int lv = k93_hex_val(c);
                p->lex_state = K93_LEX_NORMAL;
                if (lv >= 0) {
                    uint8_t byte_val = (uint8_t)((p->hex_hi << 4) | (uint8_t)lv);
                    k93_cur(p)->just_opened = 0;
                    if (p->skip_uc_chars > 0) {
                        p->skip_uc_chars--;
                    } else {
                        k93_emit_raw_byte(p, byte_val);
                    }
                } else {
                    goto reprocess;
                }
                break;
            }

            case K93_LEX_CTRL_WORD:
                if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
                    if (p->ctrl_len + 1 < K93_RTF_CTRL_WORD_MAX) {
                        p->ctrl_word[p->ctrl_len++] = (char)c;
                    }
                } else if (c == '-') {
                    p->ctrl_word[p->ctrl_len] = '\0';
                    p->has_param = 1;
                    p->param_neg = 1;
                    p->param_val = 0;
                    p->lex_state = K93_LEX_CTRL_PARAM;
                } else if (c >= '0' && c <= '9') {
                    p->ctrl_word[p->ctrl_len] = '\0';
                    p->has_param = 1;
                    p->param_neg = 0;
                    p->param_val = (int32_t)(c - '0');
                    p->lex_state = K93_LEX_CTRL_PARAM;
                } else {
                    p->ctrl_word[p->ctrl_len] = '\0';
                    k93_dispatch_control_word(p);
                    k93_cur(p)->just_opened = 0;
                    if (p->bin_skip_remaining > 0) {
                        p->lex_state = K93_LEX_BIN_SKIP;
                        if (c == ' ') break; /* consume delimiting space before binary bytes */
                        goto reprocess;
                    }
                    p->lex_state = K93_LEX_NORMAL;
                    if (c == ' ') {
                        /* Single space terminates control word and is consumed */
                        break;
                    }
                    goto reprocess;
                }
                break;

            case K93_LEX_CTRL_PARAM:
                if (c >= '0' && c <= '9') {
                    if (p->param_val < 200000000) {
                        p->param_val = p->param_val * 10 + (int32_t)(c - '0');
                    }
                } else {
                    k93_dispatch_control_word(p);
                    k93_cur(p)->just_opened = 0;
                    if (p->bin_skip_remaining > 0) {
                        p->lex_state = K93_LEX_BIN_SKIP;
                        if (c == ' ') break;
                        goto reprocess;
                    }
                    p->lex_state = K93_LEX_NORMAL;
                    if (c == ' ') {
                        break;
                    }
                    goto reprocess;
                }
                break;

            case K93_LEX_BIN_SKIP:
                if (p->bin_skip_remaining > 0) {
                    p->bin_skip_remaining--;
                    if (p->bin_skip_remaining == 0) {
                        p->lex_state = K93_LEX_NORMAL;
                    }
                } else {
                    p->lex_state = K93_LEX_NORMAL;
                }
                break;
        }
    }

    return p->stop_early ? 1 : 0;
}

int k93_rtf_parser_finish(k93_rtf_parser_t *p) {
    if (!p) return -1;
    if (p->lex_state == K93_LEX_CTRL_WORD || p->lex_state == K93_LEX_CTRL_PARAM) {
        p->ctrl_word[p->ctrl_len] = '\0';
        k93_dispatch_control_word(p);
        p->lex_state = K93_LEX_NORMAL;
    }
    k93_flush_paragraph(p);
    k93_trim_cstr(p->meta.title);
    k93_trim_cstr(p->meta.author);
    return 0;
}

void k93_rtf_parser_get_metadata(const k93_rtf_parser_t *p, k93_rtf_metadata_t *out_meta) {
    if (!p || !out_meta) return;
    *out_meta = p->meta;
    k93_trim_cstr(out_meta->title);
    k93_trim_cstr(out_meta->author);
}

int k93_rtf_parse_file(const char *path,
                       k93_rtf_paragraph_cb on_paragraph,
                       void *user_data,
                       int metadata_only,
                       k93_rtf_metadata_t *out_meta) {
    return k93_rtf_parse_file_ex(path, on_paragraph, user_data, metadata_only, NULL, out_meta);
}

typedef struct {
    k93_rtf_paragraph_cb user_cb;
    void *user_data;
    int (*should_stop)(void *user_data);
    k93_rtf_parser_t *parser;
} k93_rtf_stop_ctx_t;

static void k93_rtf_stop_wrapper_cb(const k93_rtf_paragraph_t *para, void *ctx_ptr) {
    k93_rtf_stop_ctx_t *ctx = (k93_rtf_stop_ctx_t *)ctx_ptr;
    if (ctx->user_cb) {
        ctx->user_cb(para, ctx->user_data);
    }
    if (ctx->should_stop && ctx->should_stop(ctx->user_data)) {
        k93_rtf_parser_stop(ctx->parser);
    }
}

int k93_rtf_parse_file_ex(const char *path,
                          k93_rtf_paragraph_cb on_paragraph,
                          void *user_data,
                          int metadata_only,
                          int (*should_stop)(void *user_data),
                          k93_rtf_metadata_t *out_meta) {
    if (!path || path[0] == '\0') return -1;

    FILE *fp = fopen(path, "rb");
    if (!fp) return -1;

    uint8_t *chunk = (uint8_t *)malloc(K93_RTF_CHUNK_SIZE);
    if (!chunk) {
        fclose(fp);
        return -1;
    }

    /* Validate RTF signature on first chunk */
    size_t first_read = fread(chunk, 1, K93_RTF_CHUNK_SIZE, fp);
    if (first_read < 5) {
        free(chunk);
        fclose(fp);
        return -1;
    }

    /* Allow leading UTF-8 BOM or whitespace before "{\rtf" */
    size_t sig_off = 0;
    if (first_read >= 3 && chunk[0] == 0xEF && chunk[1] == 0xBB && chunk[2] == 0xBF) {
        sig_off = 3;
    }
    while (sig_off < first_read && (chunk[sig_off] == ' ' || chunk[sig_off] == '\t' ||
                                    chunk[sig_off] == '\r' || chunk[sig_off] == '\n')) {
        sig_off++;
    }
    if (sig_off + 5 > first_read || memcmp(chunk + sig_off, "{\\rtf", 5) != 0) {
        free(chunk);
        fclose(fp);
        return -1;
    }

    k93_rtf_stop_ctx_t stop_ctx;
    stop_ctx.user_cb = on_paragraph;
    stop_ctx.user_data = user_data;
    stop_ctx.should_stop = should_stop;
    stop_ctx.parser = NULL;

    k93_rtf_parser_t *parser = k93_rtf_parser_create(
        should_stop ? k93_rtf_stop_wrapper_cb : on_paragraph,
        should_stop ? (void *)&stop_ctx : user_data,
        metadata_only);
    if (!parser) {
        free(chunk);
        fclose(fp);
        return -1;
    }
    stop_ctx.parser = parser;

    int rc = k93_rtf_parser_feed(parser, chunk + sig_off, first_read - sig_off);
    while (rc == 0) {
        if (should_stop && should_stop(user_data)) {
            rc = 1;
            break;
        }
        size_t n = fread(chunk, 1, K93_RTF_CHUNK_SIZE, fp);
        if (n == 0) break;
        rc = k93_rtf_parser_feed(parser, chunk, n);
    }

    if (rc >= 0) {
        if (rc == 0) {
            k93_rtf_parser_finish(parser);
        }
        if (out_meta) {
            k93_rtf_parser_get_metadata(parser, out_meta);
        }
    }

    k93_rtf_parser_destroy(parser);
    free(chunk);
    fclose(fp);
    return (rc >= 0) ? 0 : -1;
}

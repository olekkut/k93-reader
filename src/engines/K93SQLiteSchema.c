#include "K93SQLiteSchema.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

/* =========================================================================
 * Deterministic UTF-8 Folding & FTS4 Prefix Query Builder (C99)
 * ========================================================================= */

static size_t k93_utf8_decode_one(const unsigned char *s, uint32_t *out_cp) {
    unsigned char b0 = s[0];
    if (b0 == 0) {
        *out_cp = 0;
        return 0;
    }
    if (b0 < 0x80) {
        *out_cp = b0;
        return 1;
    }
    if ((b0 & 0xE0) == 0xC0) {
        unsigned char b1 = s[1];
        if ((b1 & 0xC0) != 0x80) { *out_cp = 0xFFFD; return 1; }
        uint32_t cp = ((uint32_t)(b0 & 0x1F) << 6) | (uint32_t)(b1 & 0x3F);
        if (cp < 0x80) { *out_cp = 0xFFFD; return 2; }
        *out_cp = cp;
        return 2;
    }
    if ((b0 & 0xF0) == 0xE0) {
        unsigned char b1 = s[1];
        if ((b1 & 0xC0) != 0x80) { *out_cp = 0xFFFD; return 1; }
        unsigned char b2 = s[2];
        if ((b2 & 0xC0) != 0x80) { *out_cp = 0xFFFD; return 2; }
        uint32_t cp = ((uint32_t)(b0 & 0x0F) << 12) |
                      ((uint32_t)(b1 & 0x3F) << 6) |
                      (uint32_t)(b2 & 0x3F);
        if (cp < 0x800) { *out_cp = 0xFFFD; return 3; }
        *out_cp = cp;
        return 3;
    }
    if ((b0 & 0xF8) == 0xF0) {
        unsigned char b1 = s[1];
        if ((b1 & 0xC0) != 0x80) { *out_cp = 0xFFFD; return 1; }
        unsigned char b2 = s[2];
        if ((b2 & 0xC0) != 0x80) { *out_cp = 0xFFFD; return 2; }
        unsigned char b3 = s[3];
        if ((b3 & 0xC0) != 0x80) { *out_cp = 0xFFFD; return 3; }
        uint32_t cp = ((uint32_t)(b0 & 0x07) << 18) |
                      ((uint32_t)(b1 & 0x3F) << 12) |
                      ((uint32_t)(b2 & 0x3F) << 6) |
                      (uint32_t)(b3 & 0x3F);
        if (cp < 0x10000 || cp > 0x10FFFF) { *out_cp = 0xFFFD; return 4; }
        *out_cp = cp;
        return 4;
    }
    *out_cp = 0xFFFD;
    return 1;
}

static size_t k93_utf8_encode_one(uint32_t cp, char out[4]) {
    if (cp < 0x80) {
        out[0] = (char)cp;
        return 1;
    }
    if (cp < 0x800) {
        out[0] = (char)(0xC0 | (cp >> 6));
        out[1] = (char)(0x80 | (cp & 0x3F));
        return 2;
    }
    if (cp < 0x10000) {
        out[0] = (char)(0xE0 | (cp >> 12));
        out[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
        out[2] = (char)(0x80 | (cp & 0x3F));
        return 3;
    }
    if (cp <= 0x10FFFF) {
        out[0] = (char)(0xF0 | (cp >> 18));
        out[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
        out[2] = (char)(0x80 | ((cp >> 6) & 0x3F));
        out[3] = (char)(0x80 | (cp & 0x3F));
        return 4;
    }
    return 0;
}

static int k93_is_combining_mark(uint32_t cp) {
    return (cp >= 0x0300 && cp <= 0x036F) ||
           (cp >= 0x1AB0 && cp <= 0x1AFF) ||
           (cp >= 0x1DC0 && cp <= 0x1DFF) ||
           (cp >= 0xFE20 && cp <= 0xFE2F);
}

static int k93_is_unicode_sep_or_punct(uint32_t cp) {
    if (cp <= 0x7F) {
        if ((cp >= 'a' && cp <= 'z') || (cp >= 'A' && cp <= 'Z') || (cp >= '0' && cp <= '9')) {
            return 0;
        }
        return 1;
    }
    if (cp >= 0x0080 && cp <= 0x00BF) return 1; /* NBSP, guillemets, symbols, punctuation */
    if (cp == 0x00D7 || cp == 0x00F7) return 1; /* multiplication / division */
    if (cp >= 0x2000 && cp <= 0x206F) return 1; /* General Punctuation (dashes, quotes, bullets) */
    if (cp >= 0x2190 && cp <= 0x27BF) return 1; /* Arrows, math, box drawing, dingbats */
    if (cp >= 0x3000 && cp <= 0x303F) return 1; /* CJK punctuation & ideographic space */
    if (cp == 0xFEFF || cp == 0xFFFD) return 1; /* BOM / replacement */
    if (cp >= 0xFF01 && cp <= 0xFF0F) return 1; /* Fullwidth punctuation */
    if (cp >= 0xFF1A && cp <= 0xFF20) return 1;
    if (cp >= 0xFF3B && cp <= 0xFF40) return 1;
    if (cp >= 0xFF5B && cp <= 0xFF65) return 1;
    return 0;
}

/* Maps a Latin-1 Supplement or Latin Extended-A/B codepoint to 1-2 ASCII chars.
 * Returns number of bytes written to dst (0 if unhandled). */
static size_t k93_fold_latin_cp(uint32_t cp, char dst[4]) {
    switch (cp) {
        /* Latin-1 Supplement (0x00C0..0x00FF) */
        case 0x00C0: case 0x00C1: case 0x00C2: case 0x00C3: case 0x00C4: case 0x00C5:
        case 0x00E0: case 0x00E1: case 0x00E2: case 0x00E3: case 0x00E4: case 0x00E5:
            dst[0] = 'a'; return 1;
        case 0x00C6: case 0x00E6:
            dst[0] = 'a'; dst[1] = 'e'; return 2;
        case 0x00C7: case 0x00E7:
            dst[0] = 'c'; return 1;
        case 0x00C8: case 0x00C9: case 0x00CA: case 0x00CB:
        case 0x00E8: case 0x00E9: case 0x00EA: case 0x00EB:
            dst[0] = 'e'; return 1;
        case 0x00CC: case 0x00CD: case 0x00CE: case 0x00CF:
        case 0x00EC: case 0x00ED: case 0x00EE: case 0x00EF:
            dst[0] = 'i'; return 1;
        case 0x00D0: case 0x00F0:
            dst[0] = 'd'; return 1;
        case 0x00D1: case 0x00F1:
            dst[0] = 'n'; return 1;
        case 0x00D2: case 0x00D3: case 0x00D4: case 0x00D5: case 0x00D6: case 0x00D8:
        case 0x00F2: case 0x00F3: case 0x00F4: case 0x00F5: case 0x00F6: case 0x00F8:
            dst[0] = 'o'; return 1;
        case 0x00D9: case 0x00DA: case 0x00DB: case 0x00DC:
        case 0x00F9: case 0x00FA: case 0x00FB: case 0x00FC:
            dst[0] = 'u'; return 1;
        case 0x00DD: case 0x00FD: case 0x00FF:
            dst[0] = 'y'; return 1;
        case 0x00DE: case 0x00FE:
            dst[0] = 't'; dst[1] = 'h'; return 2;
        case 0x00DF: case 0x1E9E: /* German sharp s */
            dst[0] = 's'; dst[1] = 's'; return 2;

        /* Latin Extended-A (0x0100..0x017F) including all Polish diacritics */
        case 0x0100: case 0x0101: case 0x0102: case 0x0103: case 0x0104: case 0x0105:
            dst[0] = 'a'; return 1;
        case 0x0106: case 0x0107: case 0x0108: case 0x0109: case 0x010A: case 0x010B:
        case 0x010C: case 0x010D:
            dst[0] = 'c'; return 1;
        case 0x010E: case 0x010F: case 0x0110: case 0x0111:
            dst[0] = 'd'; return 1;
        case 0x0112: case 0x0113: case 0x0114: case 0x0115: case 0x0116: case 0x0117:
        case 0x0118: case 0x0119: case 0x011A: case 0x011B:
            dst[0] = 'e'; return 1;
        case 0x011C: case 0x011D: case 0x011E: case 0x011F: case 0x0120: case 0x0121:
        case 0x0122: case 0x0123:
            dst[0] = 'g'; return 1;
        case 0x0124: case 0x0125: case 0x0126: case 0x0127:
            dst[0] = 'h'; return 1;
        case 0x0128: case 0x0129: case 0x012A: case 0x012B: case 0x012C: case 0x012D:
        case 0x012E: case 0x012F: case 0x0130: case 0x0131:
            dst[0] = 'i'; return 1;
        case 0x0132: case 0x0133:
            dst[0] = 'i'; dst[1] = 'j'; return 2;
        case 0x0134: case 0x0135:
            dst[0] = 'j'; return 1;
        case 0x0136: case 0x0137: case 0x0138:
            dst[0] = 'k'; return 1;
        case 0x0139: case 0x013A: case 0x013B: case 0x013C: case 0x013D: case 0x013E:
        case 0x013F: case 0x0140: case 0x0141: case 0x0142: /* Polish L-stroke / l-stroke */
            dst[0] = 'l'; return 1;
        case 0x0143: case 0x0144: case 0x0145: case 0x0146: case 0x0147: case 0x0148:
        case 0x0149: case 0x014A: case 0x014B:
            dst[0] = 'n'; return 1;
        case 0x014C: case 0x014D: case 0x014E: case 0x014F: case 0x0150: case 0x0151:
            dst[0] = 'o'; return 1;
        case 0x0152: case 0x0153:
            dst[0] = 'o'; dst[1] = 'e'; return 2;
        case 0x0154: case 0x0155: case 0x0156: case 0x0157: case 0x0158: case 0x0159:
            dst[0] = 'r'; return 1;
        case 0x015A: case 0x015B: case 0x015C: case 0x015D: case 0x015E: case 0x015F:
        case 0x0160: case 0x0161: case 0x017F: case 0x0218: case 0x0219:
            dst[0] = 's'; return 1;
        case 0x0162: case 0x0163: case 0x0164: case 0x0165: case 0x0166: case 0x0167:
        case 0x021A: case 0x021B:
            dst[0] = 't'; return 1;
        case 0x0168: case 0x0169: case 0x016A: case 0x016B: case 0x016C: case 0x016D:
        case 0x016E: case 0x016F: case 0x0170: case 0x0171: case 0x0172: case 0x0173:
            dst[0] = 'u'; return 1;
        case 0x0174: case 0x0175:
            dst[0] = 'w'; return 1;
        case 0x0176: case 0x0177: case 0x0178:
            dst[0] = 'y'; return 1;
        case 0x0179: case 0x017A: case 0x017B: case 0x017C: case 0x017D: case 0x017E:
            dst[0] = 'z'; return 1;
        default:
            return 0;
    }
}

size_t k93_fold_utf8(const char *src, char *out_buf, size_t out_cap) {
    if (out_buf == NULL || out_cap == 0) {
        return 0;
    }
    out_buf[0] = '\0';
    if (src == NULL || src[0] == '\0') {
        return 0;
    }

    const unsigned char *p = (const unsigned char *)src;
    size_t out_len = 0;
    size_t max_len = out_cap - 1;
    int pending_space = 0;

    while (*p != '\0') {
        uint32_t cp = 0;
        size_t adv = k93_utf8_decode_one(p, &cp);
        if (adv == 0) break;
        p += adv;

        if (k93_is_combining_mark(cp)) {
            continue;
        }

        if (k93_is_unicode_sep_or_punct(cp)) {
            if (out_len > 0) {
                pending_space = 1;
            }
            continue;
        }

        char piece[4];
        size_t piece_len = 0;

        if (cp <= 0x7F) {
            if (cp >= 'A' && cp <= 'Z') {
                cp += ('a' - 'A');
            }
            piece[0] = (char)cp;
            piece_len = 1;
        } else {
            piece_len = k93_fold_latin_cp(cp, piece);
            if (piece_len == 0) {
                /* Cyrillic folding */
                if (cp == 0x0401 || cp == 0x0451) {
                    /* Yo / yo -> Cyrillic small ie (U+0435) */
                    cp = 0x0435;
                } else if (cp >= 0x0410 && cp <= 0x042F) {
                    cp += 0x20;
                } else if (cp >= 0x0400 && cp <= 0x040F) {
                    cp += 0x50;
                } else if (cp == 0x0490) {
                    cp = 0x0491;
                } else if (cp >= 0x0460 && cp <= 0x04FF && (cp & 1u) == 0) {
                    /* Extended Cyrillic uppercase pairs are even -> odd */
                    cp += 1;
                } else if (cp >= 0x0391 && cp <= 0x03AB) {
                    /* Greek uppercase -> lowercase */
                    cp += 0x20;
                }
                piece_len = k93_utf8_encode_one(cp, piece);
            }
        }

        if (piece_len == 0) continue;

        size_t need = piece_len + (pending_space ? 1u : 0u);
        if (out_len + need > max_len) {
            break;
        }
        if (pending_space) {
            out_buf[out_len++] = ' ';
            pending_space = 0;
        }
        memcpy(out_buf + out_len, piece, piece_len);
        out_len += piece_len;
    }

    out_buf[out_len] = '\0';
    return out_len;
}

size_t k93_fts4_build_prefix_query(const char *raw_query, char *out_buf, size_t out_cap) {
    if (out_buf == NULL || out_cap == 0) {
        return 0;
    }
    out_buf[0] = '\0';
    if (raw_query == NULL || raw_query[0] == '\0') {
        return 0;
    }

    char folded[512];
    size_t flen = k93_fold_utf8(raw_query, folded, sizeof(folded));
    if (flen == 0) {
        return 0;
    }

    size_t out_len = 0;
    size_t max_len = out_cap - 1;
    const char *p = folded;
    while (*p != '\0') {
        while (*p == ' ') p++;
        if (*p == '\0') break;
        const char *tok_start = p;
        while (*p != '\0' && *p != ' ') p++;
        size_t tok_len = (size_t)(p - tok_start);
        if (tok_len == 0) continue;

        size_t need = tok_len + 1u + (out_len > 0 ? 1u : 0u); /* [space] + token + '*' */
        if (out_len + need > max_len) {
            break;
        }
        if (out_len > 0) {
            out_buf[out_len++] = ' ';
        }
        memcpy(out_buf + out_len, tok_start, tok_len);
        out_len += tok_len;
        out_buf[out_len++] = '*';
    }

    out_buf[out_len] = '\0';
    return out_len;
}

static void k93_set_err(char *err_buf, size_t err_cap, const char *msg) {
    if (err_buf != NULL && err_cap > 0) {
        snprintf(err_buf, err_cap, "%s", msg ? msg : "unknown sqlite error");
    }
}

static int k93_exec_sql(sqlite3 *db, const char *sql, char *err_buf, size_t err_cap) {
    char *zerr = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &zerr);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, zerr ? zerr : sqlite3_errmsg(db));
        if (zerr) {
            sqlite3_free(zerr);
        }
    }
    return rc;
}

static int k93_table_has_column(sqlite3 *db, const char *table_name, const char *col_name) {
    char sql[128];
    snprintf(sql, sizeof(sql), "PRAGMA table_info(%s);", table_name);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return 0;
    }
    int found = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char *name = sqlite3_column_text(stmt, 1);
        if (name != NULL && strcmp((const char *)name, col_name) == 0) {
            found = 1;
            break;
        }
    }
    sqlite3_finalize(stmt);
    return found;
}

int k93_db_get_schema_version(sqlite3 *db) {
    if (db == NULL) {
        return -1;
    }
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        return -1;
    }
    int version = -1;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        version = sqlite3_column_int(stmt, 0);
    }
    sqlite3_finalize(stmt);
    return version;
}

static const char *k93_migration_v1_sql =
    "CREATE TABLE IF NOT EXISTS schema_meta ("
    "  key TEXT PRIMARY KEY,"
    "  value TEXT NOT NULL"
    ");"
    "CREATE TABLE IF NOT EXISTS books ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  path TEXT NOT NULL UNIQUE,"
    "  filename TEXT NOT NULL,"
    "  title TEXT NOT NULL,"
    "  author TEXT NOT NULL DEFAULT '',"
    "  language TEXT NOT NULL DEFAULT '',"
    "  format INTEGER NOT NULL DEFAULT 0,"
    "  file_size INTEGER NOT NULL DEFAULT 0,"
    "  file_mtime REAL NOT NULL DEFAULT 0,"
    "  partial_md5 TEXT NOT NULL DEFAULT '',"
    "  cover_path TEXT NOT NULL DEFAULT '',"
    "  total_pages INTEGER NOT NULL DEFAULT 0,"
    "  current_page INTEGER NOT NULL DEFAULT 0,"
    "  current_chapter INTEGER NOT NULL DEFAULT 0,"
    "  char_offset INTEGER NOT NULL DEFAULT 0,"
    "  progress REAL NOT NULL DEFAULT 0.0,"
    "  last_opened REAL NOT NULL DEFAULT 0,"
    "  added_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_books_last_opened ON books(last_opened DESC);"
    "CREATE INDEX IF NOT EXISTS idx_books_title ON books(title COLLATE NOCASE);"
    "CREATE TABLE IF NOT EXISTS bookmarks ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  page_index INTEGER NOT NULL DEFAULT 0,"
    "  chapter_index INTEGER NOT NULL DEFAULT 0,"
    "  char_offset INTEGER NOT NULL DEFAULT 0,"
    "  label TEXT NOT NULL DEFAULT '',"
    "  excerpt TEXT NOT NULL DEFAULT '',"
    "  created_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_bookmarks_book ON bookmarks(book_id, created_at DESC);"
    "CREATE TABLE IF NOT EXISTS highlights ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  chapter_index INTEGER NOT NULL DEFAULT 0,"
    "  char_offset INTEGER NOT NULL DEFAULT 0,"
    "  char_length INTEGER NOT NULL DEFAULT 0,"
    "  page_index INTEGER NOT NULL DEFAULT 0,"
    "  selected_text TEXT NOT NULL DEFAULT '',"
    "  note TEXT NOT NULL DEFAULT '',"
    "  color_hex TEXT NOT NULL DEFAULT '#FFE58F',"
    "  created_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_highlights_book ON highlights(book_id, chapter_index, char_offset);"
    "CREATE TABLE IF NOT EXISTS book_settings ("
    "  book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,"
    "  theme_mode INTEGER NOT NULL DEFAULT 0,"
    "  font_family TEXT NOT NULL DEFAULT 'Georgia',"
    "  font_size REAL NOT NULL DEFAULT 19.0,"
    "  line_height REAL NOT NULL DEFAULT 1.45,"
    "  margin_h REAL NOT NULL DEFAULT 44.0,"
    "  margin_v REAL NOT NULL DEFAULT 36.0,"
    "  text_alignment INTEGER NOT NULL DEFAULT 1,"
    "  pdf_crop_mode INTEGER NOT NULL DEFAULT 3,"
    "  reading_direction INTEGER NOT NULL DEFAULT 0,"
    "  two_page_spread INTEGER NOT NULL DEFAULT 0,"
    "  show_footer INTEGER NOT NULL DEFAULT 1,"
    "  updated_at REAL NOT NULL DEFAULT 0"
    ");"
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '1');"
    "PRAGMA user_version = 1;";

static const char *k93_migration_v2_sql =
    "CREATE TABLE IF NOT EXISTS chapter_cache ("
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  file_mtime REAL NOT NULL,"
    "  file_size INTEGER NOT NULL,"
    "  font_key TEXT NOT NULL,"
    "  viewport_key TEXT NOT NULL,"
    "  chapter_page_counts_json TEXT NOT NULL DEFAULT '[]',"
    "  total_pages INTEGER NOT NULL DEFAULT 0,"
    "  toc_json TEXT NOT NULL DEFAULT '[]',"
    "  updated_at REAL NOT NULL DEFAULT 0,"
    "  PRIMARY KEY (book_id, file_mtime, file_size, font_key, viewport_key)"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_chapter_cache_book ON chapter_cache(book_id);"
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '2');"
    "PRAGMA user_version = 2;";

static const char *k93_migration_v3_tables_sql =
    "CREATE TABLE IF NOT EXISTS dictionary_cache ("
    "  word TEXT NOT NULL,"
    "  lang TEXT NOT NULL,"
    "  phonetic TEXT NOT NULL DEFAULT '',"
    "  definitions_json TEXT NOT NULL DEFAULT '[]',"
    "  source TEXT NOT NULL DEFAULT '',"
    "  updated_at REAL NOT NULL DEFAULT 0,"
    "  PRIMARY KEY (word, lang)"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_dictionary_cache_updated ON dictionary_cache(updated_at DESC);";

static const char *k93_migration_v3_finalize_sql =
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '3');"
    "PRAGMA user_version = 3;";

static const char *k93_migration_v4_tables_sql =
    "CREATE TABLE IF NOT EXISTS audio_notes ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  timestamp_sec REAL NOT NULL DEFAULT 0.0,"
    "  chapter_index INTEGER NOT NULL DEFAULT 0,"
    "  chapter_title TEXT NOT NULL DEFAULT '',"
    "  note TEXT NOT NULL DEFAULT '',"
    "  created_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_audio_notes_book ON audio_notes(book_id, timestamp_sec ASC);";

static const char *k93_migration_v4_finalize_sql =
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '4');"
    "PRAGMA user_version = 4;";

static const char *k93_migration_v5_tables_sql =
    "CREATE TABLE IF NOT EXISTS collections ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  name TEXT NOT NULL UNIQUE,"
    "  created_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE TABLE IF NOT EXISTS book_collections ("
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,"
    "  PRIMARY KEY (book_id, collection_id)"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_book_collections_col ON book_collections(collection_id);"
    "CREATE TABLE IF NOT EXISTS custom_fonts ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  family_name TEXT NOT NULL DEFAULT '',"
    "  style_name TEXT NOT NULL DEFAULT '',"
    "  postscript_name TEXT NOT NULL UNIQUE,"
    "  file_path TEXT NOT NULL UNIQUE,"
    "  file_size INTEGER NOT NULL DEFAULT 0,"
    "  added_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_custom_fonts_family ON custom_fonts(family_name COLLATE NOCASE);"
    "CREATE VIRTUAL TABLE IF NOT EXISTS library_fts USING fts4(entity_type, book_id, folded_text, tokenize=simple);"
    "CREATE VIRTUAL TABLE IF NOT EXISTS active_book_fts USING fts4(chapter_idx, folded_body, tokenize=simple);";

static const char *k93_migration_v5_indexes_and_backfill_sql =
    "CREATE INDEX IF NOT EXISTS idx_books_series ON books(series_name COLLATE NOCASE, series_index ASC);"
    "CREATE INDEX IF NOT EXISTS idx_books_status ON books(reading_status);"
    "UPDATE books SET reading_status = CASE "
    "  WHEN progress >= 0.98 THEN 2 "
    "  WHEN progress > 0.0 OR last_opened > 0.0 THEN 1 "
    "  ELSE 0 END "
    "WHERE reading_status = 0 AND (progress > 0.0 OR last_opened > 0.0);"
    "UPDATE book_settings SET crop_mode = pdf_crop_mode "
    "WHERE crop_mode = 0 AND pdf_crop_mode != 0;";

static const char *k93_migration_v5_finalize_sql =
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '5');"
    "PRAGMA user_version = 5;";

static const char *k93_migration_v6_tables_sql =
    "CREATE TABLE IF NOT EXISTS page_stat_data ("
    "  book_id INTEGER NOT NULL,"
    "  page INTEGER NOT NULL,"
    "  start_ts INTEGER NOT NULL,"
    "  duration_s INTEGER NOT NULL,"
    "  total_pages INTEGER NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_page_stat_start_ts ON page_stat_data(start_ts);"
    "CREATE INDEX IF NOT EXISTS idx_page_stat_book_ts ON page_stat_data(book_id, start_ts);"
    "CREATE TABLE IF NOT EXISTS custom_opds_feeds ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  title TEXT NOT NULL,"
    "  url TEXT NOT NULL UNIQUE,"
    "  added_at INTEGER NOT NULL"
    ");";

static const char *k93_migration_v6_finalize_sql =
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '6');"
    "PRAGMA user_version = 6;";

static const char *k93_migration_v7_sql =
    "CREATE TABLE IF NOT EXISTS page_drawings ("
    "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
    "  book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,"
    "  page_index INTEGER NOT NULL DEFAULT 0,"
    "  tool INTEGER NOT NULL DEFAULT 0,"
    "  color_argb INTEGER NOT NULL DEFAULT 4279308561,"
    "  width_norm REAL NOT NULL DEFAULT 0.0035,"
    "  bbox_min_x REAL NOT NULL DEFAULT 0.0,"
    "  bbox_min_y REAL NOT NULL DEFAULT 0.0,"
    "  bbox_max_x REAL NOT NULL DEFAULT 1.0,"
    "  bbox_max_y REAL NOT NULL DEFAULT 1.0,"
    "  points_blob BLOB NOT NULL,"
    "  created_at REAL NOT NULL DEFAULT 0,"
    "  updated_at REAL NOT NULL DEFAULT 0"
    ");"
    "CREATE INDEX IF NOT EXISTS idx_page_drawings_book_page ON page_drawings(book_id, page_index);"
    "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('schema_version', '7');"
    "PRAGMA user_version = 7;";

static int k93_backfill_library_fts_v5(sqlite3 *db, char *err_buf, size_t err_cap) {
    int rc = k93_exec_sql(db, "DELETE FROM library_fts;", err_buf, err_cap);
    if (rc != SQLITE_OK) return rc;

    sqlite3_stmt *ins = NULL;
    rc = sqlite3_prepare_v2(db,
                            "INSERT INTO library_fts(entity_type, book_id, folded_text) VALUES(?, ?, ?);",
                            -1, &ins, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }

    char raw_buf[4096];
    char fold_buf[4096];

    /* 1. Backfill books */
    sqlite3_stmt *sel = NULL;
    rc = sqlite3_prepare_v2(db,
                            "SELECT id, title, author, series_name, tags, filename FROM books;",
                            -1, &sel, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        sqlite3_finalize(ins);
        return rc;
    }
    int step_rc = SQLITE_OK;
    while ((step_rc = sqlite3_step(sel)) == SQLITE_ROW) {
        sqlite3_int64 book_id = sqlite3_column_int64(sel, 0);
        const char *title = (const char *)sqlite3_column_text(sel, 1);
        const char *author = (const char *)sqlite3_column_text(sel, 2);
        const char *series = (const char *)sqlite3_column_text(sel, 3);
        const char *tags = (const char *)sqlite3_column_text(sel, 4);
        const char *fname = (const char *)sqlite3_column_text(sel, 5);
        snprintf(raw_buf, sizeof(raw_buf), "%s %s %s %s %s",
                 title ? title : "", author ? author : "",
                 series ? series : "", tags ? tags : "", fname ? fname : "");
        if (k93_fold_utf8(raw_buf, fold_buf, sizeof(fold_buf)) > 0) {
            sqlite3_reset(ins);
            sqlite3_bind_text(ins, 1, "book", -1, SQLITE_STATIC);
            sqlite3_bind_int64(ins, 2, book_id);
            sqlite3_bind_text(ins, 3, fold_buf, -1, SQLITE_TRANSIENT);
            int irc = sqlite3_step(ins);
            if (irc != SQLITE_DONE) {
                k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
                sqlite3_finalize(sel);
                sqlite3_finalize(ins);
                return irc;
            }
        }
    }
    sqlite3_finalize(sel);
    if (step_rc != SQLITE_DONE) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        sqlite3_finalize(ins);
        return step_rc;
    }

    /* 2. Backfill highlights & notes */
    sel = NULL;
    rc = sqlite3_prepare_v2(db,
                            "SELECT book_id, selected_text, note FROM highlights;",
                            -1, &sel, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        sqlite3_finalize(ins);
        return rc;
    }
    while ((step_rc = sqlite3_step(sel)) == SQLITE_ROW) {
        sqlite3_int64 book_id = sqlite3_column_int64(sel, 0);
        const char *sel_txt = (const char *)sqlite3_column_text(sel, 1);
        const char *note_txt = (const char *)sqlite3_column_text(sel, 2);
        if (sel_txt && k93_fold_utf8(sel_txt, fold_buf, sizeof(fold_buf)) > 0) {
            sqlite3_reset(ins);
            sqlite3_bind_text(ins, 1, "highlight", -1, SQLITE_STATIC);
            sqlite3_bind_int64(ins, 2, book_id);
            sqlite3_bind_text(ins, 3, fold_buf, -1, SQLITE_TRANSIENT);
            int irc = sqlite3_step(ins);
            if (irc != SQLITE_DONE) {
                k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
                sqlite3_finalize(sel);
                sqlite3_finalize(ins);
                return irc;
            }
        }
        if (note_txt && k93_fold_utf8(note_txt, fold_buf, sizeof(fold_buf)) > 0) {
            sqlite3_reset(ins);
            sqlite3_bind_text(ins, 1, "note", -1, SQLITE_STATIC);
            sqlite3_bind_int64(ins, 2, book_id);
            sqlite3_bind_text(ins, 3, fold_buf, -1, SQLITE_TRANSIENT);
            int irc = sqlite3_step(ins);
            if (irc != SQLITE_DONE) {
                k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
                sqlite3_finalize(sel);
                sqlite3_finalize(ins);
                return irc;
            }
        }
    }
    sqlite3_finalize(sel);
    if (step_rc != SQLITE_DONE) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        sqlite3_finalize(ins);
        return step_rc;
    }

    /* 3. Backfill audio_notes */
    sel = NULL;
    rc = sqlite3_prepare_v2(db,
                            "SELECT book_id, chapter_title, note FROM audio_notes;",
                            -1, &sel, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        sqlite3_finalize(ins);
        return rc;
    }
    while ((step_rc = sqlite3_step(sel)) == SQLITE_ROW) {
        sqlite3_int64 book_id = sqlite3_column_int64(sel, 0);
        const char *chap = (const char *)sqlite3_column_text(sel, 1);
        const char *note_txt = (const char *)sqlite3_column_text(sel, 2);
        snprintf(raw_buf, sizeof(raw_buf), "%s %s",
                 chap ? chap : "", note_txt ? note_txt : "");
        if (k93_fold_utf8(raw_buf, fold_buf, sizeof(fold_buf)) > 0) {
            sqlite3_reset(ins);
            sqlite3_bind_text(ins, 1, "audio_note", -1, SQLITE_STATIC);
            sqlite3_bind_int64(ins, 2, book_id);
            sqlite3_bind_text(ins, 3, fold_buf, -1, SQLITE_TRANSIENT);
            int irc = sqlite3_step(ins);
            if (irc != SQLITE_DONE) {
                k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
                sqlite3_finalize(sel);
                sqlite3_finalize(ins);
                return irc;
            }
        }
    }
    sqlite3_finalize(sel);
    if (step_rc != SQLITE_DONE) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        sqlite3_finalize(ins);
        return step_rc;
    }

    sqlite3_finalize(ins);
    return SQLITE_OK;
}

int k93_db_apply_migrations(sqlite3 *db, char *err_buf, size_t err_cap) {
    if (db == NULL) {
        k93_set_err(err_buf, err_cap, "db handle is NULL");
        return SQLITE_MISUSE;
    }

    int rc = k93_exec_sql(db, "PRAGMA foreign_keys = ON;", err_buf, err_cap);
    if (rc != SQLITE_OK) return rc;

    /* Enforce 1 MB SQLite page cache cap & file-backed temp store on 512 MB iPad 2 */
    rc = k93_exec_sql(db, "PRAGMA cache_size = -1024;", err_buf, err_cap);
    if (rc != SQLITE_OK) return rc;

    (void)sqlite3_exec(db, "PRAGMA temp_store = FILE;", NULL, NULL, NULL);

    sqlite3_busy_timeout(db, 5000);

    /* Best-effort WAL mode; ignore failure on read-only or in-memory DBs */
    (void)sqlite3_exec(db, "PRAGMA journal_mode = WAL;", NULL, NULL, NULL);

    int version = k93_db_get_schema_version(db);
    if (version < 0) {
        k93_set_err(err_buf, err_cap, "failed to read PRAGMA user_version");
        return SQLITE_ERROR;
    }

    if (version < 1) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v1_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 2) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v2_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 3) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v3_tables_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        if (!k93_table_has_column(db, "books", "duration_sec")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE books ADD COLUMN duration_sec REAL NOT NULL DEFAULT 0.0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        if (!k93_table_has_column(db, "books", "last_position_sec")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE books ADD COLUMN last_position_sec REAL NOT NULL DEFAULT 0.0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        rc = k93_exec_sql(db, k93_migration_v3_finalize_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 4) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v4_tables_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        if (!k93_table_has_column(db, "books", "playback_rate")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE books ADD COLUMN playback_rate REAL NOT NULL DEFAULT 1.0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        if (!k93_table_has_column(db, "bookmarks", "timestamp_sec")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE bookmarks ADD COLUMN timestamp_sec REAL NOT NULL DEFAULT -1.0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        if (!k93_table_has_column(db, "book_settings", "column_mode")) {
            rc = k93_exec_sql(db,
                              "ALTER TABLE book_settings ADD COLUMN column_mode INTEGER NOT NULL DEFAULT 0;",
                              err_buf,
                              err_cap);
            if (rc != SQLITE_OK) {
                (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                return rc;
            }
        }

        rc = k93_exec_sql(db, k93_migration_v4_finalize_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 5) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v5_tables_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        static const struct {
            const char *table;
            const char *col;
            const char *ddl;
        } v5_cols[] = {
            { "books", "series_name",    "ALTER TABLE books ADD COLUMN series_name TEXT NOT NULL DEFAULT '';" },
            { "books", "series_index",   "ALTER TABLE books ADD COLUMN series_index REAL NOT NULL DEFAULT 0.0;" },
            { "books", "reading_status", "ALTER TABLE books ADD COLUMN reading_status INTEGER NOT NULL DEFAULT 0;" },
            { "books", "tags",           "ALTER TABLE books ADD COLUMN tags TEXT NOT NULL DEFAULT '';" },
            { "books", "folder_relpath", "ALTER TABLE books ADD COLUMN folder_relpath TEXT NOT NULL DEFAULT '';" },
            { "book_settings", "crop_mode",       "ALTER TABLE book_settings ADD COLUMN crop_mode INTEGER NOT NULL DEFAULT 0;" },
            { "book_settings", "odd_crop",        "ALTER TABLE book_settings ADD COLUMN odd_crop TEXT NOT NULL DEFAULT '';" },
            { "book_settings", "even_crop",       "ALTER TABLE book_settings ADD COLUMN even_crop TEXT NOT NULL DEFAULT '';" },
            { "book_settings", "article_flow",    "ALTER TABLE book_settings ADD COLUMN article_flow INTEGER NOT NULL DEFAULT 0;" },
            { "book_settings", "zoom_lock",       "ALTER TABLE book_settings ADD COLUMN zoom_lock INTEGER NOT NULL DEFAULT 0;" },
            { "book_settings", "scan_contrast",   "ALTER TABLE book_settings ADD COLUMN scan_contrast REAL NOT NULL DEFAULT 1.0;" },
            { "book_settings", "scan_white_clip", "ALTER TABLE book_settings ADD COLUMN scan_white_clip INTEGER NOT NULL DEFAULT 255;" },
            { "book_settings", "ink_boldness",    "ALTER TABLE book_settings ADD COLUMN ink_boldness INTEGER NOT NULL DEFAULT 0;" }
        };

        for (size_t i = 0; i < sizeof(v5_cols) / sizeof(v5_cols[0]); i++) {
            if (!k93_table_has_column(db, v5_cols[i].table, v5_cols[i].col)) {
                rc = k93_exec_sql(db, v5_cols[i].ddl, err_buf, err_cap);
                if (rc != SQLITE_OK) {
                    (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                    return rc;
                }
            }
        }

        rc = k93_exec_sql(db, k93_migration_v5_indexes_and_backfill_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_backfill_library_fts_v5(db, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, k93_migration_v5_finalize_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 6) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v6_tables_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        static const struct {
            const char *table;
            const char *col;
            const char *ddl;
        } v6_cols[] = {
            { "book_settings", "hyphenation_enabled",       "ALTER TABLE book_settings ADD COLUMN hyphenation_enabled INTEGER NOT NULL DEFAULT 1;" },
            { "book_settings", "override_publisher_styles", "ALTER TABLE book_settings ADD COLUMN override_publisher_styles INTEGER NOT NULL DEFAULT 0;" },
            { "book_settings", "paragraph_spacing",         "ALTER TABLE book_settings ADD COLUMN paragraph_spacing REAL NOT NULL DEFAULT 0.4;" },
            { "book_settings", "first_line_indent",         "ALTER TABLE book_settings ADD COLUMN first_line_indent REAL NOT NULL DEFAULT 0.0;" },
            { "book_settings", "paired_audio_book_id",      "ALTER TABLE book_settings ADD COLUMN paired_audio_book_id INTEGER NOT NULL DEFAULT 0;" }
        };

        for (size_t i = 0; i < sizeof(v6_cols) / sizeof(v6_cols[0]); i++) {
            if (!k93_table_has_column(db, v6_cols[i].table, v6_cols[i].col)) {
                rc = k93_exec_sql(db, v6_cols[i].ddl, err_buf, err_cap);
                if (rc != SQLITE_OK) {
                    (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
                    return rc;
                }
            }
        }

        rc = k93_exec_sql(db, k93_migration_v6_finalize_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    if (version < 7) {
        rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
        if (rc != SQLITE_OK) return rc;

        rc = k93_exec_sql(db, k93_migration_v7_sql, err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }

        rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
        if (rc != SQLITE_OK) {
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    return SQLITE_OK;
}

int k93_db_backup_file(sqlite3 *src_db, const char *dest_path, char *err_buf, size_t err_cap) {
    if (src_db == NULL || dest_path == NULL || dest_path[0] == '\0') {
        k93_set_err(err_buf, err_cap, "invalid arguments to k93_db_backup_file");
        return SQLITE_MISUSE;
    }

    /* Remove any stale destination file or WAL/SHM sidecars before writing snapshot */
    (void)unlink(dest_path);
    size_t dlen = strlen(dest_path);
    if (dlen < 960) {
        char sidecar[1024];
        snprintf(sidecar, sizeof(sidecar), "%s-wal", dest_path);
        (void)unlink(sidecar);
        snprintf(sidecar, sizeof(sidecar), "%s-shm", dest_path);
        (void)unlink(sidecar);
    }

    sqlite3 *dst_db = NULL;
    int rc = sqlite3_open_v2(dest_path, &dst_db,
                             SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL);
    if (rc != SQLITE_OK || dst_db == NULL) {
        k93_set_err(err_buf, err_cap, dst_db ? sqlite3_errmsg(dst_db) : "failed to open backup destination");
        if (dst_db != NULL) {
            sqlite3_close(dst_db);
        }
        return (rc != SQLITE_OK) ? rc : SQLITE_CANTOPEN;
    }

    (void)sqlite3_exec(dst_db, "PRAGMA cache_size = -1024;", NULL, NULL, NULL);
    sqlite3_busy_timeout(dst_db, 5000);

    sqlite3_backup *bk = sqlite3_backup_init(dst_db, "main", src_db, "main");
    if (bk == NULL) {
        int err_code = sqlite3_errcode(dst_db);
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(dst_db));
        sqlite3_close(dst_db);
        (void)unlink(dest_path);
        return (err_code != SQLITE_OK) ? err_code : SQLITE_ERROR;
    }

    int busy_retries = 0;
    do {
        rc = sqlite3_backup_step(bk, 64);
        if (rc == SQLITE_BUSY || rc == SQLITE_LOCKED) {
            if (++busy_retries > 200) {
                break;
            }
            sqlite3_sleep(5);
        } else {
            busy_retries = 0;
        }
    } while (rc == SQLITE_OK || rc == SQLITE_BUSY || rc == SQLITE_LOCKED);

    int finish_rc = sqlite3_backup_finish(bk);
    if (rc != SQLITE_DONE) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(dst_db));
        sqlite3_close(dst_db);
        (void)unlink(dest_path);
        return (rc != SQLITE_OK) ? rc : SQLITE_ERROR;
    }
    if (finish_rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(dst_db));
        sqlite3_close(dst_db);
        (void)unlink(dest_path);
        return finish_rc;
    }

    /*
     * Switch snapshot journal_mode to DELETE before closing so WAL header bytes
     * copied from a live WAL source DB do not leave a standalone snapshot requiring
     * -shm creation when opened SQLITE_OPEN_READONLY on SQLite 3.8.5.
     */
    (void)sqlite3_exec(dst_db, "PRAGMA journal_mode = DELETE;", NULL, NULL, NULL);
    sqlite3_close(dst_db);

    if (dlen < 960) {
        char sidecar[1024];
        snprintf(sidecar, sizeof(sidecar), "%s-wal", dest_path);
        (void)unlink(sidecar);
        snprintf(sidecar, sizeof(sidecar), "%s-shm", dest_path);
        (void)unlink(sidecar);
    }
    return SQLITE_OK;
}

int k93_db_verify_integrity(const char *sqlite_path, char *err_buf, size_t err_cap) {
    if (err_buf && err_cap > 0) {
        err_buf[0] = '\0';
    }
    if (sqlite_path == NULL || sqlite_path[0] == '\0') {
        k93_set_err(err_buf, err_cap, "sqlite_path is empty");
        return SQLITE_MISUSE;
    }

    sqlite3 *db = NULL;
    int used_rw_fallback = 0;
    int rc = sqlite3_open_v2(sqlite_path, &db, SQLITE_OPEN_READONLY, NULL);
    if (rc != SQLITE_OK || db == NULL) {
        if (db != NULL) {
            sqlite3_close(db);
            db = NULL;
        }
        rc = sqlite3_open_v2(sqlite_path, &db, SQLITE_OPEN_READWRITE, NULL);
        if (rc != SQLITE_OK || db == NULL) {
            k93_set_err(err_buf, err_cap, db ? sqlite3_errmsg(db) : "failed to open sqlite file");
            if (db != NULL) {
                sqlite3_close(db);
            }
            return (rc != SQLITE_OK) ? rc : SQLITE_CANTOPEN;
        }
        used_rw_fallback = 1;
    }

    (void)sqlite3_exec(db, "PRAGMA cache_size = -1024;", NULL, NULL, NULL);

    sqlite3_stmt *stmt = NULL;
    rc = sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, NULL);
    if (rc != SQLITE_OK && !used_rw_fallback &&
        (rc == SQLITE_CANTOPEN || rc == 8 /* SQLITE_READONLY */ || rc == 10 /* SQLITE_IOERR */)) {
        /*
         * SQLite 3.8.5 returns SQLITE_CANTOPEN when reading a WAL-header DB opened
         * SQLITE_OPEN_READONLY without an existing -shm file. Retry read-write
         * without creating new files so external WAL backups still validate cleanly.
         */
        sqlite3_close(db);
        db = NULL;
        rc = sqlite3_open_v2(sqlite_path, &db, SQLITE_OPEN_READWRITE, NULL);
        if (rc != SQLITE_OK || db == NULL) {
            k93_set_err(err_buf, err_cap, db ? sqlite3_errmsg(db) : "failed to reopen sqlite file");
            if (db != NULL) {
                sqlite3_close(db);
            }
            return (rc != SQLITE_OK) ? rc : SQLITE_CANTOPEN;
        }
        used_rw_fallback = 1;
        (void)sqlite3_exec(db, "PRAGMA cache_size = -1024;", NULL, NULL, NULL);
        rc = sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, NULL);
    }

    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        sqlite3_close(db);
        return rc;
    }

    int integrity_ok = 0;
    int row_count = 0;
    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        const unsigned char *txt = sqlite3_column_text(stmt, 0);
        row_count++;
        if (row_count == 1 && txt != NULL && strcasecmp((const char *)txt, "ok") == 0) {
            integrity_ok = 1;
        } else {
            integrity_ok = 0;
            k93_set_err(err_buf, err_cap, txt ? (const char *)txt : "integrity_check failed");
            break;
        }
    }
    sqlite3_finalize(stmt);

    if (!integrity_ok || row_count != 1) {
        if (err_buf && err_cap > 0 && err_buf[0] == '\0') {
            k93_set_err(err_buf, err_cap, "PRAGMA integrity_check did not return ok");
        }
        sqlite3_close(db);
        return SQLITE_CORRUPT;
    }

    int has_books = 0;
    rc = sqlite3_prepare_v2(db,
                            "SELECT name FROM sqlite_master WHERE type='table' AND name='books';",
                            -1, &stmt, NULL);
    if (rc == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            has_books = 1;
        }
        sqlite3_finalize(stmt);
    }

    if (used_rw_fallback) {
        (void)sqlite3_exec(db, "PRAGMA journal_mode = DELETE;", NULL, NULL, NULL);
    }
    sqlite3_close(db);

    if (used_rw_fallback && strlen(sqlite_path) < 960) {
        char sidecar[1024];
        snprintf(sidecar, sizeof(sidecar), "%s-wal", sqlite_path);
        (void)unlink(sidecar);
        snprintf(sidecar, sizeof(sidecar), "%s-shm", sqlite_path);
        (void)unlink(sidecar);
    }

    if (!has_books) {
        k93_set_err(err_buf, err_cap, "database missing core books table");
        return SQLITE_ERROR;
    }
    return SQLITE_OK;
}

/* =========================================================================
 * Zero-Cloud Reading Telemetry Ring Buffer & 90-Day Aggregate Queries (C99)
 * ========================================================================= */

void k93_stat_ring_init(K93PageStatRing *ring) {
    if (ring == NULL) return;
    memset(ring, 0, sizeof(*ring));
}

int k93_stat_clamp_dwell(int64_t elapsed_sec) {
    if (elapsed_sec < K93_STATS_MIN_DWELL_SEC) {
        return 0;
    }
    if (elapsed_sec > K93_STATS_MAX_DWELL_SEC) {
        return K93_STATS_MAX_DWELL_SEC;
    }
    return (int)elapsed_sec;
}

int k93_stat_ring_record_entry(K93PageStatRing *ring,
                               int64_t book_id,
                               int32_t page,
                               int64_t start_ts,
                               int64_t elapsed_sec,
                               int32_t total_pages) {
    if (ring == NULL || book_id <= 0) {
        return 0;
    }
    int clamped = k93_stat_clamp_dwell(elapsed_sec);
    if (clamped <= 0) {
        return (ring->count >= K93_STATS_FLUSH_THRESHOLD) ? 1 : 0;
    }

    if (ring->count >= K93_STATS_RING_CAPACITY) {
        memmove(&ring->entries[0],
                &ring->entries[1],
                (K93_STATS_RING_CAPACITY - 1) * sizeof(K93PageStatEntry));
        ring->count = K93_STATS_RING_CAPACITY - 1;
    }

    K93PageStatEntry *slot = &ring->entries[ring->count++];
    slot->book_id = book_id;
    slot->page = (page >= 0) ? page : 0;
    slot->start_ts = (start_ts > 0) ? start_ts : 0;
    slot->duration_s = (int32_t)clamped;
    slot->total_pages = (total_pages >= 0) ? total_pages : 0;

    return (ring->count >= K93_STATS_FLUSH_THRESHOLD) ? 1 : 0;
}

int k93_stat_ring_begin_page(K93PageStatRing *ring,
                             int64_t book_id,
                             int32_t page,
                             int32_t total_pages,
                             int64_t now_ts) {
    if (ring == NULL) {
        return 0;
    }
    int64_t ts = (now_ts > 0) ? now_ts : (int64_t)time(NULL);
    int needs_flush = 0;

    if (ring->active && ring->active_book_id > 0) {
        int64_t elapsed = ts - ring->active_start_ts;
        needs_flush = k93_stat_ring_record_entry(ring,
                                                 ring->active_book_id,
                                                 ring->active_page,
                                                 ring->active_start_ts,
                                                 elapsed,
                                                 ring->active_total_pages);
    }

    if (book_id > 0) {
        ring->active = 1;
        ring->active_book_id = book_id;
        ring->active_page = (page >= 0) ? page : 0;
        ring->active_total_pages = (total_pages >= 0) ? total_pages : 0;
        ring->active_start_ts = ts;
    } else {
        ring->active = 0;
        ring->active_book_id = 0;
        ring->active_page = 0;
        ring->active_total_pages = 0;
        ring->active_start_ts = 0;
    }

    return (needs_flush || ring->count >= K93_STATS_FLUSH_THRESHOLD) ? 1 : 0;
}

void k93_stat_ring_end_page(K93PageStatRing *ring, int64_t now_ts) {
    if (ring == NULL || !ring->active) {
        return;
    }
    int64_t ts = (now_ts > 0) ? now_ts : (int64_t)time(NULL);
    if (ring->active_book_id > 0) {
        int64_t elapsed = ts - ring->active_start_ts;
        (void)k93_stat_ring_record_entry(ring,
                                         ring->active_book_id,
                                         ring->active_page,
                                         ring->active_start_ts,
                                         elapsed,
                                         ring->active_total_pages);
    }
    ring->active = 0;
    ring->active_book_id = 0;
    ring->active_page = 0;
    ring->active_total_pages = 0;
    ring->active_start_ts = 0;
}

int k93_db_insert_page_stats(sqlite3 *db,
                             const K93PageStatEntry *entries,
                             size_t count,
                             char *err_buf,
                             size_t err_cap) {
    if (db == NULL) {
        k93_set_err(err_buf, err_cap, "db handle is NULL");
        return SQLITE_MISUSE;
    }
    if (entries == NULL || count == 0) {
        return SQLITE_OK;
    }

    int rc = k93_exec_sql(db, "BEGIN IMMEDIATE;", err_buf, err_cap);
    if (rc != SQLITE_OK) return rc;

    const char *sql =
        "INSERT INTO page_stat_data(book_id, page, start_ts, duration_s, total_pages) "
        "VALUES(?, ?, ?, ?, ?);";
    sqlite3_stmt *stmt = NULL;
    rc = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
        return rc;
    }

    for (size_t i = 0; i < count; i++) {
        const K93PageStatEntry *e = &entries[i];
        if (e->book_id <= 0 || e->duration_s <= 0) {
            continue;
        }
        sqlite3_reset(stmt);
        sqlite3_bind_int64(stmt, 1, e->book_id);
        sqlite3_bind_int(stmt, 2, (int)e->page);
        sqlite3_bind_int64(stmt, 3, e->start_ts);
        sqlite3_bind_int(stmt, 4, (int)e->duration_s);
        sqlite3_bind_int(stmt, 5, (int)e->total_pages);
        rc = sqlite3_step(stmt);
        if (rc != SQLITE_DONE) {
            k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
            sqlite3_finalize(stmt);
            (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
            return rc;
        }
    }

    sqlite3_finalize(stmt);

    rc = k93_exec_sql(db, "COMMIT;", err_buf, err_cap);
    if (rc != SQLITE_OK) {
        (void)sqlite3_exec(db, "ROLLBACK;", NULL, NULL, NULL);
        return rc;
    }
    return SQLITE_OK;
}

int k93_stat_ring_flush_to_db(K93PageStatRing *ring,
                              sqlite3 *db,
                              int64_t now_ts,
                              int end_active,
                              char *err_buf,
                              size_t err_cap) {
    if (ring == NULL || db == NULL) {
        k93_set_err(err_buf, err_cap, "invalid arguments to k93_stat_ring_flush_to_db");
        return SQLITE_MISUSE;
    }
    if (end_active) {
        k93_stat_ring_end_page(ring, now_ts);
    }
    if (ring->count == 0) {
        return SQLITE_OK;
    }
    int rc = k93_db_insert_page_stats(db, ring->entries, ring->count, err_buf, err_cap);
    if (rc == SQLITE_OK) {
        ring->count = 0;
    }
    return rc;
}

int k93_db_query_reading_stats(sqlite3 *db,
                               int64_t now_ts,
                               K93ReadingStatsSummaryC *out_summary,
                               char *err_buf,
                               size_t err_cap) {
    if (db == NULL || out_summary == NULL) {
        k93_set_err(err_buf, err_cap, "invalid arguments to k93_db_query_reading_stats");
        return SQLITE_MISUSE;
    }
    memset(out_summary, 0, sizeof(*out_summary));

    int64_t ref_ts = (now_ts > 0) ? now_ts : (int64_t)time(NULL);
    int64_t today_day = ref_ts / 86400;
    int64_t today_start = today_day * 86400;
    int64_t tomorrow_start = (today_day + 1) * 86400;
    int64_t week_start = (today_day - 6) * 86400;
    int64_t window90_start = (today_day - 89) * 86400;

    sqlite3_stmt *stmt = NULL;
    int rc = SQLITE_OK;

    /* 1. Total, Today, and Last-7-Days reading duration */
    const char *totals_sql =
        "SELECT "
        "  COALESCE(SUM(duration_s), 0), "
        "  COALESCE(SUM(CASE WHEN start_ts >= ?1 AND start_ts < ?2 THEN duration_s ELSE 0 END), 0), "
        "  COALESCE(SUM(CASE WHEN start_ts >= ?3 AND start_ts < ?2 THEN duration_s ELSE 0 END), 0) "
        "FROM page_stat_data "
        "WHERE duration_s > 0;";
    rc = sqlite3_prepare_v2(db, totals_sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    sqlite3_bind_int64(stmt, 1, today_start);
    sqlite3_bind_int64(stmt, 2, tomorrow_start);
    sqlite3_bind_int64(stmt, 3, week_start);
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        out_summary->total_seconds = sqlite3_column_int64(stmt, 0);
        out_summary->today_seconds = (int32_t)sqlite3_column_int64(stmt, 1);
        out_summary->last7_days_seconds = (int32_t)sqlite3_column_int64(stmt, 2);
        out_summary->total_minutes = (double)out_summary->total_seconds / 60.0;
        out_summary->today_minutes = (double)out_summary->today_seconds / 60.0;
        out_summary->last7_days_minutes = (double)out_summary->last7_days_seconds / 60.0;
    }
    sqlite3_finalize(stmt);
    stmt = NULL;

    /* 2. Finished books count (reading_status == 2) */
    rc = sqlite3_prepare_v2(db,
                            "SELECT COUNT(*) FROM books WHERE reading_status = 2;",
                            -1, &stmt, NULL);
    if (rc == SQLITE_OK) {
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            out_summary->books_finished = (int32_t)sqlite3_column_int(stmt, 0);
        }
        sqlite3_finalize(stmt);
        stmt = NULL;
    }

    /* 3. Current & longest daily streak (UTC calendar days with > 0s reading) */
    const char *streak_sql =
        "SELECT DISTINCT (start_ts / 86400) AS day_num "
        "FROM page_stat_data "
        "WHERE duration_s > 0 AND start_ts >= 0 AND start_ts < ?1 "
        "ORDER BY day_num ASC;";
    rc = sqlite3_prepare_v2(db, streak_sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    sqlite3_bind_int64(stmt, 1, tomorrow_start);
    int32_t longest_streak = 0;
    int32_t current_run = 0;
    int64_t prev_day = -1;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        int64_t day = sqlite3_column_int64(stmt, 0);
        if (prev_day >= 0 && day == prev_day + 1) {
            current_run++;
        } else {
            current_run = 1;
        }
        if (current_run > longest_streak) {
            longest_streak = current_run;
        }
        prev_day = day;
    }
    sqlite3_finalize(stmt);
    stmt = NULL;

    out_summary->longest_streak_days = longest_streak;
    if (prev_day == today_day || prev_day == today_day - 1) {
        out_summary->current_streak_days = current_run;
    } else {
        out_summary->current_streak_days = 0;
    }

    /* 4. Up to 90 daily ISO buckets (UTC YYYY-MM-DD, ordered ASC) */
    const char *daily_sql =
        "SELECT strftime('%Y-%m-%d', start_ts, 'unixepoch') AS day_iso, "
        "       COALESCE(SUM(duration_s), 0) AS dur_s, "
        "       COUNT(*) AS page_cnt "
        "FROM page_stat_data "
        "WHERE duration_s > 0 AND start_ts >= ?1 AND start_ts < ?2 "
        "GROUP BY day_iso "
        "ORDER BY day_iso ASC "
        "LIMIT 90;";
    rc = sqlite3_prepare_v2(db, daily_sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    sqlite3_bind_int64(stmt, 1, window90_start);
    sqlite3_bind_int64(stmt, 2, tomorrow_start);
    while (sqlite3_step(stmt) == SQLITE_ROW && out_summary->daily_count < K93_STATS_MAX_DAILY_BUCKETS) {
        K93DailyStatBucket *b = &out_summary->daily[out_summary->daily_count++];
        const unsigned char *iso = sqlite3_column_text(stmt, 0);
        snprintf(b->date_iso, sizeof(b->date_iso), "%s", iso ? (const char *)iso : "");
        b->total_seconds = (int32_t)sqlite3_column_int64(stmt, 1);
        b->minutes = (double)b->total_seconds / 60.0;
        b->pages = (int32_t)sqlite3_column_int(stmt, 2);
    }
    sqlite3_finalize(stmt);
    stmt = NULL;

    /* 5. Top 8 books by total reading duration */
    const char *top_sql =
        "SELECT p.book_id, "
        "       COALESCE(b.title, ''), "
        "       COALESCE(b.author, ''), "
        "       COALESCE(SUM(p.duration_s), 0) AS dur_s, "
        "       COUNT(*) AS page_cnt "
        "FROM page_stat_data p "
        "LEFT JOIN books b ON b.id = p.book_id "
        "WHERE p.duration_s > 0 "
        "GROUP BY p.book_id "
        "ORDER BY dur_s DESC, p.book_id ASC "
        "LIMIT 8;";
    rc = sqlite3_prepare_v2(db, top_sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    while (sqlite3_step(stmt) == SQLITE_ROW && out_summary->top_book_count < K93_STATS_MAX_TOP_BOOKS) {
        K93TopBookStat *tb = &out_summary->top_books[out_summary->top_book_count++];
        tb->book_id = sqlite3_column_int64(stmt, 0);
        const unsigned char *title = sqlite3_column_text(stmt, 1);
        const unsigned char *author = sqlite3_column_text(stmt, 2);
        snprintf(tb->title, sizeof(tb->title), "%s", title ? (const char *)title : "");
        snprintf(tb->author, sizeof(tb->author), "%s", author ? (const char *)author : "");
        tb->total_seconds = (int32_t)sqlite3_column_int64(stmt, 3);
        tb->minutes = (double)tb->total_seconds / 60.0;
        tb->pages = (int32_t)sqlite3_column_int(stmt, 4);
    }
    sqlite3_finalize(stmt);

    return SQLITE_OK;
}

static int k93_is_valid_iso_date(const char *iso_date) {
    if (iso_date == NULL || strlen(iso_date) != 10) {
        return 0;
    }
    if (iso_date[4] != '-' || iso_date[7] != '-') {
        return 0;
    }
    for (int i = 0; i < 10; i++) {
        if (i == 4 || i == 7) continue;
        if (iso_date[i] < '0' || iso_date[i] > '9') {
            return 0;
        }
    }
    int year = (iso_date[0] - '0') * 1000 + (iso_date[1] - '0') * 100 +
               (iso_date[2] - '0') * 10 + (iso_date[3] - '0');
    int month = (iso_date[5] - '0') * 10 + (iso_date[6] - '0');
    int day = (iso_date[8] - '0') * 10 + (iso_date[9] - '0');
    if (year < 1970 || year > 2999) return 0;
    if (month < 1 || month > 12) return 0;
    if (day < 1 || day > 31) return 0;
    return 1;
}

int k93_db_reset_all_reading_stats(sqlite3 *db, char *err_buf, size_t err_cap) {
    if (db == NULL) {
        k93_set_err(err_buf, err_cap, "db handle is NULL");
        return SQLITE_MISUSE;
    }
    return k93_exec_sql(db, "DELETE FROM page_stat_data;", err_buf, err_cap);
}

int k93_db_reset_reading_stats_for_book(sqlite3 *db,
                                        int64_t book_id,
                                        char *err_buf,
                                        size_t err_cap) {
    if (db == NULL || book_id <= 0) {
        k93_set_err(err_buf, err_cap, "invalid arguments to k93_db_reset_reading_stats_for_book");
        return SQLITE_MISUSE;
    }
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, "DELETE FROM page_stat_data WHERE book_id=?;", -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    sqlite3_bind_int64(stmt, 1, book_id);
    rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    return SQLITE_OK;
}

int k93_db_delete_reading_stats_for_iso_date(sqlite3 *db,
                                             const char *iso_date,
                                             int *out_deleted_rows,
                                             char *err_buf,
                                             size_t err_cap) {
    if (out_deleted_rows != NULL) {
        *out_deleted_rows = 0;
    }
    if (db == NULL || !k93_is_valid_iso_date(iso_date)) {
        k93_set_err(err_buf, err_cap, "invalid ISO date (expected YYYY-MM-DD)");
        return SQLITE_MISUSE;
    }
    const char *sql =
        "DELETE FROM page_stat_data "
        "WHERE strftime('%Y-%m-%d', start_ts, 'unixepoch') = ?;";
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    sqlite3_bind_text(stmt, 1, iso_date, -1, SQLITE_TRANSIENT);
    rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    if (out_deleted_rows != NULL) {
        *out_deleted_rows = sqlite3_changes(db);
    }
    return SQLITE_OK;
}

int k93_db_query_daily_reading_stats(sqlite3 *db,
                                     size_t limit,
                                     K93DailyStatBucket *out_buckets,
                                     size_t *out_count,
                                     char *err_buf,
                                     size_t err_cap) {
    if (out_count != NULL) {
        *out_count = 0;
    }
    if (db == NULL || out_buckets == NULL || out_count == NULL || limit == 0) {
        k93_set_err(err_buf, err_cap, "invalid arguments to k93_db_query_daily_reading_stats");
        return SQLITE_MISUSE;
    }
    const char *sql =
        "SELECT strftime('%Y-%m-%d', start_ts, 'unixepoch') AS day_iso, "
        "       COALESCE(SUM(duration_s), 0) AS dur_s, "
        "       COUNT(*) AS page_cnt "
        "FROM page_stat_data "
        "WHERE duration_s > 0 AND start_ts >= 0 "
        "GROUP BY day_iso "
        "ORDER BY day_iso DESC "
        "LIMIT ?;";
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        k93_set_err(err_buf, err_cap, sqlite3_errmsg(db));
        return rc;
    }
    sqlite3_int64 limit64 = (limit > (size_t)INT32_MAX) ? (sqlite3_int64)INT32_MAX : (sqlite3_int64)limit;
    sqlite3_bind_int64(stmt, 1, limit64);
    size_t count = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW && count < limit) {
        K93DailyStatBucket *b = &out_buckets[count++];
        memset(b, 0, sizeof(*b));
        const unsigned char *iso = sqlite3_column_text(stmt, 0);
        snprintf(b->date_iso, sizeof(b->date_iso), "%s", iso ? (const char *)iso : "");
        b->total_seconds = (int32_t)sqlite3_column_int64(stmt, 1);
        b->minutes = (double)b->total_seconds / 60.0;
        b->pages = (int32_t)sqlite3_column_int(stmt, 2);
    }
    sqlite3_finalize(stmt);
    *out_count = count;
    return SQLITE_OK;
}

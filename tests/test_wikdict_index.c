#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93WikDictIndex.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

typedef struct {
    const char *src;
    const char *dst;
    const char *size_str;
    uint32_t    expected_kb;
} PinnedPair;

static const PinnedPair kPinnedPairs[] = {
    { "da", "nl", "89K",   89u    },
    { "de", "en", "12M",   12288u },
    { "en", "de", "4M",    4096u  },
    { "en", "es", "4M",    4096u  },
    { "en", "fr", "4M",    4096u  },
    { "en", "pl", "4M",    4096u  },
    { "en", "ru", "4M",    4096u  },
    { "es", "en", "964K",  964u   },
    { "pl", "de", "2M",    2048u  },
    { "pl", "en", "3M",    3072u  },
    { "ru", "en", "1M",    1024u  },
    { "ru", "pl", "347K",  347u   },
};

static const char *const kIso27[27] = {
    "bg", "ca", "cs", "da", "de", "el", "en", "es", "et",
    "fi", "fr", "ga", "id", "it", "ja", "ku", "la", "lt",
    "mg", "nl", "no", "pl", "pt", "ru", "sv", "tr", "zh"
};

static const char *lookup_pinned_size(const char *src, const char *dst) {
    size_t n = sizeof(kPinnedPairs) / sizeof(kPinnedPairs[0]);
    for (size_t i = 0; i < n; i++) {
        if (strcmp(kPinnedPairs[i].src, src) == 0 && strcmp(kPinnedPairs[i].dst, dst) == 0) {
            return kPinnedPairs[i].size_str;
        }
    }
    return NULL;
}

static char *build_synthetic_wikdict_html(size_t *out_len) {
    size_t cap = 65536;
    char *buf = (char *)malloc(cap);
    CHECK(buf != NULL, "malloc synthetic HTML");
    size_t pos = 0;

    pos += (size_t)snprintf(buf + pos, cap - pos,
        "<html>\n<head><title>Index of /dictionaries/stardict/</title></head>\n"
        "<body>\n<h1>Index of /dictionaries/stardict/</h1><hr><pre><a href=\"../\">../</a>\n"
        "<a href=\"README.txt\">README.txt</a>                                      26-Nov-2026 02:10                 512\n"
        "<a href=\"wikdict-eng-pol.zip\">wikdict-eng-pol.zip</a>                            26-Nov-2026 02:10                100K\n"
        "<a href=\"wikdict-en-pl.tar.gz\">wikdict-en-pl.tar.gz</a>                         26-Nov-2026 02:10                100K\n"
        "<a href=\"wikdict-12-34.zip\">wikdict-12-34.zip</a>                              26-Nov-2026 02:10                100K\n");

    /* Emit exactly 452 unique wikdict-[src]-[dst].zip rows matching nginx autoindex format.
     * Include all 12 pinned real-world pairs and explicitly omit fr-en (absent in 26-Nov-2026 index). */
    int emitted = 0;
    size_t pinned_n = sizeof(kPinnedPairs) / sizeof(kPinnedPairs[0]);
    for (size_t i = 0; i < pinned_n; i++) {
        pos += (size_t)snprintf(buf + pos, cap - pos,
            "<a href=\"wikdict-%s-%s.zip\">wikdict-%s-%s.zip</a>"
            "                                26-Nov-2026 04:12               %5s\n",
            kPinnedPairs[i].src, kPinnedPairs[i].dst,
            kPinnedPairs[i].src, kPinnedPairs[i].dst,
            kPinnedPairs[i].size_str);
        emitted++;
    }
    /* Duplicate entry to verify deduplication keeps exact count 452 */
    pos += (size_t)snprintf(buf + pos, cap - pos,
        "<a href=\"wikdict-en-pl.zip\">wikdict-en-pl.zip</a>"
        "                                26-Nov-2026 04:12                  4M\n");

    for (int s = 0; s < 27 && emitted < 452; s++) {
        for (int d = 0; d < 27 && emitted < 452; d++) {
            if (s == d) continue;
            const char *sc = kIso27[s];
            const char *dc = kIso27[d];
            if (strcmp(sc, "fr") == 0 && strcmp(dc, "en") == 0) continue;
            if (lookup_pinned_size(sc, dc) != NULL) continue;

            unsigned sz_k = 120u + (unsigned)((s * 31 + d * 17) % 1800);
            char sz_buf[16];
            if (sz_k >= 1024u) {
                snprintf(sz_buf, sizeof(sz_buf), "%uM", sz_k / 1024u);
            } else {
                snprintf(sz_buf, sizeof(sz_buf), "%uK", sz_k);
            }
            pos += (size_t)snprintf(buf + pos, cap - pos,
                "<a href=\"wikdict-%s-%s.zip\">wikdict-%s-%s.zip</a>"
                "                                26-Nov-2026 04:15               %5s\n",
                sc, dc, sc, dc, sz_buf);
            emitted++;
        }
    }
    CHECK(emitted == 452, "Expected to generate exactly 452 synthetic WikDict rows");

    pos += (size_t)snprintf(buf + pos, cap - pos, "</pre><hr></body>\n</html>\n");
    CHECK(pos < cap, "synthetic HTML buffer overflow");
    if (out_len) *out_len = pos;
    return buf;
}

int main(int argc, char **argv) {
    const char *tmp_dir = (argc >= 2 && argv[1][0] != '\0') ? argv[1] : "/tmp";

    /* 1. Struct size & RAM budget invariants */
    CHECK(sizeof(K93WikDictEntry) == 32u, "sizeof(K93WikDictEntry) must be exactly 32 bytes");
    CHECK(sizeof(K93WikDictIndex) <= 16384u, "sizeof(K93WikDictIndex) must be <= 16 KB RAM");
    CHECK(K93_WIKDICT_LANG_COUNT == 27u, "Expected 27 ISO-639-1 languages");

    /* 2. Static 27-entry ISO-639-1 English + native table */
    size_t lang_count = 0;
    const K93WikDictLanguage *langs = k93_wikdict_languages(&lang_count);
    CHECK(langs != NULL && lang_count == 27u, "k93_wikdict_languages must return 27 entries");
    for (int i = 0; i < 27; i++) {
        const K93WikDictLanguage *l = k93_wikdict_find_language(kIso27[i]);
        CHECK(l != NULL, "All 27 ISO-639-1 codes must resolve");
        CHECK(l->english != NULL && strlen(l->english) > 0, "English name non-empty");
        CHECK(l->native != NULL && strlen(l->native) > 0, "Native name non-empty");
    }
    CHECK(strcmp(k93_wikdict_lang_english("pl"), "Polish") == 0, "pl English == Polish");
    CHECK(strcmp(k93_wikdict_lang_native("pl"), "Polski") == 0, "pl Native == Polski");
    CHECK(strcmp(k93_wikdict_lang_english("ru"), "Russian") == 0, "ru English == Russian");
    CHECK(strcmp(k93_wikdict_lang_native("ru"), "\xd0\xa0\xd1\x83\xd1\x81\xd1\x81\xd0\xba\xd0\xb8\xd0\xb9") == 0,
          "ru Native == UTF-8 Russian");
    CHECK(k93_wikdict_find_language("xx") == NULL, "Unknown code returns NULL");

    /* 3. Build synthetic 452-pair download.wikdict.com HTML autoindex */
    size_t html_len = 0;
    char *html = build_synthetic_wikdict_html(&html_len);

    /* 3a. One-shot parse */
    K93WikDictIndex idx_oneshot;
    uint32_t cnt1 = k93_wikdict_parse_html(&idx_oneshot, html, html_len);
    CHECK(cnt1 == 452u && idx_oneshot.count == 452u, "One-shot parse must extract exactly 452 pairs");

    /* 3b. Adversarial 13-byte chunked streaming parse */
    K93WikDictIndex idx_stream;
    K93WikDictStreamParser parser;
    k93_wikdict_parser_init(&parser, &idx_stream);
    for (size_t off = 0; off < html_len; ) {
        size_t take = 13u;
        if (off + take > html_len) take = html_len - off;
        k93_wikdict_parser_feed(&parser, html + off, take);
        off += take;
    }
    k93_wikdict_parser_finish(&parser);
    CHECK(idx_stream.count == 452u, "13-byte chunked stream parse must extract exactly 452 pairs");
    CHECK(memcmp(idx_oneshot.entries, idx_stream.entries, 452u * sizeof(K93WikDictEntry)) == 0,
          "Streaming and one-shot parsed entries must match byte-for-byte");

    /* 3c. File streaming parse (4 KB stack buffer) */
    char html_path[512];
    snprintf(html_path, sizeof(html_path), "%s/test_wikdict_autoindex.html", tmp_dir);
    FILE *hfp = fopen(html_path, "wb");
    CHECK(hfp != NULL, "open temp HTML file");
    CHECK(fwrite(html, 1, html_len, hfp) == html_len, "write temp HTML file");
    fclose(hfp);
    free(html);

    K93WikDictIndex idx_file;
    int cnt_file = k93_wikdict_parse_html_file(&idx_file, html_path);
    CHECK(cnt_file == 452 && idx_file.count == 452u, "File stream parse must extract 452 pairs");
    remove(html_path);

    /* 4. Verify pinned entries, sizes, URLs, and absent fr-en */
    size_t pinned_n = sizeof(kPinnedPairs) / sizeof(kPinnedPairs[0]);
    for (size_t i = 0; i < pinned_n; i++) {
        char pair_str[8];
        snprintf(pair_str, sizeof(pair_str), "%s-%s", kPinnedPairs[i].src, kPinnedPairs[i].dst);
        int found = k93_wikdict_find_pair(&idx_stream, pair_str);
        CHECK(found >= 0 && (uint32_t)found < idx_stream.count, "Pinned pair must be present");
        const K93WikDictEntry *e = &idx_stream.entries[found];
        CHECK(strcmp(e->size_str, kPinnedPairs[i].size_str) == 0, "Pinned size_str mismatch");
        CHECK(e->size_kb == kPinnedPairs[i].expected_kb, "Pinned size_kb mismatch");
        CHECK(strcmp(e->date, "26-Nov-2026") == 0, "Date string mismatch");
    }
    CHECK(k93_wikdict_find_pair(&idx_stream, "fr-en") == -1, "Absent fr-en pair must return -1");
    CHECK(k93_wikdict_find_pair(&idx_stream, "EN-PL") >= 0, "Case-insensitive pair lookup EN-PL");

    int en_pl_idx = k93_wikdict_find_pair(&idx_stream, "en-pl");
    char fbuf[160];
    k93_wikdict_format_pair(&idx_stream.entries[en_pl_idx], fbuf, sizeof(fbuf));
    CHECK(strcmp(fbuf, "en-pl") == 0, "format_pair en-pl");
    k93_wikdict_format_url(&idx_stream.entries[en_pl_idx], fbuf, sizeof(fbuf));
    CHECK(strcmp(fbuf, "https://download.wikdict.com/dictionaries/stardict/wikdict-en-pl.zip") == 0,
          "format_url en-pl");
    k93_wikdict_format_title(&idx_stream.entries[en_pl_idx], fbuf, sizeof(fbuf));
    CHECK(strstr(fbuf, "English") != NULL && strstr(fbuf, "Polish") != NULL,
          "format_title includes English and Polish");

    /* 5. Search & UTF-8 case-insensitive filtering */
    uint16_t matches[K93_WIKDICT_MAX_ENTRIES];
    uint32_t n_all = k93_wikdict_filter(&idx_stream, "", matches, K93_WIKDICT_MAX_ENTRIES);
    CHECK(n_all == 452u, "Empty query returns all 452 entries");

    uint32_t n_pl_en = k93_wikdict_filter(&idx_stream, "Polish", matches, K93_WIKDICT_MAX_ENTRIES);
    uint32_t n_pl_nat = k93_wikdict_filter(&idx_stream, "polski", matches, K93_WIKDICT_MAX_ENTRIES);
    CHECK(n_pl_en > 10u && n_pl_en == n_pl_nat, "Polish and polski must match identical entries");

    uint32_t n_ru_en = k93_wikdict_filter(&idx_stream, "Russian", matches, K93_WIKDICT_MAX_ENTRIES);
    uint32_t n_ru_nat = k93_wikdict_filter(&idx_stream, "\xd1\x80\xd1\x83\xd1\x81\xd1\x81\xd0\xba\xd0\xb8\xd0\xb9",
                                           matches, K93_WIKDICT_MAX_ENTRIES);
    CHECK(n_ru_en > 10u && n_ru_en == n_ru_nat, "Russian and lowercase Cyrillic native name must match identically");

    uint32_t n_pair = k93_wikdict_filter(&idx_stream, "en-pl", matches, K93_WIKDICT_MAX_ENTRIES);
    CHECK(n_pair == 1u && (int)matches[0] == en_pl_idx, "Exact pair query en-pl must match 1 entry");

    uint32_t n_none = k93_wikdict_filter(&idx_stream, "klingon", matches, K93_WIKDICT_MAX_ENTRIES);
    CHECK(n_none == 0u, "Non-existent language must return 0 matches");

    /* 6. Binary cache save/load round-trip + 24h TTL + corruption detection */
    char bin_path[512];
    snprintf(bin_path, sizeof(bin_path), "%s/test_wikdict_index.bin", tmp_dir);
    idx_stream.fetched_at = 1795600000LL;
    CHECK(k93_wikdict_cache_save(&idx_stream, bin_path) == K93_WIKDICT_OK, "cache_save must succeed");

    K93WikDictIndex loaded;
    int rc_fresh = k93_wikdict_cache_load(&loaded, bin_path, 1795600000LL + 3600LL, K93_WIKDICT_CACHE_TTL_SECONDS);
    CHECK(rc_fresh == K93_WIKDICT_OK, "cache_load within 24h TTL must return OK");
    CHECK(loaded.count == 452u && loaded.fetched_at == idx_stream.fetched_at, "loaded header matches");
    CHECK(memcmp(loaded.entries, idx_stream.entries, 452u * sizeof(K93WikDictEntry)) == 0,
          "loaded entries match saved entries byte-for-byte");
    CHECK(k93_wikdict_is_cache_fresh(&loaded, 1795600000LL + 86400LL, K93_WIKDICT_CACHE_TTL_SECONDS) == 1,
          "Exact 24h boundary still fresh");

    K93WikDictIndex loaded_stale;
    int rc_stale = k93_wikdict_cache_load(&loaded_stale, bin_path, 1795600000LL + 86401LL, K93_WIKDICT_CACHE_TTL_SECONDS);
    CHECK(rc_stale == K93_WIKDICT_STALE, "cache_load past 24h TTL must return STALE");
    CHECK(loaded_stale.count == 452u, "stale cache still populates fallback entries");
    CHECK(k93_wikdict_is_cache_fresh(&loaded_stale, 1795600000LL + 86401LL, K93_WIKDICT_CACHE_TTL_SECONDS) == 0,
          "is_cache_fresh returns 0 after 24h TTL");

    /* Corrupt magic detection */
    FILE *cfp = fopen(bin_path, "r+b");
    CHECK(cfp != NULL, "reopen bin for corruption check");
    uint8_t bad_magic[4] = { 'B', 'A', 'D', '!' };
    CHECK(fwrite(bad_magic, 1, 4, cfp) == 4, "write bad magic");
    fclose(cfp);
    K93WikDictIndex loaded_bad;
    CHECK(k93_wikdict_cache_load(&loaded_bad, bin_path, 1795600000LL, K93_WIKDICT_CACHE_TTL_SECONDS) < 0,
          "corrupt magic must be rejected");
    remove(bin_path);

    printf("PASS: test_wikdict_index (452 pairs streamed, 27 ISO-639-1 EN+native, bin TTL round-trip, entry=%zuB, index=%zuB <= 16KB)\n",
           sizeof(K93WikDictEntry), sizeof(K93WikDictIndex));
    return 0;
}

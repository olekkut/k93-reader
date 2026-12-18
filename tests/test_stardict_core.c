#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "K93StarDictCore.h"
#include "miniz.h"

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

typedef struct {
    char word[128];
    char def[512];
    uint32_t offset;
    uint32_t size;
} test_entry_t;

typedef struct {
    char syn[64];
    uint32_t target_idx;
} test_syn_t;

static int cmp_entries(const void *a, const void *b) {
    const test_entry_t *ea = (const test_entry_t *)a;
    const test_entry_t *eb = (const test_entry_t *)b;
    return k93_stardict_strcmp(ea->word, eb->word);
}

static int cmp_syns(const void *a, const void *b) {
    const test_syn_t *sa = (const test_syn_t *)a;
    const test_syn_t *sb = (const test_syn_t *)b;
    return k93_stardict_strcmp(sa->syn, sb->syn);
}

static void write_be32(FILE *fp, uint32_t v) {
    uint8_t b[4] = {
        (uint8_t)((v >> 24) & 0xFF),
        (uint8_t)((v >> 16) & 0xFF),
        (uint8_t)((v >> 8) & 0xFF),
        (uint8_t)(v & 0xFF)
    };
    CHECK(fwrite(b, 1, 4, fp) == 4, "write_be32 failed");
}

static void write_le16(FILE *fp, uint16_t v) {
    uint8_t b[2] = { (uint8_t)(v & 0xFF), (uint8_t)((v >> 8) & 0xFF) };
    CHECK(fwrite(b, 1, 2, fp) == 2, "write_le16 failed");
}

static void write_le32(FILE *fp, uint32_t v) {
    uint8_t b[4] = {
        (uint8_t)(v & 0xFF),
        (uint8_t)((v >> 8) & 0xFF),
        (uint8_t)((v >> 16) & 0xFF),
        (uint8_t)((v >> 24) & 0xFF)
    };
    CHECK(fwrite(b, 1, 4, fp) == 4, "write_le32 failed");
}

static void write_gzip_file(const char *path, const uint8_t *raw, size_t raw_len) {
    size_t comp_len = 0;
    void *comp = tdefl_compress_mem_to_heap(raw, raw_len, &comp_len, TDEFL_DEFAULT_MAX_PROBES);
    CHECK(comp != NULL && comp_len > 0, "miniz raw deflate for .idx.gz failed");

    FILE *fp = fopen(path, "wb");
    CHECK(fp != NULL, "fopen .idx.gz failed");
    uint8_t hdr[10] = { 0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0, 0x03 };
    CHECK(fwrite(hdr, 1, sizeof(hdr), fp) == sizeof(hdr), "fwrite gzip hdr failed");
    CHECK(fwrite(comp, 1, comp_len, fp) == comp_len, "fwrite gzip body failed");
    mz_ulong crc = mz_crc32(MZ_CRC32_INIT, raw, raw_len);
    write_le32(fp, (uint32_t)crc);
    write_le32(fp, (uint32_t)(raw_len & 0xFFFFFFFFU));
    fclose(fp);
    mz_free(comp);
}

static void write_dictzip_file(const char *path, const uint8_t *raw, size_t raw_len, uint16_t chlen) {
    CHECK(chlen >= 256 && raw_len > 0, "invalid dictzip params");
    uint16_t chcnt = (uint16_t)((raw_len + chlen - 1) / chlen);
    CHECK(chcnt >= 3, "expected multi-chunk dictzip (>= 3 chunks)");

    uint8_t **chunks = (uint8_t **)calloc(chcnt, sizeof(uint8_t *));
    uint16_t *clens = (uint16_t *)calloc(chcnt, sizeof(uint16_t));
    CHECK(chunks != NULL && clens != NULL, "OOM allocating chunk buffers");

    /* Authentic RFC 1952 DictZip compression using MZ_FULL_FLUSH between chunks and MZ_FINISH on last */
    mz_stream zs;
    memset(&zs, 0, sizeof(zs));
    CHECK(mz_deflateInit2(&zs, MZ_DEFAULT_COMPRESSION, MZ_DEFLATED,
                          -MZ_DEFAULT_WINDOW_BITS, 8, MZ_DEFAULT_STRATEGY) == MZ_OK,
          "mz_deflateInit2 failed for DictZip");

    size_t out_cap = (size_t)chlen + 2048;
    for (uint16_t c = 0; c < chcnt; c++) {
        size_t start = (size_t)c * (size_t)chlen;
        size_t take = raw_len - start;
        if (take > chlen) take = chlen;

        chunks[c] = (uint8_t *)malloc(out_cap);
        CHECK(chunks[c] != NULL, "OOM chunk out");

        zs.next_in = raw + start;
        zs.avail_in = (unsigned int)take;
        zs.next_out = chunks[c];
        zs.avail_out = (unsigned int)out_cap;

        int flush = (c + 1 == chcnt) ? MZ_FINISH : MZ_FULL_FLUSH;
        int rc = mz_deflate(&zs, flush);
        if (flush == MZ_FINISH) {
            CHECK(rc == MZ_STREAM_END, "DictZip final chunk MZ_FINISH failed");
        } else {
            CHECK(rc == MZ_OK && zs.avail_in == 0, "DictZip intermediate chunk MZ_FULL_FLUSH failed");
        }
        size_t produced = out_cap - zs.avail_out;
        CHECK(produced > 0 && produced <= 65535U, "DictZip chunk length out of uint16 range");
        clens[c] = (uint16_t)produced;
    }
    mz_deflateEnd(&zs);

    FILE *fp = fopen(path, "wb");
    CHECK(fp != NULL, "fopen .dict.dz failed");

    /* RFC 1952 header with FEXTRA (0x04) */
    uint8_t hdr[10] = { 0x1F, 0x8B, 0x08, 0x04, 0, 0, 0, 0, 0, 0x03 };
    CHECK(fwrite(hdr, 1, sizeof(hdr), fp) == sizeof(hdr), "fwrite dz hdr failed");

    uint16_t ra_len = (uint16_t)(6U + 2U * chcnt);
    uint16_t xlen = (uint16_t)(4U + ra_len);
    write_le16(fp, xlen);
    uint8_t ra_id[2] = { 'R', 'A' };
    CHECK(fwrite(ra_id, 1, 2, fp) == 2, "fwrite RA failed");
    write_le16(fp, ra_len);
    write_le16(fp, 1); /* ver = 1 */
    write_le16(fp, chlen);
    write_le16(fp, chcnt);
    for (uint16_t c = 0; c < chcnt; c++) {
        write_le16(fp, clens[c]);
    }
    for (uint16_t c = 0; c < chcnt; c++) {
        CHECK(fwrite(chunks[c], 1, clens[c], fp) == clens[c], "fwrite dz chunk failed");
        free(chunks[c]);
    }
    mz_ulong crc = mz_crc32(MZ_CRC32_INIT, raw, raw_len);
    write_le32(fp, (uint32_t)crc);
    write_le32(fp, (uint32_t)(raw_len & 0xFFFFFFFFU));
    fclose(fp);

    free(chunks);
    free(clens);
}

static void test_ifo_and_strcmp(void) {
    /* stardict_strcmp: ASCII case-insensitive primary, exact strcmp tie-break */
    CHECK(k93_stardict_strcmp("Apple", "apple") < 0, "stardict_strcmp tie-break: 'Apple' < 'apple'");
    CHECK(k93_stardict_strcmp("apple", "Banana") < 0, "stardict_strcmp case-insensitive: 'apple' < 'Banana'");
    CHECK(k93_stardict_strcmp("Banana", "cherry") < 0, "stardict_strcmp: 'Banana' < 'cherry'");
    CHECK(k93_stardict_strcmp("book", "book") == 0, "stardict_strcmp exact equality failed");

    /* Valid 2.4.2 .ifo */
    const char *ifo242 =
        "StarDict's dict ifo file\n"
        "version=2.4.2\n"
        "wordcount=100\n"
        "idxfilesize=2048\n"
        "bookname=Compact English\n"
        "sametypesequence=m\n";
    k93_stardict_ifo_t ifo;
    CHECK(k93_stardict_parse_ifo_buffer(ifo242, strlen(ifo242), &ifo) == K93_SD_OK,
          "valid 2.4.2 .ifo parse failed");
    CHECK(strcmp(ifo.version, "2.4.2") == 0, "version 2.4.2 mismatch");
    CHECK(strcmp(ifo.bookname, "Compact English") == 0, "bookname mismatch");
    CHECK(ifo.wordcount == 100 && ifo.idxfilesize == 2048, "wordcount/idxfilesize mismatch");

    /* Valid 3.0.0 with idxoffsetbits=32 */
    const char *ifo300 =
        "StarDict's dict ifo file\n"
        "version=3.0.0\n"
        "wordcount=50000\n"
        "idxfilesize=900000\n"
        "idxoffsetbits=32\n"
        "bookname=StarDict 3.0\n"
        "sametypesequence=h\n";
    CHECK(k93_stardict_parse_ifo_buffer(ifo300, strlen(ifo300), &ifo) == K93_SD_OK,
          "valid 3.0.0 (32-bit) .ifo parse failed");
    CHECK(ifo.idxoffsetbits == 32, "idxoffsetbits=32 mismatch");

    /* Reject 64-bit offsets cleanly */
    const char *ifo64 =
        "StarDict's dict ifo file\n"
        "version=3.0.0\n"
        "wordcount=1000\n"
        "idxfilesize=16000\n"
        "idxoffsetbits=64\n"
        "bookname=Huge64\n";
    CHECK(k93_stardict_parse_ifo_buffer(ifo64, strlen(ifo64), &ifo) == K93_SD_ERR_64BIT_UNSUPPORTED,
          "idxoffsetbits=64 must return K93_SD_ERR_64BIT_UNSUPPORTED");

    /* Reject bad header & bad version */
    const char *bad_hdr = "Not a StarDict file\nversion=2.4.2\n";
    CHECK(k93_stardict_parse_ifo_buffer(bad_hdr, strlen(bad_hdr), &ifo) == K93_SD_ERR_INVALID_IFO,
          "invalid .ifo header must fail");

    const char *bad_ver =
        "StarDict's dict ifo file\nversion=1.9.0\nwordcount=1\nidxfilesize=10\nbookname=Old\n";
    CHECK(k93_stardict_parse_ifo_buffer(bad_ver, strlen(bad_ver), &ifo) == K93_SD_ERR_UNSUPPORTED_VERSION,
          "unsupported version must fail");

    /* Markup stripper tests (HTML + XDXF) */
    char clean[512];
    const char *html = "<b>book</b><br/><i>n.</i> A &amp; B &lt;printed&gt; work.";
    size_t clen = k93_stardict_strip_markup('h', html, strlen(html), clean, sizeof(clean));
    CHECK(clen > 0 && strstr(clean, "<b>") == NULL && strstr(clean, "<i>") == NULL,
          "HTML tag stripping failed");
    CHECK(strstr(clean, "A & B <printed> work.") != NULL, "HTML entity decoding failed");

    const char *xdxf = "<k>ephemeral</k><co>adj.</co><dtrn>Lasting for a very short time.</dtrn>";
    clen = k93_stardict_strip_markup('x', xdxf, strlen(xdxf), clean, sizeof(clean));
    CHECK(clen > 0 && strstr(clean, "<dtrn>") == NULL && strstr(clean, "Lasting for a very short time.") != NULL,
          "XDXF tag stripping failed");
}

static void test_dictzip_bundle_and_fallbacks(const char *tmp_dir) {
    /* Build ~200 entries (> 3 Stride-64 blocks) spanning >= 6 DictZip chunks of 1024 B */
    const int n_special = 13;
    const int n_filler = 190;
    const int total = n_special + n_filler;
    test_entry_t *entries = (test_entry_t *)calloc((size_t)total, sizeof(test_entry_t));
    CHECK(entries != NULL, "OOM entries");

    int idx = 0;
    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "apple");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>apple</b><br/>A round edible fruit &amp; common orchard crop.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "book");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>book</b><br/><i>noun</i> A bound volume of printed pages.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "carry");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>carry</b><br/>To support and move from one place to another.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "city");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>city</b><br/>A large permanent human settlement.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "ephemeral");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>ephemeral</b><br/><i>adj.</i> Lasting for a very short time.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "play");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>play</b><br/>To engage in activity for enjoyment.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "straddle");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>straddle</b><br/>Long definition spanning across DictZip chunk boundaries: "
             "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ "
             "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ "
             "END_STRADDLE_MARKER.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "walk");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>walk</b><br/>To move at a regular pace by lifting feet.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "watch");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>watch</b><br/>To look at or observe attentively.");

    /* Polish entries: ksiazka (książka), czytac (czytać) */
    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "ksi\xc4\x85\xc5\xbcka");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>ksi\xc4\x85\xc5\xbcka</b><br/>Polish noun: a printed book.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "czyta\xc4\x87");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>czyta\xc4\x87</b><br/>Polish verb: to read.");

    /* Cyrillic entries: kniga (книга), chitat (читать) */
    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "\xd0\xba\xd0\xbd\xd0\xb8\xd0\xb3\xd0\xb0");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>\xd0\xba\xd0\xbd\xd0\xb8\xd0\xb3\xd0\xb0</b><br/>Russian noun: a book.");

    snprintf(entries[idx].word, sizeof(entries[idx].word), "%s", "\xd1\x87\xd0\xb8\xd1\x82\xd0\xb0\xd1\x82\xd1\x8c");
    snprintf(entries[idx++].def, sizeof(entries[idx - 1].def), "%s",
             "<b>\xd1\x87\xd0\xb8\xd1\x82\xd0\xb0\xd1\x82\xd1\x8c</b><br/>Russian verb: to read.");

    /* Filler entries spanning alphabetical range so entries sit across all Stride-64 blocks & DictZip chunks */
    for (int f = 0; f < n_filler; f++) {
        snprintf(entries[idx].word, sizeof(entries[idx].word), "term_%03d", f);
        snprintf(entries[idx].def, sizeof(entries[idx].def),
                 "<b>term_%03d</b><br/>Synthetic dictionary definition payload #%03d for multi-chunk DictZip verification.",
                 f, f);
        idx++;
    }
    CHECK(idx == total, "entry count mismatch");

    qsort(entries, (size_t)total, sizeof(test_entry_t), cmp_entries);

    /* Pack uncompressed .dict buffer and record offset/size */
    size_t dict_cap = 64 * 1024;
    uint8_t *dict_buf = (uint8_t *)malloc(dict_cap);
    CHECK(dict_buf != NULL, "OOM dict_buf");
    size_t dict_len = 0;
    uint32_t book_idx = 0, eph_idx = 0, walk_idx = 0;
    for (int i = 0; i < total; i++) {
        size_t dlen = strlen(entries[i].def);
        if (dict_len + dlen > dict_cap) {
            dict_cap *= 2;
            dict_buf = (uint8_t *)realloc(dict_buf, dict_cap);
            CHECK(dict_buf != NULL, "OOM realloc dict_buf");
        }
        entries[i].offset = (uint32_t)dict_len;
        entries[i].size = (uint32_t)dlen;
        memcpy(dict_buf + dict_len, entries[i].def, dlen);
        dict_len += dlen;
        if (strcmp(entries[i].word, "book") == 0) book_idx = (uint32_t)i;
        if (strcmp(entries[i].word, "ephemeral") == 0) eph_idx = (uint32_t)i;
        if (strcmp(entries[i].word, "walk") == 0) walk_idx = (uint32_t)i;
    }
    CHECK(dict_len > 10 * 1024, "expected > 10 KB dict payload for multi-chunk DictZip");

    /* Build flat .idx buffer in memory */
    size_t idx_cap = 16 * 1024;
    uint8_t *idx_buf = (uint8_t *)malloc(idx_cap);
    CHECK(idx_buf != NULL, "OOM idx_buf");
    size_t idx_len = 0;
    for (int i = 0; i < total; i++) {
        size_t wlen = strlen(entries[i].word) + 1;
        if (idx_len + wlen + 8 > idx_cap) {
            idx_cap *= 2;
            idx_buf = (uint8_t *)realloc(idx_buf, idx_cap);
            CHECK(idx_buf != NULL, "OOM realloc idx_buf");
        }
        memcpy(idx_buf + idx_len, entries[i].word, wlen);
        idx_len += wlen;
        uint32_t off = entries[i].offset;
        uint32_t sz = entries[i].size;
        idx_buf[idx_len++] = (uint8_t)((off >> 24) & 0xFF);
        idx_buf[idx_len++] = (uint8_t)((off >> 16) & 0xFF);
        idx_buf[idx_len++] = (uint8_t)((off >> 8) & 0xFF);
        idx_buf[idx_len++] = (uint8_t)(off & 0xFF);
        idx_buf[idx_len++] = (uint8_t)((sz >> 24) & 0xFF);
        idx_buf[idx_len++] = (uint8_t)((sz >> 16) & 0xFF);
        idx_buf[idx_len++] = (uint8_t)((sz >> 8) & 0xFF);
        idx_buf[idx_len++] = (uint8_t)(sz & 0xFF);
    }

    /* Build .syn entries */
    test_syn_t syns[3] = {
        { "tome", book_idx },
        { "fleeting", eph_idx },
        { "stroll", walk_idx }
    };
    qsort(syns, 3, sizeof(test_syn_t), cmp_syns);

    char ifo_path[512], idxgz_path[512], idx_path[512], k93idx_path[512];
    char dz_path[512], syn_path[512], k93syn_path[512];
    snprintf(ifo_path, sizeof(ifo_path), "%s/synth_dz.ifo", tmp_dir);
    snprintf(idxgz_path, sizeof(idxgz_path), "%s/synth_dz.idx.gz", tmp_dir);
    snprintf(idx_path, sizeof(idx_path), "%s/synth_dz.idx", tmp_dir);
    snprintf(k93idx_path, sizeof(k93idx_path), "%s/synth_dz.k93idx", tmp_dir);
    snprintf(dz_path, sizeof(dz_path), "%s/synth_dz.dict.dz", tmp_dir);
    snprintf(syn_path, sizeof(syn_path), "%s/synth_dz.syn", tmp_dir);
    snprintf(k93syn_path, sizeof(k93syn_path), "%s/synth_dz.k93syn", tmp_dir);

    /* Write .idx.gz (leave .idx absent to verify automatic unpack!) */
    write_gzip_file(idxgz_path, idx_buf, idx_len);

    /* Write multi-chunk RFC 1952 DictZip .dict.dz (chlen = 1024 -> >15 chunks) */
    write_dictzip_file(dz_path, dict_buf, dict_len, 1024);

    /* Write .syn */
    FILE *sfp = fopen(syn_path, "wb");
    CHECK(sfp != NULL, "fopen .syn failed");
    for (int i = 0; i < 3; i++) {
        size_t slen = strlen(syns[i].syn) + 1;
        CHECK(fwrite(syns[i].syn, 1, slen, sfp) == slen, "fwrite syn word failed");
        write_be32(sfp, syns[i].target_idx);
    }
    fclose(sfp);

    /* Write .ifo */
    FILE *ifp = fopen(ifo_path, "wb");
    CHECK(ifp != NULL, "fopen .ifo failed");
    fprintf(ifp,
            "StarDict's dict ifo file\n"
            "version=2.4.2\n"
            "wordcount=%d\n"
            "synwordcount=3\n"
            "idxfilesize=%zu\n"
            "bookname=Synthetic DictZip Multilingual\n"
            "sametypesequence=h\n",
            total, idx_len);
    fclose(ifp);

    /* Open bundle -> unpacks .idx.gz, builds .k93idx and .k93syn */
    k93_stardict_t *dict = NULL;
    k93_sd_error_t rc = k93_stardict_open(ifo_path, &dict);
    if (rc != K93_SD_OK) {
        fprintf(stderr, "k93_stardict_open(.dict.dz) failed with rc=%d\n", (int)rc);
    }
    CHECK(rc == K93_SD_OK && dict != NULL, "k93_stardict_open(.dict.dz) failed");
    CHECK(k93_stardict_is_dictzip(dict) == 1, "expected DictZip flag == 1");
    CHECK(k93_stardict_has_syn(dict) == 1, "expected has_syn == 1");

    /* Verify .idx, .k93idx, and .k93syn were materialized on disk */
    struct stat st;
    CHECK(stat(idx_path, &st) == 0 && (size_t)st.st_size == idx_len, "unpacked .idx missing or size mismatch");
    CHECK(stat(k93idx_path, &st) == 0 && st.st_size > 0, ".k93idx Stride-64 sidecar missing");
    CHECK(stat(k93syn_path, &st) == 0 && st.st_size > 0, ".k93syn sidecar missing");

    /* Verify resident memory stays strictly < 40 KB */
    size_t res_bytes = k93_stardict_resident_bytes(dict);
    CHECK(res_bytes > 0 && res_bytes < K93_STARDICT_MAX_RESIDENT_BYTES,
          "resident memory must be > 0 and < 40 KB");

    /* 1. Exact lookup + HTML stripping */
    k93_stardict_result_t res;
    CHECK(k93_stardict_lookup(dict, "book", &res) == K93_SD_OK, "exact lookup 'book' failed");
    CHECK(res.match_kind == K93_SD_MATCH_EXACT, "expected K93_SD_MATCH_EXACT for 'book'");
    CHECK(strstr(res.definition, "bound volume of printed pages") != NULL, "book definition mismatch");
    CHECK(strstr(res.definition, "<b>") == NULL && strstr(res.definition, "<br/>") == NULL,
          "HTML tags leaked into stripped definition");
    k93_stardict_result_free(&res);

    /* 2. Multi-chunk random access: straddle entry + far chunk entry (term_185) */
    CHECK(k93_stardict_lookup(dict, "straddle", &res) == K93_SD_OK, "lookup 'straddle' failed");
    CHECK(strstr(res.definition, "END_STRADDLE_MARKER") != NULL, "straddle chunk-boundary inflate truncated");
    k93_stardict_result_free(&res);

    CHECK(k93_stardict_lookup(dict, "term_185", &res) == K93_SD_OK, "lookup 'term_185' (late chunk) failed");
    CHECK(strstr(res.definition, "payload #185") != NULL, "term_185 definition mismatch");
    k93_stardict_result_free(&res);

    /* 3. Case-insensitive / lowercase lookup */
    CHECK(k93_stardict_lookup(dict, "EPHEMERAL", &res) == K93_SD_OK, "case-insensitive lookup 'EPHEMERAL' failed");
    CHECK(strstr(res.definition, "very short time") != NULL, "EPHEMERAL definition mismatch");
    k93_stardict_result_free(&res);

    /* 4. Synonym (.syn) fallback */
    CHECK(k93_stardict_lookup(dict, "tome", &res) == K93_SD_OK, "synonym lookup 'tome' failed");
    CHECK(res.match_kind == K93_SD_MATCH_SYNONYM, "expected K93_SD_MATCH_SYNONYM for 'tome'");
    CHECK(strcmp(res.matched_word, "book") == 0, "synonym 'tome' should resolve to 'book'");
    k93_stardict_result_free(&res);

    CHECK(k93_stardict_lookup(dict, "fleeting", &res) == K93_SD_OK, "synonym lookup 'fleeting' failed");
    CHECK(res.match_kind == K93_SD_MATCH_SYNONYM && strcmp(res.matched_word, "ephemeral") == 0,
          "synonym 'fleeting' should resolve to 'ephemeral'");
    k93_stardict_result_free(&res);

    /* 5. English suffix stem fallbacks (-s, -es, -ed, -ing, -ies->-y, -ied->-y) */
    const char *stems[][2] = {
        { "books", "book" },
        { "watches", "watch" },
        { "walked", "walk" },
        { "playing", "play" },
        { "cities", "city" },
        { "carried", "carry" }
    };
    for (size_t i = 0; i < sizeof(stems) / sizeof(stems[0]); i++) {
        rc = k93_stardict_lookup(dict, stems[i][0], &res);
        if (rc != K93_SD_OK || strcmp(res.matched_word, stems[i][1]) != 0) {
            fprintf(stderr, "Stem lookup failed for '%s': rc=%d matched='%s' expected='%s'\n",
                    stems[i][0], (int)rc, rc == K93_SD_OK ? res.matched_word : "", stems[i][1]);
            exit(1);
        }
        CHECK(res.match_kind == K93_SD_MATCH_STEM, "expected K93_SD_MATCH_STEM");
        k93_stardict_result_free(&res);
    }

    /* 6. Polish & Cyrillic inflected prefix neighbor fallback */
    rc = k93_stardict_lookup(dict, "ksi\xc4\x85\xc5\xbcki", &res); /* książki -> książka */
    if (rc != K93_SD_OK) {
        fprintf(stderr, "Polish prefix lookup failed rc=%d\n", (int)rc);
        exit(1);
    }
    CHECK(strcmp(res.matched_word, "ksi\xc4\x85\xc5\xbcka") == 0 &&
          strstr(res.definition, "Polish noun") != NULL,
          "Polish prefix fallback should resolve to ksiazka");
    k93_stardict_result_free(&res);

    rc = k93_stardict_lookup(dict, "\xd0\xba\xd0\xbd\xd0\xb8\xd0\xb3\xd0\xb8", &res); /* книги -> книга */
    if (rc != K93_SD_OK) {
        fprintf(stderr, "Cyrillic prefix lookup failed rc=%d\n", (int)rc);
        exit(1);
    }
    CHECK(strcmp(res.matched_word, "\xd0\xba\xd0\xbd\xd0\xb8\xd0\xb3\xd0\xb0") == 0 &&
          strstr(res.definition, "Russian noun") != NULL,
          "Cyrillic prefix fallback should resolve to kniga");
    k93_stardict_result_free(&res);

    /* 7. Miss on completely unrelated nonsense word */
    CHECK(k93_stardict_lookup(dict, "zzzznonexistentword999", &res) == K93_SD_ERR_NOT_FOUND,
          "unrelated word should return K93_SD_ERR_NOT_FOUND");

    k93_stardict_close(dict);

    /* 8. Also test uncompressed .dict + flat .idx bundle with XDXF markup ('x') */
    char plain_ifo[512], plain_idx[512], plain_dict[512];
    snprintf(plain_ifo, sizeof(plain_ifo), "%s/plain_xdxf.ifo", tmp_dir);
    snprintf(plain_idx, sizeof(plain_idx), "%s/plain_xdxf.idx", tmp_dir);
    snprintf(plain_dict, sizeof(plain_dict), "%s/plain_xdxf.dict", tmp_dir);

    const char *xdxf_body = "<k>quixotic</k><dtrn>Exceedingly idealistic and impractical.</dtrn>";
    size_t xlen = strlen(xdxf_body);
    FILE *pdfp = fopen(plain_dict, "wb");
    CHECK(pdfp != NULL, "fopen plain .dict failed");
    CHECK(fwrite(xdxf_body, 1, xlen, pdfp) == xlen, "fwrite plain .dict failed");
    fclose(pdfp);

    FILE *pifp = fopen(plain_idx, "wb");
    CHECK(pifp != NULL, "fopen plain .idx failed");
    const char *pw = "quixotic";
    CHECK(fwrite(pw, 1, strlen(pw) + 1, pifp) == strlen(pw) + 1, "fwrite plain word failed");
    write_be32(pifp, 0);
    write_be32(pifp, (uint32_t)xlen);
    fclose(pifp);

    FILE *pifo = fopen(plain_ifo, "wb");
    CHECK(pifo != NULL, "fopen plain .ifo failed");
    fprintf(pifo,
            "StarDict's dict ifo file\n"
            "version=3.0.0\n"
            "wordcount=1\n"
            "idxfilesize=%zu\n"
            "idxoffsetbits=32\n"
            "bookname=Plain XDXF Dict\n"
            "sametypesequence=x\n",
            strlen(pw) + 1 + 8);
    fclose(pifo);

    k93_stardict_t *pdict = NULL;
    CHECK(k93_stardict_open(plain_ifo, &pdict) == K93_SD_OK && pdict != NULL,
          "k93_stardict_open(plain .dict) failed");
    CHECK(k93_stardict_is_dictzip(pdict) == 0, "expected DictZip flag == 0 for plain .dict");
    CHECK(k93_stardict_lookup(pdict, "quixotic", &res) == K93_SD_OK, "plain .dict lookup failed");
    CHECK(strstr(res.definition, "Exceedingly idealistic") != NULL &&
          strstr(res.definition, "<dtrn>") == NULL,
          "XDXF definition strip mismatch");
    k93_stardict_result_free(&res);
    k93_stardict_close(pdict);

    printf("PASS: test_stardict_core (%d words, DictZip multi-chunk + .idx.gz unpack + Stride-64 .k93idx + .syn + stems + PL/RU prefix + HTML/XDXF strip + resident=%zu B < 40 KB)\n",
           total, res_bytes);

    free(entries);
    free(dict_buf);
    free(idx_buf);
}

static void test_malformed_dictzip_and_gzip(const char *tmp_dir) {
    /* 1. Truncated gzip missing 8-byte CRC/ISIZE trailer must fail */
    char bad_gz[512], out_raw[512];
    snprintf(bad_gz, sizeof(bad_gz), "%s/trunc_trailer.gz", tmp_dir);
    snprintf(out_raw, sizeof(out_raw), "%s/trunc_trailer.out", tmp_dir);
    write_gzip_file(bad_gz, (const uint8_t *)"hello stardict", 14);
    struct stat st;
    CHECK(stat(bad_gz, &st) == 0 && st.st_size > 12, "gzip test file stat failed");
    FILE *tfp = fopen(bad_gz, "r+b");
    CHECK(tfp != NULL, "fopen trunc gzip failed");
    /* Strip last 4 bytes of gzip trailer */
    uint8_t *buf = (uint8_t *)malloc((size_t)st.st_size);
    CHECK(buf != NULL, "malloc trunc gzip failed");
    CHECK(fread(buf, 1, (size_t)st.st_size, tfp) == (size_t)st.st_size, "fread trunc gzip failed");
    fclose(tfp);
    tfp = fopen(bad_gz, "wb");
    CHECK(tfp != NULL, "rewrite trunc gzip failed");
    CHECK(fwrite(buf, 1, (size_t)st.st_size - 4U, tfp) == (size_t)st.st_size - 4U, "fwrite trunc gzip failed");
    fclose(tfp);
    free(buf);
    CHECK(k93_stardict_gunzip_file(bad_gz, out_raw) != K93_SD_OK,
          "truncated gzip trailer must fail gunzip");

    /* 2. Duplicate 'RA' DictZip FEXTRA subfields must be rejected cleanly */
    char dup_ifo[512], dup_idx[512], dup_dz[512];
    snprintf(dup_ifo, sizeof(dup_ifo), "%s/dup_ra.ifo", tmp_dir);
    snprintf(dup_idx, sizeof(dup_idx), "%s/dup_ra.idx", tmp_dir);
    snprintf(dup_dz, sizeof(dup_dz), "%s/dup_ra.dict.dz", tmp_dir);

    FILE *df = fopen(dup_dz, "wb");
    CHECK(df != NULL, "fopen dup_ra.dict.dz failed");
    /* Gzip header with FEXTRA containing two 'RA' subfields (12 bytes each = 24 bytes) */
    uint8_t dup_hdr[] = {
        0x1f, 0x8b, 0x08, 0x04, 0, 0, 0, 0, 0, 0x03,
        24, 0, /* XLEN = 24 */
        'R', 'A', 8, 0, 1, 0, 0x00, 0x04, 1, 0, 4, 0,
        'R', 'A', 8, 0, 1, 0, 0x00, 0x04, 1, 0, 4, 0,
        0x03, 0x00, 0, 0, 0, 0, 0, 0, 0, 0
    };
    CHECK(fwrite(dup_hdr, 1, sizeof(dup_hdr), df) == sizeof(dup_hdr), "fwrite dup_ra.dict.dz failed");
    fclose(df);

    FILE *xf = fopen(dup_idx, "wb");
    CHECK(xf != NULL, "fopen dup_ra.idx failed");
    CHECK(fwrite("a\0", 1, 2, xf) == 2, "fwrite dup_ra word failed");
    write_be32(xf, 0);
    write_be32(xf, 1);
    fclose(xf);

    FILE *ff = fopen(dup_ifo, "wb");
    CHECK(ff != NULL, "fopen dup_ra.ifo failed");
    fprintf(ff, "StarDict's dict ifo file\nversion=2.4.2\nwordcount=1\nidxfilesize=10\nbookname=DupRA\n");
    fclose(ff);

    k93_stardict_t *bad_dict = NULL;
    CHECK(k93_stardict_open(dup_ifo, &bad_dict) != K93_SD_OK && bad_dict == NULL,
          "duplicate RA DictZip header must be rejected cleanly");
}

int main(int argc, char **argv) {
    const char *tmp_dir = (argc >= 2) ? argv[1] : "/tmp";
    test_ifo_and_strcmp();
    test_dictzip_bundle_and_fallbacks(tmp_dir);
    test_malformed_dictzip_and_gzip(tmp_dir);
    return 0;
}

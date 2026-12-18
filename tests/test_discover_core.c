#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "K93DiscoverCore.h"

static int g_checks = 0;

#define CHECK(cond, msg) do { \
    g_checks++; \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        exit(1); \
    } \
} while (0)

static void test_opds1_standard_ebooks(void) {
    const char *xml =
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        "<feed xmlns=\"http://www.w3.org/2005/Atom\" xmlns:media=\"http://search.yahoo.com/mrss/\">"
        "  <title>Standard Ebooks - Newest Ebooks</title>"
        "  <link href=\"https://standardebooks.org/opensearch\" rel=\"search\" type=\"application/opensearchdescription+xml\"/>"
        "  <link href=\"/feeds/atom/all?page=2\" rel=\"next\" type=\"application/atom+xml\"/>"
        "  <entry>"
        "    <id>https://standardebooks.org/ebooks/homer/the-iliad</id>"
        "    <title>The Iliad &amp; Notes</title>"
        "    <author><name>Homer</name></author>"
        "    <author><name>Alexander Pope</name></author>"
        "    <dc:language>en-GB</dc:language>"
        "    <summary type=\"text\">Classic &lt;i&gt;epic&lt;/i&gt; poem.</summary>"
        "    <media:thumbnail height=\"525\" url=\"https://standardebooks.org/ebooks/homer/cover-thumb.jpg\" width=\"350\"/>"
        "    <link href=\"/ebooks/homer/the-iliad_advanced.epub?source=feed\" rel=\"enclosure\" title=\"Advanced epub\" type=\"application/epub+zip\"/>"
        "    <link href=\"/ebooks/homer/the-iliad.epub?source=feed\" rel=\"enclosure\" title=\"Recommended compatible epub\" type=\"application/epub+zip\"/>"
        "    <link href=\"/ebooks/homer/the-iliad.kepub.epub?source=feed\" rel=\"enclosure\" title=\"Kobo Kepub\" type=\"application/kepub+zip\"/>"
        "  </entry>"
        "</feed>";

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    int rc = k93_discover_parse_feed(xml, strlen(xml),
                                     "https://standardebooks.org/feeds/atom/new-releases",
                                     K93_DISCOVER_FMT_AUTO, &feed);
    CHECK(rc == 0, "Standard Ebooks Atom XML parse failed");
    CHECK(feed.detected_format == K93_DISCOVER_FMT_OPDS1_XML, "detected OPDS1 XML");
    CHECK(strcmp(feed.title, "Standard Ebooks - Newest Ebooks") == 0, "feed title");
    CHECK(feed.search_template_url != NULL &&
          strcmp(feed.search_template_url, "https://standardebooks.org/opensearch") == 0,
          "search link extracted");
    CHECK(feed.next_page_url != NULL &&
          strcmp(feed.next_page_url, "https://standardebooks.org/feeds/atom/all?page=2") == 0,
          "next page relative URL resolved");
    CHECK(feed.entry_count == 1, "1 entry parsed");

    const K93DiscoverEntry *e = &feed.entries[0];
    CHECK(strcmp(e->title, "The Iliad & Notes") == 0, "entity-decoded entry title");
    CHECK(strcmp(e->author, "Homer, Alexander Pope") == 0, "multi-author joined");
    CHECK(strcmp(e->language, "en-GB") == 0, "dc:language parsed");
    CHECK(strcmp(e->summary, "Classic epic poem.") == 0, "HTML stripped from summary");
    CHECK(e->cover_url != NULL &&
          strcmp(e->cover_url, "https://standardebooks.org/ebooks/homer/cover-thumb.jpg") == 0,
          "media:thumbnail cover parsed");
    CHECK(e->download_url != NULL &&
          strcmp(e->download_url, "https://standardebooks.org/ebooks/homer/the-iliad.epub?source=feed") == 0,
          "preferred compatible EPUB selected over advanced/kepub");
    CHECK(strcmp(e->format, "EPUB") == 0, "EPUB format");
    CHECK(e->is_navigation == 0, "book entry is not navigation");
    CHECK(e->link_count == 3, "all 3 acquisition links recorded");

    k93_discover_feed_free(&feed);
}

static void test_opds1_navigation_and_thumbnails(void) {
    const char *xml =
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
        "<feed xmlns=\"http://www.w3.org/2005/Atom\">"
        "  <title>Wolne Lektury</title>"
        "  <link rel=\"search\" type=\"application/atom+xml\" href=\"/opds/search/?q={searchTerms}\"/>"
        "  <entry>"
        "    <title>Moje p\xC3\xB3\xC5\x82ki</title>"
        "    <link href=\"/opds/user/\" rel=\"subsection\" type=\"application/atom+xml\"/>"
        "    <link href=\"/static/thumb.png\" rel=\"http://opds-spec.org/image/thumbnail\" type=\"image/png\"/>"
        "    <summary>Katalog lektur</summary>"
        "  </entry>"
        "  <entry>"
        "    <title>Pan Tadeusz</title>"
        "    <author><name>Adam Mickiewicz</name></author>"
        "    <link href=\"/media/book/epub/pan-tadeusz.epub\" rel=\"http://opds-spec.org/acquisition/open-access\" type=\"application/epub+zip\"/>"
        "    <link href=\"/media/book/pdf/pan-tadeusz.pdf\" rel=\"http://opds-spec.org/acquisition/open-access\" type=\"application/pdf\"/>"
        "    <link href=\"/media/book/cover.jpg\" rel=\"http://opds-spec.org/image\" type=\"image/jpeg\"/>"
        "  </entry>"
        "</feed>";

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    int rc = k93_discover_parse_opds1_xml(xml, strlen(xml), "https://wolnelektury.pl/opds/", &feed);
    CHECK(rc == 0, "Wolne Lektury OPDS parse failed");
    CHECK(feed.entry_count == 2, "2 entries");
    CHECK(feed.search_template_url != NULL &&
          strcmp(feed.search_template_url, "https://wolnelektury.pl/opds/search/?q={searchTerms}") == 0,
          "direct search template resolved");

    CHECK(feed.entries[0].is_navigation == 1, "first entry is navigation");
    CHECK(strcmp(feed.entries[0].navigation_url, "https://wolnelektury.pl/opds/user/") == 0, "nav URL");
    CHECK(strcmp(feed.entries[0].cover_url, "https://wolnelektury.pl/static/thumb.png") == 0, "thumbnail link");

    CHECK(feed.entries[1].is_navigation == 0, "second entry is book");
    CHECK(strcmp(feed.entries[1].download_url, "https://wolnelektury.pl/media/book/epub/pan-tadeusz.epub") == 0, "EPUB preferred over PDF");
    CHECK(strcmp(feed.entries[1].cover_url, "https://wolnelektury.pl/media/book/cover.jpg") == 0, "full image fallback");
    CHECK(feed.entries[1].link_count == 2, "EPUB + PDF links preserved");

    k93_discover_feed_free(&feed);
}

static void test_opds2_openlibrary(void) {
    const char *json =
        "{"
        "  \"@context\": \"https://readium.org/webpub-manifest/context.jsonld\","
        "  \"metadata\": { \"title\": \"Open Library\", \"numberOfItems\": 42 },"
        "  \"links\": ["
        "    {\"href\": \"/opds/search{?query,language,limit}\", \"rel\": \"search\", \"type\": \"application/opds+json\"},"
        "    {\"href\": \"/opds/?page=2\", \"rel\": \"next\", \"type\": \"application/opds+json\"}"
        "  ],"
        "  \"navigation\": ["
        "    {\"href\": \"/opds/trending\", \"title\": \"Trending\", \"type\": \"application/opds+json\"}"
        "  ],"
        "  \"publications\": ["
        "    {"
        "      \"metadata\": {"
        "        \"title\": \"Beowulf\","
        "        \"author\": [{\"name\": \"Unknown\"}],"
        "        \"language\": [\"en\"],"
        "        \"description\": \"<p>Old English epic.</p>\""
        "      },"
        "      \"images\": ["
        "        {\"href\": \"https://covers.openlibrary.org/b/id/999-M.jpg\", \"type\": \"image/jpeg\"}"
        "      ],"
        "      \"links\": ["
        "        {\"href\": \"https://archive.org/download/beowulf/beowulf.epub\", \"rel\": \"http://opds-spec.org/acquisition/open-access\", \"type\": \"application/epub+zip\"}"
        "      ]"
        "    }"
        "  ],"
        "  \"groups\": ["
        "    {"
        "      \"metadata\": {\"title\": \"Reading interests\"},"
        "      \"navigation\": [{\"href\": \"/opds/sci-fi\", \"title\": \"Science Fiction\"}]"
        "    }"
        "  ]"
        "}";

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    int rc = k93_discover_parse_feed(json, strlen(json), "https://openlibrary.org/opds",
                                     K93_DISCOVER_FMT_AUTO, &feed);
    CHECK(rc == 0, "OPDS 2.0 parse failed");
    CHECK(feed.detected_format == K93_DISCOVER_FMT_OPDS2_JSON, "auto-detected OPDS 2.0");
    CHECK(strcmp(feed.title, "Open Library") == 0, "OPDS 2.0 title");
    CHECK(feed.total_results == 42, "total_results");
    CHECK(strcmp(feed.next_page_url, "https://openlibrary.org/opds/?page=2") == 0, "OPDS 2.0 next");
    CHECK(strcmp(feed.search_template_url, "https://openlibrary.org/opds/search{?query,language,limit}") == 0, "OPDS 2.0 search");
    CHECK(feed.entry_count == 3, "1 pub + 1 nav + 1 group nav = 3 entries");

    const K93DiscoverEntry *pub = &feed.entries[0];
    CHECK(pub->is_navigation == 0, "publication entry");
    CHECK(strcmp(pub->title, "Beowulf") == 0, "pub title");
    CHECK(strcmp(pub->author, "Unknown") == 0, "pub author");
    CHECK(strcmp(pub->summary, "Old English epic.") == 0, "pub description cleaned");
    CHECK(strcmp(pub->language, "en") == 0, "pub language");
    CHECK(strcmp(pub->cover_url, "https://covers.openlibrary.org/b/id/999-M.jpg") == 0, "pub cover");
    CHECK(strcmp(pub->download_url, "https://archive.org/download/beowulf/beowulf.epub") == 0, "pub download");
    CHECK(strcmp(pub->format, "EPUB") == 0, "pub format");

    CHECK(feed.entries[1].is_navigation == 1 && strcmp(feed.entries[1].title, "Trending") == 0, "nav item");
    CHECK(feed.entries[2].is_navigation == 1 && strcmp(feed.entries[2].title, "Science Fiction") == 0, "group nav item");

    k93_discover_feed_free(&feed);
}

static void test_gutendex_json(void) {
    const char *json =
        "{"
        "  \"count\": 79827,"
        "  \"next\": \"https://gutendex.com/books/?page=2\","
        "  \"previous\": null,"
        "  \"results\": ["
        "    {"
        "      \"id\": 1342,"
        "      \"title\": \"Pride and Prejudice\","
        "      \"authors\": [{\"name\": \"Austen, Jane\", \"birth_year\": 1775}],"
        "      \"summaries\": [\"A classic 1813 novel.\"],"
        "      \"languages\": [\"en\"],"
        "      \"formats\": {"
        "        \"image/jpeg\": \"https://www.gutenberg.org/cache/epub/1342/pg1342.cover.medium.jpg\","
        "        \"application/epub+zip\": \"https://www.gutenberg.org/ebooks/1342.epub3.images\","
        "        \"application/x-mobipocket-ebook\": \"https://www.gutenberg.org/ebooks/1342.kf8.images\","
        "        \"text/plain; charset=utf-8\": \"https://www.gutenberg.org/ebooks/1342.txt.utf-8\""
        "      }"
        "    }"
        "  ]"
        "}";

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    int rc = k93_discover_parse_feed(json, strlen(json), "https://gutendex.com/books/",
                                     K93_DISCOVER_FMT_AUTO, &feed);
    CHECK(rc == 0, "Gutendex parse failed");
    CHECK(feed.detected_format == K93_DISCOVER_FMT_GUTENDEX_JSON, "auto-detected Gutendex");
    CHECK(feed.total_results == 79827, "Gutendex count");
    CHECK(strcmp(feed.next_page_url, "https://gutendex.com/books/?page=2") == 0, "Gutendex next");
    CHECK(feed.entry_count == 1, "1 book");
    CHECK(strcmp(feed.entries[0].title, "Pride and Prejudice") == 0, "title");
    CHECK(strcmp(feed.entries[0].author, "Austen, Jane") == 0, "author");
    CHECK(strcmp(feed.entries[0].language, "en") == 0, "language");
    CHECK(strcmp(feed.entries[0].summary, "A classic 1813 novel.") == 0, "summary");
    CHECK(strcmp(feed.entries[0].cover_url, "https://www.gutenberg.org/cache/epub/1342/pg1342.cover.medium.jpg") == 0, "cover");
    CHECK(strcmp(feed.entries[0].download_url, "https://www.gutenberg.org/ebooks/1342.epub3.images") == 0, "EPUB preferred");
    CHECK(strcmp(feed.entries[0].format, "EPUB") == 0, "EPUB format");
    CHECK(feed.entries[0].link_count == 3, "EPUB + MOBI + TXT links");
    k93_discover_feed_free(&feed);
}

static void test_archive_json_and_files(void) {
    const char *json =
        "{"
        "  \"response\": {"
        "    \"numFound\": 1200,"
        "    \"start\": 0,"
        "    \"docs\": ["
        "      {"
        "        \"identifier\": \"beowulf_epic_01\","
        "        \"title\": \"Beowulf\","
        "        \"creator\": [\"Seamus Heaney\", \"Anonymous\"],"
        "        \"description\": \"<b>Heroic</b> poem\","
        "        \"language\": \"eng\","
        "        \"format\": [\"EPUB\", \"Text PDF\", \"DjVu\"]"
        "      }"
        "    ]"
        "  }"
        "}";

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    int rc = k93_discover_parse_feed(json, strlen(json),
                                     "https://archive.org/advancedsearch.php?q=beowulf&output=json",
                                     K93_DISCOVER_FMT_AUTO, &feed);
    CHECK(rc == 0, "Archive JSON parse failed");
    CHECK(feed.detected_format == K93_DISCOVER_FMT_ARCHIVE_JSON, "auto-detected Archive");
    CHECK(feed.total_results == 1200, "Archive numFound");
    CHECK(feed.entry_count == 1, "1 doc");
    CHECK(strcmp(feed.entries[0].cover_url, "https://archive.org/services/img/beowulf_epic_01") == 0, "Archive cover URL");
    CHECK(strcmp(feed.entries[0].download_url, "https://archive.org/download/beowulf_epic_01/beowulf_epic_01.epub") == 0, "Archive EPUB URL");
    CHECK(strcmp(feed.entries[0].format, "EPUB") == 0, "EPUB format");
    CHECK(strcmp(feed.entries[0].summary, "Heroic poem") == 0, "cleaned Archive description");
    CHECK(feed.entries[0].link_count == 4, "EPUB + PDF + DJVU + metadata link");
    k93_discover_feed_free(&feed);

    /* Test /metadata/{id}/files resolution */
    const char *files_json =
        "{\"result\":["
        "  {\"name\":\"beowulf_meta.xml\",\"format\":\"Metadata\"},"
        "  {\"name\":\"beowulf_encrypted.epub\",\"format\":\"EPUB\"},"
        "  {\"name\":\"Beowulf Final.pdf\",\"format\":\"Text PDF\"},"
        "  {\"name\":\"Beowulf Edition.epub\",\"format\":\"EPUB\"}"
        "]}";
    char resolved_url[512];
    char resolved_fmt[32];
    int frc = k93_discover_parse_archive_files_json(files_json, strlen(files_json), "beowulf_epic_01",
                                                    resolved_url, sizeof(resolved_url),
                                                    resolved_fmt, sizeof(resolved_fmt));
    CHECK(frc == 0, "Archive files JSON resolve failed");
    CHECK(strcmp(resolved_url, "https://archive.org/download/beowulf_epic_01/Beowulf%20Edition.epub") == 0,
          "Archive real EPUB filename resolved & encoded");
    CHECK(strcmp(resolved_fmt, "EPUB") == 0, "resolved EPUB format");
}

static void test_librivox_json_and_rss(void) {
    const char *json =
        "{"
        "  \"books\": ["
        "    {"
        "      \"id\": \"47\","
        "      \"title\": \"Count of Monte Cristo\","
        "      \"description\": \"<i>Adventure</i> novel by Dumas, p\\u00e8re.<br/>Great read.\","
        "      \"language\": \"English\","
        "      \"totaltime\": \"49:43:15\","
        "      \"url_rss\": \"https://librivox.org/rss/47\","
        "      \"url_zip_file\": \"https://archive.org/compress/count_monte_cristo_0711_librivox/formats=64KBPS MP3&file=/cm.zip\","
        "      \"authors\": [{\"first_name\": \"Alexandre\", \"last_name\": \"Dumas\"}]"
        "    }"
        "  ]"
        "}";

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    int rc = k93_discover_parse_feed(json, strlen(json),
                                     "https://librivox.org/api/feed/audiobooks/?format=json",
                                     K93_DISCOVER_FMT_AUTO, &feed);
    CHECK(rc == 0, "LibriVox JSON parse failed");
    CHECK(feed.detected_format == K93_DISCOVER_FMT_LIBRIVOX_JSON, "auto-detected LibriVox");
    CHECK(feed.entry_count == 1, "1 audiobook");
    CHECK(strcmp(feed.entries[0].title, "Count of Monte Cristo") == 0, "title");
    CHECK(strcmp(feed.entries[0].author, "Alexandre Dumas") == 0, "author first+last");
    CHECK(strcmp(feed.entries[0].duration, "49:43:15") == 0, "totaltime");
    CHECK(strcmp(feed.entries[0].cover_url, "https://archive.org/services/img/count_monte_cristo_0711_librivox") == 0,
          "Archive cover derived from url_zip_file");
    CHECK(strstr(feed.entries[0].download_url, "64KBPS%20MP3") != NULL, "spaces escaped in zip URL");
    CHECK(strstr(feed.entries[0].summary, "p\xC3\xA8re") != NULL, "JSON \\u00e8 decoded to UTF-8");
    CHECK(strcmp(feed.entries[0].format, "MP3") == 0, "audio format badge");
    CHECK(feed.entries[0].link_count == 2, "ZIP + RSS links");
    k93_discover_feed_free(&feed);

    const char *rss =
        "<?xml version=\"1.0\"?><rss><channel><item>"
        "<enclosure url=\"https://archive.org/download/lv/ch 01.mp3\" type=\"audio/mpeg\"/>"
        "</item></channel></rss>";
    char mp3_url[512];
    CHECK(k93_discover_parse_rss_first_audio(rss, strlen(rss), mp3_url, sizeof(mp3_url)) == 0, "RSS audio parse");
    CHECK(strcmp(mp3_url, "https://archive.org/download/lv/ch%2001.mp3") == 0, "RSS MP3 URL escaped");
}

static void test_openstax_json(void) {
    /* Minimal fields (exact brief query) */
    const char *minimal =
        "{"
        "  \"meta\": {\"total_count\": 130},"
        "  \"items\": ["
        "    {"
        "      \"id\": 867,"
        "      \"meta\": {\"slug\": \"algebra-1\", \"detail_url\": \"https://openstax.org/apps/cms/api/v2/pages/867/\", \"locale\": \"en\"},"
        "      \"title\": \"Algebra 1\","
        "      \"cover_url\": \"https://assets.openstax.org/algebra1.png\""
        "    }"
        "  ]"
        "}";

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    int rc = k93_discover_parse_feed(minimal, strlen(minimal),
                                     "https://openstax.org/apps/cms/api/v2/pages/?type=books.Book&fields=title,slug,cover_url",
                                     K93_DISCOVER_FMT_AUTO, &feed);
    CHECK(rc == 0, "OpenStax minimal JSON parse failed");
    CHECK(feed.detected_format == K93_DISCOVER_FMT_OPENSTAX_JSON, "auto-detected OpenStax");
    CHECK(feed.total_results == 130, "OpenStax total_count");
    CHECK(feed.entry_count == 1, "1 textbook");
    CHECK(strcmp(feed.entries[0].title, "Algebra 1") == 0, "OpenStax title");
    CHECK(strcmp(feed.entries[0].cover_url, "https://assets.openstax.org/algebra1.png") == 0, "OpenStax cover");
    CHECK(strcmp(feed.entries[0].download_url, "https://openstax.org/apps/cms/api/v2/pages/867/") == 0, "detail_url fallback");
    CHECK(strcmp(feed.entries[0].format, "PDF") == 0, "PDF format");
    k93_discover_feed_free(&feed);

    /* Full fields with direct PDF URL */
    const char *full =
        "{"
        "  \"meta\": {\"total_count\": 1},"
        "  \"items\": [{"
        "    \"id\": 76,"
        "    \"title\": \"Calculus Volume 1\","
        "    \"cover_url\": \"https://assets.openstax.org/calc1.jpg\","
        "    \"high_resolution_pdf_url\": \"https://assets.openstax.org/Calculus_Volume_1.pdf\","
        "    \"description\": \"<p>Designed for three-semester calculus.</p>\""
        "  }]"
        "}";
    k93_discover_feed_init(&feed);
    CHECK(k93_discover_parse_openstax_json(full, strlen(full), NULL, &feed) == 0, "OpenStax full parse");
    CHECK(strcmp(feed.entries[0].download_url, "https://assets.openstax.org/Calculus_Volume_1.pdf") == 0, "direct PDF URL");
    CHECK(strcmp(feed.entries[0].summary, "Designed for three-semester calculus.") == 0, "cleaned description");
    k93_discover_feed_free(&feed);
}

static void test_wikisource_json(void) {
    const char *pl_json =
        "[\"Pan\",[\"Pan Tadeusz\",\"Pie\\u015bni\"],[\"\",\"\"],"
        "[\"https://pl.wikisource.org/wiki/Pan_Tadeusz\",\"https://pl.wikisource.org/wiki/Pie%C5%9Bni\"]]";

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    int rc = k93_discover_parse_feed(pl_json, strlen(pl_json),
                                     "https://pl.wikisource.org/w/api.php?action=opensearch&search=Pan&format=json",
                                     K93_DISCOVER_FMT_AUTO, &feed);
    CHECK(rc == 0, "Wikisource PL parse failed");
    CHECK(feed.detected_format == K93_DISCOVER_FMT_WIKISOURCE_JSON, "auto-detected Wikisource");
    CHECK(strcmp(feed.title, "Wikisource (PL)") == 0, "Wikisource PL title");
    CHECK(feed.entry_count == 2, "2 Wikisource entries");
    CHECK(strcmp(feed.entries[0].language, "pl") == 0, "lang pl");
    CHECK(strcmp(feed.entries[0].download_url,
                 "https://ws-export.wmcloud.org/?format=epub&lang=pl&page=Pan%20Tadeusz") == 0,
          "ws-export EPUB URL constructed");
    CHECK(strcmp(feed.entries[1].download_url,
                 "https://ws-export.wmcloud.org/?format=epub&lang=pl&page=Pie%C5%9Bni") == 0,
          "ws-export UTF-8 encoded Polish title");
    CHECK(strcmp(feed.entries[0].format, "EPUB") == 0, "EPUB format");
    k93_discover_feed_free(&feed);
}

static void test_opensearch_and_url_helpers(void) {
    const char *osd =
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        "<OpenSearchDescription xmlns=\"http://a9.com/-/spec/opensearch/1.1/\">"
        "  <Url type=\"text/html\" template=\"https://example.org/search?q={searchTerms}\"/>"
        "  <Url type=\"application/atom+xml;profile=opds-catalog\" template=\"/opds/search?query={searchTerms}&amp;page={startPage?}\"/>"
        "</OpenSearchDescription>";
    char tmpl[512];
    CHECK(k93_discover_parse_opensearch_xml(osd, strlen(osd), "https://example.org/osd.xml", tmpl, sizeof(tmpl)) == 0,
          "OpenSearch XML parsed");
    CHECK(strcmp(tmpl, "https://example.org/opds/search?query={searchTerms}&page={startPage?}") == 0,
          "preferred OPDS Atom OpenSearch template");

    char expanded[512];
    CHECK(k93_discover_expand_search_url(tmpl, "Moby Dick", expanded, sizeof(expanded)) == 0, "expand OpenSearch");
    CHECK(strcmp(expanded, "https://example.org/opds/search?query=Moby%20Dick&page=") == 0, "expanded query + optional stripped");

    /* RFC 6570 OPDS 2.0 template (Open Library) */
    CHECK(k93_discover_expand_search_url("https://openlibrary.org/opds/search{?query,language,limit}",
                                         "Beowulf", expanded, sizeof(expanded)) == 0,
          "expand RFC 6570 template");
    CHECK(strcmp(expanded, "https://openlibrary.org/opds/search?query=Beowulf") == 0, "RFC 6570 expanded");

    /* Relative URL resolution */
    char resolved[512];
    CHECK(k93_discover_resolve_url("https://host.org/a/b/feed.xml", "../c/book.epub", resolved, sizeof(resolved)) == 0, "resolve ..");
    CHECK(strcmp(resolved, "https://host.org/a/c/book.epub") == 0, "normalized ..");
    CHECK(k93_discover_resolve_url("https://host.org/opds/", "//cdn.host.org/img.jpg", resolved, sizeof(resolved)) == 0, "proto-rel");
    CHECK(strcmp(resolved, "https://cdn.host.org/img.jpg") == 0, "protocol-relative resolved");
}

static void test_magic_byte_validator(void) {
    char reason[256];

    /* Valid magic signatures */
    const uint8_t epub_hdr[16] = { 0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 };
    CHECK(k93_discover_validate_download_bytes(epub_hdr, sizeof(epub_hdr), "epub", reason, sizeof(reason)) == K93_DL_VALID, "valid EPUB");
    CHECK(k93_discover_validate_download_bytes(epub_hdr, sizeof(epub_hdr), ".cbz", reason, sizeof(reason)) == K93_DL_VALID, "valid CBZ");
    CHECK(k93_discover_validate_download_bytes(epub_hdr, sizeof(epub_hdr), "ZIP", reason, sizeof(reason)) == K93_DL_VALID, "valid ZIP");

    const uint8_t pdf_hdr[16] = "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n";
    CHECK(k93_discover_validate_download_bytes(pdf_hdr, sizeof(pdf_hdr), "pdf", reason, sizeof(reason)) == K93_DL_VALID, "valid PDF");

    const uint8_t djvu_hdr[16] = { 'A','T','&','T','F','O','R','M', 0x00, 0x01, 0x23, 0x45, 'D','J','V','M' };
    CHECK(k93_discover_validate_download_bytes(djvu_hdr, sizeof(djvu_hdr), "djvu", reason, sizeof(reason)) == K93_DL_VALID, "valid DjVu");

    const uint8_t mp3_id3[16] = { 'I', 'D', '3', 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0, 0, 0, 0, 0, 0 };
    CHECK(k93_discover_validate_download_bytes(mp3_id3, sizeof(mp3_id3), "mp3", reason, sizeof(reason)) == K93_DL_VALID, "valid MP3 ID3");

    const uint8_t mp3_sync[16] = { 0xFF, 0xFB, 0x90, 0x64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    CHECK(k93_discover_validate_download_bytes(mp3_sync, sizeof(mp3_sync), "mp3", reason, sizeof(reason)) == K93_DL_VALID, "valid MP3 sync");

    const uint8_t m4b_hdr[16] = { 0x00, 0x00, 0x00, 0x20, 'f', 't', 'y', 'p', 'M', '4', 'B', ' ', 0, 0, 0, 0 };
    CHECK(k93_discover_validate_download_bytes(m4b_hdr, sizeof(m4b_hdr), "m4b", reason, sizeof(reason)) == K93_DL_VALID, "valid M4B");

    const uint8_t fb2_hdr[] = "<?xml version=\"1.0\"?>";
    CHECK(k93_discover_validate_download_bytes(fb2_hdr, sizeof(fb2_hdr) - 1U, "fb2", reason, sizeof(reason)) == K93_DL_VALID, "valid FB2 XML");

    /* Beowulf bug prevention: HTML / XML error pages MUST be rejected! */
    const uint8_t html_doctype[] = "<!DOCTYPE html><html><head><title>404 Not Found</title></head></html>";
    CHECK(k93_discover_validate_download_bytes(html_doctype, sizeof(html_doctype) - 1U, "epub", reason, sizeof(reason)) == K93_DL_ERR_HTML_ERROR_PAGE,
          "HTML DOCTYPE rejected as EPUB");
    CHECK(reason[0] != '\0', "non-empty HTML rejection reason");

    const uint8_t html_bom[] = { 0xEF, 0xBB, 0xBF, ' ', '\n', '<', 'H', 'T', 'M', 'L', '>', 'E', 'r', 'r', 'o', 'r' };
    CHECK(k93_discover_validate_download_bytes(html_bom, sizeof(html_bom), "pdf", reason, sizeof(reason)) == K93_DL_ERR_HTML_ERROR_PAGE,
          "BOM + whitespace + <HTML> rejected as PDF");

    const uint8_t xml_err[] = "<?xml version=\"1.0\"?><Error><Code>AccessDenied</Code></Error>";
    CHECK(k93_discover_validate_download_bytes(xml_err, sizeof(xml_err) - 1U, "epub", reason, sizeof(reason)) == K93_DL_ERR_XML_ERROR_PAGE,
          "XML S3 error rejected as EPUB");

    /* Empty, truncated, and mismatched binary magic */
    CHECK(k93_discover_validate_download_bytes(NULL, 0, "epub", reason, sizeof(reason)) == K93_DL_ERR_EMPTY, "empty rejected");
    CHECK(k93_discover_validate_download_bytes(epub_hdr, 2, "epub", reason, sizeof(reason)) == K93_DL_ERR_TOO_SMALL, "truncated rejected");

    const uint8_t garbage[16] = { 0xDE, 0xAD, 0xBE, 0xEF, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 };
    CHECK(k93_discover_validate_download_bytes(garbage, sizeof(garbage), "epub", reason, sizeof(reason)) == K93_DL_ERR_MAGIC_MISMATCH, "garbage EPUB rejected");
    CHECK(k93_discover_validate_download_bytes(garbage, sizeof(garbage), "pdf", reason, sizeof(reason)) == K93_DL_ERR_MAGIC_MISMATCH, "garbage PDF rejected");
    CHECK(k93_discover_validate_download_bytes(garbage, sizeof(garbage), "djvu", reason, sizeof(reason)) == K93_DL_ERR_MAGIC_MISMATCH, "garbage DjVu rejected");
    CHECK(k93_discover_validate_download_bytes(garbage, sizeof(garbage), "mp3", reason, sizeof(reason)) == K93_DL_ERR_MAGIC_MISMATCH, "garbage MP3 rejected");
    CHECK(k93_discover_validate_download_bytes(garbage, sizeof(garbage), "m4b", reason, sizeof(reason)) == K93_DL_ERR_MAGIC_MISMATCH, "garbage M4B rejected");
    CHECK(strcmp(k93_discover_download_status_string(K93_DL_ERR_HTML_ERROR_PAGE), "html_error_page") == 0, "status string");
}

static void test_malformed_and_depth_limits(void) {
    char deep[512];
    for (size_t i = 0; i < 200; i++) deep[i] = '[';
    for (size_t i = 200; i < 400; i++) deep[i] = ']';
    deep[400] = '\0';

    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    CHECK(k93_discover_parse_feed(deep, 400, NULL, K93_DISCOVER_FMT_AUTO, &feed) != 0,
          "excessively nested JSON rejected safely");
    CHECK(k93_discover_parse_feed("", 0, NULL, K93_DISCOVER_FMT_AUTO, &feed) != 0,
          "empty payload rejected");
    CHECK(k93_discover_parse_feed("{bad json", 9, NULL, K93_DISCOVER_FMT_OPDS2_JSON, &feed) != 0,
          "truncated JSON rejected");
    k93_discover_feed_free(&feed);
}

static void test_security_and_edge_regressions(void) {
    char reason[256];
    /* RTF BOM + whitespace must check trimmed length (tlen < 5), never OOB read */
    const uint8_t rtf_short[7] = { 0xEF, 0xBB, 0xBF, ' ', '{', '\\', 'r' };
    CHECK(k93_discover_validate_download_bytes(rtf_short, sizeof(rtf_short), "rtf", reason, sizeof(reason)) == K93_DL_ERR_TOO_SMALL,
          "short BOM+RTF safely rejected without OOB read");

    /* Truncated MOBI (< 68 bytes) returns TOO_SMALL */
    const uint8_t mobi_short[32] = { 'M', 'O', 'B', 'I' };
    CHECK(k93_discover_validate_download_bytes(mobi_short, sizeof(mobi_short), "mobi", reason, sizeof(reason)) == K93_DL_ERR_TOO_SMALL,
          "truncated MOBI rejected as TOO_SMALL");

    /* Strict http/https scheme allowlist in URL resolver */
    char resolved[256];
    CHECK(k93_discover_resolve_url("https://example.org/opds", "javascript:alert(1)", resolved, sizeof(resolved)) != 0,
          "javascript: URL rejected");
    CHECK(k93_discover_resolve_url("https://example.org/opds", "file:///etc/passwd", resolved, sizeof(resolved)) != 0,
          "file: URL rejected");
    CHECK(k93_discover_resolve_url("https://example.org/opds", "data:text/html,hi", resolved, sizeof(resolved)) != 0,
          "data: URL rejected");

    /* OPDS 1.2 nested <source><title> must not clobber entry <title> */
    const char *nested_opds =
        "<?xml version=\"1.0\"?><feed xmlns=\"http://www.w3.org/2005/Atom\">"
        "<title>Catalog</title>"
        "<entry>"
        "  <id>urn:book:1</id>"
        "  <title>Real Book Title</title>"
        "  <source><title>Feed Source Name</title><id>urn:src</id></source>"
        "  <link rel=\"http://opds-spec.org/acquisition\" type=\"application/epub+zip\" href=\"https://example.org/b.epub\"/>"
        "</entry></feed>";
    K93DiscoverFeed feed;
    k93_discover_feed_init(&feed);
    CHECK(k93_discover_parse_opds1_xml(nested_opds, strlen(nested_opds), "https://example.org/opds", &feed) == 0,
          "nested OPDS 1.2 parsed");
    CHECK(feed.entry_count == 1 && strcmp(feed.entries[0].title, "Real Book Title") == 0,
          "nested <source><title> did not clobber entry title");
    k93_discover_feed_free(&feed);

    /* Wikisource invalid subdomain characters sanitized to 'en' */
    const char *ws_json = "[\"Test\",[\"Book\"],[\"\"],[\"https://en.wikisource.org/wiki/Book\"]]";
    k93_discover_feed_init(&feed);
    CHECK(k93_discover_parse_wikisource_json(ws_json, strlen(ws_json),
                                             "https://en&x=1.wikisource.org/w/api.php", &feed) == 0,
          "Wikisource hostile subdomain parsed safely");
    CHECK(feed.entry_count == 1 && strcmp(feed.entries[0].language, "en") == 0,
          "Wikisource hostile lang fallback to en");
    k93_discover_feed_free(&feed);
}

int main(void) {
    test_opds1_standard_ebooks();
    test_opds1_navigation_and_thumbnails();
    test_opds2_openlibrary();
    test_gutendex_json();
    test_archive_json_and_files();
    test_librivox_json_and_rss();
    test_openstax_json();
    test_wikisource_json();
    test_opensearch_and_url_helpers();
    test_magic_byte_validator();
    test_malformed_and_depth_limits();
    test_security_and_edge_regressions();
    printf("PASS: test_discover_core (%d checks across 7 catalog formats, OpenSearch, Archive files, RSS, security regressions, and magic-byte validator)\n",
           g_checks);
    return 0;
}

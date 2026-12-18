#define MINIZ_NO_ZLIB_COMPATIBLE_NAMES
#import "K93EPUBParser.h"
#import "K93TextEncoding.h"
#import "K93XMLHelpers.h"
#import "../net/K93DiscoverCore.h"
#import "miniz.h"

#import <ctype.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

static const NSUInteger K93EPUBLargeChapterThreshold = 49152;
static const NSUInteger K93EPUBSubChapterTargetChars = 32768;

#pragma mark - ZIP Helpers

static NSString *K93ZipDecodeEntryName(const char *rawName) {
    if (rawName == NULL || rawName[0] == '\0') return @"";
    NSString *s = [NSString stringWithUTF8String:rawName];
    if (s != nil) return s;
    /* Fallback for legacy non-UTF-8 ZIP entry names (Central European / Latin-1) */
    s = [NSString stringWithCString:rawName encoding:NSWindowsCP1250StringEncoding];
    if (s != nil) return s;
    s = [NSString stringWithCString:rawName encoding:NSISOLatin1StringEncoding];
    return s ?: @"";
}

static NSString *K93ZipNormalizePath(NSString *path) {
    if (path.length == 0) return @"";
    NSString *norm = [path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    while ([norm hasPrefix:@"/"]) norm = [norm substringFromIndex:1];
    while ([norm hasPrefix:@"./"]) norm = [norm substringFromIndex:2];
    return norm;
}

static NSString *K93ZipPercentEncodePathSegments(NSString *path) {
    if (path.length == 0) return @"";
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    NSMutableArray<NSString *> *encoded = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *seg in parts) {
        char buf[1024];
        const char *utf8 = seg.UTF8String;
        if (utf8 && k93_discover_url_encode(utf8, buf, sizeof(buf)) == 0) {
            NSString *es = [NSString stringWithUTF8String:buf];
            [encoded addObject:(es ?: seg)];
        } else {
            [encoded addObject:seg];
        }
    }
    return [encoded componentsJoinedByString:@"/"];
}

static BOOL K93OpenEPUBZip(mz_zip_archive *zip, NSString *filePath, NSError **error) {
    if (zip == NULL || filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93EPUBParser" code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty file path" }];
        }
        return NO;
    }

    const char *cpath = filePath.fileSystemRepresentation;
    if (cpath == NULL || cpath[0] == '\0') {
        cpath = filePath.UTF8String;
    }

    memset(zip, 0, sizeof(*zip));
    if (mz_zip_reader_init_file(zip, cpath, 0)) {
        return YES;
    }
    memset(zip, 0, sizeof(*zip));
    if (mz_zip_reader_init_file(zip, cpath, MZ_ZIP_FLAG_DO_NOT_SORT_CENTRAL_DIRECTORY)) {
        return YES;
    }

    /* Inspect file header for leading ZIP preamble (PK\x03\x04) or HTML/XML error pages */
    FILE *fp = fopen(cpath, "rb");
    if (fp == NULL) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93EPUBParser" code:2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Unable to open EPUB file" }];
        }
        return NO;
    }

    off_t totalSize = 0;
    if (fseeko(fp, 0, SEEK_END) == 0) {
        totalSize = ftello(fp);
        fseeko(fp, 0, SEEK_SET);
    }

    size_t probeCap = 65536U;
    if (totalSize > 0 && (size_t)totalSize < probeCap) {
        probeCap = (size_t)totalSize;
    }
    uint8_t *probe = (probeCap > 0) ? (uint8_t *)malloc(probeCap) : NULL;
    size_t probeLen = (probe != NULL) ? fread(probe, 1, probeCap, fp) : 0;
    fclose(fp);

    /* Preamble recovery: scan up to first 64 KB for PK\x03\x04 local file header */
    if (probe != NULL && probeLen >= 4U && totalSize >= 22) {
        int attempts = 0;
        for (size_t ofs = 1U; ofs + 4U <= probeLen && attempts < 8; ofs++) {
            if (probe[ofs] == 0x50 && probe[ofs + 1] == 0x4B &&
                probe[ofs + 2] == 0x03 && probe[ofs + 3] == 0x04) {
                attempts++;
                if ((off_t)ofs < totalSize && (totalSize - (off_t)ofs) >= 22) {
                    mz_uint64 remSize = (mz_uint64)(totalSize - (off_t)ofs);
                    memset(zip, 0, sizeof(*zip));
                    if (mz_zip_reader_init_file_v2(zip, cpath, 0, (mz_uint64)ofs, remSize) &&
                        mz_zip_reader_get_num_files(zip) > 0) {
                        free(probe);
                        return YES;
                    }
                    mz_zip_reader_end(zip);
                    memset(zip, 0, sizeof(*zip));
                    if (mz_zip_reader_init_file_v2(zip, cpath, MZ_ZIP_FLAG_DO_NOT_SORT_CENTRAL_DIRECTORY,
                                                   (mz_uint64)ofs, remSize) &&
                        mz_zip_reader_get_num_files(zip) > 0) {
                        free(probe);
                        return YES;
                    }
                    mz_zip_reader_end(zip);
                }
            }
        }
    }

    /* Classify invalid/corrupt payload clearly (HTML error page vs XML vs truncated/corrupt) */
    NSString *errMsg = @"Invalid or corrupted EPUB ZIP archive";
    if (probeLen == 0) {
        errMsg = @"EPUB file is empty (0 bytes)";
    } else if (probe != NULL) {
        char reason[256];
        reason[0] = '\0';
        size_t checkLen = (probeLen < 512U) ? probeLen : 512U;
        K93DiscoverDownloadStatus st = k93_discover_validate_download_bytes(probe, checkLen, "epub", reason, sizeof(reason));
        if (st == K93_DL_ERR_HTML_ERROR_PAGE) {
            errMsg = @"Invalid EPUB: file contains an HTML web page instead of an EPUB archive. Please re-download this book.";
        } else if (st == K93_DL_ERR_XML_ERROR_PAGE) {
            errMsg = @"Invalid EPUB: file contains an XML error document instead of an EPUB archive.";
        } else if (reason[0] != '\0') {
            errMsg = [NSString stringWithFormat:@"Invalid EPUB: %s", reason];
        }
    }
    free(probe);

    if (error) {
        *error = [NSError errorWithDomain:@"K93EPUBParser" code:2
                                 userInfo:@{ NSLocalizedDescriptionKey: errMsg }];
    }
    return NO;
}

static NSData *K93ZipExtractIndex(mz_zip_archive *zip, int idx) {
    if (zip == NULL || idx < 0) return nil;
    mz_zip_archive_file_stat fstat;
    if (!mz_zip_reader_file_stat(zip, (mz_uint)idx, &fstat) ||
        fstat.m_uncomp_size > (32ULL * 1024ULL * 1024ULL)) {
        return nil;
    }
    size_t uncompSize = 0;
    void *ptr = mz_zip_reader_extract_to_heap(zip, (mz_uint)idx, &uncompSize, 0);
    if (ptr == NULL) return nil;
    NSData *data = [NSData dataWithBytes:ptr length:uncompSize];
    mz_free(ptr);
    return data;
}

static int K93ZipLocateEntryIndex(mz_zip_archive *zip, NSString *entryPath) {
    if (zip == NULL || entryPath.length == 0) return -1;

    NSString *clean = K93ZipNormalizePath(entryPath);
    if (clean.length == 0) return -1;

    /* Fast path 1: direct ASCII case-insensitive binary search */
    int idx = mz_zip_reader_locate_file(zip, clean.UTF8String, NULL, 0);
    if (idx >= 0) return idx;

    /* Fast path 2: NFC and NFD canonical UTF-8 forms (e.g. Beowulf / Beowuelf diacritics) */
    NSString *nfc = clean.precomposedStringWithCanonicalMapping;
    if (nfc.length > 0 && ![nfc isEqualToString:clean]) {
        idx = mz_zip_reader_locate_file(zip, nfc.UTF8String, NULL, 0);
        if (idx >= 0) return idx;
    }
    NSString *nfd = clean.decomposedStringWithCanonicalMapping;
    if (nfd.length > 0 && ![nfd isEqualToString:clean]) {
        idx = mz_zip_reader_locate_file(zip, nfd.UTF8String, NULL, 0);
        if (idx >= 0) return idx;
    }

    /* Fast path 3: literal percent-encoded spaces or UTF-8 bytes stored inside ZIP entry names */
    if ([clean containsString:@" "]) {
        NSString *pct = [clean stringByReplacingOccurrencesOfString:@" " withString:@"%20"];
        idx = mz_zip_reader_locate_file(zip, pct.UTF8String, NULL, 0);
        if (idx >= 0) return idx;
    }
    NSString *pctFull = K93ZipPercentEncodePathSegments(nfc ?: clean);
    if (pctFull.length > 0 && ![pctFull isEqualToString:clean]) {
        idx = mz_zip_reader_locate_file(zip, pctFull.UTF8String, NULL, 0);
        if (idx >= 0) return idx;
    }

    /* Fast path 4: Windows backslash separators stored inside ZIP */
    if ([clean containsString:@"/"]) {
        NSString *bs = [clean stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
        idx = mz_zip_reader_locate_file(zip, bs.UTF8String, NULL, 0);
        if (idx >= 0) return idx;
    }

    /* Resilient fallback: scan central directory comparing normalized case-insensitive NFC/NFD paths */
    NSString *targetNFC = (nfc ?: clean).lowercaseString;
    NSString *targetNFD = (nfd ?: clean).lowercaseString;
    NSString *targetPct = pctFull.lowercaseString;
    BOOL lookingForContainer = [targetNFC isEqualToString:@"meta-inf/container.xml"];

    mz_uint numFiles = mz_zip_reader_get_num_files(zip);
    for (mz_uint i = 0; i < numFiles; i++) {
        char fname[1024];
        mz_uint n = mz_zip_reader_get_filename(zip, i, fname, sizeof(fname));
        if (n == 0 || n >= sizeof(fname)) continue;
        NSString *decoded = K93ZipNormalizePath(K93ZipDecodeEntryName(fname));
        if (decoded.length == 0) continue;

        NSString *candNFC = decoded.precomposedStringWithCanonicalMapping.lowercaseString;
        if ([candNFC isEqualToString:targetNFC] ||
            [decoded.decomposedStringWithCanonicalMapping.lowercaseString isEqualToString:targetNFD] ||
            (targetPct.length > 0 && [candNFC isEqualToString:targetPct])) {
            return (int)i;
        }
        /* Handle percent-encoded entry names inside ZIP */
        if ([decoded containsString:@"%"]) {
            char *res = k93_resolve_zip_path("", decoded.UTF8String);
            if (res != NULL) {
                NSString *unesc = K93ZipNormalizePath(K93ZipDecodeEntryName(res));
                free(res);
                if ([unesc.precomposedStringWithCanonicalMapping.lowercaseString isEqualToString:targetNFC]) {
                    return (int)i;
                }
            }
        }
        if (lookingForContainer && [candNFC hasSuffix:@"/meta-inf/container.xml"]) {
            return (int)i;
        }
    }

    return -1;
}

static NSData *K93ZipReadEntry(mz_zip_archive *zip, NSString *entryPath) {
    int idx = K93ZipLocateEntryIndex(zip, entryPath);
    if (idx < 0) return nil;
    return K93ZipExtractIndex(zip, idx);
}

/* Ensures raw XML/XHTML bytes are UTF-8 (fast zero-copy path when already UTF-8,
 * falls back to K93TextEncoding for UTF-16 / Win1251 / Win1250 / ISO-8859-1). */
static NSData *K93EnsureUTF8Data(NSData *data) {
    if (data.length == 0) return data;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t len = data.length;

    /* UTF-8 BOM */
    if (len >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        return [data subdataWithRange:NSMakeRange(3, len - 3)];
    }
    /* UTF-16 BOM */
    if (len >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF))) {
        NSString *s = [K93TextEncoding decodeData:data];
        return [s dataUsingEncoding:NSUTF8StringEncoding] ?: data;
    }
    if (k93_is_valid_utf8(bytes, len)) {
        return data;
    }
    NSString *decoded = [K93TextEncoding decodeData:data];
    return [decoded dataUsingEncoding:NSUTF8StringEncoding] ?: data;
}

static NSString *K93DecodeEntitiesString(const char *ptr, size_t len) {
    if (ptr == NULL || len == 0) return @"";
    size_t outLen = 0;
    char *dec = k93_decode_html_entities_alloc(ptr, len, &outLen);
    if (dec == NULL) return @"";
    NSString *s = [[NSString alloc] initWithBytesNoCopy:dec
                                                 length:outLen
                                               encoding:NSUTF8StringEncoding
                                           freeWhenDone:YES];
    if (s == nil) {
        free(dec);
        return @"";
    }
    return s;
}

static NSString *K93AttrFromTag(const char *tag, size_t tagLen, const char *attr) {
    char *val = k93_xml_find_attr_alloc(tag, tagLen, attr);
    if (val == NULL) return nil;
    NSString *s = [NSString stringWithUTF8String:val];
    free(val);
    return s;
}

static NSString *K93ResolvePath(NSString *basePath, NSString *href) {
    if (href.length == 0) return @"";
    char *resolved = k93_resolve_zip_path(basePath.UTF8String, href.UTF8String);
    if (resolved == NULL) return @"";
    NSString *s = [NSString stringWithUTF8String:resolved] ?: @"";
    free(resolved);
    return s;
}

static NSString *K93CleanSingleLineTitle(NSString *raw) {
    if (raw.length == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:raw.length];
    BOOL wasSpace = YES;
    NSUInteger len = raw.length;
    for (NSUInteger i = 0; i < len; i++) {
        unichar ch = [raw characterAtIndex:i];
        if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == 0x2003 || ch == 0x2002 || ch == 0x00A0) {
            if (!wasSpace) {
                [out appendString:@" "];
                wasSpace = YES;
            }
        } else {
            [out appendFormat:@"%C", ch];
            wasSpace = NO;
        }
    }
    return [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

/* Fast whitespace collapse using a stack buffer (eliminates per-char NSString allocs). */
static void K93EPUBAppendCollapsedWhitespace(NSMutableString *dst, NSString *src, BOOL *lastWasSpace) {
    NSUInteger len = src.length;
    if (len == 0) return;

    unichar outBuf[512];
    NSUInteger outIdx = 0;
    BOOL wasSpace = *lastWasSpace;

    for (NSUInteger k = 0; k < len; k++) {
        unichar ch = [src characterAtIndex:k];
        if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
            if (!wasSpace) {
                outBuf[outIdx++] = ' ';
                wasSpace = YES;
            }
        } else {
            outBuf[outIdx++] = ch;
            wasSpace = NO;
        }
        if (outIdx == sizeof(outBuf) / sizeof(outBuf[0])) {
            [dst appendString:[NSString stringWithCharacters:outBuf length:outIdx]];
            outIdx = 0;
        }
    }
    if (outIdx > 0) {
        [dst appendString:[NSString stringWithCharacters:outBuf length:outIdx]];
    }
    *lastWasSpace = wasSpace;
}

/* Case-insensitive helper to extract local tag name (strips namespace prefix like "dc:" or "opf:"). */
static void K93ExtractTagName(const char *tag, size_t tagLen, char *outName, size_t outCap, BOOL *outClosing, BOOL *outSelfClosing) {
    *outClosing = NO;
    *outSelfClosing = NO;
    outName[0] = '\0';

    size_t i = 0;
    while (i < tagLen && isspace((unsigned char)tag[i])) i++;
    if (i < tagLen && tag[i] == '/') {
        *outClosing = YES;
        i++;
        while (i < tagLen && isspace((unsigned char)tag[i])) i++;
    }

    size_t start = i;
    while (i < tagLen && !isspace((unsigned char)tag[i]) && tag[i] != '/' && tag[i] != '>') {
        i++;
    }
    size_t end = i;

    /* Check self-closing before '>' */
    size_t tail = tagLen;
    while (tail > 0 && isspace((unsigned char)tag[tail - 1])) tail--;
    if (tail > 0 && tag[tail - 1] == '/') {
        *outSelfClosing = YES;
    }

    /* Strip namespace prefix if present */
    size_t colon = start;
    for (size_t k = start; k < end; k++) {
        if (tag[k] == ':') {
            colon = k + 1;
        }
    }
    size_t nameLen = end - colon;
    if (nameLen >= outCap) nameLen = outCap - 1;
    for (size_t k = 0; k < nameLen; k++) {
        outName[k] = (char)tolower((unsigned char)tag[colon + k]);
    }
    outName[nameLen] = '\0';
}

static size_t K93FindClosingRawTag(const char *buf, size_t len, size_t from, const char *rawTagName) {
    size_t nlen = strlen(rawTagName);
    size_t i = from;
    while (i + 2 + nlen <= len) {
        if (buf[i] == '<' && buf[i + 1] == '/') {
            size_t k = 0;
            while (k < nlen && tolower((unsigned char)buf[i + 2 + k]) == rawTagName[k]) k++;
            if (k == nlen) {
                size_t after = i + 2 + nlen;
                if (after >= len || isspace((unsigned char)buf[after]) || buf[after] == '>' || buf[after] == '/') {
                    while (after < len && buf[after] != '>') after++;
                    return (after < len) ? (after + 1) : len;
                }
            }
        }
        i++;
    }
    return len;
}

/* Simple XML/XHTML scanner invoking callbacks on tags and text runs. */
typedef void (^K93XMLTagBlock)(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing);
typedef void (^K93XMLTextBlock)(const char *text, size_t len);

static void K93ScanXML(const char *buf, size_t len, K93XMLTagBlock onTag, K93XMLTextBlock onText) {
    size_t i = 0;
    while (i < len) {
        if (buf[i] == '<') {
            /* XML comment <!-- ... --> */
            if (i + 4 <= len && memcmp(buf + i, "<!--", 4) == 0) {
                size_t j = i + 4;
                while (j + 3 <= len && memcmp(buf + j, "-->", 3) != 0) j++;
                i = (j + 3 <= len) ? (j + 3) : len;
                continue;
            }
            /* CDATA <![CDATA[ ... ]]> */
            if (i + 9 <= len && memcmp(buf + i, "<![CDATA[", 9) == 0) {
                size_t start = i + 9;
                size_t j = start;
                while (j + 3 <= len && memcmp(buf + j, "]]>", 3) != 0) j++;
                if (onText && j > start) onText(buf + start, j - start);
                i = (j + 3 <= len) ? (j + 3) : len;
                continue;
            }
            /* Processing instruction <? ... ?> or declaration <! ... > */
            if (i + 1 < len && (buf[i + 1] == '?' || buf[i + 1] == '!')) {
                size_t j = i + 2;
                while (j < len && buf[j] != '>') j++;
                i = (j < len) ? (j + 1) : len;
                continue;
            }

            /* Normal tag <...> respecting quoted attribute values */
            size_t start = i + 1;
            size_t j = start;
            char inQuote = 0;
            while (j < len) {
                char c = buf[j];
                if (inQuote) {
                    if (c == inQuote) inQuote = 0;
                } else {
                    if (c == '"' || c == '\'') inQuote = c;
                    else if (c == '>') break;
                }
                j++;
            }
            if (j < len && buf[j] == '>') {
                char tagName[64];
                BOOL isClosing = NO, isSelfClosing = NO;
                K93ExtractTagName(buf + start, j - start, tagName, sizeof(tagName), &isClosing, &isSelfClosing);
                if (onTag && tagName[0] != '\0') {
                    onTag(tagName, buf + start, j - start, isClosing, isSelfClosing);
                }
                i = j + 1;

                /* Safely skip raw script/style content so inline '<' cannot desync scanner */
                if (!isClosing && !isSelfClosing &&
                    (strcmp(tagName, "script") == 0 || strcmp(tagName, "style") == 0)) {
                    i = K93FindClosingRawTag(buf, len, i, tagName);
                }
            } else {
                break;
            }
        } else {
            size_t start = i;
            while (i < len && buf[i] != '<') i++;
            if (onText && i > start) {
                onText(buf + start, i - start);
            }
        }
    }
}

#pragma mark - OPF Info Structure

@interface K93OPFPackage : NSObject
@property (nonatomic, copy) NSString *opfPath;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *author;
@property (nonatomic, copy) NSString *language;
@property (nonatomic, copy) NSString *seriesName;
@property (nonatomic, assign) double seriesIndex;
@property (nonatomic, copy) NSString *coverHref;
@property (nonatomic, copy) NSString *guideCoverHref;
@property (nonatomic, copy) NSString *ncxHref;
@property (nonatomic, copy) NSString *navHref;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *manifest;
@property (nonatomic, strong) NSMutableArray<NSString *> *spineHrefs;
@end

@implementation K93OPFPackage
- (instancetype)init {
    self = [super init];
    if (self) {
        _title = @"";
        _author = @"";
        _language = @"";
        _seriesName = @"";
        _seriesIndex = 0.0;
        _manifest = [NSMutableDictionary dictionary];
        _spineHrefs = [NSMutableArray array];
    }
    return self;
}
@end

static NSString *K93FindOPFPath(mz_zip_archive *zip) {
    NSData *containerData = K93EnsureUTF8Data(K93ZipReadEntry(zip, @"META-INF/container.xml"));
    if (containerData.length > 0) {
        __block NSString *rootfilePath = nil;
        K93ScanXML((const char *)containerData.bytes, containerData.length,
                   ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
            (void)isSelfClosing;
            if (!isClosing && rootfilePath == nil && strcmp(tagName, "rootfile") == 0) {
                NSString *fp = K93AttrFromTag(rawTag, rawLen, "full-path");
                if (fp.length > 0) {
                    /* Normalize percent-encoding / leading slashes */
                    rootfilePath = K93ResolvePath(@"", fp);
                }
            }
        }, nil);
        if (rootfilePath.length > 0 && K93ZipLocateEntryIndex(zip, rootfilePath) >= 0) {
            return rootfilePath;
        }
    }

    /* Fallback: scan ZIP directory for first .opf file (supports UTF-8 & legacy non-ASCII names) */
    mz_uint numFiles = mz_zip_reader_get_num_files(zip);
    for (mz_uint i = 0; i < numFiles; i++) {
        char fname[1024];
        mz_uint n = mz_zip_reader_get_filename(zip, i, fname, sizeof(fname));
        if (n > 4 && n < sizeof(fname)) {
            NSString *s = K93ZipDecodeEntryName(fname);
            if ([s.lowercaseString hasSuffix:@".opf"]) {
                return s;
            }
        }
    }
    return nil;
}

static NSString *K93FindFallbackNCXPath(mz_zip_archive *zip) {
    mz_uint numFiles = mz_zip_reader_get_num_files(zip);
    for (mz_uint i = 0; i < numFiles; i++) {
        char fname[1024];
        mz_uint n = mz_zip_reader_get_filename(zip, i, fname, sizeof(fname));
        if (n > 4 && n < sizeof(fname)) {
            NSString *s = K93ZipDecodeEntryName(fname);
            if ([s.lowercaseString hasSuffix:@".ncx"]) {
                return s;
            }
        }
    }
    return nil;
}

static BOOL K93TokenListContains(NSString *list, NSString *token) {
    if (list.length == 0 || token.length == 0) return NO;
    NSArray<NSString *> *parts = [list componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (NSString *p in parts) {
        if ([p.lowercaseString isEqualToString:token.lowercaseString]) {
            return YES;
        }
    }
    return NO;
}

/* Extracts the first <img src=...> or SVG <image xlink:href=...> inside a cover XHTML wrapper. */
static NSString *K93ExtractImageHrefFromCoverXHTML(mz_zip_archive *zip, NSString *xhtmlPath) {
    NSData *data = K93EnsureUTF8Data(K93ZipReadEntry(zip, xhtmlPath));
    if (data.length == 0) return nil;

    __block NSString *imgHref = nil;
    K93ScanXML((const char *)data.bytes, data.length,
               ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        (void)isSelfClosing;
        if (imgHref != nil || isClosing) return;
        if (strcmp(tagName, "img") == 0 || strcmp(tagName, "image") == 0) {
            NSString *src = K93AttrFromTag(rawTag, rawLen, "src");
            if (src.length == 0) src = K93AttrFromTag(rawTag, rawLen, "xlink:href");
            if (src.length == 0) src = K93AttrFromTag(rawTag, rawLen, "href");
            if (src.length > 0) {
                imgHref = K93ResolvePath(xhtmlPath, src);
            }
        }
    }, nil);

    return imgHref;
}

static BOOL K93PathLooksLikeImage(NSString *path, NSString *mediaType) {
    if ([mediaType.lowercaseString hasPrefix:@"image/"]) return YES;
    NSString *ext = path.pathExtension.lowercaseString;
    return [ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"] ||
           [ext isEqualToString:@"png"] || [ext isEqualToString:@"gif"] ||
           [ext isEqualToString:@"webp"];
}

static K93OPFPackage *K93ParseOPF(mz_zip_archive *zip, NSString *opfPath) {
    NSData *opfData = K93EnsureUTF8Data(K93ZipReadEntry(zip, opfPath));
    if (opfData.length == 0) return nil;

    K93OPFPackage *pkg = [[K93OPFPackage alloc] init];
    pkg.opfPath = opfPath;

    __block BOOL inMetadata = NO;
    __block NSString *activeMetaTag = nil;
    __block BOOL activeCreatorIsAuthor = NO;
    __block BOOL hasExplicitAuthor = NO;
    __block NSMutableString *metaBuf = [NSMutableString string];
    __block NSString *activeMetaProp = nil;
    __block NSString *activeMetaId = nil;
    __block NSString *activeMetaRefines = nil;
    __block NSString *epub3SeriesId = nil;
    __block NSString *epub3SeriesName = nil;
    __block double epub3SeriesIndex = 0.0;
    NSMutableDictionary<NSString *, NSNumber *> *groupPositionsById = [NSMutableDictionary dictionary];
    __block NSString *metaCoverId = nil;
    __block NSString *spineTocId = nil;
    NSMutableArray<NSString *> *spineIds = [NSMutableArray array];
    NSMutableArray<NSString *> *allSpineIds = [NSMutableArray array];

    K93ScanXML((const char *)opfData.bytes, opfData.length,
               ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tagName, "metadata") == 0) {
            if (!isSelfClosing) inMetadata = !isClosing;
            return;
        }

        if (inMetadata) {
            if (!isClosing && !isSelfClosing &&
                (strcmp(tagName, "title") == 0 || strcmp(tagName, "creator") == 0 || strcmp(tagName, "language") == 0)) {
                activeMetaTag = [NSString stringWithUTF8String:tagName];
                [metaBuf setString:@""];
                if (strcmp(tagName, "creator") == 0) {
                    NSString *role = K93AttrFromTag(rawTag, rawLen, "opf:role") ?: K93AttrFromTag(rawTag, rawLen, "role");
                    activeCreatorIsAuthor = [role.lowercaseString isEqualToString:@"aut"];
                } else {
                    activeCreatorIsAuthor = NO;
                }
            } else if (isClosing && activeMetaTag != nil && strcmp(tagName, activeMetaTag.UTF8String) == 0) {
                NSString *val = K93CleanSingleLineTitle(metaBuf);
                if ([activeMetaTag isEqualToString:@"title"] && pkg.title.length == 0 && val.length > 0) {
                    pkg.title = val;
                } else if ([activeMetaTag isEqualToString:@"creator"] && val.length > 0) {
                    if (pkg.author.length == 0 || (activeCreatorIsAuthor && !hasExplicitAuthor)) {
                        pkg.author = val;
                        if (activeCreatorIsAuthor) hasExplicitAuthor = YES;
                    }
                } else if ([activeMetaTag isEqualToString:@"language"] && pkg.language.length == 0 && val.length > 0) {
                    pkg.language = val;
                }
                activeMetaTag = nil;
            } else if (!isClosing && strcmp(tagName, "meta") == 0) {
                NSString *name = K93AttrFromTag(rawTag, rawLen, "name");
                NSString *content = K93AttrFromTag(rawTag, rawLen, "content");
                NSString *lowerName = name.lowercaseString;
                if ([lowerName isEqualToString:@"cover"] && content.length > 0) {
                    metaCoverId = content;
                } else if ([lowerName isEqualToString:@"calibre:series"] && content.length > 0 && pkg.seriesName.length == 0) {
                    pkg.seriesName = K93CleanSingleLineTitle(content);
                } else if ([lowerName isEqualToString:@"calibre:series_index"] && content.length > 0 && pkg.seriesIndex <= 0.0) {
                    double idxVal = [content doubleValue];
                    if (idxVal > 0.0) pkg.seriesIndex = idxVal;
                }
                if (!isSelfClosing) {
                    NSString *prop = K93AttrFromTag(rawTag, rawLen, "property");
                    if (prop.length > 0) {
                        NSString *lp = prop.lowercaseString;
                        if ([lp isEqualToString:@"belongs-to-collection"] ||
                            [lp isEqualToString:@"group-position"]) {
                            activeMetaTag = @"meta";
                            activeMetaProp = lp;
                            activeMetaId = K93AttrFromTag(rawTag, rawLen, "id");
                            activeMetaRefines = K93AttrFromTag(rawTag, rawLen, "refines");
                            [metaBuf setString:@""];
                        }
                    }
                }
            } else if (isClosing && activeMetaTag != nil && [activeMetaTag isEqualToString:@"meta"] && strcmp(tagName, "meta") == 0) {
                NSString *val = K93CleanSingleLineTitle(metaBuf);
                if ([activeMetaProp isEqualToString:@"belongs-to-collection"] && val.length > 0 && epub3SeriesName.length == 0) {
                    epub3SeriesName = val;
                    epub3SeriesId = activeMetaId;
                } else if ([activeMetaProp isEqualToString:@"group-position"] && val.length > 0) {
                    double pos = [val doubleValue];
                    if (pos > 0.0) {
                        NSString *refKey = activeMetaRefines ?: @"";
                        while ([refKey hasPrefix:@"#"]) refKey = [refKey substringFromIndex:1];
                        if (refKey.length > 0) {
                            groupPositionsById[refKey] = @(pos);
                        } else if (epub3SeriesIndex <= 0.0) {
                            epub3SeriesIndex = pos;
                        }
                    }
                }
                activeMetaTag = nil;
                activeMetaProp = nil;
                activeMetaId = nil;
                activeMetaRefines = nil;
            }
            return;
        }

        if (!isClosing && strcmp(tagName, "item") == 0) {
            NSString *itemId = K93AttrFromTag(rawTag, rawLen, "id");
            NSString *href = K93AttrFromTag(rawTag, rawLen, "href");
            NSString *mediaType = K93AttrFromTag(rawTag, rawLen, "media-type") ?: @"";
            NSString *properties = K93AttrFromTag(rawTag, rawLen, "properties") ?: @"";

            if (itemId.length > 0 && href.length > 0) {
                NSString *resolved = K93ResolvePath(opfPath, href);
                pkg.manifest[itemId] = @{
                    @"href": resolved,
                    @"rawHref": href,
                    @"mediaType": mediaType,
                    @"properties": properties
                };
                if (K93TokenListContains(properties, @"cover-image") && pkg.coverHref.length == 0) {
                    pkg.coverHref = resolved;
                }
                if (K93TokenListContains(properties, @"nav") && pkg.navHref.length == 0) {
                    pkg.navHref = resolved;
                }
                if ([mediaType.lowercaseString isEqualToString:@"application/x-dtbncx+xml"] && pkg.ncxHref.length == 0) {
                    pkg.ncxHref = resolved;
                }
            }
        } else if (!isClosing && strcmp(tagName, "spine") == 0) {
            NSString *tocAttr = K93AttrFromTag(rawTag, rawLen, "toc");
            if (tocAttr.length > 0) {
                spineTocId = tocAttr;
            }
        } else if (!isClosing && strcmp(tagName, "itemref") == 0) {
            NSString *idref = K93AttrFromTag(rawTag, rawLen, "idref");
            NSString *linear = K93AttrFromTag(rawTag, rawLen, "linear");
            if (idref.length > 0) {
                [allSpineIds addObject:idref];
                if (![linear.lowercaseString isEqualToString:@"no"]) {
                    [spineIds addObject:idref];
                }
            }
        } else if (!isClosing && strcmp(tagName, "reference") == 0) {
            NSString *refType = K93AttrFromTag(rawTag, rawLen, "type").lowercaseString;
            NSString *refHref = K93AttrFromTag(rawTag, rawLen, "href");
            if ([refType isEqualToString:@"cover"] && refHref.length > 0 && pkg.guideCoverHref.length == 0) {
                pkg.guideCoverHref = K93ResolvePath(opfPath, refHref);
            }
        }
    }, ^(const char *text, size_t len) {
        if (activeMetaTag != nil) {
            [metaBuf appendString:K93DecodeEntitiesString(text, len)];
        }
    });

    if (pkg.seriesName.length == 0 && epub3SeriesName.length > 0) {
        pkg.seriesName = epub3SeriesName;
    }
    if (pkg.seriesIndex <= 0.0) {
        if (epub3SeriesId.length > 0 && groupPositionsById[epub3SeriesId] != nil) {
            pkg.seriesIndex = [groupPositionsById[epub3SeriesId] doubleValue];
        } else if (epub3SeriesIndex > 0.0) {
            pkg.seriesIndex = epub3SeriesIndex;
        }
    }

    /* Resolve EPUB2 cover id (exact id, case-insensitive id, or href match) */
    if (pkg.coverHref.length == 0 && metaCoverId.length > 0) {
        NSDictionary *coverItem = pkg.manifest[metaCoverId];
        if (coverItem == nil) {
            NSString *lowerCover = metaCoverId.lowercaseString;
            for (NSString *key in pkg.manifest) {
                NSDictionary *it = pkg.manifest[key];
                if ([key.lowercaseString isEqualToString:lowerCover] ||
                    [[it[@"rawHref"] lowercaseString] isEqualToString:lowerCover] ||
                    [[it[@"href"] lowercaseString] hasSuffix:lowerCover]) {
                    coverItem = it;
                    break;
                }
            }
        }
        if (coverItem[@"href"]) {
            NSString *candidate = coverItem[@"href"];
            if (K93PathLooksLikeImage(candidate, coverItem[@"mediaType"])) {
                pkg.coverHref = candidate;
            } else {
                /* Cover id points to an XHTML wrapper: extract its embedded image */
                NSString *innerImg = K93ExtractImageHrefFromCoverXHTML(zip, candidate);
                if (innerImg.length > 0) pkg.coverHref = innerImg;
            }
        }
    }

    /* Fallback 1: <guide><reference type="cover" href="..."/> */
    if (pkg.coverHref.length == 0 && pkg.guideCoverHref.length > 0) {
        if (K93PathLooksLikeImage(pkg.guideCoverHref, @"")) {
            pkg.coverHref = pkg.guideCoverHref;
        } else {
            NSString *innerImg = K93ExtractImageHrefFromCoverXHTML(zip, pkg.guideCoverHref);
            if (innerImg.length > 0) pkg.coverHref = innerImg;
        }
    }

    /* Fallback 2: manifest image item whose id or href contains "cover" */
    if (pkg.coverHref.length == 0) {
        for (NSString *key in pkg.manifest) {
            NSDictionary *item = pkg.manifest[key];
            NSString *mt = [item[@"mediaType"] lowercaseString];
            NSString *hr = [item[@"href"] lowercaseString];
            if ([mt hasPrefix:@"image/"] && ([key.lowercaseString containsString:@"cover"] || [hr containsString:@"cover"])) {
                pkg.coverHref = item[@"href"];
                break;
            }
        }
    }

    /* Resolve NCX from spine toc attribute or ZIP scan */
    if (pkg.ncxHref.length == 0 && spineTocId.length > 0) {
        NSDictionary *ncxItem = pkg.manifest[spineTocId];
        if (ncxItem[@"href"]) {
            pkg.ncxHref = ncxItem[@"href"];
        }
    }
    if (pkg.ncxHref.length == 0) {
        pkg.ncxHref = K93FindFallbackNCXPath(zip);
    }

    NSArray<NSString *> *useSpine = (spineIds.count > 0) ? spineIds : allSpineIds;
    for (NSString *idref in useSpine) {
        NSDictionary *item = pkg.manifest[idref];
        NSString *href = item[@"href"];
        if (href.length > 0) {
            [pkg.spineHrefs addObject:href];
        }
    }

    return pkg;
}

#pragma mark - TOC Parsers (EPUB3 nav.xhtml & EPUB2 toc.ncx)

static NSInteger K93ChapterIndexForHref(NSString *resolvedHref,
                                        NSDictionary<NSString *, NSNumber *> *spineMap,
                                        NSDictionary<NSString *, NSNumber *> *basenameMap) {
    if (resolvedHref.length == 0) return -1;
    NSNumber *n = spineMap[resolvedHref];
    if (n != nil) return n.integerValue;
    n = spineMap[resolvedHref.lowercaseString];
    if (n != nil) return n.integerValue;
    NSString *base = resolvedHref.lastPathComponent.lowercaseString;
    if (base.length > 0) {
        n = basenameMap[base];
        if (n != nil) return n.integerValue;
    }
    return -1;
}

static NSArray<K93TOCItem *> *K93ParseNavXHTML(mz_zip_archive *zip,
                                               NSString *navPath,
                                               NSDictionary<NSString *, NSNumber *> *spineMap,
                                               NSDictionary<NSString *, NSNumber *> *basenameMap) {
    NSData *data = K93EnsureUTF8Data(K93ZipReadEntry(zip, navPath));
    if (data.length == 0) return @[];

    NSMutableArray<K93TOCItem *> *items = [NSMutableArray array];
    __block BOOL inTocNav = NO;
    __block BOOL foundExplicitToc = NO;
    __block NSInteger navDepth = 0;
    __block NSInteger olDepth = 0;
    __block BOOL inAnchor = NO;
    __block NSString *anchorHref = nil;
    __block NSMutableString *anchorText = [NSMutableString string];

    K93ScanXML((const char *)data.bytes, data.length,
               ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tagName, "nav") == 0) {
            if (!isClosing && !isSelfClosing) {
                NSString *epubType = K93AttrFromTag(rawTag, rawLen, "epub:type") ?: K93AttrFromTag(rawTag, rawLen, "type");
                NSString *role = K93AttrFromTag(rawTag, rawLen, "role");
                BOOL isToc = K93TokenListContains(epubType, @"toc") || K93TokenListContains(role, @"doc-toc");
                if (isToc) {
                    if (!foundExplicitToc) {
                        [items removeAllObjects];
                        foundExplicitToc = YES;
                    }
                    inTocNav = YES;
                    navDepth = 1;
                } else if (!foundExplicitToc && !inTocNav && items.count == 0) {
                    inTocNav = YES;
                    navDepth = 1;
                } else if (inTocNav) {
                    navDepth++;
                }
            } else if (isClosing && inTocNav) {
                navDepth--;
                if (navDepth <= 0) {
                    inTocNav = NO;
                    navDepth = 0;
                }
            }
            return;
        }

        if (!inTocNav) return;

        if (strcmp(tagName, "ol") == 0 || strcmp(tagName, "ul") == 0) {
            if (!isClosing && !isSelfClosing) olDepth++;
            else if (isClosing && olDepth > 0) olDepth--;
        } else if (strcmp(tagName, "a") == 0) {
            if (!isClosing && !isSelfClosing) {
                inAnchor = YES;
                anchorHref = K93AttrFromTag(rawTag, rawLen, "href");
                [anchorText setString:@""];
            } else if (isClosing && inAnchor) {
                NSString *title = K93CleanSingleLineTitle(anchorText);
                if (title.length > 0 && anchorHref.length > 0) {
                    NSString *resolved = K93ResolvePath(navPath, anchorHref);
                    K93TOCItem *item = [[K93TOCItem alloc] init];
                    item.title = title;
                    item.href = resolved;
                    item.chapterIndex = K93ChapterIndexForHref(resolved, spineMap, basenameMap);
                    item.pageIndex = -1;
                    item.level = MAX(0, olDepth - 1);
                    [items addObject:item];
                }
                inAnchor = NO;
                anchorHref = nil;
            }
        }
    }, ^(const char *text, size_t len) {
        if (inTocNav && inAnchor) {
            [anchorText appendString:K93DecodeEntitiesString(text, len)];
        }
    });

    return items;
}

static NSArray<K93TOCItem *> *K93ParseNCX(mz_zip_archive *zip,
                                          NSString *ncxPath,
                                          NSDictionary<NSString *, NSNumber *> *spineMap,
                                          NSDictionary<NSString *, NSNumber *> *basenameMap) {
    NSData *data = K93EnsureUTF8Data(K93ZipReadEntry(zip, ncxPath));
    if (data.length == 0) return @[];

    NSMutableArray<K93TOCItem *> *items = [NSMutableArray array];
    NSMutableArray<K93TOCItem *> *stack = [NSMutableArray array];
    __block BOOL inNavLabel = NO;
    __block BOOL inText = NO;
    __block NSMutableString *textBuf = [NSMutableString string];

    K93ScanXML((const char *)data.bytes, data.length,
               ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tagName, "navpoint") == 0) {
            if (!isClosing && !isSelfClosing) {
                K93TOCItem *item = [[K93TOCItem alloc] init];
                item.level = (NSInteger)stack.count;
                item.pageIndex = -1;
                item.chapterIndex = -1;
                [stack addObject:item];
                [items addObject:item];
            } else if (isClosing && stack.count > 0) {
                [stack removeLastObject];
            }
        } else if (strcmp(tagName, "navlabel") == 0) {
            if (!isSelfClosing) inNavLabel = !isClosing;
        } else if (strcmp(tagName, "text") == 0 && inNavLabel) {
            if (!isClosing && !isSelfClosing) {
                inText = YES;
                [textBuf setString:@""];
            } else if (isClosing && inText) {
                inText = NO;
                K93TOCItem *curr = stack.lastObject;
                if (curr != nil) {
                    curr.title = K93CleanSingleLineTitle(textBuf);
                }
            }
        } else if (strcmp(tagName, "content") == 0 && !isClosing) {
            K93TOCItem *curr = stack.lastObject;
            NSString *src = K93AttrFromTag(rawTag, rawLen, "src");
            if (curr != nil && src.length > 0 && curr.href.length == 0) {
                NSString *resolved = K93ResolvePath(ncxPath, src);
                curr.href = resolved;
                curr.chapterIndex = K93ChapterIndexForHref(resolved, spineMap, basenameMap);
            }
        }
    }, ^(const char *text, size_t len) {
        if (inNavLabel && inText) {
            [textBuf appendString:K93DecodeEntitiesString(text, len)];
        }
    });

    NSMutableArray<K93TOCItem *> *clean = [NSMutableArray array];
    for (K93TOCItem *it in items) {
        if (it.title.length > 0) {
            [clean addObject:it];
        }
    }
    return clean;
}

#pragma mark - XHTML Chapter Parser

static K93TextBlockType K93HeadingTypeFromClass(NSString *classAttr) {
    if (classAttr.length == 0) return K93TextBlockParagraph;
    NSArray<NSString *> *tokens = [classAttr.lowercaseString componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (NSString *t in tokens) {
        if ([t isEqualToString:@"h1"] || [t isEqualToString:@"chapter-title"] || [t isEqualToString:@"chaptitle"] || [t isEqualToString:@"ct"]) {
            return K93TextBlockHeading1;
        }
        if ([t isEqualToString:@"h2"] || [t isEqualToString:@"h2sub"] || [t isEqualToString:@"section-title"] || [t isEqualToString:@"subhead"]) {
            return K93TextBlockHeading2;
        }
        if ([t isEqualToString:@"h3"] || [t isEqualToString:@"h3sub"]) {
            return K93TextBlockHeading3;
        }
    }
    return K93TextBlockParagraph;
}

static NSArray<K93TextChapter *> *K93ParseXHTMLChapter(NSData *rawXhtmlData,
                                                       NSString *chapterPath,
                                                       NSInteger startChapterIndex) {
    NSData *xhtmlData = K93EnsureUTF8Data(rawXhtmlData);
    if (xhtmlData.length == 0) {
        K93TextChapter *empty = [[K93TextChapter alloc] init];
        empty.index = startChapterIndex;
        empty.href = chapterPath;
        empty.title = [NSString stringWithFormat:@"Chapter %ld", (long)(startChapterIndex + 1)];
        empty.blocks = @[];
        return @[empty];
    }

    NSMutableArray<K93TextBlock *> *blocks = [NSMutableArray array];
    NSMutableString *curText = [NSMutableString string];
    NSMutableArray<K93InlineSpan *> *curSpans = [NSMutableArray array];
    __block K93TextBlockType curType = K93TextBlockParagraph;
    __block NSInteger curListOrdinal = 0;

    __block BOOL inHead = NO;
    __block BOOL inTitle = NO;
    __block BOOL inPre = NO;
    __block NSInteger blockquoteDepth = 0;
    __block NSInteger boldDepth = 0;
    __block NSInteger italicDepth = 0;
    __block NSInteger codeDepth = 0;
    __block NSInteger underlineDepth = 0;
    __block NSString *activeLinkHref = nil;
    __block BOOL lastWasSpace = YES;
    __block BOOL inTableRow = NO;
    __block NSInteger cellCountInRow = 0;
    __block NSMutableString *headTitleBuf = [NSMutableString string];
    __block NSString *firstHeadingTitle = nil;

    /* List stack: 0 = ul, >= 1 = ol counter */
    NSMutableArray<NSNumber *> *listStack = [NSMutableArray array];

    void (^flushCurrentBlock)(void) = ^{
        NSString *finalText = nil;
        if (inPre || curType == K93TextBlockCodeBlock) {
            finalText = [curText stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        } else {
            NSInteger end = (NSInteger)curText.length;
            while (end > 0) {
                unichar ch = [curText characterAtIndex:(NSUInteger)(end - 1)];
                if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
                    end--;
                } else {
                    break;
                }
            }
            finalText = (end > 0) ? [curText substringToIndex:(NSUInteger)end] : @"";
        }

        if (finalText.length > 0) {
            K93TextBlock *blk = [[K93TextBlock alloc] init];
            blk.type = curType;
            blk.text = finalText;
            blk.listOrdinal = curListOrdinal;

            if (curSpans.count > 0) {
                NSMutableArray<K93InlineSpan *> *validSpans = [NSMutableArray arrayWithCapacity:curSpans.count];
                for (K93InlineSpan *sp in curSpans) {
                    if (sp.range.location < finalText.length) {
                        NSUInteger maxLen = finalText.length - sp.range.location;
                        NSUInteger clampedLen = MIN(sp.range.length, maxLen);
                        if (clampedLen > 0) {
                            sp.range = NSMakeRange(sp.range.location, clampedLen);
                            [validSpans addObject:sp];
                        }
                    }
                }
                blk.spans = validSpans;
            }
            [blocks addObject:blk];

            if (firstHeadingTitle == nil &&
                curType >= K93TextBlockHeading1 && curType <= K93TextBlockHeading3) {
                firstHeadingTitle = finalText;
            }
        }

        [curText setString:@""];
        [curSpans removeAllObjects];
        curType = (blockquoteDepth > 0) ? K93TextBlockBlockquote : K93TextBlockParagraph;
        curListOrdinal = 0;
        lastWasSpace = YES;
    };

    K93ScanXML((const char *)xhtmlData.bytes, xhtmlData.length,
               ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tagName, "head") == 0) {
            if (!isSelfClosing) inHead = !isClosing;
            return;
        }
        if (strcmp(tagName, "body") == 0) {
            if (!isClosing) inHead = NO;
            return;
        }
        if (strcmp(tagName, "title") == 0) {
            if (!isSelfClosing) inTitle = !isClosing;
            return;
        }
        if (inHead) return;

        /* Line break */
        if (strcmp(tagName, "br") == 0) {
            if (!isClosing && curText.length > 0) {
                [curText appendString:@"\n"];
                lastWasSpace = YES;
            }
            return;
        }

        /* Horizontal rule */
        if (strcmp(tagName, "hr") == 0) {
            if (!isClosing) {
                flushCurrentBlock();
                K93TextBlock *hr = [[K93TextBlock alloc] init];
                hr.type = K93TextBlockHorizontalRule;
                [blocks addObject:hr];
            }
            return;
        }

        /* Inline/block images: <img src="..."> or SVG <image xlink:href="..."> */
        if (strcmp(tagName, "img") == 0 || strcmp(tagName, "image") == 0) {
            if (!isClosing) {
                NSString *src = K93AttrFromTag(rawTag, rawLen, "src");
                if (src.length == 0) src = K93AttrFromTag(rawTag, rawLen, "xlink:href");
                if (src.length == 0) src = K93AttrFromTag(rawTag, rawLen, "href");
                NSString *alt = K93AttrFromTag(rawTag, rawLen, "alt") ?: @"";
                if (src.length > 0) {
                    flushCurrentBlock();
                    K93TextBlock *imgBlk = [[K93TextBlock alloc] init];
                    imgBlk.type = K93TextBlockImage;
                    imgBlk.imageHref = K93ResolvePath(chapterPath, src);
                    imgBlk.imageAlt = alt;
                    [blocks addObject:imgBlk];
                }
            }
            return;
        }

        /* Headings h1..h6 */
        if (tagName[0] == 'h' && tagName[1] >= '1' && tagName[1] <= '6' && tagName[2] == '\0') {
            flushCurrentBlock();
            if (!isClosing && !isSelfClosing) {
                curType = (K93TextBlockType)(K93TextBlockHeading1 + (tagName[1] - '1'));
            }
            return;
        }

        /* Preformatted code block */
        if (strcmp(tagName, "pre") == 0) {
            flushCurrentBlock();
            if (!isClosing && !isSelfClosing) {
                inPre = YES;
                curType = K93TextBlockCodeBlock;
            } else if (isClosing) {
                inPre = NO;
                curType = (blockquoteDepth > 0) ? K93TextBlockBlockquote : K93TextBlockParagraph;
            }
            return;
        }

        /* Blockquote */
        if (strcmp(tagName, "blockquote") == 0) {
            flushCurrentBlock();
            if (!isClosing && !isSelfClosing) {
                blockquoteDepth++;
                curType = K93TextBlockBlockquote;
            } else if (isClosing && blockquoteDepth > 0) {
                blockquoteDepth--;
                curType = (blockquoteDepth > 0) ? K93TextBlockBlockquote : K93TextBlockParagraph;
            }
            return;
        }

        /* Lists */
        if (strcmp(tagName, "ul") == 0) {
            flushCurrentBlock();
            if (!isClosing && !isSelfClosing) [listStack addObject:@(0)];
            else if (isClosing && listStack.count > 0) [listStack removeLastObject];
            return;
        }
        if (strcmp(tagName, "ol") == 0) {
            flushCurrentBlock();
            if (!isClosing && !isSelfClosing) [listStack addObject:@(1)];
            else if (isClosing && listStack.count > 0) [listStack removeLastObject];
            return;
        }
        if (strcmp(tagName, "li") == 0) {
            flushCurrentBlock();
            if (!isClosing && !isSelfClosing) {
                curType = K93TextBlockListItem;
                NSNumber *top = listStack.lastObject;
                if (top != nil && top.integerValue > 0) {
                    curListOrdinal = top.integerValue;
                    listStack[listStack.count - 1] = @(curListOrdinal + 1);
                } else {
                    curListOrdinal = 0;
                }
            }
            return;
        }

        /* Tables */
        if (strcmp(tagName, "tr") == 0) {
            flushCurrentBlock();
            if (!isClosing && !isSelfClosing) {
                inTableRow = YES;
                cellCountInRow = 0;
            } else if (isClosing) {
                inTableRow = NO;
                cellCountInRow = 0;
            }
            return;
        }
        if (strcmp(tagName, "td") == 0 || strcmp(tagName, "th") == 0) {
            if (!isClosing && !isSelfClosing) {
                if (inTableRow && cellCountInRow > 0 && curText.length > 0) {
                    [curText appendString:lastWasSpace ? @"|  " : @"  |  "];
                    lastWasSpace = YES;
                }
                cellCountInRow++;
                if (strcmp(tagName, "th") == 0) boldDepth++;
            } else if (isClosing && strcmp(tagName, "th") == 0 && boldDepth > 0) {
                boldDepth--;
            }
            return;
        }

        /* Paragraph / sectioning block boundaries (also check heading CSS classes on <p>) */
        if (strcmp(tagName, "p") == 0) {
            flushCurrentBlock();
            if (!isClosing && !isSelfClosing) {
                NSString *cls = K93AttrFromTag(rawTag, rawLen, "class");
                K93TextBlockType hType = K93HeadingTypeFromClass(cls);
                if (hType != K93TextBlockParagraph) {
                    curType = hType;
                }
            }
            return;
        }

        if (strcmp(tagName, "div") == 0 ||
            strcmp(tagName, "section") == 0 || strcmp(tagName, "article") == 0 ||
            strcmp(tagName, "header") == 0 || strcmp(tagName, "footer") == 0 ||
            strcmp(tagName, "figure") == 0 || strcmp(tagName, "figcaption") == 0 ||
            strcmp(tagName, "dt") == 0 || strcmp(tagName, "dd") == 0 ||
            strcmp(tagName, "table") == 0 || strcmp(tagName, "caption") == 0) {
            flushCurrentBlock();
            return;
        }

        /* Inline formatting styles */
        if (strcmp(tagName, "b") == 0 || strcmp(tagName, "strong") == 0) {
            if (!isClosing && !isSelfClosing) boldDepth++;
            else if (isClosing && boldDepth > 0) boldDepth--;
            return;
        }
        if (strcmp(tagName, "i") == 0 || strcmp(tagName, "em") == 0 || strcmp(tagName, "cite") == 0) {
            if (!isClosing && !isSelfClosing) italicDepth++;
            else if (isClosing && italicDepth > 0) italicDepth--;
            return;
        }
        if (strcmp(tagName, "code") == 0 || strcmp(tagName, "tt") == 0 || strcmp(tagName, "kbd") == 0) {
            if (!isClosing && !isSelfClosing) codeDepth++;
            else if (isClosing && codeDepth > 0) codeDepth--;
            return;
        }
        if (strcmp(tagName, "u") == 0) {
            if (!isClosing && !isSelfClosing) underlineDepth++;
            else if (isClosing && underlineDepth > 0) underlineDepth--;
            return;
        }
        if (strcmp(tagName, "a") == 0) {
            if (!isClosing && !isSelfClosing) {
                NSString *href = K93AttrFromTag(rawTag, rawLen, "href");
                if (href.length > 0) {
                    activeLinkHref = href;
                    underlineDepth++;
                }
            } else if (isClosing && activeLinkHref != nil) {
                activeLinkHref = nil;
                if (underlineDepth > 0) underlineDepth--;
            }
            return;
        }
    }, ^(const char *text, size_t len) {
        if (inTitle) {
            [headTitleBuf appendString:K93DecodeEntitiesString(text, len)];
            return;
        }
        if (inHead) return;

        NSString *decoded = K93DecodeEntitiesString(text, len);
        if (decoded.length == 0) return;

        NSUInteger spanStart = curText.length;

        if (inPre) {
            [curText appendString:decoded];
        } else {
            K93EPUBAppendCollapsedWhitespace(curText, decoded, &lastWasSpace);
        }

        NSUInteger addedLen = curText.length - spanStart;
        if (addedLen > 0) {
            K93InlineStyleMask mask = K93InlineStyleNone;
            if (boldDepth > 0) mask |= K93InlineStyleBold;
            if (italicDepth > 0) mask |= K93InlineStyleItalic;
            if (codeDepth > 0) mask |= K93InlineStyleCode;
            if (underlineDepth > 0) mask |= K93InlineStyleUnderline;

            if (mask != K93InlineStyleNone) {
                K93InlineSpan *sp = [[K93InlineSpan alloc] init];
                sp.range = NSMakeRange(spanStart, addedLen);
                sp.style = mask;
                sp.linkHref = activeLinkHref;
                [curSpans addObject:sp];
            }
        }
    });

    flushCurrentBlock();

    NSString *headTitle = K93CleanSingleLineTitle(headTitleBuf);
    NSString *baseTitle = nil;
    if (firstHeadingTitle.length > 0) {
        baseTitle = firstHeadingTitle;
    } else if (headTitle.length > 0) {
        baseTitle = headTitle;
    } else {
        baseTitle = [NSString stringWithFormat:@"Chapter %ld", (long)(startChapterIndex + 1)];
    }

    /* Check total chapter text size; split very large XHTML chapters into ~32 KB virtual sub-chapters */
    NSUInteger totalChars = 0;
    for (K93TextBlock *b in blocks) {
        totalChars += b.text.length + 1;
    }

    if (totalChars <= K93EPUBLargeChapterThreshold || blocks.count <= 1) {
        K93TextChapter *chapter = [[K93TextChapter alloc] init];
        chapter.index = startChapterIndex;
        chapter.href = chapterPath;
        chapter.title = baseTitle;
        chapter.blocks = blocks;
        return @[chapter];
    }

    NSMutableArray<K93TextChapter *> *subChapters = [NSMutableArray array];
    NSMutableArray<K93TextBlock *> *curBlocks = [NSMutableArray array];
    __block NSUInteger curChars = 0;
    __block NSInteger nextIdx = startChapterIndex;

    void (^commitSub)(void) = ^{
        if (curBlocks.count == 0) return;
        K93TextChapter *sub = [[K93TextChapter alloc] init];
        sub.index = nextIdx++;
        sub.href = chapterPath;
        sub.title = (subChapters.count == 0)
            ? baseTitle
            : [NSString stringWithFormat:@"%@ (part %ld)", baseTitle, (long)(subChapters.count + 1)];
        sub.blocks = [curBlocks copy];
        [subChapters addObject:sub];
        [curBlocks removeAllObjects];
        curChars = 0;
    };

    for (K93TextBlock *b in blocks) {
        if (curBlocks.count > 0 && curChars >= K93EPUBSubChapterTargetChars) {
            commitSub();
        }
        [curBlocks addObject:b];
        curChars += b.text.length + 1;
    }
    commitSub();

    return subChapters;
}

#pragma mark - Public API

@implementation K93EPUBParser

+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData {
    if (outCoverData) *outCoverData = nil;
    if (filePath.length == 0) return @{};

    mz_zip_archive zip;
    if (!K93OpenEPUBZip(&zip, filePath, NULL)) {
        return @{};
    }

    NSString *opfPath = K93FindOPFPath(&zip);
    K93OPFPackage *pkg = (opfPath.length > 0) ? K93ParseOPF(&zip, opfPath) : nil;

    NSMutableDictionary *meta = [NSMutableDictionary dictionary];
    if (pkg != nil) {
        if (pkg.title.length > 0) meta[@"title"] = pkg.title;
        if (pkg.author.length > 0) meta[@"author"] = pkg.author;
        if (pkg.language.length > 0) meta[@"language"] = pkg.language;
        if (pkg.seriesName.length > 0) meta[@"seriesName"] = pkg.seriesName;
        if (pkg.seriesIndex > 0.0) meta[@"seriesIndex"] = @(pkg.seriesIndex);
        if (outCoverData && pkg.coverHref.length > 0) {
            *outCoverData = K93ZipReadEntry(&zip, pkg.coverHref);
        }
    }

    mz_zip_reader_end(&zip);
    return meta;
}

+ (K93TextDocument *)parseEPUBAtPath:(NSString *)filePath error:(NSError **)error {
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93EPUBParser" code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty file path" }];
        }
        return nil;
    }

    mz_zip_archive zip;
    if (!K93OpenEPUBZip(&zip, filePath, error)) {
        return nil;
    }

    NSString *opfPath = K93FindOPFPath(&zip);
    if (opfPath.length == 0) {
        mz_zip_reader_end(&zip);
        if (error) {
            *error = [NSError errorWithDomain:@"K93EPUBParser" code:3
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Missing META-INF/container.xml rootfile" }];
        }
        return nil;
    }

    K93OPFPackage *pkg = K93ParseOPF(&zip, opfPath);
    if (pkg == nil) {
        mz_zip_reader_end(&zip);
        if (error) {
            *error = [NSError errorWithDomain:@"K93EPUBParser" code:4
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to parse OPF package" }];
        }
        return nil;
    }

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = pkg.title.length > 0 ? pkg.title : filePath.lastPathComponent.stringByDeletingPathExtension;
    doc.author = pkg.author ?: @"";
    doc.language = pkg.language ?: @"";
    doc.seriesName = pkg.seriesName ?: @"";
    doc.seriesIndex = pkg.seriesIndex;
    doc.coverImageHref = pkg.coverHref;
    if (pkg.coverHref.length > 0) {
        doc.coverImageData = K93ZipReadEntry(&zip, pkg.coverHref);
    }

    /* Map spine href -> first chapter index (accounts for virtual splitting of large chapters) */
    NSMutableDictionary<NSString *, NSNumber *> *spineMap = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *basenameMap = [NSMutableDictionary dictionary];
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray arrayWithCapacity:pkg.spineHrefs.count];

    for (NSUInteger i = 0; i < pkg.spineHrefs.count; i++) {
        NSString *href = pkg.spineHrefs[i];
        NSInteger firstIdx = (NSInteger)chapters.count;
        if (spineMap[href] == nil) {
            spineMap[href] = @(firstIdx);
            spineMap[href.lowercaseString] = @(firstIdx);
        }
        NSString *base = href.lastPathComponent.lowercaseString;
        if (base.length > 0 && basenameMap[base] == nil) {
            basenameMap[base] = @(firstIdx);
        }

        @autoreleasepool {
            NSData *chData = K93ZipReadEntry(&zip, href);
            NSArray<K93TextChapter *> *parsed = K93ParseXHTMLChapter(chData, href, firstIdx);
            [chapters addObjectsFromArray:parsed];
        }
    }

    /* Parse TOC: prefer EPUB3 nav.xhtml, fallback to EPUB2 toc.ncx, fallback to chapter headings */
    NSArray<K93TOCItem *> *toc = @[];
    if (pkg.navHref.length > 0) {
        toc = K93ParseNavXHTML(&zip, pkg.navHref, spineMap, basenameMap);
    }
    if (toc.count == 0 && pkg.ncxHref.length > 0) {
        toc = K93ParseNCX(&zip, pkg.ncxHref, spineMap, basenameMap);
    }
    if (toc.count == 0) {
        NSMutableArray<K93TOCItem *> *fallback = [NSMutableArray array];
        for (K93TextChapter *ch in chapters) {
            K93TOCItem *item = [[K93TOCItem alloc] init];
            item.title = ch.title;
            item.href = ch.href;
            item.chapterIndex = ch.index;
            item.pageIndex = -1;
            [fallback addObject:item];
        }
        toc = fallback;
    } else {
        /* Propagate cleaner TOC titles back to chapters when chapter title is generic or duplicates book title */
        for (K93TOCItem *it in toc) {
            if (it.chapterIndex >= 0 && (NSUInteger)it.chapterIndex < chapters.count && it.title.length > 0) {
                K93TextChapter *ch = chapters[(NSUInteger)it.chapterIndex];
                BOOL isGeneric = (ch.title.length == 0 ||
                                  [ch.title hasPrefix:@"Chapter "] ||
                                  (pkg.title.length > 0 && [ch.title isEqualToString:pkg.title]));
                if (isGeneric) {
                    ch.title = it.title;
                }
            }
        }
    }

    mz_zip_reader_end(&zip);

    doc.chapters = chapters;
    doc.tableOfContents = toc;

    /* Lazy resource loader for inline EPUB images (keeps RAM footprint minimal on iPad 2) */
    NSString *epubPathCopy = [filePath copy];
    doc.resourceLoader = ^NSData *(NSString *href) {
        if (href.length == 0) return nil;
        mz_zip_archive z;
        if (!K93OpenEPUBZip(&z, epubPathCopy, NULL)) {
            return nil;
        }
        NSData *res = K93ZipReadEntry(&z, href);
        mz_zip_reader_end(&z);
        return res;
    };

    return doc;
}

+ (K93TextDocument *)parseEPUBAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error {
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93EPUBParser" code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty file path" }];
        }
        return nil;
    }

    mz_zip_archive zip;
    if (!K93OpenEPUBZip(&zip, filePath, error)) {
        return nil;
    }

    NSString *opfPath = K93FindOPFPath(&zip);
    if (opfPath.length == 0) {
        mz_zip_reader_end(&zip);
        if (error) {
            *error = [NSError errorWithDomain:@"K93EPUBParser" code:3
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Missing META-INF/container.xml rootfile" }];
        }
        return nil;
    }

    K93OPFPackage *pkg = K93ParseOPF(&zip, opfPath);
    if (pkg == nil) {
        mz_zip_reader_end(&zip);
        if (error) {
            *error = [NSError errorWithDomain:@"K93EPUBParser" code:4
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to parse OPF package" }];
        }
        return nil;
    }

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = pkg.title.length > 0 ? pkg.title : filePath.lastPathComponent.stringByDeletingPathExtension;
    doc.author = pkg.author ?: @"";
    doc.language = pkg.language ?: @"";
    doc.seriesName = pkg.seriesName ?: @"";
    doc.seriesIndex = pkg.seriesIndex;
    doc.coverImageHref = pkg.coverHref;
    /* Skip decompressing cover image bytes during lazy reader open (K93LibraryManager handles thumbnails). */

    NSMutableDictionary<NSString *, NSNumber *> *spineMap = [NSMutableDictionary dictionaryWithCapacity:pkg.spineHrefs.count * 2];
    NSMutableDictionary<NSString *, NSNumber *> *basenameMap = [NSMutableDictionary dictionaryWithCapacity:pkg.spineHrefs.count];
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray arrayWithCapacity:pkg.spineHrefs.count];

    NSInteger clampedTarget = 0;
    if (pkg.spineHrefs.count > 0) {
        clampedTarget = MAX(0, MIN(targetChapter, (NSInteger)pkg.spineHrefs.count - 1));
    }

    for (NSUInteger i = 0; i < pkg.spineHrefs.count; i++) {
        NSString *href = pkg.spineHrefs[i];
        if (spineMap[href] == nil) {
            spineMap[href] = @((NSInteger)i);
            spineMap[href.lowercaseString] = @((NSInteger)i);
        }
        NSString *base = href.lastPathComponent.lowercaseString;
        if (base.length > 0 && basenameMap[base] == nil) {
            basenameMap[base] = @((NSInteger)i);
        }

        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)i;
        ch.href = href;
        ch.title = [NSString stringWithFormat:@"Chapter %lu", (unsigned long)(i + 1)];
        ch.estimatedCharCount = 4096;

        if ((NSInteger)i == clampedTarget) {
            @autoreleasepool {
                NSData *chData = K93ZipReadEntry(&zip, href);
                NSArray<K93TextChapter *> *parsed = K93ParseXHTMLChapter(chData, href, (NSInteger)i);
                NSMutableArray<K93TextBlock *> *mergedBlocks = [NSMutableArray array];
                NSUInteger actualChars = 0;
                for (K93TextChapter *sub in parsed) {
                    if (sub.blocks.count > 0) {
                        [mergedBlocks addObjectsFromArray:sub.blocks];
                        for (K93TextBlock *b in sub.blocks) {
                            actualChars += b.text.length + 1;
                        }
                    }
                }
                if (parsed.count > 0 && parsed[0].title.length > 0) {
                    ch.title = parsed[0].title;
                }
                ch.blocks = mergedBlocks;
                ch.estimatedCharCount = MAX((NSUInteger)1, actualChars);
                ch.isLoaded = YES;
            }
        } else {
            ch.blocks = @[];
            ch.isLoaded = NO;
        }
        [chapters addObject:ch];
    }

    /* Parse TOC: prefer the smaller TOC file (e.g. compact toc.ncx over large nav.xhtml)
     * and memoize by (filePath, href, crc32, uncomp_size) so warm re-opens skip re-parsing 20+ KB nav.xhtml! */
    static NSCache *sEPUBTOCCache = nil;
    static dispatch_once_t tocCacheOnce;
    dispatch_once(&tocCacheOnce, ^{
        sEPUBTOCCache = [[NSCache alloc] init];
        sEPUBTOCCache.countLimit = 8;
    });

    NSArray<K93TOCItem *> *toc = @[];
    NSString *primaryTOCHref = nil;
    NSString *fallbackTOCHref = nil;
    BOOL primaryIsNCX = NO;
    mz_uint32 primaryCRC = 0;
    mz_uint64 primarySize = 0;

    mz_uint64 ncxSize = UINT64_MAX, navSize = UINT64_MAX;
    mz_uint32 ncxCRC = 0, navCRC = 0;
    if (pkg.ncxHref.length > 0) {
        int ncxIdx = K93ZipLocateEntryIndex(&zip, pkg.ncxHref);
        mz_zip_archive_file_stat st;
        if (ncxIdx >= 0 && mz_zip_reader_file_stat(&zip, (mz_uint)ncxIdx, &st)) {
            ncxSize = st.m_uncomp_size;
            ncxCRC = st.m_crc32;
        }
    }
    if (pkg.navHref.length > 0) {
        int navIdx = K93ZipLocateEntryIndex(&zip, pkg.navHref);
        mz_zip_archive_file_stat st;
        if (navIdx >= 0 && mz_zip_reader_file_stat(&zip, (mz_uint)navIdx, &st)) {
            navSize = st.m_uncomp_size;
            navCRC = st.m_crc32;
        }
    }

    if (pkg.ncxHref.length > 0 && (pkg.navHref.length == 0 || ncxSize <= navSize)) {
        primaryTOCHref = pkg.ncxHref;
        fallbackTOCHref = pkg.navHref;
        primaryIsNCX = YES;
        primaryCRC = ncxCRC;
        primarySize = ncxSize;
    } else if (pkg.navHref.length > 0) {
        primaryTOCHref = pkg.navHref;
        fallbackTOCHref = pkg.ncxHref;
        primaryIsNCX = NO;
        primaryCRC = navCRC;
        primarySize = navSize;
    }

    NSString *tocCacheKey = primaryTOCHref.length > 0
        ? [NSString stringWithFormat:@"%@|%@|%u|%llu|%lu",
           filePath, primaryTOCHref, (unsigned)primaryCRC, (unsigned long long)primarySize, (unsigned long)chapters.count]
        : nil;
    NSArray<K93TOCItem *> *cachedTOC = tocCacheKey ? [sEPUBTOCCache objectForKey:tocCacheKey] : nil;

    if (cachedTOC != nil) {
        toc = cachedTOC;
    } else {
        if (primaryTOCHref.length > 0) {
            toc = primaryIsNCX
                ? K93ParseNCX(&zip, primaryTOCHref, spineMap, basenameMap)
                : K93ParseNavXHTML(&zip, primaryTOCHref, spineMap, basenameMap);
        }
        if (toc.count == 0 && fallbackTOCHref.length > 0) {
            toc = primaryIsNCX
                ? K93ParseNavXHTML(&zip, fallbackTOCHref, spineMap, basenameMap)
                : K93ParseNCX(&zip, fallbackTOCHref, spineMap, basenameMap);
        }
        if (tocCacheKey && toc.count > 0) {
            [sEPUBTOCCache setObject:toc forKey:tocCacheKey];
        }
    }
    if (toc.count == 0) {
        NSMutableArray<K93TOCItem *> *fallback = [NSMutableArray arrayWithCapacity:chapters.count];
        for (K93TextChapter *ch in chapters) {
            K93TOCItem *item = [[K93TOCItem alloc] init];
            item.title = ch.title;
            item.href = ch.href;
            item.chapterIndex = ch.index;
            item.pageIndex = -1;
            [fallback addObject:item];
        }
        toc = fallback;
    } else {
        for (K93TOCItem *it in toc) {
            if (it.chapterIndex >= 0 && (NSUInteger)it.chapterIndex < chapters.count && it.title.length > 0) {
                K93TextChapter *ch = chapters[(NSUInteger)it.chapterIndex];
                BOOL isGeneric = (ch.title.length == 0 ||
                                  [ch.title hasPrefix:@"Chapter "] ||
                                  (pkg.title.length > 0 && [ch.title isEqualToString:pkg.title]));
                if (isGeneric) {
                    ch.title = it.title;
                }
            }
        }
    }

    mz_zip_reader_end(&zip);

    if (chapters.count == 0) {
        K93TextChapter *emptyCh = [[K93TextChapter alloc] init];
        emptyCh.index = 0;
        emptyCh.title = doc.title;
        emptyCh.blocks = @[];
        emptyCh.isLoaded = YES;
        [chapters addObject:emptyCh];
    }

    doc.chapters = chapters;
    doc.tableOfContents = toc;

    NSString *epubPathCopy = [filePath copy];
    NSArray<NSString *> *spineCopy = [pkg.spineHrefs copy];

    doc.chapterLoader = ^NSArray<K93TextBlock *> *(NSInteger chIdx) {
        if (chIdx < 0 || (NSUInteger)chIdx >= spineCopy.count) return @[];
        NSString *href = spineCopy[(NSUInteger)chIdx];
        mz_zip_archive z;
        if (!K93OpenEPUBZip(&z, epubPathCopy, NULL)) {
            return @[];
        }
        NSData *chData = K93ZipReadEntry(&z, href);
        mz_zip_reader_end(&z);
        if (chData.length == 0) return @[];

        NSArray<K93TextChapter *> *parsed = K93ParseXHTMLChapter(chData, href, chIdx);
        NSMutableArray<K93TextBlock *> *merged = [NSMutableArray array];
        for (K93TextChapter *sub in parsed) {
            if (sub.blocks.count > 0) {
                [merged addObjectsFromArray:sub.blocks];
            }
        }
        return merged;
    };

    doc.resourceLoader = ^NSData *(NSString *href) {
        if (href.length == 0) return nil;
        mz_zip_archive z;
        if (!K93OpenEPUBZip(&z, epubPathCopy, NULL)) {
            return nil;
        }
        NSData *res = K93ZipReadEntry(&z, href);
        mz_zip_reader_end(&z);
        return res;
    };

    return doc;
}

@end

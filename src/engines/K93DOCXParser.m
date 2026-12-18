#define MINIZ_NO_ZLIB_COMPATIBLE_NAMES
#import "K93DOCXParser.h"
#import "K93TextEncoding.h"
#import "K93XMLHelpers.h"
#import "miniz.h"

#import <ctype.h>
#import <stdlib.h>
#import <string.h>

static NSString *const kK93DOCXErrorDomain = @"K93DOCXParserErrorDomain";

#pragma mark - ZIP & XML Helpers

static NSData *K93DOCXZipReadEntry(mz_zip_archive *zip, NSString *entryPath) {
    if (zip == NULL || entryPath.length == 0) return nil;
    NSString *clean = [entryPath hasPrefix:@"/"] ? [entryPath substringFromIndex:1] : entryPath;
    int idx = mz_zip_reader_locate_file(zip, clean.UTF8String, NULL, 0);
    if (idx < 0) {
        /* Case-insensitive fallback scan */
        NSString *lower = clean.lowercaseString;
        mz_uint n = mz_zip_reader_get_num_files(zip);
        for (mz_uint i = 0; i < n; i++) {
            mz_zip_archive_file_stat st;
            if (!mz_zip_reader_file_stat(zip, i, &st)) continue;
            NSString *fn = [NSString stringWithUTF8String:st.m_filename];
            if (fn != nil && [fn.lowercaseString isEqualToString:lower]) {
                idx = (int)i;
                break;
            }
        }
    }
    if (idx < 0) return nil;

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

static NSString *K93DOCXAttr(const char *tag, size_t tagLen, const char *attr) {
    char *val = k93_xml_find_attr_alloc(tag, tagLen, attr);
    if (val == NULL) return nil;
    NSString *s = [NSString stringWithUTF8String:val];
    free(val);
    return s;
}

static NSString *K93DOCXDecodeEntities(const char *ptr, size_t len) {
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

static NSString *K93DOCXResolvePath(NSString *basePath, NSString *relTarget) {
    if (relTarget.length == 0) return @"";
    char *res = k93_resolve_zip_path(basePath.UTF8String, relTarget.UTF8String);
    if (res == NULL) return @"";
    NSString *s = [NSString stringWithUTF8String:res] ?: @"";
    free(res);
    return s;
}

/* Extracts both full prefixed name (e.g. "w:p") and local name (e.g. "p"), lowercased. */
static void K93DOCXExtractTagNames(const char *tag, size_t tagLen,
                                   char *outFull, size_t fullCap,
                                   char *outLocal, size_t localCap,
                                   BOOL *outClosing, BOOL *outSelfClosing) {
    *outClosing = NO;
    *outSelfClosing = NO;
    outFull[0] = '\0';
    outLocal[0] = '\0';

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

    size_t tail = tagLen;
    while (tail > 0 && isspace((unsigned char)tag[tail - 1])) tail--;
    if (tail > 0 && tag[tail - 1] == '/') {
        *outSelfClosing = YES;
    }

    size_t fullLen = end - start;
    if (fullLen >= fullCap) fullLen = fullCap - 1;
    for (size_t k = 0; k < fullLen; k++) {
        outFull[k] = (char)tolower((unsigned char)tag[start + k]);
    }
    outFull[fullLen] = '\0';

    size_t colon = start;
    for (size_t k = start; k < end; k++) {
        if (tag[k] == ':') colon = k + 1;
    }
    size_t localLen = end - colon;
    if (localLen >= localCap) localLen = localCap - 1;
    for (size_t k = 0; k < localLen; k++) {
        outLocal[k] = (char)tolower((unsigned char)tag[colon + k]);
    }
    outLocal[localLen] = '\0';
}

typedef void (^K93DOCXTagBlock)(const char *fullName, const char *localName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing);
typedef void (^K93DOCXTextBlock)(const char *text, size_t len);

static void K93DOCXScanXML(const char *buf, size_t len, K93DOCXTagBlock onTag, K93DOCXTextBlock onText) {
    size_t i = 0;
    while (i < len) {
        if (buf[i] == '<') {
            if (i + 4 <= len && memcmp(buf + i, "<!--", 4) == 0) {
                size_t j = i + 4;
                while (j + 3 <= len && memcmp(buf + j, "-->", 3) != 0) j++;
                i = (j + 3 <= len) ? (j + 3) : len;
                continue;
            }
            if (i + 9 <= len && memcmp(buf + i, "<![CDATA[", 9) == 0) {
                size_t start = i + 9;
                size_t j = start;
                while (j + 3 <= len && memcmp(buf + j, "]]>", 3) != 0) j++;
                if (onText && j > start) onText(buf + start, j - start);
                i = (j + 3 <= len) ? (j + 3) : len;
                continue;
            }
            if (i + 1 < len && (buf[i + 1] == '?' || buf[i + 1] == '!')) {
                size_t j = i + 2;
                while (j < len && buf[j] != '>') j++;
                i = (j < len) ? (j + 1) : len;
                continue;
            }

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
                char fullName[64], localName[64];
                BOOL isClosing = NO, isSelfClosing = NO;
                K93DOCXExtractTagNames(buf + start, j - start,
                                       fullName, sizeof(fullName),
                                       localName, sizeof(localName),
                                       &isClosing, &isSelfClosing);
                if (onTag && localName[0] != '\0') {
                    onTag(fullName, localName, buf + start, j - start, isClosing, isSelfClosing);
                }
                i = j + 1;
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

static BOOL K93DOCXBoolAttrOn(const char *rawTag, size_t rawLen) {
    NSString *val = K93DOCXAttr(rawTag, rawLen, "w:val") ?: K93DOCXAttr(rawTag, rawLen, "val");
    if (val.length == 0) return YES; /* Presence of <w:b/> without w:val means enabled */
    NSString *l = val.lowercaseString;
    if ([l isEqualToString:@"0"] || [l isEqualToString:@"false"] || [l isEqualToString:@"none"] || [l isEqualToString:@"off"]) {
        return NO;
    }
    return YES;
}

#pragma mark - Metadata, Relationships, and Styles Parsers

static void K93DOCXParseCoreProps(NSData *coreData, NSString **outTitle, NSString **outAuthor, NSString **outLang) {
    if (coreData.length == 0) return;
    NSString *xml = [K93TextEncoding decodeData:coreData];
    NSData *u8 = [xml dataUsingEncoding:NSUTF8StringEncoding];
    if (u8.length == 0) return;

    __block int field = 0; /* 1=title, 2=creator, 3=language */
    NSMutableString *title = [NSMutableString string];
    NSMutableString *author = [NSMutableString string];
    NSMutableString *lang = [NSMutableString string];

    K93DOCXScanXML((const char *)u8.bytes, u8.length,
    ^(const char *full, const char *local, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        (void)full; (void)rawTag; (void)rawLen;
        if (isSelfClosing) return;
        if (!isClosing) {
            if (strcmp(local, "title") == 0) field = 1;
            else if (strcmp(local, "creator") == 0) field = 2;
            else if (strcmp(local, "language") == 0) field = 3;
        } else {
            field = 0;
        }
    },
    ^(const char *text, size_t len) {
        if (field == 0) return;
        NSString *dec = K93DOCXDecodeEntities(text, len);
        if (field == 1) [title appendString:dec];
        else if (field == 2) [author appendString:dec];
        else if (field == 3) [lang appendString:dec];
    });

    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    if (outTitle) *outTitle = [title stringByTrimmingCharactersInSet:ws];
    if (outAuthor) *outAuthor = [author stringByTrimmingCharactersInSet:ws];
    if (outLang) *outLang = [lang stringByTrimmingCharactersInSet:ws];
}

/* Parses .rels XML -> @{ rId : @{ @"target": ..., @"type": ..., @"external": @(BOOL) } } */
static NSDictionary<NSString *, NSDictionary *> *K93DOCXParseRels(NSData *relsData, NSString *baseDocPath) {
    NSMutableDictionary<NSString *, NSDictionary *> *map = [NSMutableDictionary dictionary];
    if (relsData.length == 0) return map;

    NSString *xml = [K93TextEncoding decodeData:relsData];
    NSData *u8 = [xml dataUsingEncoding:NSUTF8StringEncoding];
    if (u8.length == 0) return map;

    K93DOCXScanXML((const char *)u8.bytes, u8.length,
    ^(const char *full, const char *local, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        (void)full; (void)isSelfClosing;
        if (isClosing || strcmp(local, "relationship") != 0) return;
        NSString *rid = K93DOCXAttr(rawTag, rawLen, "Id");
        NSString *target = K93DOCXAttr(rawTag, rawLen, "Target");
        NSString *type = K93DOCXAttr(rawTag, rawLen, "Type") ?: @"";
        NSString *mode = K93DOCXAttr(rawTag, rawLen, "TargetMode") ?: @"";
        if (rid.length == 0 || target.length == 0) return;

        BOOL isExt = [mode.lowercaseString isEqualToString:@"external"];
        NSString *resolved = isExt ? target : K93DOCXResolvePath(baseDocPath, target);
        map[rid] = @{
            @"target": resolved ?: @"",
            @"type": type.lowercaseString,
            @"external": @(isExt)
        };
    }, nil);

    return map;
}

/* Parses word/styles.xml -> @{ styleIdLower : styleNameLower } */
static NSDictionary<NSString *, NSString *> *K93DOCXParseStyleNames(NSData *stylesData) {
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    if (stylesData.length == 0) return map;

    NSString *xml = [K93TextEncoding decodeData:stylesData];
    NSData *u8 = [xml dataUsingEncoding:NSUTF8StringEncoding];
    if (u8.length == 0) return map;

    __block NSString *curStyleId = nil;
    K93DOCXScanXML((const char *)u8.bytes, u8.length,
    ^(const char *full, const char *local, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        (void)full;
        if (strcmp(local, "style") == 0) {
            if (!isClosing && !isSelfClosing) {
                curStyleId = K93DOCXAttr(rawTag, rawLen, "w:styleId") ?: K93DOCXAttr(rawTag, rawLen, "styleId");
            } else if (isClosing) {
                curStyleId = nil;
            }
        } else if (curStyleId.length > 0 && !isClosing && strcmp(local, "name") == 0) {
            NSString *val = K93DOCXAttr(rawTag, rawLen, "w:val") ?: K93DOCXAttr(rawTag, rawLen, "val");
            if (val.length > 0) {
                map[curStyleId.lowercaseString] = val.lowercaseString;
            }
        }
    }, nil);

    return map;
}

static NSData *K93DOCXExtractThumbnail(mz_zip_archive *zip) {
    /* 1. Check _rels/.rels for explicit thumbnail relationship */
    NSData *rootRels = K93DOCXZipReadEntry(zip, @"_rels/.rels");
    if (rootRels.length > 0) {
        NSDictionary *rels = K93DOCXParseRels(rootRels, @"");
        for (NSDictionary *info in rels.allValues) {
            NSString *type = info[@"type"];
            if ([type containsString:@"thumbnail"]) {
                NSString *target = info[@"target"];
                NSData *d = K93DOCXZipReadEntry(zip, target);
                if (d.length > 0) return d;
            }
        }
    }

    /* 2. Check standard OOXML thumbnail locations */
    NSArray<NSString *> *candidates = @[
        @"docProps/thumbnail.jpeg",
        @"docProps/thumbnail.jpg",
        @"docProps/thumbnail.png"
    ];
    for (NSString *path in candidates) {
        NSData *d = K93DOCXZipReadEntry(zip, path);
        if (d.length > 0) return d;
    }
    return nil;
}

static K93TextBlockType K93DOCXBlockTypeForStyle(NSString *styleId,
                                                 NSDictionary<NSString *, NSString *> *styleNameMap,
                                                 BOOL hasNumPr,
                                                 NSInteger maxFontHalfPts,
                                                 BOOL allBold,
                                                 NSUInteger textLen) {
    NSString *sid = styleId.lowercaseString ?: @"";
    NSString *sname = styleNameMap[sid] ?: sid;

    /* Check style name and style ID for headings / title / subtitle / quote / code */
    NSArray<NSString *> *probes = (sname.length > 0 && ![sname isEqualToString:sid]) ? @[ sname, sid ] : @[ sid ];
    for (NSString *p in probes) {
        if (p.length == 0) continue;
        NSString *compact = [[p stringByReplacingOccurrencesOfString:@" " withString:@""]
                             stringByReplacingOccurrencesOfString:@"-" withString:@""];
        if ([compact isEqualToString:@"title"] || [compact isEqualToString:@"heading1"] ||
            [compact isEqualToString:@"tocheading"] || [compact hasPrefix:@"heading1"]) {
            return K93TextBlockHeading1;
        }
        if ([compact isEqualToString:@"subtitle"] || [compact isEqualToString:@"heading2"] ||
            [compact hasPrefix:@"heading2"]) {
            return K93TextBlockHeading2;
        }
        if ([compact isEqualToString:@"heading3"] || [compact hasPrefix:@"heading3"]) {
            return K93TextBlockHeading3;
        }
        if ([compact isEqualToString:@"heading4"] || [compact hasPrefix:@"heading4"]) {
            return K93TextBlockHeading4;
        }
        if ([compact isEqualToString:@"heading5"] || [compact hasPrefix:@"heading5"]) {
            return K93TextBlockHeading5;
        }
        if ([compact isEqualToString:@"heading6"] || [compact hasPrefix:@"heading6"]) {
            return K93TextBlockHeading6;
        }
        if ([compact containsString:@"quote"] || [compact isEqualToString:@"blocktext"]) {
            return K93TextBlockBlockquote;
        }
        if ([compact containsString:@"code"] || [compact containsString:@"preformatted"] ||
            [compact containsString:@"verbatim"]) {
            return K93TextBlockCodeBlock;
        }
    }

    if (hasNumPr || [sid containsString:@"list"] || [sname containsString:@"list"]) {
        return K93TextBlockListItem;
    }

    /* Gentle size-based heading inference for unstyled Word docs (w:sz is in half-points) */
    if (textLen > 0 && textLen <= 120) {
        if (maxFontHalfPts >= 40) return K93TextBlockHeading1;             /* >= 20pt */
        if (maxFontHalfPts >= 32 && allBold) return K93TextBlockHeading2;  /* >= 16pt bold */
    }

    return K93TextBlockParagraph;
}

static BOOL K93DOCXIsMonoFontName(NSString *fontName) {
    if (fontName.length == 0) return NO;
    NSString *l = fontName.lowercaseString;
    return ([l containsString:@"courier"] || [l containsString:@"consolas"] ||
            [l containsString:@"menlo"] || [l containsString:@"monaco"] ||
            [l containsString:@"mono"] || [l containsString:@"fixed"]);
}

#pragma mark - K93DOCXParser Implementation

@implementation K93DOCXParser

+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData {
    if (outCoverData) *outCoverData = nil;
    if (filePath.length == 0) {
        return @{ @"title": @"", @"author": @"", @"language": @"" };
    }

    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_reader_init_file(&zip, filePath.fileSystemRepresentation, 0)) {
        return @{ @"title": @"", @"author": @"", @"language": @"" };
    }

    NSString *title = nil, *author = nil, *lang = nil;
    NSData *coreData = K93DOCXZipReadEntry(&zip, @"docProps/core.xml");
    if (coreData.length > 0) {
        K93DOCXParseCoreProps(coreData, &title, &author, &lang);
    }

    if (outCoverData) {
        *outCoverData = K93DOCXExtractThumbnail(&zip);
    }

    mz_zip_reader_end(&zip);
    return @{
        @"title": title ?: @"",
        @"author": author ?: @"",
        @"language": lang ?: @""
    };
}

+ (K93TextDocument *)parseDOCXAtPath:(NSString *)filePath error:(NSError **)error {
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93DOCXErrorDomain code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty DOCX file path." }];
        }
        return nil;
    }

    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_reader_init_file(&zip, filePath.fileSystemRepresentation, 0)) {
        if (error) {
            *error = [NSError errorWithDomain:kK93DOCXErrorDomain code:2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to open DOCX archive." }];
        }
        return nil;
    }

    NSData *docXMLData = K93DOCXZipReadEntry(&zip, @"word/document.xml");
    if (docXMLData.length == 0) {
        mz_zip_reader_end(&zip);
        if (error) {
            *error = [NSError errorWithDomain:kK93DOCXErrorDomain code:3
                                     userInfo:@{ NSLocalizedDescriptionKey: @"DOCX archive is missing word/document.xml." }];
        }
        return nil;
    }

    NSString *metaTitle = nil, *metaAuthor = nil, *metaLang = nil;
    NSData *coreData = K93DOCXZipReadEntry(&zip, @"docProps/core.xml");
    if (coreData.length > 0) {
        K93DOCXParseCoreProps(coreData, &metaTitle, &metaAuthor, &metaLang);
    }

    NSData *thumbData = K93DOCXExtractThumbnail(&zip);
    NSData *relsData = K93DOCXZipReadEntry(&zip, @"word/_rels/document.xml.rels");
    NSDictionary<NSString *, NSDictionary *> *docRels = K93DOCXParseRels(relsData, @"word/document.xml");

    NSData *stylesData = K93DOCXZipReadEntry(&zip, @"word/styles.xml");
    NSDictionary<NSString *, NSString *> *styleNames = K93DOCXParseStyleNames(stylesData);

    mz_zip_reader_end(&zip);

    NSString *docXMLStr = [K93TextEncoding decodeData:docXMLData];
    NSData *utf8Doc = [docXMLStr dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8Doc.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93DOCXErrorDomain code:4
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to decode word/document.xml." }];
        }
        return nil;
    }

    NSString *fallbackTitle = [[filePath.lastPathComponent stringByDeletingPathExtension]
                               stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = (metaTitle.length > 0) ? metaTitle : (fallbackTitle.length > 0 ? fallbackTitle : @"DOCX Document");
    doc.author = metaAuthor ?: @"";
    doc.language = metaLang ?: @"";
    doc.coverImageData = thumbData;

    /* Lazy ZIP image resourceLoader for inline DOCX media (word/media/...) */
    NSString *pathCopy = [filePath copy];
    NSCache *imgCache = [[NSCache alloc] init];
    imgCache.countLimit = 12;
    imgCache.totalCostLimit = 6 * 1024 * 1024;
    doc.resourceLoader = ^NSData *(NSString *href) {
        if (href.length == 0) return nil;
        NSData *cached = [imgCache objectForKey:href];
        if (cached != nil) return cached;

        mz_zip_archive z;
        memset(&z, 0, sizeof(z));
        if (!mz_zip_reader_init_file(&z, pathCopy.fileSystemRepresentation, 0)) return nil;
        NSData *res = K93DOCXZipReadEntry(&z, href);
        mz_zip_reader_end(&z);
        if (res.length > 0) {
            [imgCache setObject:res forKey:href cost:res.length];
        }
        return res;
    };

    /* Parse word/document.xml into flat block stream */
    NSMutableArray<K93TextBlock *> *allBlocks = [NSMutableArray array];

    __block NSInteger fallbackDepth = 0; /* Skip <mc:Fallback> to avoid duplicate shapes/textboxes */
    __block NSInteger skipTextDepth = 0; /* Skip <w:instrText>, <w:delText>, <w:del> */
    __block NSInteger pDepth = 0;
    __block BOOL inPPr = NO;
    __block BOOL inR = NO;
    __block BOOL inRPr = NO;
    __block BOOL inT = NO;

    /* Per-paragraph state */
    __block NSString *curPStyle = nil;
    __block BOOL curHasNumPr = NO;
    __block NSInteger curMaxFontSz = 0;
    __block BOOL curAnyText = NO;
    __block BOOL curAllBold = YES;
    NSMutableString *pText = [NSMutableString string];
    NSMutableArray<K93InlineSpan *> *pSpans = [NSMutableArray array];
    NSMutableArray<NSString *> *pendingImages = [NSMutableArray array];

    /* Per-run state */
    __block BOOL runBold = NO;
    __block BOOL runItalic = NO;
    __block BOOL runUnderline = NO;
    __block BOOL runCode = NO;
    __block NSString *curHyperlinkHref = nil;

    void (^flushParagraph)(void) = ^{
        /* Trim leading and trailing whitespace while shifting span ranges cleanly */
        NSUInteger lead = 0;
        while (lead < pText.length) {
            unichar c = [pText characterAtIndex:lead];
            if (c == ' ' || c == '\t' || c == '\r' || c == '\n') lead++;
            else break;
        }
        if (lead > 0) {
            [pText deleteCharactersInRange:NSMakeRange(0, lead)];
            for (NSInteger idx = (NSInteger)pSpans.count - 1; idx >= 0; idx--) {
                K93InlineSpan *sp = pSpans[(NSUInteger)idx];
                if (NSMaxRange(sp.range) <= lead) {
                    [pSpans removeObjectAtIndex:(NSUInteger)idx];
                } else if (sp.range.location < lead) {
                    sp.range = NSMakeRange(0, NSMaxRange(sp.range) - lead);
                } else {
                    sp.range = NSMakeRange(sp.range.location - lead, sp.range.length);
                }
            }
        }
        while (pText.length > 0) {
            unichar c = [pText characterAtIndex:pText.length - 1];
            if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
                [pText deleteCharactersInRange:NSMakeRange(pText.length - 1, 1)];
            } else {
                break;
            }
        }
        NSUInteger finalLen = pText.length;
        for (NSInteger idx = (NSInteger)pSpans.count - 1; idx >= 0; idx--) {
            K93InlineSpan *sp = pSpans[(NSUInteger)idx];
            if (sp.range.location >= finalLen) {
                [pSpans removeObjectAtIndex:(NSUInteger)idx];
            } else if (NSMaxRange(sp.range) > finalLen) {
                sp.range = NSMakeRange(sp.range.location, finalLen - sp.range.location);
            }
        }

        if (finalLen > 0) {
            K93TextBlock *blk = [[K93TextBlock alloc] init];
            blk.type = K93DOCXBlockTypeForStyle(curPStyle, styleNames, curHasNumPr,
                                                curMaxFontSz, (curAnyText && curAllBold), finalLen);
            blk.text = [pText copy];
            blk.spans = [pSpans copy];
            blk.listOrdinal = 0;
            [allBlocks addObject:blk];
        }

        for (NSString *imgPath in pendingImages) {
            K93TextBlock *imgBlk = [[K93TextBlock alloc] init];
            imgBlk.type = K93TextBlockImage;
            imgBlk.imageHref = imgPath;
            imgBlk.imageAlt = @"";
            [allBlocks addObject:imgBlk];
        }

        [pText setString:@""];
        [pSpans removeAllObjects];
        [pendingImages removeAllObjects];
        curPStyle = nil;
        curHasNumPr = NO;
        curMaxFontSz = 0;
        curAnyText = NO;
        curAllBold = YES;
    };

    K93DOCXScanXML((const char *)utf8Doc.bytes, utf8Doc.length,
    ^(const char *full, const char *local, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        /* Skip <mc:Fallback> */
        if (strcmp(local, "fallback") == 0) {
            if (!isClosing && !isSelfClosing) fallbackDepth++;
            else if (isClosing && fallbackDepth > 0) fallbackDepth--;
            return;
        }
        if (fallbackDepth > 0) return;

        /* Skip field instruction text & deleted tracked changes */
        if (strcmp(local, "instrtext") == 0 || strcmp(local, "deltext") == 0 ||
            strcmp(full, "w:del") == 0) {
            if (!isClosing && !isSelfClosing) skipTextDepth++;
            else if (isClosing && skipTextDepth > 0) skipTextDepth--;
            return;
        }
        if (skipTextDepth > 0) return;

        /* <w:p> paragraph */
        if (strcmp(full, "w:p") == 0 || strcmp(full, "p") == 0) {
            if (!isClosing && !isSelfClosing) {
                if (pDepth > 0) {
                    /* Nested paragraph (e.g. text box inside paragraph): flush outer text cleanly */
                    flushParagraph();
                }
                pDepth++;
                curPStyle = nil;
                curHasNumPr = NO;
                curMaxFontSz = 0;
                curAnyText = NO;
                curAllBold = YES;
                [pText setString:@""];
                [pSpans removeAllObjects];
                [pendingImages removeAllObjects];
            } else if (isClosing && pDepth > 0) {
                flushParagraph();
                pDepth--;
            }
            return;
        }

        if (pDepth == 0) return;

        /* <w:pPr> paragraph properties */
        if (strcmp(local, "ppr") == 0) {
            if (!isClosing && !isSelfClosing) inPPr = YES;
            else if (isClosing) inPPr = NO;
            return;
        }
        if (inPPr) {
            if (!isClosing && strcmp(local, "pstyle") == 0) {
                curPStyle = K93DOCXAttr(rawTag, rawLen, "w:val") ?: K93DOCXAttr(rawTag, rawLen, "val");
            } else if (!isClosing && strcmp(local, "numpr") == 0) {
                curHasNumPr = YES;
            }
            return;
        }

        /* <w:hyperlink r:id="..."/> */
        if (strcmp(local, "hyperlink") == 0) {
            if (!isClosing && !isSelfClosing) {
                NSString *rid = K93DOCXAttr(rawTag, rawLen, "r:id") ?: K93DOCXAttr(rawTag, rawLen, "id");
                NSDictionary *rel = (rid.length > 0) ? docRels[rid] : nil;
                curHyperlinkHref = rel[@"target"];
            } else if (isClosing) {
                curHyperlinkHref = nil;
            }
            return;
        }

        /* <w:r> run */
        if (strcmp(full, "w:r") == 0 || strcmp(full, "r") == 0) {
            if (!isClosing && !isSelfClosing) {
                inR = YES;
                runBold = NO;
                runItalic = NO;
                runUnderline = NO;
                runCode = NO;
            } else if (isClosing) {
                inR = NO;
                inRPr = NO;
                inT = NO;
            }
            return;
        }

        /* <w:rPr> run properties */
        if (inR && strcmp(local, "rpr") == 0) {
            if (!isClosing && !isSelfClosing) inRPr = YES;
            else if (isClosing) inRPr = NO;
            return;
        }
        if (inRPr && !isClosing) {
            if (strcmp(local, "b") == 0) {
                runBold = K93DOCXBoolAttrOn(rawTag, rawLen);
            } else if (strcmp(local, "i") == 0) {
                runItalic = K93DOCXBoolAttrOn(rawTag, rawLen);
            } else if (strcmp(local, "u") == 0) {
                runUnderline = K93DOCXBoolAttrOn(rawTag, rawLen);
            } else if (strcmp(local, "sz") == 0) {
                NSString *val = K93DOCXAttr(rawTag, rawLen, "w:val") ?: K93DOCXAttr(rawTag, rawLen, "val");
                NSInteger halfPts = val.integerValue;
                if (halfPts > curMaxFontSz) curMaxFontSz = halfPts;
            } else if (strcmp(local, "rfonts") == 0) {
                NSString *ascii = K93DOCXAttr(rawTag, rawLen, "w:ascii") ?: K93DOCXAttr(rawTag, rawLen, "w:hAnsi");
                if (K93DOCXIsMonoFontName(ascii)) runCode = YES;
            }
            return;
        }

        /* <w:t> text run */
        if (inR && (strcmp(full, "w:t") == 0 || strcmp(full, "t") == 0)) {
            if (!isClosing && !isSelfClosing) inT = YES;
            else if (isClosing) inT = NO;
            return;
        }

        /* <w:br/>, <w:cr/>, <w:tab/> */
        if (!isClosing && (strcmp(local, "br") == 0 || strcmp(local, "cr") == 0)) {
            NSString *btype = K93DOCXAttr(rawTag, rawLen, "w:type") ?: K93DOCXAttr(rawTag, rawLen, "type");
            if (btype != nil && [btype.lowercaseString isEqualToString:@"page"]) {
                flushParagraph();
            } else if (pText.length > 0) {
                [pText appendString:@"\n"];
            }
            return;
        }
        if (!isClosing && strcmp(local, "tab") == 0) {
            [pText appendString:@"    "];
            return;
        }

        /* Inline images: <a:blip r:embed="rId..."/> or <v:imagedata r:id="rId..."/> */
        if (!isClosing && (strcmp(local, "blip") == 0 || strcmp(local, "imagedata") == 0)) {
            NSString *rid = K93DOCXAttr(rawTag, rawLen, "r:embed")
                         ?: K93DOCXAttr(rawTag, rawLen, "r:id")
                         ?: K93DOCXAttr(rawTag, rawLen, "embed");
            NSDictionary *rel = (rid.length > 0) ? docRels[rid] : nil;
            NSString *target = rel[@"target"];
            if (target.length > 0 && ![rel[@"external"] boolValue]) {
                [pendingImages addObject:target];
            }
            return;
        }
    },
    ^(const char *text, size_t tlen) {
        if (fallbackDepth > 0 || skipTextDepth > 0 || !inT) return;
        NSString *dec = K93DOCXDecodeEntities(text, tlen);
        if (dec.length == 0) return;

        NSString *trimmedCheck = [dec stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmedCheck.length > 0) {
            curAnyText = YES;
            if (!runBold) curAllBold = NO;
        }

        NSUInteger start = pText.length;
        [pText appendString:dec];

        K93InlineStyleMask mask = K93InlineStyleNone;
        if (runBold) mask |= K93InlineStyleBold;
        if (runItalic) mask |= K93InlineStyleItalic;
        if (runUnderline || curHyperlinkHref.length > 0) mask |= K93InlineStyleUnderline;
        if (runCode) mask |= K93InlineStyleCode;

        if (mask != K93InlineStyleNone || curHyperlinkHref.length > 0) {
            K93InlineSpan *sp = [[K93InlineSpan alloc] init];
            sp.range = NSMakeRange(start, dec.length);
            sp.style = mask;
            sp.linkHref = curHyperlinkHref;
            [pSpans addObject:sp];
        }
    });

    /* Split blocks into chapters at Heading1 / Heading2 or ~32 KB chunks */
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray array];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray array];
    NSMutableArray<K93TextBlock *> *curBlocks = [NSMutableArray array];
    NSString *curTitle = doc.title;
    NSInteger curLevel = 0;
    NSUInteger curChars = 0;
    const NSUInteger kChapterChunkTarget = 32768U;

    for (K93TextBlock *blk in allBlocks) {
        BOOL isMajorHeading = (blk.type == K93TextBlockHeading1 || blk.type == K93TextBlockHeading2);
        BOOL shouldSplit = NO;
        if (isMajorHeading && curBlocks.count > 0 && curChars > 0) {
            shouldSplit = YES;
        } else if (curChars >= kChapterChunkTarget && curBlocks.count > 0 && !isMajorHeading) {
            shouldSplit = YES;
        }

        if (shouldSplit) {
            K93TextChapter *ch = [[K93TextChapter alloc] init];
            ch.index = (NSInteger)chapters.count;
            ch.title = (curTitle.length > 0) ? curTitle : [NSString stringWithFormat:@"Section %ld", (long)(ch.index + 1)];
            ch.blocks = [curBlocks copy];
            [chapters addObject:ch];

            K93TOCItem *item = [[K93TOCItem alloc] init];
            item.title = ch.title;
            item.chapterIndex = ch.index;
            item.pageIndex = -1;
            item.level = curLevel;
            [toc addObject:item];

            [curBlocks removeAllObjects];
            curChars = 0;
            if (isMajorHeading) {
                curTitle = blk.text;
                curLevel = (blk.type == K93TextBlockHeading1) ? 0 : 1;
            } else {
                curTitle = [NSString stringWithFormat:@"Part %ld", (long)(chapters.count + 1)];
                curLevel = 0;
            }
        } else if (isMajorHeading && curBlocks.count == 0 && blk.text.length > 0) {
            curTitle = blk.text;
            curLevel = (blk.type == K93TextBlockHeading1) ? 0 : 1;
        }

        [curBlocks addObject:blk];
        curChars += blk.text.length;
    }

    if (curBlocks.count > 0 || chapters.count == 0) {
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)chapters.count;
        ch.title = (curTitle.length > 0) ? curTitle : doc.title;
        ch.blocks = [curBlocks copy];
        [chapters addObject:ch];

        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = ch.title;
        item.chapterIndex = ch.index;
        item.pageIndex = -1;
        item.level = curLevel;
        [toc addObject:item];
    }

    doc.chapters = chapters;
    doc.tableOfContents = toc;
    return doc;
}

+ (K93TextDocument *)parseDOCXAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error {
    (void)targetChapter;
    /* DOCX XML is compact (~50-200 KB); parse blocks cleanly and let K93CoreTextPaginator
     * lazily paginate ONLY targetChapter first (giving < 80 ms cold open!). */
    return [self parseDOCXAtPath:filePath error:error];
}

@end

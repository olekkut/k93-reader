#import "K93MOBIParser.h"
#import "K93MOBICore.h"
#import "K93HTMLParser.h"
#import "K93TextEncoding.h"
#import "K93XMLHelpers.h"

#import <ctype.h>
#import <stdlib.h>
#import <string.h>

static const NSUInteger K93MOBIChapterMaxChars = 32768;

#pragma mark - Encoding Helpers

static BOOL K93IsCyrillicLangCode(NSString *lang) {
    if (lang.length == 0) return NO;
    NSString *l = lang.lowercaseString;
    return [l hasPrefix:@"ru"] || [l hasPrefix:@"uk"] || [l hasPrefix:@"bg"] ||
           [l hasPrefix:@"be"] || [l hasPrefix:@"sr"] || [l hasPrefix:@"mk"];
}

static NSString *K93DecodeMOBIMetaString(const char *bytes,
                                         size_t len,
                                         uint32_t textEncoding,
                                         BOOL preferWin1251) {
    if (bytes == NULL || len == 0) return @"";
    /* Trim trailing NULs */
    while (len > 0 && bytes[len - 1] == '\0') len--;
    if (len == 0) return @"";

    const uint8_t *u8 = (const uint8_t *)bytes;
    int codepage;
    if (textEncoding == K93_MOBI_ENC_UTF8 || k93_is_valid_utf8(u8, len)) {
        codepage = 65001;
    } else if (preferWin1251 || k93_mobi_looks_like_win1251(u8, len)) {
        codepage = 1251;
    } else {
        codepage = 1252;
    }

    NSString *s = [K93TextEncoding decodeBytes:u8 length:len codepage:codepage];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static NSString *K93DecodeMOBIBodyBytes(const uint8_t *bytes,
                                        size_t len,
                                        uint32_t textEncoding,
                                        NSString *langHint) {
    if (bytes == NULL || len == 0) return @"";

    int codepage = 65001;
    if (textEncoding == K93_MOBI_ENC_UTF8) {
        if (k93_is_valid_utf8(bytes, len)) {
            codepage = 65001;
        } else if (K93IsCyrillicLangCode(langHint) || k93_mobi_looks_like_win1251(bytes, len)) {
            codepage = 1251;
        } else {
            /* Decode tolerantly via K93TextEncoding (handles occasional stray bytes in UTF-8) */
            NSData *d = [NSData dataWithBytesNoCopy:(void *)bytes length:len freeWhenDone:NO];
            return [K93TextEncoding decodeData:d declaredCharset:@"utf-8"];
        }
    } else {
        /* Declared CP1252 (or plain PalmDOC): check if actually UTF-8 or Win1251 Cyrillic */
        BOOL hasHigh = NO;
        size_t probe = MIN(len, (size_t)65536);
        for (size_t i = 0; i < probe; i++) {
            if (bytes[i] >= 0x80) { hasHigh = YES; break; }
        }
        if (hasHigh && k93_is_valid_utf8(bytes, len)) {
            codepage = 65001;
        } else if (K93IsCyrillicLangCode(langHint) || k93_mobi_looks_like_win1251(bytes, len)) {
            codepage = 1251;
        } else {
            codepage = 1252;
        }
    }

    return [K93TextEncoding decodeBytes:bytes length:len codepage:codepage];
}

#pragma mark - Chapter Splitting Helpers

static BOOL K93LooksLikeHTML(NSString *text) {
    NSUInteger probeLen = MIN(text.length, (NSUInteger)4096);
    if (probeLen == 0) return NO;
    NSString *head = [[text substringToIndex:probeLen] lowercaseString];
    return [head containsString:@"<html"] ||
           [head containsString:@"<body"] ||
           [head containsString:@"<p"] ||
           [head containsString:@"<div"] ||
           [head containsString:@"<br"] ||
           [head containsString:@"<h1"] ||
           [head containsString:@"<h2"] ||
           [head containsString:@"<mbp:"];
}

/* Split raw MOBI HTML on <mbp:pagebreak...> tags (case-insensitive). */
static NSArray<NSString *> *K93SplitOnPagebreaks(NSString *html) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSUInteger len = html.length;
    NSUInteger searchStart = 0;
    NSUInteger chunkStart = 0;

    while (searchStart < len) {
        NSRange r = [html rangeOfString:@"<mbp:pagebreak"
                                options:NSCaseInsensitiveSearch
                                  range:NSMakeRange(searchStart, len - searchStart)];
        if (r.location == NSNotFound) break;

        NSRange gt = [html rangeOfString:@">"
                                 options:0
                                   range:NSMakeRange(r.location, len - r.location)];
        NSUInteger tagEnd = (gt.location != NSNotFound) ? NSMaxRange(gt) : NSMaxRange(r);

        if (r.location > chunkStart) {
            [parts addObject:[html substringWithRange:NSMakeRange(chunkStart, r.location - chunkStart)]];
        }
        chunkStart = tagEnd;
        searchStart = tagEnd;
    }

    if (chunkStart < len) {
        [parts addObject:[html substringFromIndex:chunkStart]];
    }
    return parts;
}

/* Fallback split on <h1> / <h2> tags if no <mbp:pagebreak> tags exist. */
static NSArray<NSString *> *K93SplitOnHeadingTags(NSString *html) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSUInteger len = html.length;
    NSUInteger searchStart = 0;
    NSUInteger chunkStart = 0;

    while (searchStart < len) {
        NSRange r1 = [html rangeOfString:@"<h1"
                                 options:NSCaseInsensitiveSearch
                                   range:NSMakeRange(searchStart, len - searchStart)];
        NSRange r2 = [html rangeOfString:@"<h2"
                                 options:NSCaseInsensitiveSearch
                                   range:NSMakeRange(searchStart, len - searchStart)];
        NSRange r = (r1.location <= r2.location) ? r1 : r2;
        if (r.location == NSNotFound) break;

        /* Confirm next char after <h1/<h2 is whitespace, '>', or '/' */
        NSUInteger after = NSMaxRange(r);
        BOOL validTag = (after < len);
        if (validTag) {
            unichar ch = [html characterAtIndex:after];
            validTag = (ch == '>' || ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '/');
        }
        if (validTag && r.location > chunkStart + 256) {
            [parts addObject:[html substringWithRange:NSMakeRange(chunkStart, r.location - chunkStart)]];
            chunkStart = r.location;
        }
        searchStart = after;
    }

    if (chunkStart < len) {
        [parts addObject:[html substringFromIndex:chunkStart]];
    }
    return parts;
}

static NSString *K93InferChapterTitle(NSArray<K93TextBlock *> *blocks, NSInteger chapterNumber) {
    for (K93TextBlock *blk in blocks) {
        if (blk.type >= K93TextBlockHeading1 && blk.type <= K93TextBlockHeading3 && blk.text.length > 0) {
            return blk.text;
        }
    }
    /* MOBI often styles chapter titles as a short bold leading paragraph/div instead of <h1> */
    for (NSUInteger i = 0; i < MIN(blocks.count, (NSUInteger)3); i++) {
        K93TextBlock *blk = blocks[i];
        if (blk.type == K93TextBlockParagraph && blk.text.length > 0 && blk.text.length <= 96) {
            if (blk.spans.count > 0) {
                K93InlineSpan *first = blk.spans[0];
                if ((first.style & K93InlineStyleBold) != 0 &&
                    first.range.location == 0 &&
                    first.range.length >= blk.text.length * 3 / 4) {
                    return blk.text;
                }
            }
        }
    }
    return [NSString stringWithFormat:@"Chapter %ld", (long)chapterNumber];
}

static void K93AppendSubsplitChapters(NSArray<K93TextBlock *> *blocks,
                                      NSMutableArray<K93TextChapter *> *chapters,
                                      NSMutableArray<K93TOCItem *> *toc) {
    if (blocks.count == 0) return;

    NSMutableArray<K93TextBlock *> *curBlocks = [NSMutableArray array];
    __block NSUInteger curChars = 0;
    __block BOOL isFirstSub = YES;
    NSString *baseTitle = K93InferChapterTitle(blocks, (NSInteger)chapters.count + 1);

    void (^flush)(void) = ^{
        if (curBlocks.count == 0) return;
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)chapters.count;
        ch.href = [NSString stringWithFormat:@"mobi-ch-%ld.html", (long)(ch.index + 1)];
        ch.title = isFirstSub ? baseTitle : [NSString stringWithFormat:@"%@ (cont.)", baseTitle];
        ch.blocks = [curBlocks copy];
        [chapters addObject:ch];

        if (isFirstSub) {
            K93TOCItem *item = [[K93TOCItem alloc] init];
            item.title = ch.title;
            item.href = ch.href;
            item.chapterIndex = ch.index;
            item.pageIndex = -1;
            item.level = 0;
            [toc addObject:item];
        }

        [curBlocks removeAllObjects];
        curChars = 0;
        isFirstSub = NO;
    };

    for (K93TextBlock *blk in blocks) {
        if (curBlocks.count > 0 && curChars >= K93MOBIChapterMaxChars) {
            flush();
        }
        [curBlocks addObject:blk];
        curChars += blk.text.length + 1;
    }
    flush();
}

static void K93BuildPlainTextChapters(NSString *plainText,
                                      NSString *docTitle,
                                      NSMutableArray<K93TextChapter *> *chapters,
                                      NSMutableArray<K93TOCItem *> *toc) {
    NSString *normalized = [plainText stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    normalized = [normalized stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray<NSString *> *lines = [normalized componentsSeparatedByString:@"\n"];

    NSMutableArray<K93TextBlock *> *blocks = [NSMutableArray array];
    NSMutableString *para = [NSMutableString string];

    for (NSString *line in lines) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0) {
            if (para.length > 0) {
                K93TextBlock *blk = [[K93TextBlock alloc] init];
                blk.type = K93TextBlockParagraph;
                blk.text = [para copy];
                [blocks addObject:blk];
                [para setString:@""];
            }
        } else {
            if (para.length > 0) [para appendString:@" "];
            [para appendString:trimmed];
        }
    }
    if (para.length > 0) {
        K93TextBlock *blk = [[K93TextBlock alloc] init];
        blk.type = K93TextBlockParagraph;
        blk.text = [para copy];
        [blocks addObject:blk];
    }

    NSMutableArray<K93TextBlock *> *curBlocks = [NSMutableArray array];
    __block NSUInteger curChars = 0;

    void (^flush)(void) = ^{
        if (curBlocks.count == 0) return;
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)chapters.count;
        ch.href = [NSString stringWithFormat:@"prc-part-%ld.txt", (long)(ch.index + 1)];
        ch.title = (chapters.count == 0 && docTitle.length > 0)
            ? docTitle
            : [NSString stringWithFormat:@"Part %ld", (long)(ch.index + 1)];
        ch.blocks = [curBlocks copy];
        [chapters addObject:ch];

        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = ch.title;
        item.href = ch.href;
        item.chapterIndex = ch.index;
        item.pageIndex = -1;
        item.level = 0;
        [toc addObject:item];

        [curBlocks removeAllObjects];
        curChars = 0;
    };

    for (K93TextBlock *blk in blocks) {
        if (curBlocks.count > 0 && curChars >= K93MOBIChapterMaxChars) {
            flush();
        }
        [curBlocks addObject:blk];
        curChars += blk.text.length + 1;
    }
    flush();
}

#pragma mark - Metadata Helper

static NSDictionary *K93ExtractMetaDictFromInfo(const k93_mobi_info_t *info) {
    NSString *lang = @"";
    if (info->exth_language && info->exth_language_len > 0) {
        lang = K93DecodeMOBIMetaString(info->exth_language, info->exth_language_len, K93_MOBI_ENC_UTF8, NO);
    }
    if (lang.length == 0 && info->has_mobi_header) {
        const char *loc = k93_mobi_locale_language(info->locale);
        if (loc && loc[0] != '\0') {
            lang = [NSString stringWithUTF8String:loc] ?: @"";
        }
    }

    BOOL preferWin1251 = K93IsCyrillicLangCode(lang);

    NSString *title = @"";
    if (info->exth_title && info->exth_title_len > 0) {
        title = K93DecodeMOBIMetaString(info->exth_title, info->exth_title_len, info->text_encoding, preferWin1251);
    }
    if (title.length == 0 && info->full_name && info->full_name_len > 0) {
        title = K93DecodeMOBIMetaString(info->full_name, info->full_name_len, info->text_encoding, preferWin1251);
    }
    if (title.length == 0 && info->pdb_name[0] != '\0') {
        title = K93DecodeMOBIMetaString(info->pdb_name, strlen(info->pdb_name), info->text_encoding, preferWin1251);
    }

    NSString *author = @"";
    if (info->exth_author && info->exth_author_len > 0) {
        author = K93DecodeMOBIMetaString(info->exth_author, info->exth_author_len, info->text_encoding, preferWin1251);
    }

    NSMutableDictionary *meta = [NSMutableDictionary dictionary];
    if (title.length > 0) meta[@"title"] = title;
    if (author.length > 0) meta[@"author"] = author;
    if (lang.length > 0) meta[@"language"] = lang;
    return meta;
}

#pragma mark - Public API

@implementation K93MOBIParser

+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData {
    if (outCoverData) *outCoverData = nil;
    if (filePath.length == 0) return @{};

    NSData *fileData = [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:nil];
    if (fileData.length < 78) return @{};

    k93_mobi_info_t info;
    k93_mobi_error_t err = k93_mobi_parse_headers((const uint8_t *)fileData.bytes, fileData.length, &info);
    if (err != K93_MOBI_OK && err != K93_MOBI_ERR_DRM) {
        k93_mobi_info_free(&info);
        return @{};
    }

    NSDictionary *meta = K93ExtractMetaDictFromInfo(&info);

    if (outCoverData && err == K93_MOBI_OK) {
        const uint8_t *coverPtr = NULL;
        size_t coverLen = 0;
        if (k93_mobi_get_cover_image((const uint8_t *)fileData.bytes, fileData.length, &info, &coverPtr, &coverLen)) {
            *outCoverData = [NSData dataWithBytes:coverPtr length:coverLen];
        }
    }

    k93_mobi_info_free(&info);
    return meta;
}

+ (K93TextDocument *)parseMOBIAtPath:(NSString *)filePath error:(NSError **)error {
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93MOBIParser" code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty MOBI file path" }];
        }
        return nil;
    }

    NSError *readErr = nil;
    NSData *fileData = [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:&readErr];
    if (fileData == nil || fileData.length < 78) {
        if (error) {
            *error = readErr ?: [NSError errorWithDomain:@"K93MOBIParser" code:2
                                                userInfo:@{ NSLocalizedDescriptionKey: @"Failed to read MOBI/PRC/AZW file" }];
        }
        return nil;
    }

    k93_mobi_info_t info;
    k93_mobi_error_t err = k93_mobi_parse_headers((const uint8_t *)fileData.bytes, fileData.length, &info);
    if (err == K93_MOBI_ERR_DRM) {
        NSString *msg = [NSString stringWithFormat:@"This MOBI/AZW book is DRM-protected (encryption type %u) and cannot be opened.",
                         (unsigned)info.encryption_type];
        k93_mobi_info_free(&info);
        if (error) {
            *error = [NSError errorWithDomain:@"K93MOBIParser" code:K93_MOBI_ERR_DRM
                                     userInfo:@{ NSLocalizedDescriptionKey: msg }];
        }
        return nil;
    }
    if (err != K93_MOBI_OK) {
        NSString *msg = [NSString stringWithUTF8String:k93_mobi_error_string(err)] ?: @"Invalid MOBI file";
        k93_mobi_info_free(&info);
        if (error) {
            *error = [NSError errorWithDomain:@"K93MOBIParser" code:err
                                     userInfo:@{ NSLocalizedDescriptionKey: msg }];
        }
        return nil;
    }

    NSDictionary *meta = K93ExtractMetaDictFromInfo(&info);

    NSData *coverData = nil;
    const uint8_t *coverPtr = NULL;
    size_t coverLen = 0;
    if (k93_mobi_get_cover_image((const uint8_t *)fileData.bytes, fileData.length, &info, &coverPtr, &coverLen)) {
        coverData = [NSData dataWithBytes:coverPtr length:coverLen];
    }

    /* Decompress full text payload */
    uint8_t *rawText = NULL;
    size_t rawTextLen = 0;
    err = k93_mobi_decompress_text((const uint8_t *)fileData.bytes, fileData.length, &info, &rawText, &rawTextLen);
    uint32_t textEncoding = info.text_encoding;
    uint32_t firstImgIdx = info.first_image_index;
    k93_mobi_info_free(&info);

    if (err != K93_MOBI_OK) {
        free(rawText);
        NSString *msg = [NSString stringWithUTF8String:k93_mobi_error_string(err)] ?: @"Failed to decompress MOBI text";
        if (error) {
            *error = [NSError errorWithDomain:@"K93MOBIParser" code:err
                                     userInfo:@{ NSLocalizedDescriptionKey: msg }];
        }
        return nil;
    }

    NSString *decodedText = K93DecodeMOBIBodyBytes(rawText, rawTextLen, textEncoding, meta[@"language"]);
    free(rawText);
    rawText = NULL;

    NSString *docTitle = meta[@"title"];
    if (docTitle.length == 0) {
        docTitle = filePath.lastPathComponent.stringByDeletingPathExtension;
    }

    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray array];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray array];

    if (K93LooksLikeHTML(decodedText)) {
        NSArray<NSString *> *slices = K93SplitOnPagebreaks(decodedText);
        if (slices.count <= 1) {
            NSArray<NSString *> *headingSlices = K93SplitOnHeadingTags(decodedText);
            if (headingSlices.count > 1) {
                slices = headingSlices;
            }
        }

        for (NSString *slice in slices) {
            @autoreleasepool {
                NSArray<K93TextBlock *> *blocks = [K93HTMLParser parseHTMLFragment:slice baseHref:nil];
                if (blocks.count > 0) {
                    K93AppendSubsplitChapters(blocks, chapters, toc);
                }
            }
        }
    } else {
        K93BuildPlainTextChapters(decodedText, docTitle, chapters, toc);
    }

    /* Guarantee at least one chapter */
    if (chapters.count == 0) {
        K93TextChapter *emptyCh = [[K93TextChapter alloc] init];
        emptyCh.index = 0;
        emptyCh.href = @"mobi-ch-1.html";
        emptyCh.title = docTitle;
        emptyCh.blocks = @[];
        [chapters addObject:emptyCh];

        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = docTitle;
        item.href = emptyCh.href;
        item.chapterIndex = 0;
        item.pageIndex = -1;
        [toc addObject:item];
    }

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = docTitle;
    doc.author = meta[@"author"] ?: @"";
    doc.language = meta[@"language"] ?: @"";
    doc.coverImageData = coverData;
    doc.chapters = chapters;
    doc.tableOfContents = toc;

    /* Lazy PDB image resourceLoader for inline <img recindex="..."> */
    if (firstImgIdx != 0xFFFFFFFFU) {
        NSString *mobiPathCopy = [filePath copy];
        doc.resourceLoader = ^NSData *(NSString *href) {
            if (![href hasPrefix:@"mobi-rec:"]) return nil;
            NSInteger recOneBased = [[href substringFromIndex:9] integerValue];
            if (recOneBased <= 0) return nil;

            NSData *mapped = [NSData dataWithContentsOfFile:mobiPathCopy options:NSDataReadingMappedIfSafe error:nil];
            if (mapped.length < 78) return nil;

            k93_mobi_info_t imgInfo;
            if (k93_mobi_parse_headers((const uint8_t *)mapped.bytes, mapped.length, &imgInfo) != K93_MOBI_OK) {
                k93_mobi_info_free(&imgInfo);
                return nil;
            }
            NSData *result = nil;
            const uint8_t *imgPtr = NULL;
            size_t imgLen = 0;
            if (k93_mobi_get_image_record((const uint8_t *)mapped.bytes, mapped.length,
                                          &imgInfo, (uint32_t)(recOneBased - 1), &imgPtr, &imgLen)) {
                result = [NSData dataWithBytes:imgPtr length:imgLen];
            }
            k93_mobi_info_free(&imgInfo);
            return result;
        };
    }

    return doc;
}

#pragma mark - Fast Lazy Chapter Splitting & Loading (v0.3.0)

static int K93MOBIDetectCodepage(const uint8_t *bytes, size_t len, uint32_t textEncoding, NSString *langHint) {
    if (bytes == NULL || len == 0) return 65001;
    if (textEncoding == K93_MOBI_ENC_UTF8) {
        if (k93_is_valid_utf8(bytes, MIN(len, (size_t)65536))) {
            return 65001;
        }
        if (K93IsCyrillicLangCode(langHint) || k93_mobi_looks_like_win1251(bytes, MIN(len, (size_t)65536))) {
            return 1251;
        }
        return 65001;
    }
    BOOL hasHigh = NO;
    size_t probe = MIN(len, (size_t)65536);
    for (size_t i = 0; i < probe; i++) {
        if (bytes[i] >= 0x80) { hasHigh = YES; break; }
    }
    if (hasHigh && k93_is_valid_utf8(bytes, probe)) {
        return 65001;
    }
    if (K93IsCyrillicLangCode(langHint) || k93_mobi_looks_like_win1251(bytes, probe)) {
        return 1251;
    }
    return 1252;
}

static BOOL K93MOBIBytesLookLikeHTML(const uint8_t *bytes, size_t len) {
    size_t probe = MIN(len, (size_t)4096);
    for (size_t i = 0; i + 2 < probe; i++) {
        if (bytes[i] == '<') {
            char c1 = (char)tolower(bytes[i + 1]);
            char c2 = (char)tolower(bytes[i + 2]);
            if ((c1 == 'h' && (c2 == 't' || c2 == '1' || c2 == '2')) ||
                (c1 == 'b' && (c2 == 'o' || c2 == 'r')) ||
                (c1 == 'p' && (c2 == '>' || c2 == ' ')) ||
                (c1 == 'd' && c2 == 'i') ||
                (c1 == 'm' && c2 == 'b')) {
                return YES;
            }
        }
    }
    return NO;
}

static const uint8_t *K93FindTagCI(const uint8_t *buf, size_t len, size_t from, const char *needle) {
    size_t nlen = strlen(needle);
    if (from + nlen > len) return NULL;
    for (size_t i = from; i + nlen <= len; i++) {
        if (buf[i] != '<') continue;
        size_t j = 1;
        while (j < nlen && tolower(buf[i + j]) == needle[j]) j++;
        if (j == nlen) return buf + i;
    }
    return NULL;
}

static void K93AppendByteSliceWithSubsplit(const uint8_t *buf,
                                           size_t start,
                                           size_t end,
                                           BOOL isHTML,
                                           NSMutableArray<NSValue *> *ranges) {
    const size_t kMaxSliceBytes = 24 * 1024;
    while (start < end) {
        /* Trim leading whitespace */
        while (start < end && (buf[start] == ' ' || buf[start] == '\t' || buf[start] == '\r' || buf[start] == '\n')) {
            start++;
        }
        if (start >= end) break;

        size_t rem = end - start;
        if (rem <= kMaxSliceBytes) {
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(start, rem)]];
            break;
        }

        /* Find a clean split boundary near kMaxSliceBytes (</p>, </div>, <br, or newline) */
        size_t target = start + kMaxSliceBytes;
        size_t splitAt = target;
        size_t searchEnd = MIN(end, target + 8192);

        if (isHTML) {
            BOOL found = NO;
            for (size_t i = target; i + 4 <= searchEnd; i++) {
                if (buf[i] == '<' && buf[i + 1] == '/') {
                    char c = (char)tolower(buf[i + 2]);
                    if ((c == 'p' && buf[i + 3] == '>') ||
                        (c == 'd' && i + 6 <= searchEnd && tolower(buf[i + 3]) == 'i' &&
                         tolower(buf[i + 4]) == 'v' && buf[i + 5] == '>')) {
                        splitAt = (c == 'p') ? (i + 4) : (i + 6);
                        found = YES;
                        break;
                    }
                }
            }
            if (!found) {
                /* Avoid splitting mid-tag or mid-UTF-8 multibyte sequence */
                for (size_t i = target; i < searchEnd; i++) {
                    if (buf[i] == '>' || buf[i] == '\n') {
                        splitAt = i + 1;
                        break;
                    }
                }
            }
        } else {
            for (size_t i = target; i < searchEnd; i++) {
                if (buf[i] == '\n') {
                    splitAt = i + 1;
                    break;
                }
            }
        }

        /* Ensure we don't split inside a UTF-8 continuation byte (0x80..0xBF) */
        while (splitAt < end && (buf[splitAt] & 0xC0) == 0x80) {
            splitAt++;
        }

        if (splitAt <= start) splitAt = MIN(end, start + kMaxSliceBytes);
        [ranges addObject:[NSValue valueWithRange:NSMakeRange(start, splitAt - start)]];
        start = splitAt;
    }
}

static NSArray<NSValue *> *K93ComputeMOBIByteRanges(const uint8_t *buf, size_t len, BOOL isHTML) {
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    if (len == 0) return ranges;

    if (!isHTML) {
        K93AppendByteSliceWithSubsplit(buf, 0, len, NO, ranges);
        return ranges;
    }

    /* Try <mbp:pagebreak first */
    size_t pos = 0;
    size_t chunkStart = 0;
    NSInteger pbCount = 0;
    while (pos < len) {
        const uint8_t *hit = K93FindTagCI(buf, len, pos, "<mbp:pagebreak");
        if (!hit) break;
        size_t hitOff = (size_t)(hit - buf);
        const uint8_t *gt = (const uint8_t *)memchr(hit, '>', len - hitOff);
        size_t tagEnd = gt ? (size_t)(gt - buf) + 1 : (hitOff + 14);
        if (hitOff > chunkStart) {
            K93AppendByteSliceWithSubsplit(buf, chunkStart, hitOff, YES, ranges);
        }
        chunkStart = tagEnd;
        pos = tagEnd;
        pbCount++;
    }
    if (pbCount > 0) {
        if (chunkStart < len) {
            K93AppendByteSliceWithSubsplit(buf, chunkStart, len, YES, ranges);
        }
        return ranges;
    }

    /* Fallback: split on <h1> / <h2> tags */
    pos = 0;
    chunkStart = 0;
    while (pos < len) {
        const uint8_t *h1 = K93FindTagCI(buf, len, pos, "<h1");
        const uint8_t *h2 = K93FindTagCI(buf, len, pos, "<h2");
        const uint8_t *hit = NULL;
        if (h1 && h2) hit = (h1 < h2) ? h1 : h2;
        else hit = h1 ? h1 : h2;
        if (!hit) break;

        size_t hitOff = (size_t)(hit - buf);
        size_t after = hitOff + 3;
        BOOL valid = (after < len && (buf[after] == '>' || buf[after] == ' ' || buf[after] == '\t' || buf[after] == '\n' || buf[after] == '\r'));
        if (valid && hitOff > chunkStart + 256) {
            K93AppendByteSliceWithSubsplit(buf, chunkStart, hitOff, YES, ranges);
            chunkStart = hitOff;
        }
        pos = after;
    }
    if (chunkStart < len) {
        K93AppendByteSliceWithSubsplit(buf, chunkStart, len, YES, ranges);
    }
    return ranges;
}

static NSString *K93PeekMOBISliceTitle(const uint8_t *buf, NSRange range, int codepage, NSInteger chapterNumber, NSString *docTitle) {
    if (range.length == 0) return [NSString stringWithFormat:@"Chapter %ld", (long)chapterNumber];
    size_t probe = MIN(range.length, (size_t)768);
    const uint8_t *p = buf + range.location;

    const char *tags[3] = { "<h1", "<h2", "<h3" };
    for (int t = 0; t < 3; t++) {
        const uint8_t *open = K93FindTagCI(p, probe, 0, tags[t]);
        if (!open) continue;
        size_t off = (size_t)(open - p);
        const uint8_t *gt = (const uint8_t *)memchr(open, '>', probe - off);
        if (!gt) continue;
        size_t contentStart = (size_t)(gt - p) + 1;
        char closeTag[8];
        snprintf(closeTag, sizeof(closeTag), "</h%d", t + 1);
        const uint8_t *close = K93FindTagCI(p, probe, contentStart, closeTag);
        if (!close || (size_t)(close - p) <= contentStart) continue;
        size_t contentLen = (size_t)(close - p) - contentStart;
        if (contentLen > 240) contentLen = 240;

        /* Strip any nested tags inside heading */
        uint8_t clean[256];
        size_t outLen = 0;
        BOOL inTag = NO;
        for (size_t i = 0; i < contentLen && outLen + 1 < sizeof(clean); i++) {
            uint8_t c = p[contentStart + i];
            if (c == '<') { inTag = YES; continue; }
            if (c == '>') { inTag = NO; continue; }
            if (!inTag) {
                clean[outLen++] = (c == '\r' || c == '\n' || c == '\t') ? ' ' : c;
            }
        }
        if (outLen > 0) {
            NSString *decoded = [K93TextEncoding decodeBytes:clean length:outLen codepage:codepage];
            decoded = [decoded stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (decoded.length > 0 && decoded.length <= 120) {
                return decoded;
            }
        }
    }

    if (chapterNumber == 1 && docTitle.length > 0) {
        return docTitle;
    }
    return [NSString stringWithFormat:@"Chapter %ld", (long)chapterNumber];
}

static NSArray<K93TextBlock *> *K93ParseMOBISliceBlocks(NSData *rawData,
                                                        NSRange range,
                                                        int codepage,
                                                        BOOL isHTML) {
    if (rawData == nil || range.location >= rawData.length || range.length == 0) return @[];
    NSUInteger clampedLen = MIN(range.length, rawData.length - range.location);
    const uint8_t *bytes = (const uint8_t *)rawData.bytes + range.location;
    NSString *text = [K93TextEncoding decodeBytes:bytes length:clampedLen codepage:codepage];
    if (text.length == 0) return @[];

    if (isHTML) {
        return [K93HTMLParser parseHTMLFragment:text baseHref:nil] ?: @[];
    }

    NSString *normalized = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    normalized = [normalized stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray<NSString *> *lines = [normalized componentsSeparatedByString:@"\n"];
    NSMutableArray<K93TextBlock *> *blocks = [NSMutableArray array];
    NSMutableString *para = [NSMutableString string];

    for (NSString *line in lines) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0) {
            if (para.length > 0) {
                K93TextBlock *blk = [[K93TextBlock alloc] init];
                blk.type = K93TextBlockParagraph;
                blk.text = [para copy];
                [blocks addObject:blk];
                [para setString:@""];
            }
        } else {
            if (para.length > 0) [para appendString:@" "];
            [para appendString:trimmed];
        }
    }
    if (para.length > 0) {
        K93TextBlock *blk = [[K93TextBlock alloc] init];
        blk.type = K93TextBlockParagraph;
        blk.text = [para copy];
        [blocks addObject:blk];
    }
    return blocks;
}

+ (K93TextDocument *)parseMOBIAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error {
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93MOBIParser" code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty MOBI file path" }];
        }
        return nil;
    }

    NSError *readErr = nil;
    NSData *fileData = [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:&readErr];
    if (fileData == nil || fileData.length < 78) {
        if (error) {
            *error = readErr ?: [NSError errorWithDomain:@"K93MOBIParser" code:2
                                                userInfo:@{ NSLocalizedDescriptionKey: @"Failed to read MOBI/PRC/AZW file" }];
        }
        return nil;
    }

    k93_mobi_info_t info;
    k93_mobi_error_t err = k93_mobi_parse_headers((const uint8_t *)fileData.bytes, fileData.length, &info);
    if (err == K93_MOBI_ERR_DRM) {
        NSString *msg = [NSString stringWithFormat:@"This MOBI/AZW book is DRM-protected (encryption type %u) and cannot be opened.",
                         (unsigned)info.encryption_type];
        k93_mobi_info_free(&info);
        if (error) {
            *error = [NSError errorWithDomain:@"K93MOBIParser" code:K93_MOBI_ERR_DRM
                                     userInfo:@{ NSLocalizedDescriptionKey: msg }];
        }
        return nil;
    }
    if (err != K93_MOBI_OK) {
        NSString *msg = [NSString stringWithUTF8String:k93_mobi_error_string(err)] ?: @"Invalid MOBI file";
        k93_mobi_info_free(&info);
        if (error) {
            *error = [NSError errorWithDomain:@"K93MOBIParser" code:err
                                     userInfo:@{ NSLocalizedDescriptionKey: msg }];
        }
        return nil;
    }

    NSDictionary *meta = K93ExtractMetaDictFromInfo(&info);

    /* For targetChapter == 0 on multi-record PalmDOC/uncompressed MOBI, decompress ONLY
     * the first 12 records (~48 KB) so Cold/Warm Page 1 opens in < 5 ms! */
    BOOL usePrefix = (targetChapter <= 0 &&
                      info.text_record_count > 16U &&
                      (info.compression == K93_MOBI_COMP_NONE || info.compression == K93_MOBI_COMP_PALMDOC));
    uint32_t maxRecs = usePrefix ? 12U : 0U;

    uint8_t *rawText = NULL;
    size_t rawTextLen = 0;
    err = k93_mobi_decompress_text_prefix((const uint8_t *)fileData.bytes, fileData.length, &info, maxRecs, &rawText, &rawTextLen);
    uint32_t textEncoding = info.text_encoding;
    uint32_t firstImgIdx = info.first_image_index;
    k93_mobi_info_free(&info);

    if (err != K93_MOBI_OK) {
        free(rawText);
        NSString *msg = [NSString stringWithUTF8String:k93_mobi_error_string(err)] ?: @"Failed to decompress MOBI text";
        if (error) {
            *error = [NSError errorWithDomain:@"K93MOBIParser" code:err
                                     userInfo:@{ NSLocalizedDescriptionKey: msg }];
        }
        return nil;
    }

    /* Take ownership of rawText without extra copy */
    NSData *rawData = [NSData dataWithBytesNoCopy:rawText length:rawTextLen freeWhenDone:YES];
    int codepage = K93MOBIDetectCodepage((const uint8_t *)rawData.bytes, rawData.length, textEncoding, meta[@"language"]);
    BOOL isHTML = K93MOBIBytesLookLikeHTML((const uint8_t *)rawData.bytes, rawData.length);

    NSString *docTitle = meta[@"title"];
    if (docTitle.length == 0) {
        docTitle = filePath.lastPathComponent.stringByDeletingPathExtension;
    }

    NSArray<NSValue *> *byteRanges = K93ComputeMOBIByteRanges((const uint8_t *)rawData.bytes, rawData.length, isHTML);
    if (usePrefix && byteRanges.count > 1) {
        /* Keep ONLY Chapter 0 slice from prefix so partial chapter boundaries match full parse cleanly */
        byteRanges = @[ byteRanges[0] ];
    }
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray arrayWithCapacity:MAX((NSUInteger)1, byteRanges.count)];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray arrayWithCapacity:MAX((NSUInteger)1, byteRanges.count)];

    NSInteger clampedTarget = 0;
    if (byteRanges.count > 0) {
        clampedTarget = MAX(0, MIN(targetChapter, (NSInteger)byteRanges.count - 1));
    }

    for (NSUInteger i = 0; i < byteRanges.count; i++) {
        NSRange rng = byteRanges[i].rangeValue;
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)i;
        ch.href = [NSString stringWithFormat:@"mobi-ch-%lu.html", (unsigned long)(i + 1)];
        ch.title = K93PeekMOBISliceTitle((const uint8_t *)rawData.bytes, rng, codepage, (NSInteger)i + 1, docTitle);
        ch.estimatedCharCount = MAX((NSUInteger)128, rng.length / (isHTML ? 2 : 1));

        if ((NSInteger)i == clampedTarget) {
            @autoreleasepool {
                NSArray<K93TextBlock *> *blocks = K93ParseMOBISliceBlocks(rawData, rng, codepage, isHTML);
                ch.blocks = blocks;
                ch.isLoaded = YES;
                NSString *inferred = K93InferChapterTitle(blocks, (NSInteger)i + 1);
                if (inferred.length > 0 && ![inferred hasPrefix:@"Chapter "]) {
                    ch.title = inferred;
                }
            }
        } else {
            ch.blocks = @[];
            ch.isLoaded = NO;
        }
        [chapters addObject:ch];

        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = ch.title;
        item.href = ch.href;
        item.chapterIndex = ch.index;
        item.pageIndex = -1;
        item.level = 0;
        [toc addObject:item];
    }

    if (chapters.count == 0) {
        K93TextChapter *emptyCh = [[K93TextChapter alloc] init];
        emptyCh.index = 0;
        emptyCh.href = @"mobi-ch-1.html";
        emptyCh.title = docTitle;
        emptyCh.blocks = @[];
        emptyCh.isLoaded = YES;
        [chapters addObject:emptyCh];

        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = docTitle;
        item.href = emptyCh.href;
        item.chapterIndex = 0;
        item.pageIndex = -1;
        [toc addObject:item];
    }

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = docTitle;
    doc.author = meta[@"author"] ?: @"";
    doc.language = meta[@"language"] ?: @"";
    doc.chapters = chapters;
    doc.tableOfContents = toc;
    doc.isPartialDocument = usePrefix;

    if (usePrefix) {
        NSString *pathCopy = [filePath copy];
        NSString *docTitleCopy = [docTitle copy];
        NSString *langCopy = [meta[@"language"] copy];
        K93TextChapter *ch0Preloaded = chapters.count > 0 ? chapters[0] : nil;
        NSRange ch0PrefixRange = byteRanges.count > 0 ? byteRanges[0].rangeValue : NSMakeRange(NSNotFound, 0);

        /* Lazily decompress full MOBI text once if user navigates beyond Ch0 or bg completion runs */
        __block NSData *fullRawCache = nil;
        __block NSArray<NSValue *> *fullRangesCache = nil;
        __block int fullCodepage = codepage;
        __block BOOL fullIsHTML = isHTML;
        NSObject *fullLock = [[NSObject alloc] init];

        void (^ensureFullDecompressed)(void) = ^{
            @synchronized(fullLock) {
                if (fullRawCache != nil) return;
                NSData *mapped = [NSData dataWithContentsOfFile:pathCopy options:NSDataReadingMappedIfSafe error:nil];
                if (mapped.length < 78) return;
                k93_mobi_info_t fInfo;
                if (k93_mobi_parse_headers((const uint8_t *)mapped.bytes, mapped.length, &fInfo) != K93_MOBI_OK) {
                    k93_mobi_info_free(&fInfo);
                    return;
                }
                uint8_t *fullBuf = NULL;
                size_t fullLen = 0;
                k93_mobi_error_t derr = k93_mobi_decompress_text((const uint8_t *)mapped.bytes, mapped.length, &fInfo, &fullBuf, &fullLen);
                uint32_t enc = fInfo.text_encoding;
                k93_mobi_info_free(&fInfo);
                if (derr != K93_MOBI_OK || !fullBuf) {
                    free(fullBuf);
                    return;
                }
                fullRawCache = [NSData dataWithBytesNoCopy:fullBuf length:fullLen freeWhenDone:YES];
                fullCodepage = K93MOBIDetectCodepage((const uint8_t *)fullRawCache.bytes, fullRawCache.length, enc, langCopy);
                fullIsHTML = K93MOBIBytesLookLikeHTML((const uint8_t *)fullRawCache.bytes, fullRawCache.length);
                fullRangesCache = K93ComputeMOBIByteRanges((const uint8_t *)fullRawCache.bytes, fullRawCache.length, fullIsHTML);
            }
        };

        doc.chapterLoader = ^NSArray<K93TextBlock *> *(NSInteger chIdx) {
            ensureFullDecompressed();
            @synchronized(fullLock) {
                if (fullRawCache == nil || chIdx < 0 || (NSUInteger)chIdx >= fullRangesCache.count) return @[];
                @autoreleasepool {
                    return K93ParseMOBISliceBlocks(fullRawCache, fullRangesCache[(NSUInteger)chIdx].rangeValue, fullCodepage, fullIsHTML);
                }
            }
        };

        doc.backgroundCompleteLoader = ^(BOOL (^shouldCancel)(void), K93DocumentCompletionProgressBlock progress) {
            if (shouldCancel && shouldCancel()) return;
            ensureFullDecompressed();
            if (shouldCancel && shouldCancel()) return;

            NSData *fRaw = nil;
            NSArray<NSValue *> *fRanges = nil;
            int fCP = 65001;
            BOOL fHTML = YES;
            @synchronized(fullLock) {
                fRaw = fullRawCache;
                fRanges = fullRangesCache;
                fCP = fullCodepage;
                fHTML = fullIsHTML;
            }
            if (fRaw == nil || fRanges.count == 0) return;

            NSMutableArray<K93TextChapter *> *allChs = [NSMutableArray arrayWithCapacity:fRanges.count];
            NSMutableArray<K93TOCItem *> *allTOC = [NSMutableArray arrayWithCapacity:fRanges.count];
            for (NSUInteger i = 0; i < fRanges.count; i++) {
                NSRange r = fRanges[i].rangeValue;
                if (i == 0 && ch0Preloaded != nil &&
                    ch0PrefixRange.location != NSNotFound &&
                    NSEqualRanges(r, ch0PrefixRange)) {
                    [allChs addObject:ch0Preloaded];
                } else {
                    K93TextChapter *c = [[K93TextChapter alloc] init];
                    c.index = (NSInteger)i;
                    c.href = [NSString stringWithFormat:@"mobi-ch-%lu.html", (unsigned long)(i + 1)];
                    c.title = K93PeekMOBISliceTitle((const uint8_t *)fRaw.bytes, r, fCP, (NSInteger)i + 1, docTitleCopy);
                    c.estimatedCharCount = MAX((NSUInteger)128, r.length / (fHTML ? 2 : 1));
                    c.blocks = @[];
                    c.isLoaded = NO;
                    [allChs addObject:c];
                }
                K93TOCItem *it = [[K93TOCItem alloc] init];
                it.title = allChs[i].title;
                it.href = allChs[i].href;
                it.chapterIndex = (NSInteger)i;
                it.pageIndex = -1;
                [allTOC addObject:it];
            }
            if (progress) {
                progress(allChs, allTOC, YES);
            }
        };
    } else {
        doc.chapterLoader = ^NSArray<K93TextBlock *> *(NSInteger chIdx) {
            if (chIdx < 0 || (NSUInteger)chIdx >= byteRanges.count) return @[];
            @autoreleasepool {
                return K93ParseMOBISliceBlocks(rawData, byteRanges[(NSUInteger)chIdx].rangeValue, codepage, isHTML);
            }
        };
    }

    if (firstImgIdx != 0xFFFFFFFFU) {
        NSString *mobiPathCopy = [filePath copy];
        doc.resourceLoader = ^NSData *(NSString *href) {
            if (![href hasPrefix:@"mobi-rec:"]) return nil;
            NSInteger recOneBased = [[href substringFromIndex:9] integerValue];
            if (recOneBased <= 0) return nil;

            NSData *mapped = [NSData dataWithContentsOfFile:mobiPathCopy options:NSDataReadingMappedIfSafe error:nil];
            if (mapped.length < 78) return nil;

            k93_mobi_info_t imgInfo;
            if (k93_mobi_parse_headers((const uint8_t *)mapped.bytes, mapped.length, &imgInfo) != K93_MOBI_OK) {
                k93_mobi_info_free(&imgInfo);
                return nil;
            }
            NSData *result = nil;
            const uint8_t *imgPtr = NULL;
            size_t imgLen = 0;
            if (k93_mobi_get_image_record((const uint8_t *)mapped.bytes, mapped.length,
                                          &imgInfo, (uint32_t)(recOneBased - 1), &imgPtr, &imgLen)) {
                result = [NSData dataWithBytes:imgPtr length:imgLen];
            }
            k93_mobi_info_free(&imgInfo);
            return result;
        };
    }

    return doc;
}

@end

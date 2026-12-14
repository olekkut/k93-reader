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

@end

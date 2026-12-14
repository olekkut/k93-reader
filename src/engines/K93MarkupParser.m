#import "K93MarkupParser.h"
#import "K93TextEncoding.h"
#import "K93XMLHelpers.h"
#import <stdlib.h>

@implementation K93MarkupParser

+ (NSString *)decodeTextDataWithUTF8OrWin1250:(NSData *)data {
    return [K93TextEncoding decodeData:data];
}

#pragma mark - Markdown Inline Parser

static void K93ParseMarkdownInline(NSString *raw, NSString **outText, NSArray<K93InlineSpan *> **outSpans) {
    NSMutableString *buf = [NSMutableString stringWithCapacity:raw.length];
    NSMutableArray<K93InlineSpan *> *spans = [NSMutableArray array];

    NSUInteger len = raw.length;
    NSUInteger i = 0;

    while (i < len) {
        unichar c = [raw characterAtIndex:i];

        /* Backslash escape */
        if (c == '\\' && i + 1 < len) {
            [buf appendFormat:@"%C", [raw characterAtIndex:i + 1]];
            i += 2;
            continue;
        }

        /* Inline code: `code` */
        if (c == '`') {
            NSRange close = [raw rangeOfString:@"`" options:0 range:NSMakeRange(i + 1, len - (i + 1))];
            if (close.location != NSNotFound) {
                NSString *inner = [raw substringWithRange:NSMakeRange(i + 1, close.location - (i + 1))];
                NSUInteger start = buf.length;
                [buf appendString:inner];
                if (inner.length > 0) {
                    K93InlineSpan *sp = [[K93InlineSpan alloc] init];
                    sp.range = NSMakeRange(start, inner.length);
                    sp.style = K93InlineStyleCode;
                    [spans addObject:sp];
                }
                i = close.location + 1;
                continue;
            }
        }

        /* Bold: **text** or __text__ */
        if ((c == '*' || c == '_') && i + 1 < len && [raw characterAtIndex:i + 1] == c) {
            NSString *delim = (c == '*') ? @"**" : @"__";
            NSRange close = [raw rangeOfString:delim options:0 range:NSMakeRange(i + 2, len - (i + 2))];
            if (close.location != NSNotFound && close.location > i + 2) {
                NSString *inner = [raw substringWithRange:NSMakeRange(i + 2, close.location - (i + 2))];
                NSUInteger start = buf.length;
                [buf appendString:inner];
                K93InlineSpan *sp = [[K93InlineSpan alloc] init];
                sp.range = NSMakeRange(start, inner.length);
                sp.style = K93InlineStyleBold;
                [spans addObject:sp];
                i = close.location + 2;
                continue;
            }
        }

        /* Italic: *text* or _text_ */
        if ((c == '*' || c == '_') && i + 1 < len && [raw characterAtIndex:i + 1] != ' ') {
            NSString *delim = (c == '*') ? @"*" : @"_";
            NSRange close = [raw rangeOfString:delim options:0 range:NSMakeRange(i + 1, len - (i + 1))];
            if (close.location != NSNotFound && close.location > i + 1) {
                NSString *inner = [raw substringWithRange:NSMakeRange(i + 1, close.location - (i + 1))];
                NSUInteger start = buf.length;
                [buf appendString:inner];
                K93InlineSpan *sp = [[K93InlineSpan alloc] init];
                sp.range = NSMakeRange(start, inner.length);
                sp.style = K93InlineStyleItalic;
                [spans addObject:sp];
                i = close.location + 1;
                continue;
            }
        }

        /* Link: [label](url) */
        if (c == '[') {
            NSRange closeBracket = [raw rangeOfString:@"](" options:0 range:NSMakeRange(i + 1, len - (i + 1))];
            if (closeBracket.location != NSNotFound) {
                NSUInteger urlStart = closeBracket.location + 2;
                NSRange closeParen = [raw rangeOfString:@")" options:0 range:NSMakeRange(urlStart, len - urlStart)];
                if (closeParen.location != NSNotFound) {
                    NSString *label = [raw substringWithRange:NSMakeRange(i + 1, closeBracket.location - (i + 1))];
                    NSString *href = [raw substringWithRange:NSMakeRange(urlStart, closeParen.location - urlStart)];
                    NSUInteger start = buf.length;
                    [buf appendString:label];
                    if (label.length > 0) {
                        K93InlineSpan *sp = [[K93InlineSpan alloc] init];
                        sp.range = NSMakeRange(start, label.length);
                        sp.style = K93InlineStyleUnderline;
                        sp.linkHref = href;
                        [spans addObject:sp];
                    }
                    i = closeParen.location + 1;
                    continue;
                }
            }
        }

        [buf appendFormat:@"%C", c];
        i++;
    }

    *outText = buf;
    *outSpans = spans;
}

static BOOL K93IsHorizontalRuleLine(NSString *trimmed) {
    if (trimmed.length < 3) return NO;
    unichar marker = 0;
    NSUInteger count = 0;
    for (NSUInteger i = 0; i < trimmed.length; i++) {
        unichar c = [trimmed characterAtIndex:i];
        if (c == ' ' || c == '\t') continue;
        if (c == '-' || c == '*' || c == '_') {
            if (marker == 0) marker = c;
            if (c != marker) return NO;
            count++;
        } else {
            return NO;
        }
    }
    return (count >= 3);
}

+ (K93TextDocument *)parseMarkdownAtPath:(NSString *)filePath error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:filePath options:0 error:error];
    if (data == nil) return nil;
    NSString *text = [self decodeTextDataWithUTF8OrWin1250:data];
    NSString *fallbackTitle = [[filePath.lastPathComponent stringByDeletingPathExtension]
                               stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    K93TextDocument *doc = [self parseMarkdownString:text title:fallbackTitle];
    doc.filePath = filePath;
    return doc;
}

+ (K93TextDocument *)parseMarkdownString:(NSString *)markdown title:(NSString *)title {
    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.title = title.length > 0 ? title : @"Markdown Document";
    doc.author = @"";

    NSString *normalized = [[markdown stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                            stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray<NSString *> *lines = [normalized componentsSeparatedByString:@"\n"];

    NSMutableArray<K93TextBlock *> *blocks = [NSMutableArray array];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray array];

    BOOL inCodeFence = NO;
    NSMutableString *codeBuf = [NSMutableString string];
    NSMutableString *paraBuf = [NSMutableString string];
    NSMutableString *quoteBuf = [NSMutableString string];

    void (^flushParagraph)(void) = ^{
        if (paraBuf.length == 0) return;
        NSString *text = nil;
        NSArray<K93InlineSpan *> *spans = nil;
        K93ParseMarkdownInline(paraBuf, &text, &spans);
        K93TextBlock *blk = [[K93TextBlock alloc] init];
        blk.type = K93TextBlockParagraph;
        blk.text = text;
        blk.spans = spans;
        [blocks addObject:blk];
        [paraBuf setString:@""];
    };

    void (^flushQuote)(void) = ^{
        if (quoteBuf.length == 0) return;
        NSString *text = nil;
        NSArray<K93InlineSpan *> *spans = nil;
        K93ParseMarkdownInline(quoteBuf, &text, &spans);
        K93TextBlock *blk = [[K93TextBlock alloc] init];
        blk.type = K93TextBlockBlockquote;
        blk.text = text;
        blk.spans = spans;
        [blocks addObject:blk];
        [quoteBuf setString:@""];
    };

    BOOL foundH1Title = NO;

    for (NSString *rawLine in lines) {
        NSString *trimmed = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];

        /* Fenced code blocks ``` or ~~~ */
        if ([trimmed hasPrefix:@"```"] || [trimmed hasPrefix:@"~~~"]) {
            flushParagraph();
            flushQuote();
            if (!inCodeFence) {
                inCodeFence = YES;
                [codeBuf setString:@""];
            } else {
                inCodeFence = NO;
                K93TextBlock *blk = [[K93TextBlock alloc] init];
                blk.type = K93TextBlockCodeBlock;
                blk.text = [codeBuf copy];
                [blocks addObject:blk];
                [codeBuf setString:@""];
            }
            continue;
        }

        if (inCodeFence) {
            if (codeBuf.length > 0) [codeBuf appendString:@"\n"];
            [codeBuf appendString:rawLine];
            continue;
        }

        if (trimmed.length == 0) {
            flushParagraph();
            flushQuote();
            continue;
        }

        /* Headings # .. ###### */
        if ([trimmed hasPrefix:@"#"]) {
            NSUInteger hashes = 0;
            while (hashes < trimmed.length && hashes < 6 && [trimmed characterAtIndex:hashes] == '#') {
                hashes++;
            }
            if (hashes < trimmed.length && [trimmed characterAtIndex:hashes] == ' ') {
                flushParagraph();
                flushQuote();
                NSString *hraw = [[trimmed substringFromIndex:hashes + 1]
                                  stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                NSString *htext = nil;
                NSArray<K93InlineSpan *> *hspans = nil;
                K93ParseMarkdownInline(hraw, &htext, &hspans);

                K93TextBlock *blk = [[K93TextBlock alloc] init];
                blk.type = (K93TextBlockType)(K93TextBlockHeading1 + (NSInteger)(hashes - 1));
                blk.text = htext;
                blk.spans = hspans;
                [blocks addObject:blk];

                if (hashes == 1 && !foundH1Title && htext.length > 0) {
                    doc.title = htext;
                    foundH1Title = YES;
                }

                K93TOCItem *item = [[K93TOCItem alloc] init];
                item.title = htext;
                item.chapterIndex = 0;
                item.pageIndex = -1;
                item.level = (NSInteger)(hashes - 1);
                [toc addObject:item];
                continue;
            }
        }

        /* Horizontal rule */
        if (K93IsHorizontalRuleLine(trimmed)) {
            flushParagraph();
            flushQuote();
            K93TextBlock *blk = [[K93TextBlock alloc] init];
            blk.type = K93TextBlockHorizontalRule;
            blk.text = @"";
            [blocks addObject:blk];
            continue;
        }

        /* Blockquote */
        if ([trimmed hasPrefix:@">"]) {
            flushParagraph();
            NSString *q = [[trimmed substringFromIndex:1]
                           stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (quoteBuf.length > 0) [quoteBuf appendString:@" "];
            [quoteBuf appendString:q];
            continue;
        } else {
            flushQuote();
        }

        /* Unordered list item */
        if ((trimmed.length >= 2) &&
            ([trimmed hasPrefix:@"- "] || [trimmed hasPrefix:@"* "] || [trimmed hasPrefix:@"+ "])) {
            flushParagraph();
            NSString *itemRaw = [trimmed substringFromIndex:2];
            NSString *text = nil;
            NSArray<K93InlineSpan *> *spans = nil;
            K93ParseMarkdownInline(itemRaw, &text, &spans);
            K93TextBlock *blk = [[K93TextBlock alloc] init];
            blk.type = K93TextBlockListItem;
            blk.listOrdinal = 0;
            blk.text = text;
            blk.spans = spans;
            [blocks addObject:blk];
            continue;
        }

        /* Ordered list item (e.g. "1. Item") */
        NSUInteger digitEnd = 0;
        while (digitEnd < trimmed.length && isdigit([trimmed characterAtIndex:digitEnd])) {
            digitEnd++;
        }
        if (digitEnd > 0 && digitEnd + 1 < trimmed.length &&
            [trimmed characterAtIndex:digitEnd] == '.' &&
            [trimmed characterAtIndex:digitEnd + 1] == ' ') {
            flushParagraph();
            NSInteger ord = [[trimmed substringToIndex:digitEnd] integerValue];
            NSString *itemRaw = [trimmed substringFromIndex:digitEnd + 2];
            NSString *text = nil;
            NSArray<K93InlineSpan *> *spans = nil;
            K93ParseMarkdownInline(itemRaw, &text, &spans);
            K93TextBlock *blk = [[K93TextBlock alloc] init];
            blk.type = K93TextBlockListItem;
            blk.listOrdinal = MAX(1, ord);
            blk.text = text;
            blk.spans = spans;
            [blocks addObject:blk];
            continue;
        }

        /* Regular paragraph continuation */
        if (paraBuf.length > 0) [paraBuf appendString:@" "];
        [paraBuf appendString:trimmed];
    }

    if (inCodeFence && codeBuf.length > 0) {
        K93TextBlock *blk = [[K93TextBlock alloc] init];
        blk.type = K93TextBlockCodeBlock;
        blk.text = [codeBuf copy];
        [blocks addObject:blk];
    }
    flushParagraph();
    flushQuote();

    /* Partition into chapters on Heading1/Heading2 if multiple sections exist, or single chapter */
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray array];
    NSMutableArray<K93TextBlock *> *curBlocks = [NSMutableArray array];
    NSString *curTitle = doc.title;

    for (K93TextBlock *b in blocks) {
        if ((b.type == K93TextBlockHeading1 || b.type == K93TextBlockHeading2) && curBlocks.count > 0) {
            K93TextChapter *ch = [[K93TextChapter alloc] init];
            ch.index = (NSInteger)chapters.count;
            ch.title = curTitle;
            ch.blocks = [curBlocks copy];
            [chapters addObject:ch];
            [curBlocks removeAllObjects];
            curTitle = b.text.length > 0 ? b.text : doc.title;
        } else if ((b.type == K93TextBlockHeading1 || b.type == K93TextBlockHeading2) && curBlocks.count == 0) {
            if (b.text.length > 0) curTitle = b.text;
        }
        [curBlocks addObject:b];
    }

    if (curBlocks.count > 0 || chapters.count == 0) {
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)chapters.count;
        ch.title = curTitle;
        ch.blocks = [curBlocks copy];
        [chapters addObject:ch];
    }

    /* Update TOC chapter indices to match split chapters */
    NSMutableArray<K93TOCItem *> *mappedTOC = [NSMutableArray array];
    for (K93TextChapter *ch in chapters) {
        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = ch.title.length > 0 ? ch.title : [NSString stringWithFormat:@"Section %ld", (long)(ch.index + 1)];
        item.chapterIndex = ch.index;
        item.pageIndex = -1;
        item.level = 0;
        [mappedTOC addObject:item];
    }

    doc.chapters = chapters;
    doc.tableOfContents = mappedTOC.count > 0 ? mappedTOC : toc;
    return doc;
}

#pragma mark - Plain Text Parser

+ (K93TextDocument *)parsePlainTextAtPath:(NSString *)filePath error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:filePath options:0 error:error];
    if (data == nil) return nil;
    NSString *text = [self decodeTextDataWithUTF8OrWin1250:data];
    NSString *fallbackTitle = [[filePath.lastPathComponent stringByDeletingPathExtension]
                               stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    K93TextDocument *doc = [self parsePlainTextString:text title:fallbackTitle];
    doc.filePath = filePath;
    return doc;
}

+ (K93TextDocument *)parsePlainTextString:(NSString *)text title:(NSString *)title {
    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.title = title.length > 0 ? title : @"Text Document";
    doc.author = @"";

    NSString *normalized = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                            stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray<NSString *> *lines = [normalized componentsSeparatedByString:@"\n"];

    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray array];
    NSMutableArray<K93TextBlock *> *curBlocks = [NSMutableArray array];
    NSMutableString *para = [NSMutableString string];
    __block NSUInteger curChapterChars = 0;
    const NSUInteger kChapterChunkTarget = 32768;

    void (^flushPara)(void) = ^{
        if (para.length == 0) return;
        K93TextBlock *blk = [[K93TextBlock alloc] init];
        blk.type = K93TextBlockParagraph;
        blk.text = [para copy];
        [curBlocks addObject:blk];
        curChapterChars += para.length;
        [para setString:@""];
    };

    for (NSString *line in lines) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0) {
            flushPara();
            if (curChapterChars >= kChapterChunkTarget && curBlocks.count > 0) {
                K93TextChapter *ch = [[K93TextChapter alloc] init];
                ch.index = (NSInteger)chapters.count;
                ch.title = (chapters.count == 0) ? doc.title : [NSString stringWithFormat:@"Part %ld", (long)(chapters.count + 1)];
                ch.blocks = [curBlocks copy];
                [chapters addObject:ch];
                [curBlocks removeAllObjects];
                curChapterChars = 0;
            }
        } else {
            if (para.length > 0) [para appendString:@" "];
            [para appendString:trimmed];
        }
    }
    flushPara();

    if (curBlocks.count > 0 || chapters.count == 0) {
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)chapters.count;
        ch.title = (chapters.count == 0) ? doc.title : [NSString stringWithFormat:@"Part %ld", (long)(chapters.count + 1)];
        ch.blocks = [curBlocks copy];
        [chapters addObject:ch];
    }

    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray array];
    for (K93TextChapter *ch in chapters) {
        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = ch.title;
        item.chapterIndex = ch.index;
        item.pageIndex = -1;
        [toc addObject:item];
    }

    doc.chapters = chapters;
    doc.tableOfContents = toc;
    return doc;
}

#pragma mark - Fast Lazy Chunked Loaders (v0.3.0)

static NSArray<NSValue *> *K93SplitTextByteRanges(const uint8_t *buf, size_t len, size_t targetChunkBytes) {
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    size_t pos = 0;
    while (pos < len) {
        size_t rem = len - pos;
        if (rem <= targetChunkBytes) {
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(pos, rem)]];
            break;
        }
        size_t target = pos + targetChunkBytes;
        size_t searchEnd = MIN(len, target + 4096);
        size_t splitAt = target;
        /* Prefer double newline paragraph break */
        BOOL found = NO;
        for (size_t i = target; i + 1 < searchEnd; i++) {
            if (buf[i] == '\n' && (buf[i + 1] == '\n' || (buf[i + 1] == '\r' && i + 2 < searchEnd && buf[i + 2] == '\n'))) {
                splitAt = i + 1;
                found = YES;
                break;
            }
        }
        if (!found) {
            for (size_t i = target; i < searchEnd; i++) {
                if (buf[i] == '\n') {
                    splitAt = i + 1;
                    break;
                }
            }
        }
        while (splitAt < len && (buf[splitAt] & 0xC0u) == 0x80u) splitAt++;
        if (splitAt <= pos) splitAt = MIN(len, pos + targetChunkBytes);
        [ranges addObject:[NSValue valueWithRange:NSMakeRange(pos, splitAt - pos)]];
        pos = splitAt;
    }
    return ranges;
}

+ (K93TextDocument *)parseMarkdownAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:error];
    if (data == nil) return nil;
    if (data.length <= 65536U) {
        return [self parseMarkdownAtPath:filePath error:error];
    }

    NSString *fallbackTitle = [[filePath.lastPathComponent stringByDeletingPathExtension]
                               stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    NSArray<NSValue *> *ranges = K93SplitTextByteRanges((const uint8_t *)data.bytes, data.length, 32768U);
    if (ranges.count == 0) return [self parseMarkdownAtPath:filePath error:error];

    NSInteger clampedTarget = MAX(0, MIN(targetChapter, (NSInteger)ranges.count - 1));
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray arrayWithCapacity:ranges.count];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray arrayWithCapacity:ranges.count];
    NSString *docTitle = fallbackTitle.length > 0 ? fallbackTitle : @"Markdown";

    for (NSUInteger i = 0; i < ranges.count; i++) {
        NSRange r = ranges[i].rangeValue;
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)i;
        ch.title = (i == 0) ? docTitle : [NSString stringWithFormat:@"Part %lu", (unsigned long)(i + 1)];
        ch.estimatedCharCount = MAX((NSUInteger)128, r.length);
        if ((NSInteger)i == clampedTarget) {
            @autoreleasepool {
                NSString *sliceText = [self decodeTextDataWithUTF8OrWin1250:[data subdataWithRange:r]];
                K93TextDocument *subDoc = [self parseMarkdownString:sliceText title:ch.title];
                NSMutableArray<K93TextBlock *> *merged = [NSMutableArray array];
                for (K93TextChapter *sc in subDoc.chapters) {
                    if (sc.blocks.count > 0) [merged addObjectsFromArray:sc.blocks];
                }
                if (i == 0 && subDoc.title.length > 0) {
                    docTitle = subDoc.title;
                    ch.title = subDoc.title;
                }
                ch.blocks = merged;
                ch.isLoaded = YES;
            }
        } else {
            ch.blocks = @[];
            ch.isLoaded = NO;
        }
        [chapters addObject:ch];

        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = ch.title;
        item.chapterIndex = ch.index;
        item.pageIndex = -1;
        [toc addObject:item];
    }

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = docTitle;
    doc.author = @"";
    doc.chapters = chapters;
    doc.tableOfContents = toc;

    NSArray<NSValue *> *rangesCopy = [ranges copy];
    doc.chapterLoader = ^NSArray<K93TextBlock *> *(NSInteger chIdx) {
        if (chIdx < 0 || (NSUInteger)chIdx >= rangesCopy.count) return @[];
        @autoreleasepool {
            NSRange r = rangesCopy[(NSUInteger)chIdx].rangeValue;
            if (r.location >= data.length) return @[];
            NSUInteger clen = MIN(r.length, data.length - r.location);
            NSString *sliceText = [K93MarkupParser decodeTextDataWithUTF8OrWin1250:[data subdataWithRange:NSMakeRange(r.location, clen)]];
            K93TextDocument *subDoc = [K93MarkupParser parseMarkdownString:sliceText title:@""];
            NSMutableArray<K93TextBlock *> *merged = [NSMutableArray array];
            for (K93TextChapter *sc in subDoc.chapters) {
                if (sc.blocks.count > 0) [merged addObjectsFromArray:sc.blocks];
            }
            return merged;
        }
    };
    return doc;
}

+ (K93TextDocument *)parsePlainTextAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:error];
    if (data == nil) return nil;
    if (data.length <= 65536U) {
        return [self parsePlainTextAtPath:filePath error:error];
    }

    NSString *fallbackTitle = [[filePath.lastPathComponent stringByDeletingPathExtension]
                               stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    NSArray<NSValue *> *ranges = K93SplitTextByteRanges((const uint8_t *)data.bytes, data.length, 32768U);
    if (ranges.count == 0) return [self parsePlainTextAtPath:filePath error:error];

    NSInteger clampedTarget = MAX(0, MIN(targetChapter, (NSInteger)ranges.count - 1));
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray arrayWithCapacity:ranges.count];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray arrayWithCapacity:ranges.count];
    NSString *docTitle = fallbackTitle.length > 0 ? fallbackTitle : @"Text Document";

    for (NSUInteger i = 0; i < ranges.count; i++) {
        NSRange r = ranges[i].rangeValue;
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)i;
        ch.title = (i == 0) ? docTitle : [NSString stringWithFormat:@"Part %lu", (unsigned long)(i + 1)];
        ch.estimatedCharCount = MAX((NSUInteger)128, r.length);
        if ((NSInteger)i == clampedTarget) {
            @autoreleasepool {
                NSString *sliceText = [self decodeTextDataWithUTF8OrWin1250:[data subdataWithRange:r]];
                K93TextDocument *subDoc = [self parsePlainTextString:sliceText title:ch.title];
                NSMutableArray<K93TextBlock *> *merged = [NSMutableArray array];
                for (K93TextChapter *sc in subDoc.chapters) {
                    if (sc.blocks.count > 0) [merged addObjectsFromArray:sc.blocks];
                }
                ch.blocks = merged;
                ch.isLoaded = YES;
            }
        } else {
            ch.blocks = @[];
            ch.isLoaded = NO;
        }
        [chapters addObject:ch];

        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = ch.title;
        item.chapterIndex = ch.index;
        item.pageIndex = -1;
        [toc addObject:item];
    }

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = docTitle;
    doc.author = @"";
    doc.chapters = chapters;
    doc.tableOfContents = toc;

    NSArray<NSValue *> *rangesCopy = [ranges copy];
    doc.chapterLoader = ^NSArray<K93TextBlock *> *(NSInteger chIdx) {
        if (chIdx < 0 || (NSUInteger)chIdx >= rangesCopy.count) return @[];
        @autoreleasepool {
            NSRange r = rangesCopy[(NSUInteger)chIdx].rangeValue;
            if (r.location >= data.length) return @[];
            NSUInteger clen = MIN(r.length, data.length - r.location);
            NSString *sliceText = [K93MarkupParser decodeTextDataWithUTF8OrWin1250:[data subdataWithRange:NSMakeRange(r.location, clen)]];
            K93TextDocument *subDoc = [K93MarkupParser parsePlainTextString:sliceText title:@""];
            NSMutableArray<K93TextBlock *> *merged = [NSMutableArray array];
            for (K93TextChapter *sc in subDoc.chapters) {
                if (sc.blocks.count > 0) [merged addObjectsFromArray:sc.blocks];
            }
            return merged;
        }
    };
    return doc;
}

@end

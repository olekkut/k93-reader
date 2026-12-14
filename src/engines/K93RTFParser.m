#import "K93RTFParser.h"
#import "K93RTFCore.h"

static const NSUInteger kK93RTFVirtualChapterTargetChars = 32768;
static const NSUInteger kK93RTFMinHeadingSplitChars     = 4096;

@interface K93RTFBuilderState : NSObject
@property (nonatomic, strong) NSMutableArray<K93TextChapter *> *chapters;
@property (nonatomic, strong) NSMutableArray<K93TextBlock *>   *currentBlocks;
@property (nonatomic, strong) NSMutableArray<K93TOCItem *>     *toc;
@property (nonatomic, copy)   NSString                         *currentChapterTitle;
@property (nonatomic, copy)   NSString                         *documentFallbackTitle;
@property (nonatomic, assign) NSUInteger                        currentChapterChars;
@property (nonatomic, assign) NSUInteger                        paragraphCounter;
@end

@implementation K93RTFBuilderState
@end

static void K93RTFFinalizeChapter(K93RTFBuilderState *state) {
    if (state.currentBlocks.count == 0) return;

    NSInteger chIdx = (NSInteger)state.chapters.count;
    NSString *chTitle = state.currentChapterTitle;
    if (chTitle.length == 0) {
        chTitle = (chIdx == 0 && state.documentFallbackTitle.length > 0)
            ? state.documentFallbackTitle
            : [NSString stringWithFormat:@"Part %ld", (long)(chIdx + 1)];
    }

    K93TextChapter *ch = [[K93TextChapter alloc] init];
    ch.index = chIdx;
    ch.title = chTitle;
    ch.href = [NSString stringWithFormat:@"rtf-chapter-%ld", (long)chIdx];
    ch.blocks = [state.currentBlocks copy];
    [state.chapters addObject:ch];

    K93TOCItem *item = [[K93TOCItem alloc] init];
    item.title = chTitle;
    item.href = ch.href;
    item.chapterIndex = chIdx;
    item.pageIndex = -1;
    item.level = 0;
    [state.toc addObject:item];

    [state.currentBlocks removeAllObjects];
    state.currentChapterChars = 0;
    state.currentChapterTitle = nil;
}

static void K93RTFOnParagraph(const k93_rtf_paragraph_t *para, void *userData) {
    if (!para || para->utf8_len == 0 || !userData) return;
    K93RTFBuilderState *state = (__bridge K93RTFBuilderState *)userData;

    @autoreleasepool {
        NSString *text = [[NSString alloc] initWithBytes:para->utf8_text
                                                  length:para->utf8_len
                                                encoding:NSUTF8StringEncoding];
        if (text.length == 0) return;

        K93TextBlockType btype = K93TextBlockParagraph;
        if (para->heading_level == 1) {
            btype = K93TextBlockHeading1;
        } else if (para->heading_level == 2) {
            btype = K93TextBlockHeading2;
        } else if (para->heading_level == 3) {
            btype = K93TextBlockHeading3;
        }

        /* Start a new virtual chapter on major headings (once current chapter has content)
         * or whenever accumulated chapter text reaches ~32 KB on a paragraph boundary. */
        BOOL isMajorHeading = (btype == K93TextBlockHeading1 || btype == K93TextBlockHeading2);
        if (state.currentBlocks.count > 0) {
            if ((isMajorHeading && state.currentChapterChars >= kK93RTFMinHeadingSplitChars) ||
                state.currentChapterChars >= kK93RTFVirtualChapterTargetChars) {
                K93RTFFinalizeChapter(state);
            }
        }

        if (isMajorHeading && state.currentBlocks.count == 0 && text.length <= 120) {
            state.currentChapterTitle = text;
        }

        K93TextBlock *block = [[K93TextBlock alloc] init];
        block.type = btype;
        block.text = text;

        if (para->span_count > 0 && btype == K93TextBlockParagraph) {
            NSUInteger textLen = text.length;
            NSMutableArray<K93InlineSpan *> *spans = [NSMutableArray arrayWithCapacity:para->span_count];
            for (size_t i = 0; i < para->span_count; i++) {
                NSUInteger loc = (NSUInteger)para->spans[i].utf16_location;
                NSUInteger len = (NSUInteger)para->spans[i].utf16_length;
                if (loc >= textLen || len == 0) continue;
                if (loc + len > textLen) {
                    len = textLen - loc;
                }
                if (len == 0) continue;
                K93InlineSpan *sp = [[K93InlineSpan alloc] init];
                sp.range = NSMakeRange(loc, len);
                sp.style = (K93InlineStyleMask)para->spans[i].style_mask;
                [spans addObject:sp];
            }
            if (spans.count > 0) {
                block.spans = spans;
            }
        }

        [state.currentBlocks addObject:block];
        state.currentChapterChars += text.length;
        state.paragraphCounter++;
    }
}

@implementation K93RTFParser

+ (NSString *)fallbackTitleForPath:(NSString *)filePath {
    return [[filePath.lastPathComponent stringByDeletingPathExtension]
            stringByReplacingOccurrencesOfString:@"_" withString:@" "];
}

+ (K93TextDocument *)parseRTFAtPath:(NSString *)filePath error:(NSError **)error {
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93RTFParser"
                                         code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty RTF file path" }];
        }
        return nil;
    }

    NSString *fallbackTitle = [self fallbackTitleForPath:filePath];

    K93RTFBuilderState *state = [[K93RTFBuilderState alloc] init];
    state.chapters = [NSMutableArray array];
    state.currentBlocks = [NSMutableArray array];
    state.toc = [NSMutableArray array];
    state.documentFallbackTitle = fallbackTitle;

    k93_rtf_metadata_t meta;
    memset(&meta, 0, sizeof(meta));

    int rc = k93_rtf_parse_file(filePath.fileSystemRepresentation,
                                K93RTFOnParagraph,
                                (__bridge void *)state,
                                0,
                                &meta);
    if (rc != 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93RTFParser"
                                         code:2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Invalid or unreadable RTF document" }];
        }
        return nil;
    }

    K93RTFFinalizeChapter(state);

    if (state.chapters.count == 0) {
        K93TextChapter *emptyCh = [[K93TextChapter alloc] init];
        emptyCh.index = 0;
        emptyCh.title = fallbackTitle.length > 0 ? fallbackTitle : @"RTF Document";
        emptyCh.blocks = @[];
        [state.chapters addObject:emptyCh];
    }

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;

    NSString *metaTitle = (meta.title[0] != '\0')
        ? [NSString stringWithUTF8String:meta.title]
        : nil;
    NSString *metaAuthor = (meta.author[0] != '\0')
        ? [NSString stringWithUTF8String:meta.author]
        : nil;

    doc.title = (metaTitle.length > 0) ? metaTitle : (fallbackTitle.length > 0 ? fallbackTitle : @"RTF Document");
    doc.author = metaAuthor ?: @"";
    doc.language = (meta.codepage == 1251 || meta.codepage == 20866) ? @"ru"
                 : (meta.codepage == 1250 ? @"pl" : @"");

    /* Update first chapter/TOC title if it fell back to filename and \info had a richer title */
    if (metaTitle.length > 0 && state.chapters.count > 0 &&
        [state.chapters[0].title isEqualToString:fallbackTitle]) {
        state.chapters[0].title = metaTitle;
        if (state.toc.count > 0) {
            state.toc[0].title = metaTitle;
        }
    }

    doc.chapters = state.chapters;
    doc.tableOfContents = state.toc;
    return doc;
}

+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData {
    if (outCoverData) {
        *outCoverData = nil;
    }
    if (filePath.length == 0) {
        return @{};
    }

    k93_rtf_metadata_t meta;
    memset(&meta, 0, sizeof(meta));

    if (k93_rtf_parse_file(filePath.fileSystemRepresentation, NULL, NULL, 1, &meta) != 0) {
        return @{};
    }

    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    if (meta.title[0] != '\0') {
        NSString *t = [NSString stringWithUTF8String:meta.title];
        if (t.length > 0) dict[@"title"] = t;
    }
    if (meta.author[0] != '\0') {
        NSString *a = [NSString stringWithUTF8String:meta.author];
        if (a.length > 0) dict[@"author"] = a;
    }
    if (meta.codepage == 1251 || meta.codepage == 20866) {
        dict[@"language"] = @"ru";
    } else if (meta.codepage == 1250) {
        dict[@"language"] = @"pl";
    }
    return dict;
}

@end

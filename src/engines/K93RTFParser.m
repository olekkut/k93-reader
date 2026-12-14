#import "K93RTFParser.h"
#import "K93RTFCore.h"

static const NSUInteger kK93RTFVirtualChapterTargetChars = 16384;
static const NSUInteger kK93RTFMinHeadingSplitChars     = 4096;

@interface K93RTFBuilderState : NSObject
@property (nonatomic, strong) NSMutableArray<K93TextChapter *> *chapters;
@property (nonatomic, strong) NSMutableArray<K93TextBlock *>   *currentBlocks;
@property (nonatomic, strong) NSMutableArray<K93TOCItem *>     *toc;
@property (nonatomic, copy)   NSString                         *currentChapterTitle;
@property (nonatomic, copy)   NSString                         *documentFallbackTitle;
@property (nonatomic, assign) NSUInteger                        currentChapterChars;
@property (nonatomic, assign) NSUInteger                        currentChapterParaCount;
@property (nonatomic, assign) NSUInteger                        paragraphCounter;
/* Selective / early-stop controls:
 * targetChapter >= 0: only materialize blocks for targetChapter (earlier chapters become lightweight stubs)
 * stopAfterTarget = YES: stop streaming as soon as targetChapter is finalized
 */
@property (nonatomic, assign) NSInteger                         targetChapter;
@property (nonatomic, assign) BOOL                              stopAfterTarget;
@property (nonatomic, assign) BOOL                              stoppedEarly;
@property (nonatomic, copy)   BOOL                            (^externalCancel)(void);
@property (nonatomic, strong) K93TextChapter                   *preloadedTargetChapter;
@end

@implementation K93RTFBuilderState
@end

static BOOL K93RTFShouldMaterializeCurrentChapter(K93RTFBuilderState *state) {
    if (state.targetChapter < 0) return YES;
    return ((NSInteger)state.chapters.count == state.targetChapter);
}

static void K93RTFFinalizeChapter(K93RTFBuilderState *state) {
    if (state.currentChapterParaCount == 0 && state.currentBlocks.count == 0) return;

    NSInteger chIdx = (NSInteger)state.chapters.count;
    NSString *chTitle = state.currentChapterTitle;
    if (chTitle.length == 0) {
        chTitle = (chIdx == 0 && state.documentFallbackTitle.length > 0)
            ? state.documentFallbackTitle
            : [NSString stringWithFormat:@"Part %ld", (long)(chIdx + 1)];
    }

    K93TextChapter *ch = nil;
    if (state.preloadedTargetChapter != nil && state.preloadedTargetChapter.index == chIdx) {
        ch = state.preloadedTargetChapter;
    } else {
        ch = [[K93TextChapter alloc] init];
        ch.index = chIdx;
        ch.title = chTitle;
        ch.href = [NSString stringWithFormat:@"rtf-chapter-%ld", (long)chIdx];
        ch.estimatedCharCount = state.currentChapterChars;
        if (K93RTFShouldMaterializeCurrentChapter(state)) {
            ch.blocks = [state.currentBlocks copy];
            ch.isLoaded = YES;
        } else {
            ch.blocks = @[];
            ch.isLoaded = NO;
        }
    }
    [state.chapters addObject:ch];

    K93TOCItem *item = [[K93TOCItem alloc] init];
    item.title = ch.title;
    item.href = ch.href;
    item.chapterIndex = chIdx;
    item.pageIndex = -1;
    item.level = 0;
    [state.toc addObject:item];

    [state.currentBlocks removeAllObjects];
    state.currentChapterChars = 0;
    state.currentChapterParaCount = 0;
    state.currentChapterTitle = nil;

    if (state.stopAfterTarget && state.targetChapter >= 0 && chIdx >= state.targetChapter) {
        state.stoppedEarly = YES;
    }
}

static int K93RTFShouldStop(void *userData) {
    if (!userData) return 0;
    K93RTFBuilderState *state = (__bridge K93RTFBuilderState *)userData;
    if (state.stoppedEarly) return 1;
    if (state.externalCancel && state.externalCancel()) {
        state.stoppedEarly = YES;
        return 1;
    }
    return 0;
}

static void K93RTFOnParagraph(const k93_rtf_paragraph_t *para, void *userData) {
    if (!para || para->utf8_len == 0 || !userData) return;
    K93RTFBuilderState *state = (__bridge K93RTFBuilderState *)userData;
    if (state.stoppedEarly) return;

    NSUInteger utf16Len = (NSUInteger)para->utf16_len;
    if (utf16Len == 0) return;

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
    if (state.currentChapterParaCount > 0) {
        if ((isMajorHeading && state.currentChapterChars >= kK93RTFMinHeadingSplitChars) ||
            state.currentChapterChars >= kK93RTFVirtualChapterTargetChars) {
            K93RTFFinalizeChapter(state);
            if (state.stoppedEarly) return;
        }
    }

    BOOL materialize = K93RTFShouldMaterializeCurrentChapter(state);
    BOOL reusePreloaded = (state.preloadedTargetChapter != nil &&
                           state.preloadedTargetChapter.index == (NSInteger)state.chapters.count);

    if (!materialize || reusePreloaded) {
        /* Fast skip path: zero NSString/K93TextBlock allocations except short chapter headings for TOC */
        if (isMajorHeading && state.currentChapterParaCount == 0 && utf16Len <= 120) {
            @autoreleasepool {
                NSString *hTitle = [[NSString alloc] initWithBytes:para->utf8_text
                                                            length:para->utf8_len
                                                          encoding:NSUTF8StringEncoding];
                if (hTitle.length > 0 && hTitle.length <= 120) {
                    state.currentChapterTitle = hTitle;
                }
            }
        }
        state.currentChapterChars += utf16Len;
        state.currentChapterParaCount++;
        state.paragraphCounter++;
        return;
    }

    @autoreleasepool {
        NSString *text = [[NSString alloc] initWithBytes:para->utf8_text
                                                  length:para->utf8_len
                                                encoding:NSUTF8StringEncoding];
        if (text.length == 0) return;

        if (isMajorHeading && state.currentChapterParaCount == 0 && text.length <= 120) {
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
        state.currentChapterParaCount++;
        state.paragraphCounter++;
    }
}

@implementation K93RTFParser

+ (NSString *)fallbackTitleForPath:(NSString *)filePath {
    return [[filePath.lastPathComponent stringByDeletingPathExtension]
            stringByReplacingOccurrencesOfString:@"_" withString:@" "];
}

+ (K93TextDocument *)parseRTFAtPath:(NSString *)filePath error:(NSError **)error {
    return [self parseRTFInternalAtPath:filePath targetChapter:-1 stopAfterTarget:NO error:error];
}

+ (K93TextDocument *)parseRTFAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error {
    NSInteger clampedTarget = MAX(0, targetChapter);
    return [self parseRTFInternalAtPath:filePath targetChapter:clampedTarget stopAfterTarget:YES error:error];
}

+ (K93TextDocument *)parseRTFInternalAtPath:(NSString *)filePath
                              targetChapter:(NSInteger)targetChapter
                            stopAfterTarget:(BOOL)stopAfterTarget
                                      error:(NSError **)error {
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
    state.targetChapter = targetChapter;
    state.stopAfterTarget = stopAfterTarget;

    k93_rtf_metadata_t meta;
    memset(&meta, 0, sizeof(meta));

    int rc = k93_rtf_parse_file_ex(filePath.fileSystemRepresentation,
                                   K93RTFOnParagraph,
                                   (__bridge void *)state,
                                   0,
                                   stopAfterTarget ? K93RTFShouldStop : NULL,
                                   &meta);
    if (rc != 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93RTFParser"
                                         code:2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Invalid or unreadable RTF document" }];
        }
        return nil;
    }

    if (!state.stoppedEarly) {
        K93RTFFinalizeChapter(state);
    }

    /* If targetChapter was beyond EOF, fall back to materializing last chapter */
    if (stopAfterTarget && targetChapter > 0 && (NSInteger)state.chapters.count <= targetChapter && state.chapters.count > 0) {
        NSInteger lastIdx = (NSInteger)state.chapters.count - 1;
        K93RTFBuilderState *retry = [[K93RTFBuilderState alloc] init];
        retry.chapters = [NSMutableArray array];
        retry.currentBlocks = [NSMutableArray array];
        retry.toc = [NSMutableArray array];
        retry.documentFallbackTitle = fallbackTitle;
        retry.targetChapter = lastIdx;
        retry.stopAfterTarget = YES;
        if (k93_rtf_parse_file_ex(filePath.fileSystemRepresentation,
                                  K93RTFOnParagraph,
                                  (__bridge void *)retry,
                                  0,
                                  K93RTFShouldStop,
                                  &meta) == 0) {
            if (!retry.stoppedEarly) {
                K93RTFFinalizeChapter(retry);
            }
            if (retry.chapters.count > 0) {
                state = retry;
            }
        }
    }

    if (state.chapters.count == 0) {
        K93TextChapter *emptyCh = [[K93TextChapter alloc] init];
        emptyCh.index = 0;
        emptyCh.title = fallbackTitle.length > 0 ? fallbackTitle : @"RTF Document";
        emptyCh.blocks = @[];
        emptyCh.isLoaded = YES;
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
    doc.isPartialDocument = state.stoppedEarly;

    if (stopAfterTarget) {
        NSString *pathCopy = [filePath copy];
        NSString *fallbackCopy = [fallbackTitle copy];
        NSString *metaTitleCopy = [metaTitle copy];
        K93TextChapter *preloaded = (targetChapter >= 0 && (NSUInteger)targetChapter < state.chapters.count)
            ? state.chapters[(NSUInteger)targetChapter]
            : nil;

        /* On-demand single-chapter loader if user jumps to an unloaded chapter before background completes */
        doc.chapterLoader = ^NSArray<K93TextBlock *> *(NSInteger chIdx) {
            K93RTFBuilderState *st = [[K93RTFBuilderState alloc] init];
            st.chapters = [NSMutableArray array];
            st.currentBlocks = [NSMutableArray array];
            st.toc = [NSMutableArray array];
            st.documentFallbackTitle = fallbackCopy;
            st.targetChapter = chIdx;
            st.stopAfterTarget = YES;
            k93_rtf_metadata_t m;
            memset(&m, 0, sizeof(m));
            if (k93_rtf_parse_file_ex(pathCopy.fileSystemRepresentation,
                                      K93RTFOnParagraph,
                                      (__bridge void *)st,
                                      0,
                                      K93RTFShouldStop,
                                      &m) == 0) {
                if (!st.stoppedEarly) {
                    K93RTFFinalizeChapter(st);
                }
                if (chIdx >= 0 && (NSUInteger)chIdx < st.chapters.count) {
                    return st.chapters[(NSUInteger)chIdx].blocks ?: @[];
                }
            }
            return @[];
        };

        if (state.stoppedEarly) {
            doc.backgroundCompleteLoader = ^(BOOL (^shouldCancel)(void), K93DocumentCompletionProgressBlock progress) {
                @autoreleasepool {
                    K93RTFBuilderState *full = [[K93RTFBuilderState alloc] init];
                    full.chapters = [NSMutableArray array];
                    full.currentBlocks = [NSMutableArray array];
                    full.toc = [NSMutableArray array];
                    full.documentFallbackTitle = fallbackCopy;
                    full.targetChapter = -1; /* Materialize all chapters (reusing preloaded target) */
                    full.stopAfterTarget = NO;
                    full.externalCancel = shouldCancel;
                    full.preloadedTargetChapter = preloaded;

                    k93_rtf_metadata_t fullMeta;
                    memset(&fullMeta, 0, sizeof(fullMeta));
                    int fullRc = k93_rtf_parse_file_ex(pathCopy.fileSystemRepresentation,
                                                       K93RTFOnParagraph,
                                                       (__bridge void *)full,
                                                       0,
                                                       K93RTFShouldStop,
                                                       &fullMeta);
                    if (shouldCancel && shouldCancel()) return;
                    if (fullRc != 0) return;

                    K93RTFFinalizeChapter(full);
                    if (metaTitleCopy.length > 0 && full.chapters.count > 0 &&
                        [full.chapters[0].title isEqualToString:fallbackCopy]) {
                        full.chapters[0].title = metaTitleCopy;
                        if (full.toc.count > 0) {
                            full.toc[0].title = metaTitleCopy;
                        }
                    }
                    if (progress) {
                        progress([full.chapters copy], [full.toc copy], YES);
                    }
                }
            };
        }
    }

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

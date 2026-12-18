#import "K93HTMLParser.h"
#import "K93TextEncoding.h"
#import "K93XMLHelpers.h"

#import <ctype.h>
#import <stdlib.h>
#import <string.h>

static const NSUInteger K93HTMLVirtualChapterTargetChars = 32768;
static const NSUInteger K93HTMLHeadingSplitMinChars      = 8192;
static const NSUInteger K93HTMLMetadataReadLimit         = 65536;

#pragma mark - Low-Level HTML Scanner Helpers

static NSString *K93HTMLDecodeEntities(const char *ptr, size_t len) {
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

static NSString *K93HTMLAttrFromTag(const char *tag, size_t tagLen, const char *attr) {
    char *val = k93_xml_find_attr_alloc(tag, tagLen, attr);
    if (val == NULL) return nil;
    NSString *s = [NSString stringWithUTF8String:val];
    free(val);
    return s;
}

static void K93HTMLExtractTagName(const char *tag,
                                  size_t tagLen,
                                  char *outName,
                                  size_t outCap,
                                  BOOL *outClosing,
                                  BOOL *outSelfClosing) {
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

    size_t tail = tagLen;
    while (tail > 0 && isspace((unsigned char)tag[tail - 1])) tail--;
    if (tail > 0 && tag[tail - 1] == '/') {
        *outSelfClosing = YES;
    }

    /* Strip namespace prefix if present (e.g. mbp:pagebreak -> pagebreak) */
    size_t colon = start;
    for (size_t k = start; k < end; k++) {
        if (tag[k] == ':') colon = k + 1;
    }

    size_t nameLen = end - colon;
    if (nameLen >= outCap) nameLen = outCap - 1;
    for (size_t k = 0; k < nameLen; k++) {
        outName[k] = (char)tolower((unsigned char)tag[colon + k]);
    }
    outName[nameLen] = '\0';
}

/* Case-insensitive search for closing tag like </script or </style */
static size_t K93HTMLFindClosingRawTag(const char *buf, size_t len, size_t from, const char *rawTagName) {
    size_t nlen = strlen(rawTagName);
    size_t i = from;
    while (i + 2 + nlen <= len) {
        if (buf[i] == '<' && buf[i + 1] == '/') {
            size_t k = 0;
            while (k < nlen && tolower((unsigned char)buf[i + 2 + k]) == rawTagName[k]) {
                k++;
            }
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

typedef void (^K93HTMLTagCallback)(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing);
typedef void (^K93HTMLTextCallback)(const char *text, size_t len);

static void K93ScanHTML(const char *buf, size_t len, K93HTMLTagCallback onTag, K93HTMLTextCallback onText) {
    size_t i = 0;
    while (i < len) {
        if (buf[i] == '<') {
            /* HTML comment <!-- ... --> */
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
            /* Processing instruction <? ... ?> or declaration <!DOCTYPE ...> */
            if (i + 1 < len && (buf[i + 1] == '?' || buf[i + 1] == '!')) {
                size_t j = i + 2;
                while (j < len && buf[j] != '>') j++;
                i = (j < len) ? (j + 1) : len;
                continue;
            }
            /* Stray '<' not starting a tag (e.g. "x < 5" in sloppy HTML) */
            if (i + 1 < len && !isalpha((unsigned char)buf[i + 1]) && buf[i + 1] != '/') {
                if (onText) onText(buf + i, 1);
                i++;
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
                K93HTMLExtractTagName(buf + start, j - start, tagName, sizeof(tagName), &isClosing, &isSelfClosing);
                if (onTag && tagName[0] != '\0') {
                    onTag(tagName, buf + start, j - start, isClosing, isSelfClosing);
                }
                i = j + 1;

                /* Raw text elements: skip directly to matching closing tag */
                if (!isClosing && !isSelfClosing &&
                    (strcmp(tagName, "script") == 0 ||
                     strcmp(tagName, "style") == 0 ||
                     strcmp(tagName, "noscript") == 0 ||
                     strcmp(tagName, "template") == 0)) {
                    i = K93HTMLFindClosingRawTag(buf, len, i, tagName);
                }
            } else {
                /* Unclosed '<' at EOF: emit as text */
                if (onText && len > i) onText(buf + i, len - i);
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

/* Fast whitespace collapse into NSMutableString using a stack buffer (no per-char appendFormat). */
static void K93AppendCollapsedWhitespace(NSMutableString *dst, NSString *src, BOOL *lastWasSpace) {
    NSUInteger len = src.length;
    if (len == 0) return;

    unichar outBuf[512];
    NSUInteger outIdx = 0;
    BOOL wasSpace = *lastWasSpace;

    for (NSUInteger k = 0; k < len; k++) {
        unichar ch = [src characterAtIndex:k];
        if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == 0x000C) {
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

static NSString *K93ResolveHTMLImageHref(const char *rawTag, size_t rawLen, NSString *baseHref) {
    /* Check MOBI recindex attribute first (1-based index into PDB image records) */
    NSString *recIndex = K93HTMLAttrFromTag(rawTag, rawLen, "recindex");
    if (recIndex.length > 0) {
        NSInteger idx = [recIndex integerValue];
        if (idx > 0) {
            return [NSString stringWithFormat:@"mobi-rec:%ld", (long)idx];
        }
    }

    NSString *src = K93HTMLAttrFromTag(rawTag, rawLen, "src");
    if (src.length == 0) src = K93HTMLAttrFromTag(rawTag, rawLen, "xlink:href");
    if (src.length == 0) src = K93HTMLAttrFromTag(rawTag, rawLen, "href");
    if (src.length == 0) return nil;

    NSString *trimmed = [src stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return nil;

    /* Kindle/MOBI embedded image reference: kindle:embed:0002 */
    NSString *lower = trimmed.lowercaseString;
    if ([lower hasPrefix:@"kindle:embed:"]) {
        NSString *tail = [trimmed substringFromIndex:13];
        NSRange q = [tail rangeOfString:@"?"];
        if (q.location != NSNotFound) tail = [tail substringToIndex:q.location];
        unsigned long val = strtoul(tail.UTF8String, NULL, 10);
        if (val > 0) {
            return [NSString stringWithFormat:@"mobi-rec:%lu", val];
        }
    }

    /* Skip external web URLs and data URIs when resolving local paths */
    if ([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"] || [lower hasPrefix:@"data:"]) {
        return trimmed;
    }

    if (baseHref.length > 0) {
        char *resolved = k93_resolve_zip_path(baseHref.UTF8String, trimmed.UTF8String);
        if (resolved != NULL) {
            NSString *res = [NSString stringWithUTF8String:resolved] ?: trimmed;
            free(resolved);
            return res;
        }
    }

    return trimmed;
}

/* Extract declared charset from HTML <meta> tags (handles multiline & any attribute order). */
static NSString *K93ExtractHTMLDeclaredCharset(NSData *data) {
    if (data.length == 0) return nil;
    size_t scanLen = MIN(data.length, (size_t)8192);
    const char *bytes = (const char *)data.bytes;

    __block NSString *foundCharset = nil;
    K93ScanHTML(bytes, scanLen,
                ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        (void)isSelfClosing;
        if (foundCharset != nil || isClosing) return;
        if (strcmp(tagName, "meta") != 0) return;

        NSString *cs = K93HTMLAttrFromTag(rawTag, rawLen, "charset");
        if (cs.length > 0) {
            foundCharset = [cs stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            return;
        }

        NSString *content = K93HTMLAttrFromTag(rawTag, rawLen, "content");
        if (content.length > 0) {
            NSString *lower = content.lowercaseString;
            NSRange r = [lower rangeOfString:@"charset="];
            if (r.location != NSNotFound) {
                NSString *sub = [content substringFromIndex:NSMaxRange(r)];
                sub = [sub stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                NSCharacterSet *stops = [NSCharacterSet characterSetWithCharactersInString:@";'\" \t\r\n"];
                NSRange stopRange = [sub rangeOfCharacterFromSet:stops];
                if (stopRange.location != NSNotFound) {
                    sub = [sub substringToIndex:stopRange.location];
                }
                if (sub.length > 0) {
                    foundCharset = sub;
                }
            }
        }
    }, nil);

    return foundCharset;
}

#pragma mark - Core HTML -> Blocks + Metadata Parser

static NSArray<K93TextBlock *> *K93ParseHTMLToBlocks(NSString *html,
                                                     NSString *baseHref,
                                                     NSString **outTitle,
                                                     NSString **outAuthor,
                                                     NSString **outLanguage) {
    if (outTitle) *outTitle = nil;
    if (outAuthor) *outAuthor = nil;
    if (outLanguage) *outLanguage = nil;
    if (html.length == 0) return @[];

    NSData *utf8Data = [html dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8Data.length == 0) return @[];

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
    __block NSString *metaAuthor = nil;
    __block NSString *metaLang = nil;
    __block NSString *firstHeading = nil;

    /* List stack: 0 = ul, >=1 = ol next ordinal */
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

            if (firstHeading == nil &&
                curType >= K93TextBlockHeading1 && curType <= K93TextBlockHeading3) {
                firstHeading = finalText;
            }
        }

        [curText setString:@""];
        [curSpans removeAllObjects];
        curType = (blockquoteDepth > 0) ? K93TextBlockBlockquote : K93TextBlockParagraph;
        curListOrdinal = 0;
        lastWasSpace = YES;
    };

    K93ScanHTML((const char *)utf8Data.bytes, utf8Data.length,
                ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tagName, "html") == 0) {
            if (!isClosing && metaLang.length == 0) {
                NSString *lang = K93HTMLAttrFromTag(rawTag, rawLen, "lang");
                if (lang.length == 0) lang = K93HTMLAttrFromTag(rawTag, rawLen, "xml:lang");
                if (lang.length > 0) metaLang = lang;
            }
            return;
        }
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
        if (strcmp(tagName, "meta") == 0 && !isClosing) {
            NSString *name = K93HTMLAttrFromTag(rawTag, rawLen, "name").lowercaseString;
            NSString *content = K93HTMLAttrFromTag(rawTag, rawLen, "content");
            if (content.length > 0) {
                NSString *trimmed = [content stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if ([name isEqualToString:@"author"] && metaAuthor.length == 0) {
                    metaAuthor = trimmed;
                } else if (([name isEqualToString:@"language"] || [name isEqualToString:@"dc.language"]) && metaLang.length == 0) {
                    metaLang = trimmed;
                }
            }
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

        /* Images */
        if (strcmp(tagName, "img") == 0 || strcmp(tagName, "image") == 0) {
            if (!isClosing) {
                NSString *href = K93ResolveHTMLImageHref(rawTag, rawLen, baseHref);
                NSString *alt = K93HTMLAttrFromTag(rawTag, rawLen, "alt") ?: @"";
                if (href.length > 0) {
                    flushCurrentBlock();
                    K93TextBlock *imgBlk = [[K93TextBlock alloc] init];
                    imgBlk.type = K93TextBlockImage;
                    imgBlk.imageHref = href;
                    imgBlk.imageAlt = alt;
                    [blocks addObject:imgBlk];
                }
            }
            return;
        }

        /* Headings h1..h6 */
        if (tagName[0] == 'h' && tagName[1] >= '1' && tagName[1] <= '6' && tagName[2] == '\0') {
            flushCurrentBlock();
            /* Reset any stray unclosed inline tags at heading boundaries */
            boldDepth = 0; italicDepth = 0; codeDepth = 0; underlineDepth = 0; activeLinkHref = nil;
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
            if (!isClosing && !isSelfClosing) {
                NSString *startAttr = K93HTMLAttrFromTag(rawTag, rawLen, "start");
                NSInteger startOrd = (startAttr.length > 0) ? MAX(1, startAttr.integerValue) : 1;
                [listStack addObject:@(startOrd)];
            } else if (isClosing && listStack.count > 0) {
                [listStack removeLastObject];
            }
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

        /* Table rows and cells */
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
                if (inTableRow && cellCountInRow > 0 && curText.length > 0 && !lastWasSpace) {
                    [curText appendString:@"  |  "];
                    lastWasSpace = YES;
                } else if (inTableRow && cellCountInRow > 0 && curText.length > 0) {
                    [curText appendString:@"|  "];
                    lastWasSpace = YES;
                }
                cellCountInRow++;
                if (strcmp(tagName, "th") == 0) boldDepth++;
            } else if (isClosing) {
                if (strcmp(tagName, "th") == 0 && boldDepth > 0) boldDepth--;
            }
            return;
        }

        /* Block-level containers */
        if (strcmp(tagName, "p") == 0 || strcmp(tagName, "div") == 0 ||
            strcmp(tagName, "section") == 0 || strcmp(tagName, "article") == 0 ||
            strcmp(tagName, "main") == 0 || strcmp(tagName, "aside") == 0 ||
            strcmp(tagName, "header") == 0 || strcmp(tagName, "footer") == 0 ||
            strcmp(tagName, "figure") == 0 || strcmp(tagName, "figcaption") == 0 ||
            strcmp(tagName, "address") == 0 || strcmp(tagName, "center") == 0 ||
            strcmp(tagName, "caption") == 0 || strcmp(tagName, "dt") == 0 ||
            strcmp(tagName, "dd") == 0 || strcmp(tagName, "table") == 0) {
            flushCurrentBlock();
            return;
        }

        /* Inline styles */
        if (strcmp(tagName, "b") == 0 || strcmp(tagName, "strong") == 0) {
            if (!isClosing && !isSelfClosing) boldDepth++;
            else if (isClosing && boldDepth > 0) boldDepth--;
            return;
        }
        if (strcmp(tagName, "i") == 0 || strcmp(tagName, "em") == 0 ||
            strcmp(tagName, "cite") == 0 || strcmp(tagName, "dfn") == 0 ||
            strcmp(tagName, "var") == 0) {
            if (!isClosing && !isSelfClosing) italicDepth++;
            else if (isClosing && italicDepth > 0) italicDepth--;
            return;
        }
        if (strcmp(tagName, "code") == 0 || strcmp(tagName, "tt") == 0 ||
            strcmp(tagName, "kbd") == 0 || strcmp(tagName, "samp") == 0) {
            if (!isClosing && !isSelfClosing) codeDepth++;
            else if (isClosing && codeDepth > 0) codeDepth--;
            return;
        }
        if (strcmp(tagName, "u") == 0 || strcmp(tagName, "ins") == 0) {
            if (!isClosing && !isSelfClosing) underlineDepth++;
            else if (isClosing && underlineDepth > 0) underlineDepth--;
            return;
        }
        if (strcmp(tagName, "a") == 0) {
            if (!isClosing && !isSelfClosing) {
                NSString *href = K93HTMLAttrFromTag(rawTag, rawLen, "href");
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
            [headTitleBuf appendString:K93HTMLDecodeEntities(text, len)];
            return;
        }
        if (inHead) return;

        NSString *decoded = K93HTMLDecodeEntities(text, len);
        if (decoded.length == 0) return;

        NSUInteger spanStart = curText.length;
        if (inPre) {
            [curText appendString:decoded];
        } else {
            K93AppendCollapsedWhitespace(curText, decoded, &lastWasSpace);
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

    NSString *headTitle = [headTitleBuf stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (outTitle) {
        *outTitle = (headTitle.length > 0) ? headTitle : firstHeading;
    }
    if (outAuthor) {
        *outAuthor = metaAuthor;
    }
    if (outLanguage) {
        *outLanguage = metaLang;
    }

    return blocks;
}

#pragma mark - Virtual Chapter Splitting & TOC Builder

static void K93BuildChaptersAndTOC(NSArray<K93TextBlock *> *blocks,
                                   NSString *fallbackTitle,
                                   NSArray<K93TextChapter *> **outChapters,
                                   NSArray<K93TOCItem *> **outTOC) {
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray array];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray array];

    NSMutableArray<K93TextBlock *> *curBlocks = [NSMutableArray array];
    __block NSUInteger curChars = 0;
    __block NSString *curTitle = nil;

    void (^commitChapter)(void) = ^{
        if (curBlocks.count == 0) return;
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)chapters.count;
        ch.href = [NSString stringWithFormat:@"part-%ld.html", (long)(ch.index + 1)];
        if (curTitle.length > 0) {
            ch.title = curTitle;
        } else if (chapters.count == 0 && fallbackTitle.length > 0) {
            ch.title = fallbackTitle;
        } else {
            ch.title = [NSString stringWithFormat:@"Part %ld", (long)(ch.index + 1)];
        }
        ch.blocks = [curBlocks copy];
        [chapters addObject:ch];

        [curBlocks removeAllObjects];
        curChars = 0;
        curTitle = nil;
    };

    for (K93TextBlock *blk in blocks) {
        BOOL isMajorHeading = (blk.type == K93TextBlockHeading1 || blk.type == K93TextBlockHeading2);
        BOOL isAnyHeading = (blk.type >= K93TextBlockHeading1 && blk.type <= K93TextBlockHeading3);

        /* Split on major heading if current chapter already has substantial text,
         * or force-split at ~32 KB on any block boundary. */
        if (curBlocks.count > 0) {
            if ((isMajorHeading && curChars >= K93HTMLHeadingSplitMinChars) ||
                curChars >= K93HTMLVirtualChapterTargetChars) {
                commitChapter();
            }
        }

        if (isAnyHeading && blk.text.length > 0) {
            if (curTitle == nil) {
                curTitle = blk.text;
            }
            K93TOCItem *item = [[K93TOCItem alloc] init];
            item.title = blk.text;
            item.href = [NSString stringWithFormat:@"part-%ld.html", (long)(chapters.count + 1)];
            item.chapterIndex = (NSInteger)chapters.count;
            item.pageIndex = -1;
            item.level = (NSInteger)(blk.type - K93TextBlockHeading1);
            [toc addObject:item];
        }

        [curBlocks addObject:blk];
        curChars += blk.text.length + 1;
    }

    commitChapter();

    /* Ensure at least one chapter even for empty/image-less HTML */
    if (chapters.count == 0) {
        K93TextChapter *emptyCh = [[K93TextChapter alloc] init];
        emptyCh.index = 0;
        emptyCh.href = @"part-1.html";
        emptyCh.title = (fallbackTitle.length > 0) ? fallbackTitle : @"Document";
        emptyCh.blocks = @[];
        [chapters addObject:emptyCh];
    }

    if (toc.count == 0) {
        for (K93TextChapter *ch in chapters) {
            K93TOCItem *item = [[K93TOCItem alloc] init];
            item.title = ch.title;
            item.href = ch.href;
            item.chapterIndex = ch.index;
            item.pageIndex = -1;
            item.level = 0;
            [toc addObject:item];
        }
    }

    if (outChapters) *outChapters = chapters;
    if (outTOC) *outTOC = toc;
}

#pragma mark - Public API

@implementation K93HTMLParser

+ (NSArray<K93TextBlock *> *)parseHTMLFragment:(NSString *)html baseHref:(NSString *)baseHref {
    return K93ParseHTMLToBlocks(html, baseHref, nil, nil, nil);
}

+ (K93TextDocument *)parseHTMLString:(NSString *)html title:(NSString *)title {
    NSString *extractedTitle = nil;
    NSString *extractedAuthor = nil;
    NSString *extractedLang = nil;

    NSArray<K93TextBlock *> *blocks = K93ParseHTMLToBlocks(html, nil,
                                                           &extractedTitle,
                                                           &extractedAuthor,
                                                           &extractedLang);

    NSString *finalTitle = (extractedTitle.length > 0) ? extractedTitle : (title.length > 0 ? title : @"Untitled");

    NSArray<K93TextChapter *> *chapters = nil;
    NSArray<K93TOCItem *> *toc = nil;
    K93BuildChaptersAndTOC(blocks, finalTitle, &chapters, &toc);

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.title = finalTitle;
    doc.author = extractedAuthor ?: @"";
    doc.language = extractedLang ?: @"";
    doc.chapters = chapters;
    doc.tableOfContents = toc;
    return doc;
}

+ (K93TextDocument *)parseHTMLAtPath:(NSString *)filePath error:(NSError **)error {
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93HTMLParser" code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty HTML file path" }];
        }
        return nil;
    }

    NSError *readErr = nil;
    NSData *data = [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:&readErr];
    if (data == nil) {
        if (error) {
            *error = readErr ?: [NSError errorWithDomain:@"K93HTMLParser" code:2
                                                userInfo:@{ NSLocalizedDescriptionKey: @"Failed to read HTML file" }];
        }
        return nil;
    }

    NSString *declaredCharset = K93ExtractHTMLDeclaredCharset(data);
    NSString *html = [K93TextEncoding decodeData:data declaredCharset:declaredCharset];
    NSString *fallbackTitle = filePath.lastPathComponent.stringByDeletingPathExtension;

    NSString *extractedTitle = nil;
    NSString *extractedAuthor = nil;
    NSString *extractedLang = nil;

    NSArray<K93TextBlock *> *blocks = K93ParseHTMLToBlocks(html, nil,
                                                           &extractedTitle,
                                                           &extractedAuthor,
                                                           &extractedLang);

    NSString *finalTitle = (extractedTitle.length > 0) ? extractedTitle : fallbackTitle;
    NSArray<K93TextChapter *> *chapters = nil;
    NSArray<K93TOCItem *> *toc = nil;
    K93BuildChaptersAndTOC(blocks, finalTitle, &chapters, &toc);

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = finalTitle;
    doc.author = extractedAuthor ?: @"";
    doc.language = extractedLang ?: @"";
    doc.chapters = chapters;
    doc.tableOfContents = toc;

    /* Lazy loader for local relative images next to the HTML file */
    NSString *baseDir = [filePath stringByDeletingLastPathComponent];
    doc.resourceLoader = ^NSData *(NSString *href) {
        if (href.length == 0) return nil;
        NSString *lower = href.lowercaseString;
        if ([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"] || [lower hasPrefix:@"data:"]) {
            return nil;
        }
        NSString *fullPath = [baseDir stringByAppendingPathComponent:href];
        NSString *stdBase = [[baseDir stringByStandardizingPath] stringByResolvingSymlinksInPath];
        NSString *basePrefix = [stdBase hasSuffix:@"/"] ? stdBase : [stdBase stringByAppendingString:@"/"];
        NSString *stdFull = [[fullPath stringByStandardizingPath] stringByResolvingSymlinksInPath];
        if (![stdFull hasPrefix:basePrefix]) return nil;
        return [NSData dataWithContentsOfFile:stdFull];
    };

    return doc;
}

static const uint8_t *K93HTMLFindByteCI(const uint8_t *buf, size_t len, size_t from, const char *needle) {
    size_t nlen = strlen(needle);
    if (from + nlen > len) return NULL;
    for (size_t i = from; i + nlen <= len; i++) {
        if (buf[i] != (uint8_t)needle[0] && tolower(buf[i]) != needle[0]) continue;
        size_t j = 1;
        while (j < nlen && tolower(buf[i + j]) == needle[j]) j++;
        if (j == nlen) return buf + i;
    }
    return NULL;
}

+ (K93TextDocument *)parseHTMLAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error {
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93HTMLParser" code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty HTML file path" }];
        }
        return nil;
    }

    NSError *readErr = nil;
    NSData *data = [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:&readErr];
    if (data == nil) {
        if (error) {
            *error = readErr ?: [NSError errorWithDomain:@"K93HTMLParser" code:2
                                                userInfo:@{ NSLocalizedDescriptionKey: @"Failed to read HTML file" }];
        }
        return nil;
    }

    /* Small HTML files parse completely in < 5 ms */
    if (data.length <= 16384U) {
        return [self parseHTMLAtPath:filePath error:error];
    }

    const uint8_t *buf = (const uint8_t *)data.bytes;
    size_t len = data.length;

    NSString *declaredCharset = K93ExtractHTMLDeclaredCharset(data);
    NSString *fallbackTitle = filePath.lastPathComponent.stringByDeletingPathExtension;

    /* Fast <title> extraction directly from mapped header bytes (<= 8 KB, zero second file open!) */
    NSString *extractedTitle = nil;
    size_t headLimit = MIN(len, (size_t)8192U);
    const uint8_t *headClose = K93HTMLFindByteCI(buf, headLimit, 0, "</head>");
    if (headClose) headLimit = (size_t)(headClose - buf);
    const uint8_t *tOpen = K93HTMLFindByteCI(buf, headLimit, 0, "<title");
    if (tOpen) {
        const uint8_t *tGt = (const uint8_t *)memchr(tOpen, '>', headLimit - (size_t)(tOpen - buf));
        if (tGt) {
            size_t tStart = (size_t)(tGt - buf) + 1;
            const uint8_t *tClose = K93HTMLFindByteCI(buf, headLimit, tStart, "</title>");
            if (tClose && (size_t)(tClose - buf) > tStart) {
                size_t tLen = MIN((size_t)(tClose - buf) - tStart, (size_t)512U);
                NSData *tSlice = [NSData dataWithBytesNoCopy:(void *)(buf + tStart) length:tLen freeWhenDone:NO];
                NSString *decodedT = [K93TextEncoding decodeData:tSlice declaredCharset:declaredCharset];
                NSData *tUTF8 = [decodedT dataUsingEncoding:NSUTF8StringEncoding];
                if (tUTF8.length > 0) {
                    decodedT = K93HTMLDecodeEntities((const char *)tUTF8.bytes, tUTF8.length);
                }
                decodedT = [decodedT stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (decodedT.length > 0) extractedTitle = decodedT;
            }
        }
    }
    NSString *finalTitle = (extractedTitle.length > 0) ? extractedTitle : fallbackTitle;

    size_t bodyStart = 0;
    size_t bodyEnd = len;
    const uint8_t *bOpen = K93HTMLFindByteCI(buf, len, 0, "<body");
    if (bOpen) {
        const uint8_t *gt = (const uint8_t *)memchr(bOpen, '>', len - (size_t)(bOpen - buf));
        if (gt) bodyStart = (size_t)(gt - buf) + 1;
    }
    const uint8_t *bClose = K93HTMLFindByteCI(buf, len, bodyStart, "</body>");
    if (bClose) bodyEnd = (size_t)(bClose - buf);

    /* Split body into ~12 KB slices at </p> / </div> boundaries for instant cold/warm Page 1 */
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    const size_t kSliceBytes = 12 * 1024;
    size_t pos = bodyStart;
    while (pos < bodyEnd) {
        while (pos < bodyEnd && buf[pos] <= 0x20u) pos++;
        if (pos >= bodyEnd) break;
        size_t rem = bodyEnd - pos;
        if (rem <= kSliceBytes) {
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(pos, rem)]];
            break;
        }
        size_t target = pos + kSliceBytes;
        size_t searchEnd = MIN(bodyEnd, target + 8192);
        size_t splitAt = target;
        const uint8_t *pClose = K93HTMLFindByteCI(buf, searchEnd, target, "</p>");
        if (pClose) {
            splitAt = (size_t)(pClose - buf) + 4;
        } else {
            const uint8_t *dClose = K93HTMLFindByteCI(buf, searchEnd, target, "</div>");
            if (dClose) {
                splitAt = (size_t)(dClose - buf) + 6;
            } else {
                const uint8_t *gt = (const uint8_t *)memchr(buf + target, '>', searchEnd - target);
                if (gt) splitAt = (size_t)(gt - buf) + 1;
            }
        }
        while (splitAt < bodyEnd && (buf[splitAt] & 0xC0u) == 0x80u) splitAt++;
        if (splitAt <= pos) splitAt = MIN(bodyEnd, pos + kSliceBytes);
        [ranges addObject:[NSValue valueWithRange:NSMakeRange(pos, splitAt - pos)]];
        pos = splitAt;
    }

    if (ranges.count == 0) {
        [ranges addObject:[NSValue valueWithRange:NSMakeRange(0, len)]];
    }

    NSInteger clampedTarget = MAX(0, MIN(targetChapter, (NSInteger)ranges.count - 1));
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray arrayWithCapacity:ranges.count];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray arrayWithCapacity:ranges.count];

    for (NSUInteger i = 0; i < ranges.count; i++) {
        NSRange rng = ranges[i].rangeValue;
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)i;
        ch.href = [NSString stringWithFormat:@"html-part-%lu", (unsigned long)i];
        ch.title = (i == 0) ? finalTitle : [NSString stringWithFormat:@"Part %lu", (unsigned long)(i + 1)];
        ch.estimatedCharCount = MAX((NSUInteger)128, rng.length / 2);

        if ((NSInteger)i == clampedTarget) {
            @autoreleasepool {
                NSData *sub = [data subdataWithRange:rng];
                NSString *htmlSlice = [K93TextEncoding decodeData:sub declaredCharset:declaredCharset];
                ch.blocks = [self parseHTMLFragment:htmlSlice baseHref:nil] ?: @[];
                ch.isLoaded = YES;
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
        [toc addObject:item];
    }

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = finalTitle;
    doc.author = @"";
    doc.language = @"";
    doc.chapters = chapters;
    doc.tableOfContents = toc;

    NSArray<NSValue *> *rangesCopy = [ranges copy];
    NSString *charsetCopy = [declaredCharset copy];
    doc.chapterLoader = ^NSArray<K93TextBlock *> *(NSInteger chIdx) {
        if (chIdx < 0 || (NSUInteger)chIdx >= rangesCopy.count) return @[];
        @autoreleasepool {
            NSRange r = rangesCopy[(NSUInteger)chIdx].rangeValue;
            if (r.location >= data.length) return @[];
            NSUInteger clen = MIN(r.length, data.length - r.location);
            NSData *sub = [data subdataWithRange:NSMakeRange(r.location, clen)];
            NSString *htmlSlice = [K93TextEncoding decodeData:sub declaredCharset:charsetCopy];
            return [K93HTMLParser parseHTMLFragment:htmlSlice baseHref:nil] ?: @[];
        }
    };

    NSString *baseDir = [filePath stringByDeletingLastPathComponent];
    doc.resourceLoader = ^NSData *(NSString *href) {
        if (href.length == 0) return nil;
        NSString *lower = href.lowercaseString;
        if ([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"] || [lower hasPrefix:@"data:"]) {
            return nil;
        }
        NSString *fullPath = [baseDir stringByAppendingPathComponent:href];
        NSString *stdBase = [[baseDir stringByStandardizingPath] stringByResolvingSymlinksInPath];
        NSString *basePrefix = [stdBase hasSuffix:@"/"] ? stdBase : [stdBase stringByAppendingString:@"/"];
        NSString *stdFull = [[fullPath stringByStandardizingPath] stringByResolvingSymlinksInPath];
        if (![stdFull hasPrefix:basePrefix]) return nil;
        return [NSData dataWithContentsOfFile:stdFull];
    };

    return doc;
}

+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData {
    if (outCoverData) *outCoverData = nil;
    if (filePath.length == 0) return @{};

    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:filePath];
    if (fh == nil) return @{};
    NSData *headData = [fh readDataOfLength:K93HTMLMetadataReadLimit];
    [fh closeFile];
    if (headData.length == 0) return @{};

    NSString *declaredCharset = K93ExtractHTMLDeclaredCharset(headData);
    NSString *html = [K93TextEncoding decodeData:headData declaredCharset:declaredCharset];
    if (html.length == 0) return @{};

    NSData *utf8Data = [html dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8Data.length == 0) return @{};

    __block BOOL inTitle = NO;
    __block BOOL inH1 = NO;
    __block NSMutableString *titleBuf = [NSMutableString string];
    __block NSMutableString *h1Buf = [NSMutableString string];
    __block NSString *author = nil;
    __block NSString *language = nil;

    K93ScanHTML((const char *)utf8Data.bytes, utf8Data.length,
                ^(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tagName, "html") == 0 && !isClosing && language.length == 0) {
            NSString *lang = K93HTMLAttrFromTag(rawTag, rawLen, "lang") ?: K93HTMLAttrFromTag(rawTag, rawLen, "xml:lang");
            if (lang.length > 0) language = lang;
        } else if (strcmp(tagName, "title") == 0) {
            if (!isSelfClosing) inTitle = !isClosing;
        } else if (strcmp(tagName, "h1") == 0 && h1Buf.length == 0) {
            if (!isSelfClosing) inH1 = !isClosing;
        } else if (strcmp(tagName, "meta") == 0 && !isClosing) {
            NSString *name = K93HTMLAttrFromTag(rawTag, rawLen, "name").lowercaseString;
            NSString *content = K93HTMLAttrFromTag(rawTag, rawLen, "content");
            if (content.length > 0) {
                NSString *trimmed = [content stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if ([name isEqualToString:@"author"] && author.length == 0) {
                    author = trimmed;
                } else if (([name isEqualToString:@"language"] || [name isEqualToString:@"dc.language"]) && language.length == 0) {
                    language = trimmed;
                }
            }
        }
    }, ^(const char *text, size_t len) {
        if (inTitle) {
            [titleBuf appendString:K93HTMLDecodeEntities(text, len)];
        } else if (inH1) {
            [h1Buf appendString:K93HTMLDecodeEntities(text, len)];
        }
    });

    NSMutableDictionary *meta = [NSMutableDictionary dictionary];
    NSString *t = [titleBuf stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (t.length == 0) {
        t = [h1Buf stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if (t.length > 0) meta[@"title"] = t;
    if (author.length > 0) meta[@"author"] = author;
    if (language.length > 0) meta[@"language"] = language;
    return meta;
}

@end

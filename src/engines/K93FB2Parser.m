#define MINIZ_NO_ZLIB_COMPATIBLE_NAMES
#import "K93FB2Parser.h"
#import "K93TextEncoding.h"
#import "K93TextEncodingCore.h"
#import "K93XMLHelpers.h"
#import "miniz.h"

#import <ctype.h>
#import <stdlib.h>
#import <string.h>

static NSString *const kK93FB2ErrorDomain = @"K93FB2ParserErrorDomain";

#pragma mark - Raw FB2 / FB2.ZIP Loading

static BOOL K93FB2IsZipData(const uint8_t *bytes, size_t len) {
    return (bytes != NULL && len >= 4 &&
            bytes[0] == 0x50 && bytes[1] == 0x4B &&
            (bytes[2] == 0x03 || bytes[2] == 0x05 || bytes[2] == 0x07) &&
            (bytes[3] == 0x04 || bytes[3] == 0x06 || bytes[3] == 0x08));
}

static NSData *K93FB2ExtractFromZipPath(NSString *filePath, NSString **outEntryName, NSError **error) {
    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_reader_init_file(&zip, filePath.fileSystemRepresentation, 0)) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:1
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to open FB2 ZIP archive." }];
        }
        return nil;
    }

    mz_uint numFiles = mz_zip_reader_get_num_files(&zip);
    int bestFB2Idx = -1;
    int bestXMLIdx = -1;
    int largestIdx = -1;
    mz_uint64 largestSize = 0;

    for (mz_uint i = 0; i < numFiles; i++) {
        if (mz_zip_reader_is_file_a_directory(&zip, i)) continue;
        mz_zip_archive_file_stat st;
        if (!mz_zip_reader_file_stat(&zip, i, &st)) continue;

        NSString *name = [NSString stringWithUTF8String:st.m_filename] ?: @"";
        if ([name hasPrefix:@"__MACOSX/"] || [name.lastPathComponent hasPrefix:@"._"]) continue;

        NSString *lower = name.lowercaseString;
        if ([lower hasSuffix:@".fb2"] && bestFB2Idx < 0) {
            bestFB2Idx = (int)i;
            break;
        }
        if ([lower hasSuffix:@".xml"] && bestXMLIdx < 0) {
            bestXMLIdx = (int)i;
        }
        if (st.m_uncomp_size > largestSize) {
            largestSize = st.m_uncomp_size;
            largestIdx = (int)i;
        }
    }

    int targetIdx = (bestFB2Idx >= 0) ? bestFB2Idx : ((bestXMLIdx >= 0) ? bestXMLIdx : largestIdx);
    if (targetIdx < 0) {
        mz_zip_reader_end(&zip);
        if (error) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"No FB2 entry found inside ZIP archive." }];
        }
        return nil;
    }

    mz_zip_archive_file_stat st;
    if (!mz_zip_reader_file_stat(&zip, (mz_uint)targetIdx, &st) ||
        st.m_uncomp_size == 0 ||
        st.m_uncomp_size > (48ULL * 1024ULL * 1024ULL)) {
        mz_zip_reader_end(&zip);
        if (error) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:3
                                     userInfo:@{ NSLocalizedDescriptionKey: @"FB2 ZIP entry is empty or exceeds 48 MB safety limit." }];
        }
        return nil;
    }
    if (outEntryName) {
        *outEntryName = [NSString stringWithUTF8String:st.m_filename];
    }

    size_t uncompSize = 0;
    void *ptr = mz_zip_reader_extract_to_heap(&zip, (mz_uint)targetIdx, &uncompSize, 0);
    mz_zip_reader_end(&zip);

    if (ptr == NULL || uncompSize == 0) {
        if (ptr) mz_free(ptr);
        if (error) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:3
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to decompress FB2 entry from ZIP." }];
        }
        return nil;
    }

    NSData *data = [NSData dataWithBytes:ptr length:uncompSize];
    mz_free(ptr);
    return data;
}

static NSData *K93FB2LoadRawData(NSString *filePath, BOOL *outIsZip, NSError **error) {
    if (outIsZip) *outIsZip = NO;
    if (filePath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:4
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Empty FB2 file path." }];
        }
        return nil;
    }

    /* Peek first 4 bytes to detect ZIP even if renamed */
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:filePath];
    if (fh == nil) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:5
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Unable to open FB2 file." }];
        }
        return nil;
    }
    NSData *head = [fh readDataOfLength:4];
    [fh closeFile];

    if (K93FB2IsZipData((const uint8_t *)head.bytes, head.length) ||
        [filePath.lowercaseString hasSuffix:@".zip"]) {
        if (outIsZip) *outIsZip = YES;
        return K93FB2ExtractFromZipPath(filePath, NULL, error);
    }

    return [NSData dataWithContentsOfFile:filePath options:NSDataReadingMappedIfSafe error:error];
}

#pragma mark - XML Scanning & Attribute Helpers

static int K93FB2StrCaseEqN(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        if (tolower((unsigned char)a[i]) != tolower((unsigned char)b[i])) return 0;
    }
    return 1;
}

static NSString *K93FB2Attr(const char *tag, size_t tagLen, const char *attrName) {
    char *val = k93_xml_find_attr_alloc(tag, tagLen, attrName);
    if (val == NULL) return nil;
    NSString *s = [NSString stringWithUTF8String:val];
    free(val);
    return s;
}

/* Matches l:href, xlink:href, href, or any <prefix>:href attribute on an FB2 tag. */
static NSString *K93FB2FindHrefAttr(const char *tag, size_t tagLen) {
    NSString *v = K93FB2Attr(tag, tagLen, "l:href");
    if (v.length == 0) v = K93FB2Attr(tag, tagLen, "xlink:href");
    if (v.length == 0) v = K93FB2Attr(tag, tagLen, "href");
    if (v.length > 0) return v;

    /* Fallback: scan attributes for any *:href */
    size_t i = 0;
    while (i < tagLen && isspace((unsigned char)tag[i])) i++;
    while (i < tagLen && !isspace((unsigned char)tag[i]) && tag[i] != '/' && tag[i] != '>') i++;

    while (i < tagLen) {
        while (i < tagLen && (isspace((unsigned char)tag[i]) || tag[i] == '/')) i++;
        if (i >= tagLen || tag[i] == '>') break;

        size_t nstart = i;
        while (i < tagLen && !isspace((unsigned char)tag[i]) && tag[i] != '=' && tag[i] != '>') i++;
        size_t nlen = i - nstart;

        while (i < tagLen && isspace((unsigned char)tag[i])) i++;
        if (i >= tagLen || tag[i] != '=') continue;
        i++;
        while (i < tagLen && isspace((unsigned char)tag[i])) i++;
        if (i >= tagLen) break;

        size_t vstart = 0, vlen = 0;
        if (tag[i] == '"' || tag[i] == '\'') {
            char q = tag[i++];
            vstart = i;
            while (i < tagLen && tag[i] != q) i++;
            vlen = i - vstart;
            if (i < tagLen) i++;
        } else {
            vstart = i;
            while (i < tagLen && !isspace((unsigned char)tag[i]) && tag[i] != '>') i++;
            vlen = i - vstart;
        }

        if (nlen >= 5 && K93FB2StrCaseEqN(tag + nstart + nlen - 5, ":href", 5)) {
            char *dec = k93_decode_html_entities_alloc(tag + vstart, vlen, NULL);
            if (dec) {
                NSString *res = [NSString stringWithUTF8String:dec];
                free(dec);
                if (res.length > 0) return res;
            }
        }
    }
    return nil;
}

static NSString *K93FB2CleanRefId(NSString *href) {
    if (href.length == 0) return nil;
    NSString *trimmed = [href stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmed hasPrefix:@"#"]) {
        trimmed = [trimmed substringFromIndex:1];
    }
    return trimmed.length > 0 ? trimmed : nil;
}

static NSString *K93FB2DecodeEntities(const char *ptr, size_t len) {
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

static void K93FB2ExtractTagName(const char *tag, size_t tagLen,
                                 char *outName, size_t outCap,
                                 BOOL *outClosing, BOOL *outSelfClosing) {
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

    size_t colon = start;
    for (size_t k = start; k < end; k++) {
        if (tag[k] == ':') colon = k + 1;
    }
    size_t nlen = end - colon;
    if (nlen >= outCap) nlen = outCap - 1;
    for (size_t k = 0; k < nlen; k++) {
        outName[k] = (char)tolower((unsigned char)tag[colon + k]);
    }
    outName[nlen] = '\0';
}

typedef void (^K93FB2TagBlock)(const char *tagName, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing);
typedef void (^K93FB2TextBlock)(const char *text, size_t len);

static void K93FB2ScanXML(const char *buf, size_t len, K93FB2TagBlock onTag, K93FB2TextBlock onText) {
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
                char tagName[64];
                BOOL isClosing = NO, isSelfClosing = NO;
                K93FB2ExtractTagName(buf + start, j - start, tagName, sizeof(tagName), &isClosing, &isSelfClosing);
                if (onTag && tagName[0] != '\0') {
                    onTag(tagName, buf + start, j - start, isClosing, isSelfClosing);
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

#pragma mark - Binary Index & Base64 Extraction

@interface K93FB2BinaryRange : NSObject
@property (nonatomic, assign) unsigned long long offset;
@property (nonatomic, assign) NSUInteger length;
@end

@implementation K93FB2BinaryRange
@end

/*
 * Scans raw ASCII-compatible XML bytes for <binary id="...">...</binary> blocks,
 * populating binaryRanges[id] = {offset, length} and building a compact copy of the
 * XML without <binary> payloads so text decoding skips multi-megabyte base64 blobs.
 */
static NSData *K93FB2StripAndIndexBinaries(NSData *rawData,
                                           NSMutableDictionary<NSString *, K93FB2BinaryRange *> *binaryRanges,
                                           NSMutableDictionary<NSString *, NSData *> *eagerDecoded,
                                           NSUInteger eagerCapBytes) {
    const char *buf = (const char *)rawData.bytes;
    size_t len = rawData.length;
    if (buf == NULL || len == 0) return rawData;

    NSMutableData *xmlWithoutBinaries = nil;
    size_t lastCopy = 0;
    NSUInteger eagerUsed = 0;

    size_t i = 0;
    while (i + 7 < len) {
        if (buf[i] == '<' && K93FB2StrCaseEqN(buf + i, "<binary", 7) &&
            (isspace((unsigned char)buf[i + 7]) || buf[i + 7] == '>')) {
            /* Find end of <binary ...> opening tag */
            size_t tagStart = i + 1;
            size_t tagEnd = tagStart;
            char inQ = 0;
            while (tagEnd < len) {
                char c = buf[tagEnd];
                if (inQ) {
                    if (c == inQ) inQ = 0;
                } else {
                    if (c == '"' || c == '\'') inQ = c;
                    else if (c == '>') break;
                }
                tagEnd++;
            }
            if (tagEnd >= len) break;

            size_t payloadStart = tagEnd + 1;
            /* Find closing </binary> */
            size_t closePos = payloadStart;
            while (closePos + 9 <= len) {
                if (buf[closePos] == '<' && buf[closePos + 1] == '/' &&
                    K93FB2StrCaseEqN(buf + closePos + 2, "binary", 6)) {
                    break;
                }
                closePos++;
            }

            size_t payloadEnd = (closePos + 9 <= len) ? closePos : len;
            size_t afterClose = payloadEnd;
            while (afterClose < len && buf[afterClose] != '>') afterClose++;
            if (afterClose < len) afterClose++;

            NSString *binId = K93FB2Attr(buf + tagStart, tagEnd - tagStart, "id");
            if (binId.length > 0 && payloadEnd > payloadStart) {
                K93FB2BinaryRange *rng = [[K93FB2BinaryRange alloc] init];
                rng.offset = (unsigned long long)payloadStart;
                rng.length = (NSUInteger)(payloadEnd - payloadStart);
                binaryRanges[binId] = rng;
                binaryRanges[binId.lowercaseString] = rng;

                if (eagerDecoded != nil && eagerUsed < eagerCapBytes) {
                    NSData *b64Slice = [NSData dataWithBytesNoCopy:(void *)(buf + payloadStart)
                                                            length:(payloadEnd - payloadStart)
                                                      freeWhenDone:NO];
                    NSData *decoded = [[NSData alloc] initWithBase64EncodedData:b64Slice
                                                                        options:NSDataBase64DecodingIgnoreUnknownCharacters];
                    if (decoded.length > 0 && eagerUsed + decoded.length <= eagerCapBytes) {
                        eagerDecoded[binId] = decoded;
                        eagerDecoded[binId.lowercaseString] = decoded;
                        eagerUsed += decoded.length;
                    }
                }
            }

            if (xmlWithoutBinaries == nil) {
                xmlWithoutBinaries = [NSMutableData dataWithCapacity:i + 1024];
            }
            if (i > lastCopy) {
                [xmlWithoutBinaries appendBytes:(buf + lastCopy) length:(i - lastCopy)];
            }
            lastCopy = afterClose;
            i = afterClose;
            continue;
        }
        i++;
    }

    if (xmlWithoutBinaries == nil) {
        return rawData;
    }
    if (lastCopy < len) {
        [xmlWithoutBinaries appendBytes:(buf + lastCopy) length:(len - lastCopy)];
    }
    return xmlWithoutBinaries;
}

static NSData *K93FB2DecodeBinaryFromData(NSData *rawData, K93FB2BinaryRange *rng) {
    if (rawData == nil || rng == nil || rng.length == 0) return nil;
    if (rng.offset + rng.length > rawData.length) return nil;
    NSData *b64 = [NSData dataWithBytesNoCopy:(void *)((const uint8_t *)rawData.bytes + rng.offset)
                                       length:rng.length
                                 freeWhenDone:NO];
    return [[NSData alloc] initWithBase64EncodedData:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
}

static NSData *K93FB2DecodeBinaryFromFile(NSString *filePath, K93FB2BinaryRange *rng) {
    if (filePath.length == 0 || rng == nil || rng.length == 0) return nil;
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:filePath];
    if (fh == nil) return nil;
    @try {
        [fh seekToFileOffset:rng.offset];
        NSData *b64 = [fh readDataOfLength:rng.length];
        [fh closeFile];
        if (b64.length == 0) return nil;
        return [[NSData alloc] initWithBase64EncodedData:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
    } @catch (NSException *ex) {
        (void)ex;
        [fh closeFile];
        return nil;
    }
}

/* Finds a single <binary id="targetId">...</binary> in rawData and decodes it (for fast cover extraction). */
static NSData *K93FB2ExtractSingleBinary(NSData *rawData, NSString *targetId) {
    if (rawData.length == 0 || targetId.length == 0) return nil;
    NSString *targetLower = targetId.lowercaseString;
    const char *buf = (const char *)rawData.bytes;
    size_t len = rawData.length;

    size_t i = 0;
    while (i + 7 < len) {
        if (buf[i] == '<' && K93FB2StrCaseEqN(buf + i, "<binary", 7) &&
            (isspace((unsigned char)buf[i + 7]) || buf[i + 7] == '>')) {
            size_t tagStart = i + 1;
            size_t tagEnd = tagStart;
            char inQ = 0;
            while (tagEnd < len) {
                char c = buf[tagEnd];
                if (inQ) {
                    if (c == inQ) inQ = 0;
                } else {
                    if (c == '"' || c == '\'') inQ = c;
                    else if (c == '>') break;
                }
                tagEnd++;
            }
            if (tagEnd >= len) break;

            NSString *binId = K93FB2Attr(buf + tagStart, tagEnd - tagStart, "id");
            size_t payloadStart = tagEnd + 1;
            size_t closePos = payloadStart;
            while (closePos + 9 <= len) {
                if (buf[closePos] == '<' && buf[closePos + 1] == '/' &&
                    K93FB2StrCaseEqN(buf + closePos + 2, "binary", 6)) {
                    break;
                }
                closePos++;
            }
            size_t payloadEnd = (closePos + 9 <= len) ? closePos : len;

            if (binId.length > 0 &&
                ([binId isEqualToString:targetId] || [binId.lowercaseString isEqualToString:targetLower])) {
                NSData *b64 = [NSData dataWithBytesNoCopy:(void *)(buf + payloadStart)
                                                   length:(payloadEnd - payloadStart)
                                             freeWhenDone:NO];
                return [[NSData alloc] initWithBase64EncodedData:b64
                                                         options:NSDataBase64DecodingIgnoreUnknownCharacters];
            }

            i = payloadEnd;
            while (i < len && buf[i] != '>') i++;
            if (i < len) i++;
            continue;
        }
        i++;
    }
    return nil;
}

#pragma mark - Whitespace & Inline Text Helpers

static NSString *K93FB2CollapseWhitespace(NSString *raw) {
    if (raw.length == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:raw.length];
    BOOL prevSpace = NO;
    for (NSUInteger i = 0; i < raw.length; i++) {
        unichar c = [raw characterAtIndex:i];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            if (!prevSpace) {
                [out appendString:@" "];
                prevSpace = YES;
            }
        } else {
            [out appendFormat:@"%C", c];
            prevSpace = NO;
        }
    }
    return out;
}

static void K93FB2AppendInlineText(NSMutableString *buf,
                                   NSMutableArray<K93InlineSpan *> *spans,
                                   NSString *decoded,
                                   K93InlineStyleMask style,
                                   NSString *linkHref) {
    if (decoded.length == 0) return;
    NSString *collapsed = K93FB2CollapseWhitespace(decoded);
    if (collapsed.length == 0) return;

    /* Avoid double space at boundary */
    if (buf.length == 0 && [collapsed hasPrefix:@" "]) {
        collapsed = [collapsed substringFromIndex:1];
    } else if (buf.length > 0 && [buf characterAtIndex:buf.length - 1] == ' ' && [collapsed hasPrefix:@" "]) {
        collapsed = [collapsed substringFromIndex:1];
    }
    if (collapsed.length == 0) return;

    NSUInteger start = buf.length;
    [buf appendString:collapsed];

    if (style != K93InlineStyleNone || linkHref.length > 0) {
        K93InlineSpan *sp = [[K93InlineSpan alloc] init];
        sp.range = NSMakeRange(start, collapsed.length);
        sp.style = style | (linkHref.length > 0 ? K93InlineStyleUnderline : 0);
        sp.linkHref = linkHref;
        [spans addObject:sp];
    }
}

static NSString *K93FB2TrimTrailingSpaces(NSMutableString *buf, NSMutableArray<K93InlineSpan *> *spans) {
    while (buf.length > 0) {
        unichar last = [buf characterAtIndex:buf.length - 1];
        if (last == ' ' || last == '\t' || last == '\n' || last == '\r') {
            [buf deleteCharactersInRange:NSMakeRange(buf.length - 1, 1)];
        } else {
            break;
        }
    }
    NSUInteger finalLen = buf.length;
    if (spans != nil) {
        for (NSInteger idx = (NSInteger)spans.count - 1; idx >= 0; idx--) {
            K93InlineSpan *sp = spans[(NSUInteger)idx];
            if (sp.range.location >= finalLen) {
                [spans removeObjectAtIndex:(NSUInteger)idx];
            } else if (NSMaxRange(sp.range) > finalLen) {
                sp.range = NSMakeRange(sp.range.location, finalLen - sp.range.location);
            }
        }
    }
    return [buf copy];
}

#pragma mark - Metadata Extraction

static void K93FB2ParseDescriptionUTF8(const char *xml, size_t len,
                                      NSString **outTitle,
                                      NSString **outAuthor,
                                      NSString **outLang,
                                      NSString **outCoverId,
                                      NSString **outSeriesName,
                                      double *outSeriesIndex) {
    __block BOOL inDesc = NO;
    __block BOOL inTitleInfo = NO;
    __block BOOL inAuthor = NO;
    __block BOOL inCoverpage = NO;
    __block int captureField = 0; /* 1=book-title, 2=first, 3=middle, 4=last, 5=nick, 6=lang */

    NSMutableString *bookTitle = [NSMutableString string];
    NSMutableString *langBuf = [NSMutableString string];
    NSMutableArray<NSString *> *authors = [NSMutableArray array];
    NSMutableString *curFirst = [NSMutableString string];
    NSMutableString *curMiddle = [NSMutableString string];
    NSMutableString *curLast = [NSMutableString string];
    NSMutableString *curNick = [NSMutableString string];
    __block NSString *coverId = nil;
    __block NSString *seriesName = nil;
    __block double seriesIndex = 0.0;

    K93FB2ScanXML(xml, len,
    ^(const char *tag, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tag, "description") == 0) {
            inDesc = !isClosing;
            return;
        }
        if (!inDesc) return;

        if (strcmp(tag, "title-info") == 0) {
            inTitleInfo = !isClosing;
            return;
        }
        if (!inTitleInfo) return;

        if (strcmp(tag, "author") == 0) {
            if (!isClosing && !isSelfClosing) {
                inAuthor = YES;
                [curFirst setString:@""];
                [curMiddle setString:@""];
                [curLast setString:@""];
                [curNick setString:@""];
            } else if (isClosing) {
                inAuthor = NO;
                NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
                NSString *f = [curFirst stringByTrimmingCharactersInSet:ws];
                NSString *m = [curMiddle stringByTrimmingCharactersInSet:ws];
                NSString *l = [curLast stringByTrimmingCharactersInSet:ws];
                NSString *nk = [curNick stringByTrimmingCharactersInSet:ws];
                NSMutableArray<NSString *> *parts = [NSMutableArray array];
                if (f.length > 0) [parts addObject:f];
                if (m.length > 0) [parts addObject:m];
                if (l.length > 0) [parts addObject:l];
                NSString *full = [parts componentsJoinedByString:@" "];
                if (full.length == 0 && nk.length > 0) full = nk;
                if (full.length > 0) [authors addObject:full];
            }
            return;
        }

        if (strcmp(tag, "coverpage") == 0) {
            inCoverpage = !isClosing;
            return;
        }

        if (inCoverpage && strcmp(tag, "image") == 0 && !isClosing && coverId == nil) {
            NSString *href = K93FB2FindHrefAttr(rawTag, rawLen);
            coverId = K93FB2CleanRefId(href);
            return;
        }

        if (strcmp(tag, "sequence") == 0 && !isClosing && seriesName.length == 0) {
            NSString *seqName = K93FB2Attr(rawTag, rawLen, "name");
            if (seqName.length > 0) {
                NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
                NSString *clean = [K93FB2CollapseWhitespace(seqName) stringByTrimmingCharactersInSet:ws];
                if (clean.length > 0) {
                    seriesName = clean;
                    NSString *seqNum = K93FB2Attr(rawTag, rawLen, "number");
                    if (seqNum.length > 0) {
                        double num = [seqNum doubleValue];
                        if (num > 0.0) seriesIndex = num;
                    }
                }
            }
            return;
        }

        if (isSelfClosing) return;

        if (!isClosing) {
            if (strcmp(tag, "book-title") == 0 && bookTitle.length == 0) captureField = 1;
            else if (inAuthor && strcmp(tag, "first-name") == 0) captureField = 2;
            else if (inAuthor && strcmp(tag, "middle-name") == 0) captureField = 3;
            else if (inAuthor && strcmp(tag, "last-name") == 0) captureField = 4;
            else if (inAuthor && strcmp(tag, "nickname") == 0) captureField = 5;
            else if (strcmp(tag, "lang") == 0 && langBuf.length == 0) captureField = 6;
        } else {
            captureField = 0;
        }
    },
    ^(const char *text, size_t tlen) {
        if (captureField == 0) return;
        NSString *dec = K93FB2DecodeEntities(text, tlen);
        switch (captureField) {
            case 1: [bookTitle appendString:dec]; break;
            case 2: [curFirst appendString:dec]; break;
            case 3: [curMiddle appendString:dec]; break;
            case 4: [curLast appendString:dec]; break;
            case 5: [curNick appendString:dec]; break;
            case 6: [langBuf appendString:dec]; break;
            default: break;
        }
    });

    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *finalTitle = [K93FB2CollapseWhitespace(bookTitle) stringByTrimmingCharactersInSet:ws];
    NSString *finalAuthor = [authors componentsJoinedByString:@", "];
    NSString *finalLang = [langBuf stringByTrimmingCharactersInSet:ws];

    if (outTitle) *outTitle = finalTitle;
    if (outAuthor) *outAuthor = finalAuthor;
    if (outLang) *outLang = finalLang;
    if (outCoverId) *outCoverId = coverId;
    if (outSeriesName) *outSeriesName = seriesName ?: @"";
    if (outSeriesIndex) *outSeriesIndex = seriesIndex;
}

@implementation K93FB2Parser

+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData {
    if (outCoverData) *outCoverData = nil;
    BOOL isZip = NO;
    NSData *rawData = K93FB2LoadRawData(filePath, &isZip, NULL);
    if (rawData.length == 0) {
        return @{ @"title": @"", @"author": @"", @"language": @"" };
    }

    /* Convert UTF-16 whole buffer if needed, otherwise slice <description> in raw bytes */
    int detectedCP = k93_detect_codepage((const uint8_t *)rawData.bytes, rawData.length);
    NSData *scanData = rawData;
    if (detectedCP == K93CodepageUTF16LE || detectedCP == K93CodepageUTF16BE) {
        NSString *u = [K93TextEncoding decodeData:rawData];
        scanData = [u dataUsingEncoding:NSUTF8StringEncoding] ?: rawData;
    }

    char declaredCS[64];
    NSString *declaredCharset = nil;
    if (k93_extract_declared_charset((const uint8_t *)scanData.bytes, scanData.length, declaredCS, sizeof(declaredCS))) {
        declaredCharset = [NSString stringWithUTF8String:declaredCS];
    }

    /* Locate </description> so we only decode the header slice */
    const char *buf = (const char *)scanData.bytes;
    size_t len = scanData.length;
    size_t descEnd = MIN(len, (size_t)65536U);
    for (size_t i = 0; i + 14 <= len; i++) {
        if (buf[i] == '<' && buf[i + 1] == '/' && K93FB2StrCaseEqN(buf + i + 2, "description>", 12)) {
            descEnd = i + 14;
            break;
        }
    }

    NSData *descSlice = [NSData dataWithBytesNoCopy:(void *)buf length:descEnd freeWhenDone:NO];
    NSString *descUTF8 = (declaredCharset.length > 0)
        ? [K93TextEncoding decodeData:descSlice declaredCharset:declaredCharset]
        : [K93TextEncoding decodeBytes:(const uint8_t *)buf length:descEnd codepage:detectedCP];

    NSData *utf8Data = [descUTF8 dataUsingEncoding:NSUTF8StringEncoding];
    NSString *title = nil, *author = nil, *lang = nil, *coverId = nil, *seriesName = nil;
    double seriesIndex = 0.0;
    if (utf8Data.length > 0) {
        K93FB2ParseDescriptionUTF8((const char *)utf8Data.bytes, utf8Data.length,
                                   &title, &author, &lang, &coverId, &seriesName, &seriesIndex);
    }

    if (outCoverData && coverId.length > 0) {
        *outCoverData = K93FB2ExtractSingleBinary(scanData, coverId);
    }

    NSMutableDictionary *meta = [NSMutableDictionary dictionaryWithDictionary:@{
        @"title": title ?: @"",
        @"author": author ?: @"",
        @"language": lang ?: @""
    }];
    if (seriesName.length > 0) {
        meta[@"seriesName"] = seriesName;
    }
    if (seriesIndex > 0.0) {
        meta[@"seriesIndex"] = @(seriesIndex);
    }
    return meta;
}

#pragma mark - Full FB2 Parser

+ (K93TextDocument *)parseFB2AtPath:(NSString *)filePath error:(NSError **)error {
    BOOL isZip = NO;
    NSData *rawData = K93FB2LoadRawData(filePath, &isZip, error);
    if (rawData.length == 0) {
        if (error && *error == nil) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:6
                                     userInfo:@{ NSLocalizedDescriptionKey: @"FB2 file is empty or unreadable." }];
        }
        return nil;
    }

    /* Normalize UTF-16 to UTF-8 bytes up front if needed */
    int detectedCP = k93_detect_codepage((const uint8_t *)rawData.bytes, rawData.length);
    BOOL isUTF16 = (detectedCP == K93CodepageUTF16LE || detectedCP == K93CodepageUTF16BE);
    NSData *workingRaw = rawData;
    if (isUTF16) {
        NSString *u = [K93TextEncoding decodeData:rawData];
        workingRaw = [u dataUsingEncoding:NSUTF8StringEncoding] ?: rawData;
    }

    /* Index <binary> ranges and strip base64 blobs before text decoding */
    NSMutableDictionary<NSString *, K93FB2BinaryRange *> *binaryRanges = [NSMutableDictionary dictionary];
    /* For ZIP or UTF-16, keep decoded images up to 8 MB in dictionary; for plain FB2, decode lazily from disk! */
    NSMutableDictionary<NSString *, NSData *> *eagerBinaries = (isZip || isUTF16) ? [NSMutableDictionary dictionary] : nil;
    const NSUInteger kEagerBinaryCap = 8U * 1024U * 1024U;
    NSData *xmlNoBinaries = K93FB2StripAndIndexBinaries(workingRaw, binaryRanges, eagerBinaries, kEagerBinaryCap);

    /* Decode stripped XML text using K93TextEncoding */
    NSString *xmlStr = [K93TextEncoding decodeData:xmlNoBinaries];
    NSData *utf8XML = [xmlStr dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8XML.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:7
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Failed to decode FB2 XML text." }];
        }
        return nil;
    }

    const char *xmlBuf = (const char *)utf8XML.bytes;
    size_t xmlLen = utf8XML.length;

    /* 1. Extract metadata from <description><title-info> */
    NSString *metaTitle = nil, *metaAuthor = nil, *metaLang = nil, *coverId = nil, *metaSeries = nil;
    double metaSeriesIndex = 0.0;
    K93FB2ParseDescriptionUTF8(xmlBuf, xmlLen, &metaTitle, &metaAuthor, &metaLang, &coverId, &metaSeries, &metaSeriesIndex);

    NSString *fallbackTitle = filePath.lastPathComponent;
    if ([fallbackTitle.lowercaseString hasSuffix:@".fb2.zip"]) {
        fallbackTitle = [fallbackTitle substringToIndex:fallbackTitle.length - 8];
    } else {
        fallbackTitle = [fallbackTitle stringByDeletingPathExtension];
    }
    fallbackTitle = [fallbackTitle stringByReplacingOccurrencesOfString:@"_" withString:@" "];

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = (metaTitle.length > 0) ? metaTitle : (fallbackTitle.length > 0 ? fallbackTitle : @"FB2 Book");
    doc.author = metaAuthor ?: @"";
    doc.language = metaLang ?: @"";
    doc.seriesName = metaSeries ?: @"";
    doc.seriesIndex = metaSeriesIndex;
    doc.coverImageHref = coverId;

    /* Decode cover image immediately if present */
    if (coverId.length > 0) {
        NSData *coverData = eagerBinaries[coverId] ?: eagerBinaries[coverId.lowercaseString];
        if (coverData == nil) {
            K93FB2BinaryRange *rng = binaryRanges[coverId] ?: binaryRanges[coverId.lowercaseString];
            if (rng != nil) {
                coverData = K93FB2DecodeBinaryFromData(workingRaw, rng);
            }
        }
        doc.coverImageData = coverData;
    }

    /* Configure memory-conscious lazy resourceLoader for inline images */
    if (binaryRanges.count > 0) {
        NSDictionary<NSString *, K93FB2BinaryRange *> *rangesCopy = [binaryRanges copy];
        NSDictionary<NSString *, NSData *> *eagerCopy = [eagerBinaries copy];
        NSString *pathCopy = [filePath copy];
        BOOL zipCopy = isZip;
        BOOL utf16Copy = isUTF16;
        NSCache *imgCache = [[NSCache alloc] init];
        imgCache.countLimit = 12;
        imgCache.totalCostLimit = 6 * 1024 * 1024;

        doc.resourceLoader = ^NSData *(NSString *href) {
            NSString *key = K93FB2CleanRefId(href);
            if (key.length == 0) return nil;
            NSString *lkey = key.lowercaseString;

            NSData *cached = [imgCache objectForKey:lkey];
            if (cached != nil) return cached;

            if (eagerCopy != nil) {
                NSData *hit = eagerCopy[key] ?: eagerCopy[lkey];
                if (hit != nil) return hit;
            }

            K93FB2BinaryRange *rng = rangesCopy[key] ?: rangesCopy[lkey];
            if (rng == nil) return nil;

            NSData *decoded = nil;
            if (!zipCopy && !utf16Copy) {
                decoded = K93FB2DecodeBinaryFromFile(pathCopy, rng);
            } else {
                BOOL tmpZip = NO;
                NSData *reloaded = K93FB2LoadRawData(pathCopy, &tmpZip, NULL);
                if (utf16Copy && reloaded.length > 0) {
                    NSString *u = [K93TextEncoding decodeData:reloaded];
                    reloaded = [u dataUsingEncoding:NSUTF8StringEncoding];
                }
                decoded = K93FB2DecodeBinaryFromData(reloaded, rng);
            }
            if (decoded.length > 0) {
                [imgCache setObject:decoded forKey:lkey cost:decoded.length];
            }
            return decoded;
        };
    }

    /* 2. Parse <body> elements into chapters & TOC */
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray array];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray array];
    NSMutableArray<K93TOCItem *> *subtitleTOC = [NSMutableArray array];

    NSMutableArray<K93TextBlock *> *curBlocks = [NSMutableArray array];
    __block NSString *curChapterTitle = doc.title;
    __block NSInteger curChapterLevel = 0;
    __block NSInteger curChapterPart = 1;
    __block NSUInteger curChapterChars = 0;
    __block BOOL curChapterHasTOC = NO;
    __block NSInteger sectionCountTotal = 0;
    const NSUInteger kChapterSoftLimit = 32768U;
    const NSUInteger kSubtitleSplitLimit = 16384U;

    /* State variables */
    __block BOOL inBody = NO;
    __block BOOL inNotesBody = NO;
    __block NSInteger sectionDepth = 0;
    __block NSInteger titleDepth = 0;
    __block NSInteger epigraphDepth = 0;
    __block NSInteger citeDepth = 0;
    __block NSInteger poemDepth = 0;
    __block NSInteger stanzaDepth = 0;
    __block BOOL inP = NO;
    __block BOOL inV = NO;
    __block BOOL inSubtitle = NO;
    __block BOOL inTextAuthor = NO;
    __block NSInteger strongDepth = 0;
    __block NSInteger emDepth = 0;
    __block NSInteger codeDepth = 0;
    __block NSInteger linkDepth = 0;
    __block NSString *curLinkHref = nil;

    NSMutableString *curText = [NSMutableString string];
    NSMutableArray<K93InlineSpan *> *curSpans = [NSMutableArray array];
    NSMutableArray<NSString *> *titleLines = [NSMutableArray array];
    NSMutableString *stanzaText = [NSMutableString string];
    NSMutableArray<K93InlineSpan *> *stanzaSpans = [NSMutableArray array];

    void (^flushChapter)(NSString *, NSInteger, BOOL) = ^(NSString *nextTitle, NSInteger nextLevel, BOOL isContinuation) {
        if (curBlocks.count > 0) {
            K93TextChapter *ch = [[K93TextChapter alloc] init];
            ch.index = (NSInteger)chapters.count;
            if (curChapterPart > 1 && curChapterTitle.length > 0) {
                ch.title = [NSString stringWithFormat:@"%@ (%ld)", curChapterTitle, (long)curChapterPart];
            } else {
                ch.title = (curChapterTitle.length > 0) ? curChapterTitle : doc.title;
            }
            ch.blocks = [curBlocks copy];
            [chapters addObject:ch];

            if (!curChapterHasTOC && !isContinuation) {
                K93TOCItem *item = [[K93TOCItem alloc] init];
                item.title = ch.title;
                item.chapterIndex = ch.index;
                item.pageIndex = -1;
                item.level = curChapterLevel;
                [toc addObject:item];
            }

            [curBlocks removeAllObjects];
            curChapterChars = 0;
        }
        if (isContinuation) {
            curChapterPart++;
            curChapterHasTOC = YES; /* Don't add "(2)" continuations to TOC */
        } else {
            curChapterPart = 1;
            curChapterHasTOC = NO;
            if (nextTitle.length > 0) curChapterTitle = nextTitle;
            curChapterLevel = MAX(0, nextLevel);
        }
    };

    void (^maybeSplitHugeChapter)(void) = ^{
        if (curChapterChars >= kChapterSoftLimit && curBlocks.count > 0) {
            flushChapter(curChapterTitle, curChapterLevel, YES);
        }
    };

    void (^appendBlock)(K93TextBlock *) = ^(K93TextBlock *blk) {
        if (blk == nil) return;
        if (blk.type == K93TextBlockHorizontalRule) {
            if (curBlocks.count == 0 || curBlocks.lastObject.type == K93TextBlockHorizontalRule) {
                return; /* Avoid leading or duplicate blank lines */
            }
        }
        [curBlocks addObject:blk];
        curChapterChars += blk.text.length;
    };

    K93FB2ScanXML(xmlBuf, xmlLen,
    ^(const char *tag, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tag, "body") == 0) {
            if (!isClosing && !isSelfClosing) {
                if (curBlocks.count > 0) {
                    flushChapter(doc.title, 0, NO);
                }
                inBody = YES;
                NSString *bname = K93FB2Attr(rawTag, rawLen, "name");
                inNotesBody = (bname != nil && [bname.lowercaseString isEqualToString:@"notes"]);
                if (inNotesBody) {
                    curChapterTitle = @"Notes";
                    curChapterLevel = 0;
                    curChapterPart = 1;
                    curChapterHasTOC = NO;
                }
            } else if (isClosing) {
                if (curBlocks.count > 0) {
                    flushChapter(doc.title, 0, NO);
                }
                inBody = NO;
                inNotesBody = NO;
                sectionDepth = 0;
            }
            return;
        }
        if (!inBody) return;

        /* <section> */
        if (strcmp(tag, "section") == 0) {
            if (!isClosing && !isSelfClosing) {
                sectionCountTotal++;
                if (curBlocks.count > 0) {
                    flushChapter(doc.title, sectionDepth, NO);
                }
                sectionDepth++;
                curChapterLevel = MAX(0, sectionDepth - 1);
                curChapterPart = 1;
                curChapterHasTOC = NO;
                if (inNotesBody) {
                    NSString *secId = K93FB2Attr(rawTag, rawLen, "id");
                    if (secId.length > 0) curChapterTitle = secId;
                }
            } else if (isClosing) {
                if (curBlocks.count > 0) {
                    flushChapter(doc.title, MAX(0, sectionDepth - 2), NO);
                }
                if (sectionDepth > 0) sectionDepth--;
            }
            return;
        }

        /* <title> */
        if (strcmp(tag, "title") == 0) {
            if (!isClosing && !isSelfClosing) {
                titleDepth++;
                [titleLines removeAllObjects];
            } else if (isClosing && titleDepth > 0) {
                titleDepth--;
                if (titleDepth == 0 && titleLines.count > 0) {
                    NSString *joined = [titleLines componentsJoinedByString:@" - "];
                    NSString *blockText = [titleLines componentsJoinedByString:@"\n"];
                    K93TextBlock *blk = [[K93TextBlock alloc] init];
                    if (poemDepth > 0) {
                        blk.type = K93TextBlockHeading3;
                    } else if (sectionDepth <= 1) {
                        blk.type = K93TextBlockHeading1;
                    } else if (sectionDepth == 2) {
                        blk.type = K93TextBlockHeading2;
                    } else {
                        blk.type = K93TextBlockHeading3;
                    }
                    blk.text = blockText;
                    appendBlock(blk);

                    if (poemDepth == 0 && joined.length > 0) {
                        curChapterTitle = joined;
                        if (!curChapterHasTOC) {
                            K93TOCItem *item = [[K93TOCItem alloc] init];
                            item.title = joined;
                            item.chapterIndex = (NSInteger)chapters.count;
                            item.pageIndex = -1;
                            item.level = MAX(0, sectionDepth - 1);
                            [toc addObject:item];
                            curChapterHasTOC = YES;
                        }
                    }
                    [titleLines removeAllObjects];
                }
            }
            return;
        }

        /* <epigraph>, <cite>, <poem>, <stanza> */
        if (strcmp(tag, "epigraph") == 0) {
            if (!isClosing && !isSelfClosing) epigraphDepth++;
            else if (isClosing && epigraphDepth > 0) epigraphDepth--;
            return;
        }
        if (strcmp(tag, "cite") == 0) {
            if (!isClosing && !isSelfClosing) citeDepth++;
            else if (isClosing && citeDepth > 0) citeDepth--;
            return;
        }
        if (strcmp(tag, "poem") == 0) {
            if (!isClosing && !isSelfClosing) poemDepth++;
            else if (isClosing && poemDepth > 0) poemDepth--;
            return;
        }
        if (strcmp(tag, "stanza") == 0) {
            if (!isClosing && !isSelfClosing) {
                stanzaDepth++;
                [stanzaText setString:@""];
                [stanzaSpans removeAllObjects];
            } else if (isClosing && stanzaDepth > 0) {
                stanzaDepth--;
                if (stanzaText.length > 0) {
                    K93TextBlock *blk = [[K93TextBlock alloc] init];
                    blk.type = K93TextBlockBlockquote;
                    blk.text = [stanzaText copy];
                    blk.spans = [stanzaSpans copy];
                    appendBlock(blk);
                    maybeSplitHugeChapter();
                    [stanzaText setString:@""];
                    [stanzaSpans removeAllObjects];
                }
            }
            return;
        }

        /* <empty-line/> */
        if (strcmp(tag, "empty-line") == 0) {
            if (!isClosing && titleDepth == 0) {
                K93TextBlock *hr = [[K93TextBlock alloc] init];
                hr.type = K93TextBlockHorizontalRule;
                hr.text = @"";
                appendBlock(hr);
                maybeSplitHugeChapter();
            }
            return;
        }

        /* <image l:href="#id" alt="..."/> */
        if (strcmp(tag, "image") == 0 && !isClosing) {
            NSString *href = K93FB2FindHrefAttr(rawTag, rawLen);
            NSString *imgId = K93FB2CleanRefId(href);
            if (imgId.length > 0) {
                /* If inline inside <p>, flush preceding paragraph text first */
                if (inP && curText.length > 0) {
                    NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                    if (t.length > 0) {
                        K93TextBlock *pblk = [[K93TextBlock alloc] init];
                        pblk.type = (epigraphDepth > 0 || citeDepth > 0) ? K93TextBlockBlockquote : K93TextBlockParagraph;
                        pblk.text = t;
                        pblk.spans = [curSpans copy];
                        appendBlock(pblk);
                    }
                    [curText setString:@""];
                    [curSpans removeAllObjects];
                }
                K93TextBlock *imgBlk = [[K93TextBlock alloc] init];
                imgBlk.type = K93TextBlockImage;
                imgBlk.imageHref = imgId;
                imgBlk.imageAlt = K93FB2Attr(rawTag, rawLen, "alt") ?: @"";
                appendBlock(imgBlk);
            }
            return;
        }

        /* <subtitle> */
        if (strcmp(tag, "subtitle") == 0) {
            if (!isClosing && !isSelfClosing) {
                inSubtitle = YES;
                [curText setString:@""];
                [curSpans removeAllObjects];
            } else if (isClosing && inSubtitle) {
                inSubtitle = NO;
                NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                if (t.length > 0) {
                    /* Split large single-section books cleanly at subtitles */
                    if (curChapterChars >= kSubtitleSplitLimit && curBlocks.count > 0) {
                        flushChapter(t, MAX(1, curChapterLevel), NO);
                        curChapterHasTOC = YES; /* Handled via subtitleTOC or section TOC */
                    }
                    K93TextBlock *blk = [[K93TextBlock alloc] init];
                    blk.type = (sectionDepth <= 1) ? K93TextBlockHeading2 : K93TextBlockHeading3;
                    blk.text = t;
                    blk.spans = [curSpans copy];
                    appendBlock(blk);

                    K93TOCItem *subItem = [[K93TOCItem alloc] init];
                    subItem.title = t;
                    subItem.chapterIndex = (NSInteger)chapters.count;
                    subItem.pageIndex = -1;
                    subItem.level = 1;
                    [subtitleTOC addObject:subItem];
                }
                [curText setString:@""];
                [curSpans removeAllObjects];
            }
            return;
        }

        /* <text-author> */
        if (strcmp(tag, "text-author") == 0) {
            if (!isClosing && !isSelfClosing) {
                inTextAuthor = YES;
                [curText setString:@""];
                [curSpans removeAllObjects];
            } else if (isClosing && inTextAuthor) {
                inTextAuthor = NO;
                NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                if (t.length > 0) {
                    K93TextBlock *blk = [[K93TextBlock alloc] init];
                    blk.type = K93TextBlockBlockquote;
                    blk.text = t;
                    if (curSpans.count == 0) {
                        K93InlineSpan *it = [[K93InlineSpan alloc] init];
                        it.range = NSMakeRange(0, t.length);
                        it.style = K93InlineStyleItalic;
                        blk.spans = @[ it ];
                    } else {
                        blk.spans = [curSpans copy];
                    }
                    appendBlock(blk);
                }
                [curText setString:@""];
                [curSpans removeAllObjects];
            }
            return;
        }

        /* <v> (verse line inside <stanza>) */
        if (strcmp(tag, "v") == 0) {
            if (!isClosing && !isSelfClosing) {
                inV = YES;
                [curText setString:@""];
                [curSpans removeAllObjects];
            } else if (isClosing && inV) {
                inV = NO;
                NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                if (t.length > 0) {
                    if (stanzaDepth > 0) {
                        if (stanzaText.length > 0) [stanzaText appendString:@"\n"];
                        NSUInteger offset = stanzaText.length;
                        [stanzaText appendString:t];
                        for (K93InlineSpan *sp in curSpans) {
                            K93InlineSpan *shifted = [[K93InlineSpan alloc] init];
                            shifted.range = NSMakeRange(offset + sp.range.location, sp.range.length);
                            shifted.style = sp.style;
                            shifted.linkHref = sp.linkHref;
                            [stanzaSpans addObject:shifted];
                        }
                    } else {
                        K93TextBlock *blk = [[K93TextBlock alloc] init];
                        blk.type = K93TextBlockBlockquote;
                        blk.text = t;
                        blk.spans = [curSpans copy];
                        appendBlock(blk);
                        maybeSplitHugeChapter();
                    }
                }
                [curText setString:@""];
                [curSpans removeAllObjects];
            }
            return;
        }

        /* <p> */
        if (strcmp(tag, "p") == 0) {
            if (!isClosing && !isSelfClosing) {
                inP = YES;
                [curText setString:@""];
                [curSpans removeAllObjects];
            } else if (isClosing && inP) {
                inP = NO;
                NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                if (t.length > 0) {
                    if (titleDepth > 0) {
                        [titleLines addObject:t];
                    } else {
                        K93TextBlock *blk = [[K93TextBlock alloc] init];
                        blk.type = (epigraphDepth > 0 || citeDepth > 0)
                            ? K93TextBlockBlockquote
                            : K93TextBlockParagraph;
                        blk.text = t;
                        blk.spans = [curSpans copy];
                        appendBlock(blk);
                        maybeSplitHugeChapter();
                    }
                }
                [curText setString:@""];
                [curSpans removeAllObjects];
            }
            return;
        }

        /* Inline style tags */
        if (strcmp(tag, "strong") == 0) {
            if (!isClosing && !isSelfClosing) strongDepth++;
            else if (isClosing && strongDepth > 0) strongDepth--;
        } else if (strcmp(tag, "emphasis") == 0) {
            if (!isClosing && !isSelfClosing) emDepth++;
            else if (isClosing && emDepth > 0) emDepth--;
        } else if (strcmp(tag, "code") == 0) {
            if (!isClosing && !isSelfClosing) codeDepth++;
            else if (isClosing && codeDepth > 0) codeDepth--;
        } else if (strcmp(tag, "a") == 0) {
            if (!isClosing && !isSelfClosing) {
                linkDepth++;
                curLinkHref = K93FB2FindHrefAttr(rawTag, rawLen);
            } else if (isClosing && linkDepth > 0) {
                linkDepth--;
                if (linkDepth == 0) curLinkHref = nil;
            }
        }
    },
    ^(const char *text, size_t tlen) {
        if (!inBody) return;
        if (!(inP || inV || inSubtitle || inTextAuthor)) return;

        NSString *dec = K93FB2DecodeEntities(text, tlen);
        K93InlineStyleMask mask = K93InlineStyleNone;
        if (strongDepth > 0) mask |= K93InlineStyleBold;
        if (emDepth > 0) mask |= K93InlineStyleItalic;
        if (codeDepth > 0) mask |= K93InlineStyleCode;
        if (linkDepth > 0) mask |= K93InlineStyleUnderline;

        K93FB2AppendInlineText(curText, curSpans, dec, mask, (linkDepth > 0 ? curLinkHref : nil));
    });

    /* Flush any trailing chapter */
    if (curBlocks.count > 0 || chapters.count == 0) {
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)chapters.count;
        if (curChapterPart > 1 && curChapterTitle.length > 0) {
            ch.title = [NSString stringWithFormat:@"%@ (%ld)", curChapterTitle, (long)curChapterPart];
        } else {
            ch.title = (curChapterTitle.length > 0) ? curChapterTitle : doc.title;
        }
        ch.blocks = [curBlocks copy];
        [chapters addObject:ch];
        if (toc.count == 0) {
            K93TOCItem *item = [[K93TOCItem alloc] init];
            item.title = ch.title;
            item.chapterIndex = ch.index;
            item.pageIndex = -1;
            item.level = 0;
            [toc addObject:item];
        }
    }

    /* If the book had only 0-1 real <section>s but multiple <subtitle>s, enrich TOC with subtitles */
    if (sectionCountTotal <= 1 && subtitleTOC.count > 1) {
        NSMutableArray<K93TOCItem *> *merged = [NSMutableArray arrayWithArray:toc];
        for (K93TOCItem *sub in subtitleTOC) {
            if (sub.chapterIndex >= 0 && sub.chapterIndex < (NSInteger)chapters.count) {
                [merged addObject:sub];
            }
        }
        toc = merged;
    }

    doc.chapters = chapters;
    doc.tableOfContents = toc;
    return doc;
}

#pragma mark - Fast Lazy FB2 Parser (v0.3.0)

static const char *K93FB2FindTagByteCI(const char *buf, size_t len, size_t from, const char *needle) {
    size_t nlen = strlen(needle);
    if (from + nlen > len) return NULL;
    for (size_t i = from; i + nlen <= len; i++) {
        if (buf[i] != '<') continue;
        if (K93FB2StrCaseEqN(buf + i, needle, nlen)) {
            return buf + i;
        }
    }
    return NULL;
}

static BOOL K93FB2SliceHasContentTag(const char *buf, size_t len) {
    for (size_t i = 0; i + 2 < len; i++) {
        if (buf[i] != '<') continue;
        char c1 = (char)tolower((unsigned char)buf[i + 1]);
        char c2 = (char)tolower((unsigned char)buf[i + 2]);
        if ((c1 == 'p' && (c2 == '>' || c2 == ' ' || c2 == '\t' || c2 == '\n' || c2 == '\r')) ||
            (c1 == 'v' && (c2 == '>' || c2 == ' ')) ||
            (c1 == 'i' && c2 == 'm') ||
            (c1 == 't' && c2 == 'i') ||
            (c1 == 's' && c2 == 'u')) {
            return YES;
        }
    }
    return NO;
}

static void K93FB2AppendByteSliceSubsplit(const char *buf,
                                          size_t start,
                                          size_t end,
                                          NSInteger level,
                                          NSMutableArray<NSValue *> *ranges,
                                          NSMutableArray<NSNumber *> *levels) {
    if (start >= end || !K93FB2SliceHasContentTag(buf + start, end - start)) return;
    const size_t kMaxBytes = 20 * 1024;
    while (start < end) {
        while (start < end && ((unsigned char)buf[start] <= 0x20u)) start++;
        if (start >= end) break;
        size_t rem = end - start;
        if (rem <= kMaxBytes) {
            [ranges addObject:[NSValue valueWithRange:NSMakeRange(start, rem)]];
            [levels addObject:@(level)];
            break;
        }
        size_t target = start + kMaxBytes;
        size_t splitAt = target;
        size_t searchEnd = MIN(end, target + 8192);
        const char *pClose = K93FB2FindTagByteCI(buf, searchEnd, target, "</p>");
        if (pClose) {
            splitAt = (size_t)(pClose - buf) + 4;
        } else {
            const char *stClose = K93FB2FindTagByteCI(buf, searchEnd, target, "</stanza>");
            if (stClose) {
                splitAt = (size_t)(stClose - buf) + 9;
            } else {
                const char *gt = (const char *)memchr(buf + target, '>', searchEnd - target);
                if (gt) splitAt = (size_t)(gt - buf) + 1;
            }
        }
        while (splitAt < end && (((unsigned char)buf[splitAt]) & 0xC0u) == 0x80u) {
            splitAt++;
        }
        if (splitAt <= start) splitAt = MIN(end, start + kMaxBytes);
        [ranges addObject:[NSValue valueWithRange:NSMakeRange(start, splitAt - start)]];
        [levels addObject:@(level)];
        start = splitAt;
    }
}

static NSString *K93FB2PeekSliceTitle(const char *buf,
                                      NSRange range,
                                      int codepage,
                                      NSString *declaredCharset,
                                      NSInteger chapterNum,
                                      NSString *docTitle) {
    if (range.length == 0) return [NSString stringWithFormat:@"Chapter %ld", (long)chapterNum];
    const char *p = buf + range.location;
    size_t probe = MIN(range.length, (size_t)2048);

    const char *tOpen = K93FB2FindTagByteCI(p, probe, 0, "<title");
    if (tOpen) {
        size_t off = (size_t)(tOpen - p);
        const char *gt = (const char *)memchr(tOpen, '>', probe - off);
        if (gt) {
            size_t contentStart = (size_t)(gt - p) + 1;
            const char *tClose = K93FB2FindTagByteCI(p, probe, contentStart, "</title>");
            if (tClose && (size_t)(tClose - p) > contentStart) {
                size_t contentLen = (size_t)(tClose - p) - contentStart;
                if (contentLen > 512) contentLen = 512;
                char clean[520];
                size_t outLen = 0;
                BOOL inTag = NO;
                BOOL lastWs = YES;
                for (size_t i = 0; i < contentLen && outLen + 1 < sizeof(clean); i++) {
                    char c = p[contentStart + i];
                    if (c == '<') {
                        inTag = YES;
                        if (!lastWs && outLen > 0) {
                            clean[outLen++] = ' ';
                            lastWs = YES;
                        }
                        continue;
                    }
                    if (c == '>') { inTag = NO; continue; }
                    if (!inTag) {
                        if (c == '\r' || c == '\n' || c == '\t' || c == ' ') {
                            if (!lastWs && outLen > 0) {
                                clean[outLen++] = ' ';
                                lastWs = YES;
                            }
                        } else {
                            clean[outLen++] = c;
                            lastWs = NO;
                        }
                    }
                }
                while (outLen > 0 && clean[outLen - 1] == ' ') outLen--;
                if (outLen > 0) {
                    NSData *slice = [NSData dataWithBytesNoCopy:clean length:outLen freeWhenDone:NO];
                    NSString *decoded = (declaredCharset.length > 0)
                        ? [K93TextEncoding decodeData:slice declaredCharset:declaredCharset]
                        : [K93TextEncoding decodeBytes:(const uint8_t *)clean length:outLen codepage:codepage];
                    NSData *u8 = [decoded dataUsingEncoding:NSUTF8StringEncoding];
                    if (u8.length > 0) {
                        decoded = K93FB2DecodeEntities((const char *)u8.bytes, u8.length);
                    }
                    decoded = [decoded stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (decoded.length > 0 && decoded.length <= 140) {
                        return decoded;
                    }
                }
            }
        }
    }
    if (chapterNum == 1 && docTitle.length > 0) return docTitle;
    return [NSString stringWithFormat:@"Chapter %ld", (long)chapterNum];
}

static NSArray<K93TextBlock *> *K93FB2ParseSliceToBlocks(NSData *xmlNoBinaries,
                                                         NSRange range,
                                                         int codepage,
                                                         NSString *declaredCharset,
                                                         NSInteger sectionLevel) {
    if (xmlNoBinaries == nil || range.location >= xmlNoBinaries.length || range.length == 0) return @[];
    NSUInteger clampedLen = MIN(range.length, xmlNoBinaries.length - range.location);
    const uint8_t *bytes = (const uint8_t *)xmlNoBinaries.bytes + range.location;

    NSData *sliceData = [NSData dataWithBytesNoCopy:(void *)bytes length:clampedLen freeWhenDone:NO];
    NSString *decodedStr = (declaredCharset.length > 0)
        ? [K93TextEncoding decodeData:sliceData declaredCharset:declaredCharset]
        : [K93TextEncoding decodeBytes:bytes length:clampedLen codepage:codepage];
    NSData *utf8 = [decodedStr dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8.length == 0) return @[];

    NSMutableArray<K93TextBlock *> *blocks = [NSMutableArray array];
    __block NSInteger titleDepth = 0;
    __block NSInteger epigraphDepth = 0;
    __block NSInteger citeDepth = 0;
    __block NSInteger poemDepth = 0;
    __block NSInteger stanzaDepth = 0;
    __block BOOL inP = NO;
    __block BOOL inV = NO;
    __block BOOL inSubtitle = NO;
    __block BOOL inTextAuthor = NO;
    __block NSInteger strongDepth = 0;
    __block NSInteger emDepth = 0;
    __block NSInteger codeDepth = 0;
    __block NSInteger linkDepth = 0;
    __block NSString *curLinkHref = nil;

    NSMutableString *curText = [NSMutableString string];
    NSMutableArray<K93InlineSpan *> *curSpans = [NSMutableArray array];
    NSMutableArray<NSString *> *titleLines = [NSMutableArray array];
    NSMutableString *stanzaText = [NSMutableString string];
    NSMutableArray<K93InlineSpan *> *stanzaSpans = [NSMutableArray array];

    void (^appendBlock)(K93TextBlock *) = ^(K93TextBlock *blk) {
        if (!blk) return;
        if (blk.type == K93TextBlockHorizontalRule) {
            if (blocks.count == 0 || blocks.lastObject.type == K93TextBlockHorizontalRule) return;
        }
        [blocks addObject:blk];
    };

    K93FB2ScanXML((const char *)utf8.bytes, utf8.length,
    ^(const char *tag, const char *rawTag, size_t rawLen, BOOL isClosing, BOOL isSelfClosing) {
        if (strcmp(tag, "title") == 0) {
            if (!isClosing && !isSelfClosing) {
                titleDepth++;
                [titleLines removeAllObjects];
            } else if (isClosing && titleDepth > 0) {
                titleDepth--;
                if (titleDepth == 0 && titleLines.count > 0) {
                    K93TextBlock *blk = [[K93TextBlock alloc] init];
                    blk.type = (poemDepth > 0) ? K93TextBlockHeading3
                             : (sectionLevel <= 0 ? K93TextBlockHeading1
                             : (sectionLevel == 1 ? K93TextBlockHeading2 : K93TextBlockHeading3));
                    blk.text = [titleLines componentsJoinedByString:@"\n"];
                    appendBlock(blk);
                    [titleLines removeAllObjects];
                }
            }
            return;
        }
        if (strcmp(tag, "epigraph") == 0) {
            if (!isClosing && !isSelfClosing) epigraphDepth++;
            else if (isClosing && epigraphDepth > 0) epigraphDepth--;
            return;
        }
        if (strcmp(tag, "cite") == 0) {
            if (!isClosing && !isSelfClosing) citeDepth++;
            else if (isClosing && citeDepth > 0) citeDepth--;
            return;
        }
        if (strcmp(tag, "poem") == 0) {
            if (!isClosing && !isSelfClosing) poemDepth++;
            else if (isClosing && poemDepth > 0) poemDepth--;
            return;
        }
        if (strcmp(tag, "stanza") == 0) {
            if (!isClosing && !isSelfClosing) {
                stanzaDepth++;
                [stanzaText setString:@""];
                [stanzaSpans removeAllObjects];
            } else if (isClosing && stanzaDepth > 0) {
                stanzaDepth--;
                if (stanzaText.length > 0) {
                    K93TextBlock *blk = [[K93TextBlock alloc] init];
                    blk.type = K93TextBlockBlockquote;
                    blk.text = [stanzaText copy];
                    blk.spans = [stanzaSpans copy];
                    appendBlock(blk);
                    [stanzaText setString:@""];
                    [stanzaSpans removeAllObjects];
                }
            }
            return;
        }
        if (strcmp(tag, "empty-line") == 0) {
            if (!isClosing && titleDepth == 0) {
                K93TextBlock *hr = [[K93TextBlock alloc] init];
                hr.type = K93TextBlockHorizontalRule;
                hr.text = @"";
                appendBlock(hr);
            }
            return;
        }
        if (strcmp(tag, "image") == 0 && !isClosing) {
            NSString *href = K93FB2FindHrefAttr(rawTag, rawLen);
            NSString *imgId = K93FB2CleanRefId(href);
            if (imgId.length > 0) {
                if (inP && curText.length > 0) {
                    NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                    if (t.length > 0) {
                        K93TextBlock *pblk = [[K93TextBlock alloc] init];
                        pblk.type = (epigraphDepth > 0 || citeDepth > 0) ? K93TextBlockBlockquote : K93TextBlockParagraph;
                        pblk.text = t;
                        pblk.spans = [curSpans copy];
                        appendBlock(pblk);
                    }
                    [curText setString:@""];
                    [curSpans removeAllObjects];
                }
                K93TextBlock *imgBlk = [[K93TextBlock alloc] init];
                imgBlk.type = K93TextBlockImage;
                imgBlk.imageHref = imgId;
                imgBlk.imageAlt = K93FB2Attr(rawTag, rawLen, "alt") ?: @"";
                appendBlock(imgBlk);
            }
            return;
        }
        if (strcmp(tag, "subtitle") == 0) {
            if (!isClosing && !isSelfClosing) {
                inSubtitle = YES;
                [curText setString:@""];
                [curSpans removeAllObjects];
            } else if (isClosing && inSubtitle) {
                inSubtitle = NO;
                NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                if (t.length > 0) {
                    K93TextBlock *blk = [[K93TextBlock alloc] init];
                    blk.type = (sectionLevel <= 0) ? K93TextBlockHeading2 : K93TextBlockHeading3;
                    blk.text = t;
                    blk.spans = [curSpans copy];
                    appendBlock(blk);
                }
                [curText setString:@""];
                [curSpans removeAllObjects];
            }
            return;
        }
        if (strcmp(tag, "text-author") == 0) {
            if (!isClosing && !isSelfClosing) {
                inTextAuthor = YES;
                [curText setString:@""];
                [curSpans removeAllObjects];
            } else if (isClosing && inTextAuthor) {
                inTextAuthor = NO;
                NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                if (t.length > 0) {
                    K93TextBlock *blk = [[K93TextBlock alloc] init];
                    blk.type = K93TextBlockBlockquote;
                    blk.text = t;
                    if (curSpans.count == 0) {
                        K93InlineSpan *it = [[K93InlineSpan alloc] init];
                        it.range = NSMakeRange(0, t.length);
                        it.style = K93InlineStyleItalic;
                        blk.spans = @[ it ];
                    } else {
                        blk.spans = [curSpans copy];
                    }
                    appendBlock(blk);
                }
                [curText setString:@""];
                [curSpans removeAllObjects];
            }
            return;
        }
        if (strcmp(tag, "v") == 0) {
            if (!isClosing && !isSelfClosing) {
                inV = YES;
                [curText setString:@""];
                [curSpans removeAllObjects];
            } else if (isClosing && inV) {
                inV = NO;
                NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                if (t.length > 0) {
                    if (stanzaDepth > 0) {
                        if (stanzaText.length > 0) [stanzaText appendString:@"\n"];
                        NSUInteger offset = stanzaText.length;
                        [stanzaText appendString:t];
                        for (K93InlineSpan *sp in curSpans) {
                            K93InlineSpan *shifted = [[K93InlineSpan alloc] init];
                            shifted.range = NSMakeRange(offset + sp.range.location, sp.range.length);
                            shifted.style = sp.style;
                            shifted.linkHref = sp.linkHref;
                            [stanzaSpans addObject:shifted];
                        }
                    } else {
                        K93TextBlock *blk = [[K93TextBlock alloc] init];
                        blk.type = K93TextBlockBlockquote;
                        blk.text = t;
                        blk.spans = [curSpans copy];
                        appendBlock(blk);
                    }
                }
                [curText setString:@""];
                [curSpans removeAllObjects];
            }
            return;
        }
        if (strcmp(tag, "p") == 0) {
            if (!isClosing && !isSelfClosing) {
                inP = YES;
                [curText setString:@""];
                [curSpans removeAllObjects];
            } else if (isClosing && inP) {
                inP = NO;
                NSString *t = K93FB2TrimTrailingSpaces(curText, curSpans);
                if (t.length > 0) {
                    if (titleDepth > 0) {
                        [titleLines addObject:t];
                    } else {
                        K93TextBlock *blk = [[K93TextBlock alloc] init];
                        blk.type = (epigraphDepth > 0 || citeDepth > 0) ? K93TextBlockBlockquote : K93TextBlockParagraph;
                        blk.text = t;
                        blk.spans = [curSpans copy];
                        appendBlock(blk);
                    }
                }
                [curText setString:@""];
                [curSpans removeAllObjects];
            }
            return;
        }
        if (strcmp(tag, "strong") == 0) {
            if (!isClosing && !isSelfClosing) strongDepth++;
            else if (isClosing && strongDepth > 0) strongDepth--;
        } else if (strcmp(tag, "emphasis") == 0) {
            if (!isClosing && !isSelfClosing) emDepth++;
            else if (isClosing && emDepth > 0) emDepth--;
        } else if (strcmp(tag, "code") == 0) {
            if (!isClosing && !isSelfClosing) codeDepth++;
            else if (isClosing && codeDepth > 0) codeDepth--;
        } else if (strcmp(tag, "a") == 0) {
            if (!isClosing && !isSelfClosing) {
                linkDepth++;
                curLinkHref = K93FB2FindHrefAttr(rawTag, rawLen);
            } else if (isClosing && linkDepth > 0) {
                linkDepth--;
                if (linkDepth == 0) curLinkHref = nil;
            }
        }
    },
    ^(const char *text, size_t tlen) {
        if (!(inP || inV || inSubtitle || inTextAuthor)) return;
        NSString *dec = K93FB2DecodeEntities(text, tlen);
        K93InlineStyleMask mask = K93InlineStyleNone;
        if (strongDepth > 0) mask |= K93InlineStyleBold;
        if (emDepth > 0) mask |= K93InlineStyleItalic;
        if (codeDepth > 0) mask |= K93InlineStyleCode;
        if (linkDepth > 0) mask |= K93InlineStyleUnderline;
        K93FB2AppendInlineText(curText, curSpans, dec, mask, (linkDepth > 0 ? curLinkHref : nil));
    });

    return blocks;
}

+ (K93TextDocument *)parseFB2AtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error {
    BOOL isZip = NO;
    NSData *rawData = K93FB2LoadRawData(filePath, &isZip, error);
    if (rawData.length == 0) {
        if (error && *error == nil) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:6
                                     userInfo:@{ NSLocalizedDescriptionKey: @"FB2 file is empty or unreadable." }];
        }
        return nil;
    }

    int detectedCP = k93_detect_codepage((const uint8_t *)rawData.bytes, MIN(rawData.length, (size_t)65536));
    BOOL isUTF16 = (detectedCP == K93CodepageUTF16LE || detectedCP == K93CodepageUTF16BE);
    NSData *workingRaw = rawData;
    if (isUTF16) {
        NSString *u = [K93TextEncoding decodeData:rawData];
        workingRaw = [u dataUsingEncoding:NSUTF8StringEncoding] ?: rawData;
        detectedCP = K93CodepageUTF8;
    }

    char declaredCS[64];
    NSString *declaredCharset = nil;
    if (k93_extract_declared_charset((const uint8_t *)workingRaw.bytes, MIN(workingRaw.length, (size_t)4096),
                                     declaredCS, sizeof(declaredCS))) {
        declaredCharset = [NSString stringWithUTF8String:declaredCS];
    }

    /* Index <binary> ranges ONLY (skip eager base64 decoding for instant cold open!) */
    NSMutableDictionary<NSString *, K93FB2BinaryRange *> *binaryRanges = [NSMutableDictionary dictionary];
    NSData *xmlNoBinaries = K93FB2StripAndIndexBinaries(workingRaw, binaryRanges, nil, 0);
    if (xmlNoBinaries.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93FB2ErrorDomain code:7
                                     userInfo:@{ NSLocalizedDescriptionKey: @"FB2 XML content is empty." }];
        }
        return nil;
    }

    const char *buf = (const char *)xmlNoBinaries.bytes;
    size_t len = xmlNoBinaries.length;

    /* 1. Extract metadata from <description> slice only (< 64 KB) */
    size_t descEnd = MIN(len, (size_t)65536);
    const char *descClose = K93FB2FindTagByteCI(buf, len, 0, "</description>");
    if (descClose) {
        descEnd = (size_t)(descClose - buf) + 14;
    }
    NSData *descSlice = [NSData dataWithBytesNoCopy:(void *)buf length:descEnd freeWhenDone:NO];
    NSString *descStr = (declaredCharset.length > 0)
        ? [K93TextEncoding decodeData:descSlice declaredCharset:declaredCharset]
        : [K93TextEncoding decodeBytes:(const uint8_t *)buf length:descEnd codepage:detectedCP];
    NSData *descUTF8 = [descStr dataUsingEncoding:NSUTF8StringEncoding];
    NSString *metaTitle = nil, *metaAuthor = nil, *metaLang = nil, *coverId = nil, *metaSeries = nil;
    double metaSeriesIndex = 0.0;
    if (descUTF8.length > 0) {
        K93FB2ParseDescriptionUTF8((const char *)descUTF8.bytes, descUTF8.length,
                                   &metaTitle, &metaAuthor, &metaLang, &coverId, &metaSeries, &metaSeriesIndex);
    }

    NSString *fallbackTitle = filePath.lastPathComponent;
    if ([fallbackTitle.lowercaseString hasSuffix:@".fb2.zip"]) {
        fallbackTitle = [fallbackTitle substringToIndex:fallbackTitle.length - 8];
    } else {
        fallbackTitle = [fallbackTitle stringByDeletingPathExtension];
    }
    fallbackTitle = [fallbackTitle stringByReplacingOccurrencesOfString:@"_" withString:@" "];

    K93TextDocument *doc = [[K93TextDocument alloc] init];
    doc.filePath = filePath;
    doc.title = (metaTitle.length > 0) ? metaTitle : (fallbackTitle.length > 0 ? fallbackTitle : @"FB2 Book");
    doc.author = metaAuthor ?: @"";
    doc.language = metaLang ?: @"";
    doc.seriesName = metaSeries ?: @"";
    doc.seriesIndex = metaSeriesIndex;
    doc.coverImageHref = coverId;
    /* Skip base64-decoding cover image during lazy reader open (K93LibraryManager handles thumbnails). */

    if (binaryRanges.count > 0) {
        NSDictionary<NSString *, K93FB2BinaryRange *> *rangesCopy = [binaryRanges copy];
        NSString *pathCopy = [filePath copy];
        BOOL zipCopy = isZip;
        BOOL utf16Copy = isUTF16;
        NSCache *imgCache = [[NSCache alloc] init];
        imgCache.countLimit = 12;
        imgCache.totalCostLimit = 6 * 1024 * 1024;

        doc.resourceLoader = ^NSData *(NSString *href) {
            NSString *key = K93FB2CleanRefId(href);
            if (key.length == 0) return nil;
            NSString *lkey = key.lowercaseString;
            NSData *cached = [imgCache objectForKey:lkey];
            if (cached != nil) return cached;

            K93FB2BinaryRange *rng = rangesCopy[key] ?: rangesCopy[lkey];
            if (rng == nil) return nil;
            NSData *decoded = nil;
            if (!zipCopy && !utf16Copy) {
                decoded = K93FB2DecodeBinaryFromFile(pathCopy, rng);
            } else {
                BOOL tmpZip = NO;
                NSData *reloaded = K93FB2LoadRawData(pathCopy, &tmpZip, NULL);
                if (utf16Copy && reloaded.length > 0) {
                    NSString *u = [K93TextEncoding decodeData:reloaded];
                    reloaded = [u dataUsingEncoding:NSUTF8StringEncoding];
                }
                decoded = K93FB2DecodeBinaryFromData(reloaded, rng);
            }
            if (decoded.length > 0) {
                [imgCache setObject:decoded forKey:lkey cost:decoded.length];
            }
            return decoded;
        };
    }

    /* 2. Fast pure-C byte-level scan of <body> sections to create lazy chapter byte ranges */
    NSMutableArray<NSValue *> *sliceRanges = [NSMutableArray array];
    NSMutableArray<NSNumber *> *sliceLevels = [NSMutableArray array];

    size_t pos = descClose ? (size_t)(descClose - buf) + 14 : 0;
    while (pos < len) {
        const char *bodyOpen = K93FB2FindTagByteCI(buf, len, pos, "<body");
        if (!bodyOpen) break;
        const char *bodyGt = (const char *)memchr(bodyOpen, '>', len - (size_t)(bodyOpen - buf));
        if (!bodyGt) break;
        size_t bodyStart = (size_t)(bodyGt - buf) + 1;
        const char *bodyClose = K93FB2FindTagByteCI(buf, len, bodyStart, "</body>");
        size_t bodyEnd = bodyClose ? (size_t)(bodyClose - buf) : len;

        /* Scan <section> / </section> boundaries inside this <body> */
        size_t p = bodyStart;
        size_t chunkStart = bodyStart;
        NSInteger depth = 0;
        NSInteger chunkLevel = 0;

        while (p < bodyEnd) {
            const char *lt = (const char *)memchr(buf + p, '<', bodyEnd - p);
            if (!lt) break;
            size_t tagPos = (size_t)(lt - buf);
            if (tagPos + 8 <= bodyEnd && K93FB2StrCaseEqN(lt, "<section", 8)) {
                char next = (tagPos + 8 < bodyEnd) ? lt[8] : '>';
                if (next == '>' || next == ' ' || next == '\t' || next == '\r' || next == '\n') {
                    if (tagPos > chunkStart + 32) {
                        K93FB2AppendByteSliceSubsplit(buf, chunkStart, tagPos, chunkLevel, sliceRanges, sliceLevels);
                    }
                    const char *gt = (const char *)memchr(lt, '>', bodyEnd - tagPos);
                    depth++;
                    chunkLevel = MAX(0, depth - 1);
                    chunkStart = gt ? (size_t)(gt - buf) + 1 : (tagPos + 8);
                    p = chunkStart;
                    continue;
                }
            } else if (tagPos + 10 <= bodyEnd && K93FB2StrCaseEqN(lt, "</section>", 10)) {
                if (tagPos > chunkStart + 16) {
                    K93FB2AppendByteSliceSubsplit(buf, chunkStart, tagPos, chunkLevel, sliceRanges, sliceLevels);
                }
                if (depth > 0) depth--;
                chunkLevel = MAX(0, depth - 1);
                chunkStart = tagPos + 10;
                p = chunkStart;
                continue;
            }
            p = tagPos + 1;
        }
        if (bodyEnd > chunkStart + 16) {
            K93FB2AppendByteSliceSubsplit(buf, chunkStart, bodyEnd, chunkLevel, sliceRanges, sliceLevels);
        }

        pos = bodyClose ? (bodyEnd + 7) : len;
    }

    if (sliceRanges.count == 0) {
        [sliceRanges addObject:[NSValue valueWithRange:NSMakeRange(0, len)]];
        [sliceLevels addObject:@(0)];
    }

    NSInteger clampedTarget = MAX(0, MIN(targetChapter, (NSInteger)sliceRanges.count - 1));
    NSMutableArray<K93TextChapter *> *chapters = [NSMutableArray arrayWithCapacity:sliceRanges.count];
    NSMutableArray<K93TOCItem *> *toc = [NSMutableArray arrayWithCapacity:sliceRanges.count];

    for (NSUInteger i = 0; i < sliceRanges.count; i++) {
        NSRange rng = sliceRanges[i].rangeValue;
        NSInteger lvl = sliceLevels[i].integerValue;
        K93TextChapter *ch = [[K93TextChapter alloc] init];
        ch.index = (NSInteger)i;
        ch.href = [NSString stringWithFormat:@"fb2-sec-%lu", (unsigned long)i];
        ch.title = K93FB2PeekSliceTitle(buf, rng, detectedCP, declaredCharset, (NSInteger)i + 1, doc.title);
        ch.estimatedCharCount = MAX((NSUInteger)128, rng.length / 2);

        if ((NSInteger)i == clampedTarget) {
            @autoreleasepool {
                ch.blocks = K93FB2ParseSliceToBlocks(xmlNoBinaries, rng, detectedCP, declaredCharset, lvl);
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
        item.level = lvl;
        [toc addObject:item];
    }

    doc.chapters = chapters;
    doc.tableOfContents = toc;

    NSArray<NSValue *> *rangesCopy = [sliceRanges copy];
    NSArray<NSNumber *> *levelsCopy = [sliceLevels copy];
    NSString *charsetCopy = [declaredCharset copy];
    int cpCopy = detectedCP;

    doc.chapterLoader = ^NSArray<K93TextBlock *> *(NSInteger chIdx) {
        if (chIdx < 0 || (NSUInteger)chIdx >= rangesCopy.count) return @[];
        @autoreleasepool {
            return K93FB2ParseSliceToBlocks(xmlNoBinaries,
                                            rangesCopy[(NSUInteger)chIdx].rangeValue,
                                            cpCopy,
                                            charsetCopy,
                                            levelsCopy[(NSUInteger)chIdx].integerValue);
        }
    };

    return doc;
}

@end

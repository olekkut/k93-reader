#import "K93AudiobookDocument.h"
#import <CoreMedia/CoreMedia.h>
#import <math.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

@implementation K93AudioChapter

- (id)copyWithZone:(NSZone *)zone {
    K93AudioChapter *c = [[[self class] allocWithZone:zone] init];
    c.index = self.index;
    c.title = self.title;
    c.startSeconds = self.startSeconds;
    c.durationSeconds = self.durationSeconds;
    return c;
}

- (double)endSeconds {
    return self.startSeconds + (self.durationSeconds > 0 ? self.durationSeconds : 0);
}

@end

#pragma mark - Seeking-Only MP4 / M4B Chapter Fallback Parser

/*
 * Lightweight ISO-BMFF / QuickTime box reader using fseeko/fread only.
 * Skips mdat and unrelated boxes without buffering audio payloads into RAM.
 * Supports:
 *   1. QuickTime chapter tracks (moov -> trak(tref/chap) -> text/sbtl trak: mdhd, stts, stsc, stsz, stco/co64)
 *   2. Nero chapter list atom (moov -> udta -> chpl)
 */

#define K93_FOURCC(a,b,c,d) \
    (((uint32_t)(uint8_t)(a) << 24) | ((uint32_t)(uint8_t)(b) << 16) | \
     ((uint32_t)(uint8_t)(c) << 8)  |  (uint32_t)(uint8_t)(d))

#define K93_MP4_MAX_SAMPLES 10000U
#define K93_MP4_MAX_CHUNKS  10000U
#define K93_MP4_MAX_TEXT    2048U

typedef struct {
    uint32_t sampleCount;
    uint32_t sampleDelta;
} K93MP4SttsEntry;

typedef struct {
    uint32_t firstChunk;
    uint32_t samplesPerChunk;
} K93MP4StscEntry;

typedef struct {
    uint32_t trackId;
    uint32_t handlerType;
    uint32_t timescale;

    uint32_t *chapRefs;
    uint32_t chapRefCount;

    K93MP4SttsEntry *stts;
    uint32_t sttsCount;

    K93MP4StscEntry *stsc;
    uint32_t stscCount;

    uint32_t defaultSampleSize;
    uint32_t *sampleSizes;
    uint32_t sampleCount;

    uint64_t *chunkOffsets;
    uint32_t chunkCount;
} K93MP4TrackInfo;

static uint16_t k93_be16(const uint8_t *p) {
    return (uint16_t)(((uint16_t)p[0] << 8) | (uint16_t)p[1]);
}

static uint32_t k93_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8)  |  (uint32_t)p[3];
}

static uint64_t k93_be64(const uint8_t *p) {
    return ((uint64_t)k93_be32(p) << 32) | (uint64_t)k93_be32(p + 4);
}

static void k93_mp4_track_free(K93MP4TrackInfo *t) {
    if (!t) return;
    free(t->chapRefs);
    free(t->stts);
    free(t->stsc);
    free(t->sampleSizes);
    free(t->chunkOffsets);
    memset(t, 0, sizeof(*t));
}

static int k93_mp4_read_box_header(FILE *fp, int64_t pos, int64_t limit,
                                   uint32_t *outType, int64_t *outPayloadPos, int64_t *outBoxEnd) {
    if (pos < 0 || pos + 8 > limit) return 0;
    if (fseeko(fp, (off_t)pos, SEEK_SET) != 0) return 0;

    uint8_t hdr[8];
    if (fread(hdr, 1, 8, fp) != 8) return 0;

    uint32_t size32 = k93_be32(hdr);
    uint32_t type = k93_be32(hdr + 4);
    int64_t hdrSize = 8;
    int64_t boxSize = (int64_t)size32;

    if (size32 == 1) {
        if (pos + 16 > limit) return 0;
        uint8_t ext[8];
        if (fread(ext, 1, 8, fp) != 8) return 0;
        uint64_t s64 = k93_be64(ext);
        if (s64 < 16 || s64 > (uint64_t)(limit - pos)) return 0;
        boxSize = (int64_t)s64;
        hdrSize = 16;
    } else if (size32 == 0) {
        boxSize = limit - pos;
    }

    if (boxSize < hdrSize || pos + boxSize > limit) return 0;
    *outType = type;
    *outPayloadPos = pos + hdrSize;
    *outBoxEnd = pos + boxSize;
    return 1;
}

static uint8_t *k93_mp4_read_slice(FILE *fp, int64_t pos, int64_t len, size_t maxBytes) {
    if (len <= 0 || (uint64_t)len > (uint64_t)maxBytes) return NULL;
    if (fseeko(fp, (off_t)pos, SEEK_SET) != 0) return NULL;
    uint8_t *buf = (uint8_t *)malloc((size_t)len);
    if (!buf) return NULL;
    if (fread(buf, 1, (size_t)len, fp) != (size_t)len) {
        free(buf);
        return NULL;
    }
    return buf;
}

static NSString *k93_mp4_decode_text_bytes(const uint8_t *bytes, size_t len) {
    if (!bytes || len == 0) return nil;

    NSString *decoded = nil;
    if (len >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
        decoded = [[NSString alloc] initWithBytes:(bytes + 2)
                                           length:(len - 2)
                                         encoding:NSUTF16BigEndianStringEncoding];
    } else if (len >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
        decoded = [[NSString alloc] initWithBytes:(bytes + 2)
                                           length:(len - 2)
                                         encoding:NSUTF16LittleEndianStringEncoding];
    } else if (len >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        decoded = [[NSString alloc] initWithBytes:(bytes + 3)
                                           length:(len - 3)
                                         encoding:NSUTF8StringEncoding];
    } else {
        decoded = [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
        if (!decoded) {
            decoded = [[NSString alloc] initWithBytes:bytes length:len encoding:NSWindowsCP1251StringEncoding];
        }
        if (!decoded) {
            decoded = [[NSString alloc] initWithBytes:bytes length:len encoding:NSISOLatin1StringEncoding];
        }
    }

    if (decoded.length == 0) return nil;
    NSString *clean = [decoded stringByReplacingOccurrencesOfString:@"\0" withString:@""];
    clean = [clean stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return clean.length > 0 ? clean : nil;
}

static void k93_mp4_parse_stbl(FILE *fp, int64_t start, int64_t end, K93MP4TrackInfo *track) {
    int64_t pos = start;
    while (pos + 8 <= end) {
        uint32_t type = 0;
        int64_t pStart = 0, bEnd = 0;
        if (!k93_mp4_read_box_header(fp, pos, end, &type, &pStart, &bEnd)) break;
        int64_t pLen = bEnd - pStart;

        if (type == K93_FOURCC('s','t','t','s') && pLen >= 8 && pLen <= (int64_t)(8 + K93_MP4_MAX_SAMPLES * 8)) {
            uint8_t *buf = k93_mp4_read_slice(fp, pStart, pLen, (size_t)pLen);
            if (buf) {
                uint32_t count = k93_be32(buf + 4);
                if (count > 0 && count <= K93_MP4_MAX_SAMPLES && (int64_t)(8 + (uint64_t)count * 8) <= pLen) {
                    K93MP4SttsEntry *arr = (K93MP4SttsEntry *)malloc(sizeof(K93MP4SttsEntry) * count);
                    if (arr) {
                        for (uint32_t i = 0; i < count; i++) {
                            arr[i].sampleCount = k93_be32(buf + 8 + i * 8);
                            arr[i].sampleDelta = k93_be32(buf + 12 + i * 8);
                        }
                        free(track->stts);
                        track->stts = arr;
                        track->sttsCount = count;
                    }
                }
                free(buf);
            }
        } else if (type == K93_FOURCC('s','t','s','c') && pLen >= 8 && pLen <= (int64_t)(8 + K93_MP4_MAX_CHUNKS * 12)) {
            uint8_t *buf = k93_mp4_read_slice(fp, pStart, pLen, (size_t)pLen);
            if (buf) {
                uint32_t count = k93_be32(buf + 4);
                if (count > 0 && count <= K93_MP4_MAX_CHUNKS && (int64_t)(8 + (uint64_t)count * 12) <= pLen) {
                    K93MP4StscEntry *arr = (K93MP4StscEntry *)malloc(sizeof(K93MP4StscEntry) * count);
                    if (arr) {
                        for (uint32_t i = 0; i < count; i++) {
                            arr[i].firstChunk = k93_be32(buf + 8 + i * 12);
                            arr[i].samplesPerChunk = k93_be32(buf + 12 + i * 12);
                        }
                        free(track->stsc);
                        track->stsc = arr;
                        track->stscCount = count;
                    }
                }
                free(buf);
            }
        } else if (type == K93_FOURCC('s','t','s','z') && pLen >= 12 && pLen <= (int64_t)(12 + K93_MP4_MAX_SAMPLES * 4)) {
            uint8_t *buf = k93_mp4_read_slice(fp, pStart, pLen, (size_t)pLen);
            if (buf) {
                uint32_t defSize = k93_be32(buf + 4);
                uint32_t count = k93_be32(buf + 8);
                if (count > 0 && count <= K93_MP4_MAX_SAMPLES) {
                    if (defSize != 0) {
                        free(track->sampleSizes);
                        track->sampleSizes = NULL;
                        track->defaultSampleSize = defSize;
                        track->sampleCount = count;
                    } else if ((int64_t)(12 + (uint64_t)count * 4) <= pLen) {
                        uint32_t *sizes = (uint32_t *)malloc(sizeof(uint32_t) * count);
                        if (sizes) {
                            for (uint32_t i = 0; i < count; i++) {
                                sizes[i] = k93_be32(buf + 12 + i * 4);
                            }
                            free(track->sampleSizes);
                            track->sampleSizes = sizes;
                            track->defaultSampleSize = 0;
                            track->sampleCount = count;
                        }
                    }
                }
                free(buf);
            }
        } else if (type == K93_FOURCC('s','t','c','o') && pLen >= 8 && pLen <= (int64_t)(8 + K93_MP4_MAX_CHUNKS * 4)) {
            uint8_t *buf = k93_mp4_read_slice(fp, pStart, pLen, (size_t)pLen);
            if (buf) {
                uint32_t count = k93_be32(buf + 4);
                if (count > 0 && count <= K93_MP4_MAX_CHUNKS && (int64_t)(8 + (uint64_t)count * 4) <= pLen) {
                    uint64_t *offs = (uint64_t *)malloc(sizeof(uint64_t) * count);
                    if (offs) {
                        for (uint32_t i = 0; i < count; i++) {
                            offs[i] = (uint64_t)k93_be32(buf + 8 + i * 4);
                        }
                        free(track->chunkOffsets);
                        track->chunkOffsets = offs;
                        track->chunkCount = count;
                    }
                }
                free(buf);
            }
        } else if (type == K93_FOURCC('c','o','6','4') && pLen >= 8 && pLen <= (int64_t)(8 + K93_MP4_MAX_CHUNKS * 8)) {
            uint8_t *buf = k93_mp4_read_slice(fp, pStart, pLen, (size_t)pLen);
            if (buf) {
                uint32_t count = k93_be32(buf + 4);
                if (count > 0 && count <= K93_MP4_MAX_CHUNKS && (int64_t)(8 + (uint64_t)count * 8) <= pLen) {
                    uint64_t *offs = (uint64_t *)malloc(sizeof(uint64_t) * count);
                    if (offs) {
                        for (uint32_t i = 0; i < count; i++) {
                            offs[i] = k93_be64(buf + 8 + i * 8);
                        }
                        free(track->chunkOffsets);
                        track->chunkOffsets = offs;
                        track->chunkCount = count;
                    }
                }
                free(buf);
            }
        }

        pos = bEnd;
    }
}

static void k93_mp4_parse_mdia(FILE *fp, int64_t start, int64_t end, K93MP4TrackInfo *track) {
    int64_t pos = start;
    while (pos + 8 <= end) {
        uint32_t type = 0;
        int64_t pStart = 0, bEnd = 0;
        if (!k93_mp4_read_box_header(fp, pos, end, &type, &pStart, &bEnd)) break;
        int64_t pLen = bEnd - pStart;

        if (type == K93_FOURCC('m','d','h','d') && pLen >= 24) {
            uint8_t hdr[32];
            size_t toRead = (pLen < 32) ? (size_t)pLen : 32;
            if (fseeko(fp, (off_t)pStart, SEEK_SET) == 0 && fread(hdr, 1, toRead, fp) == toRead) {
                uint8_t ver = hdr[0];
                if (ver == 0 && toRead >= 16) {
                    track->timescale = k93_be32(hdr + 12);
                } else if (ver == 1 && toRead >= 24) {
                    track->timescale = k93_be32(hdr + 20);
                }
            }
        } else if (type == K93_FOURCC('h','d','l','r') && pLen >= 12) {
            uint8_t hdr[12];
            if (fseeko(fp, (off_t)pStart, SEEK_SET) == 0 && fread(hdr, 1, 12, fp) == 12) {
                track->handlerType = k93_be32(hdr + 8);
            }
        } else if (type == K93_FOURCC('m','i','n','f')) {
            int64_t mPos = pStart;
            while (mPos + 8 <= bEnd) {
                uint32_t mType = 0;
                int64_t mStart = 0, mEnd = 0;
                if (!k93_mp4_read_box_header(fp, mPos, bEnd, &mType, &mStart, &mEnd)) break;
                if (mType == K93_FOURCC('s','t','b','l')) {
                    k93_mp4_parse_stbl(fp, mStart, mEnd, track);
                }
                mPos = mEnd;
            }
        }

        pos = bEnd;
    }
}

static void k93_mp4_parse_trak(FILE *fp, int64_t start, int64_t end, K93MP4TrackInfo *track) {
    memset(track, 0, sizeof(*track));
    int64_t pos = start;
    while (pos + 8 <= end) {
        uint32_t type = 0;
        int64_t pStart = 0, bEnd = 0;
        if (!k93_mp4_read_box_header(fp, pos, end, &type, &pStart, &bEnd)) break;
        int64_t pLen = bEnd - pStart;

        if (type == K93_FOURCC('t','k','h','d') && pLen >= 24) {
            uint8_t hdr[32];
            size_t toRead = (pLen < 32) ? (size_t)pLen : 32;
            if (fseeko(fp, (off_t)pStart, SEEK_SET) == 0 && fread(hdr, 1, toRead, fp) == toRead) {
                uint8_t ver = hdr[0];
                if (ver == 0 && toRead >= 16) {
                    track->trackId = k93_be32(hdr + 12);
                } else if (ver == 1 && toRead >= 24) {
                    track->trackId = k93_be32(hdr + 20);
                }
            }
        } else if (type == K93_FOURCC('t','r','e','f')) {
            int64_t rPos = pStart;
            while (rPos + 8 <= bEnd) {
                uint32_t rType = 0;
                int64_t rStart = 0, rEnd = 0;
                if (!k93_mp4_read_box_header(fp, rPos, bEnd, &rType, &rStart, &rEnd)) break;
                int64_t rLen = rEnd - rStart;
                if (rType == K93_FOURCC('c','h','a','p') && rLen >= 4 && rLen <= 256) {
                    uint8_t *buf = k93_mp4_read_slice(fp, rStart, rLen, 256);
                    if (buf) {
                        uint32_t n = (uint32_t)(rLen / 4);
                        uint32_t *refs = (uint32_t *)malloc(sizeof(uint32_t) * n);
                        if (refs) {
                            for (uint32_t i = 0; i < n; i++) {
                                refs[i] = k93_be32(buf + i * 4);
                            }
                            free(track->chapRefs);
                            track->chapRefs = refs;
                            track->chapRefCount = n;
                        }
                        free(buf);
                    }
                }
                rPos = rEnd;
            }
        } else if (type == K93_FOURCC('m','d','i','a')) {
            k93_mp4_parse_mdia(fp, pStart, bEnd, track);
        }

        pos = bEnd;
    }
}

static NSArray<K93AudioChapter *> *k93_mp4_extract_qt_chapters(FILE *fp, int64_t fileSize,
                                                               const K93MP4TrackInfo *track) {
    if (!track || track->timescale == 0 || track->sampleCount == 0 ||
        track->chunkCount == 0 || !track->chunkOffsets || !track->stts || track->sttsCount == 0) {
        return nil;
    }
    if (track->defaultSampleSize == 0 && !track->sampleSizes) {
        return nil;
    }

    uint32_t sampleCount = track->sampleCount;
    double *startSecs = (double *)calloc(sampleCount, sizeof(double));
    double *durSecs = (double *)calloc(sampleCount, sizeof(double));
    uint64_t *offsets = (uint64_t *)calloc(sampleCount, sizeof(uint64_t));
    uint32_t *sizes = (uint32_t *)calloc(sampleCount, sizeof(uint32_t));

    if (!startSecs || !durSecs || !offsets || !sizes) {
        free(startSecs);
        free(durSecs);
        free(offsets);
        free(sizes);
        return nil;
    }

    /* Expand stts to per-sample start/duration seconds */
    uint64_t runningTicks = 0;
    uint32_t sIdx = 0;
    double ts = (double)track->timescale;
    for (uint32_t i = 0; i < track->sttsCount && sIdx < sampleCount; i++) {
        uint32_t cnt = track->stts[i].sampleCount;
        uint32_t delta = track->stts[i].sampleDelta;
        for (uint32_t j = 0; j < cnt && sIdx < sampleCount; j++) {
            startSecs[sIdx] = (double)runningTicks / ts;
            durSecs[sIdx] = (double)delta / ts;
            runningTicks += (uint64_t)delta;
            sIdx++;
        }
    }

    /* Expand stsc + stco/co64 + stsz to per-sample file offsets */
    uint32_t sampleCursor = 0;
    uint32_t stscCursor = 0;
    for (uint32_t c = 0; c < track->chunkCount && sampleCursor < sampleCount; c++) {
        uint32_t chunkNum = c + 1; /* 1-based per ISO 14496-12 */
        uint32_t samplesInChunk = 1;
        if (track->stsc && track->stscCount > 0) {
            while (stscCursor + 1 < track->stscCount &&
                   track->stsc[stscCursor + 1].firstChunk <= chunkNum) {
                stscCursor++;
            }
            if (track->stsc[stscCursor].firstChunk <= chunkNum) {
                samplesInChunk = track->stsc[stscCursor].samplesPerChunk;
            }
        }
        uint64_t off = track->chunkOffsets[c];
        for (uint32_t k = 0; k < samplesInChunk && sampleCursor < sampleCount; k++) {
            uint32_t sz = (track->defaultSampleSize != 0)
                ? track->defaultSampleSize
                : track->sampleSizes[sampleCursor];
            offsets[sampleCursor] = off;
            sizes[sampleCursor] = sz;
            off += (uint64_t)sz;
            sampleCursor++;
        }
    }

    uint32_t validCount = (sampleCursor < sampleCount) ? sampleCursor : sampleCount;
    NSMutableArray<K93AudioChapter *> *chapters = [NSMutableArray arrayWithCapacity:validCount];
    uint8_t sampleBuf[K93_MP4_MAX_TEXT];

    for (uint32_t i = 0; i < validCount; i++) {
        uint64_t off = offsets[i];
        uint32_t sz = sizes[i];
        NSString *title = nil;

        if (sz >= 2 && off < (uint64_t)fileSize) {
            size_t avail = (size_t)((uint64_t)fileSize - off);
            size_t toRead = sz;
            if (toRead > K93_MP4_MAX_TEXT) toRead = K93_MP4_MAX_TEXT;
            if (toRead > avail) toRead = avail;

            if (toRead >= 2 && fseeko(fp, (off_t)off, SEEK_SET) == 0 &&
                fread(sampleBuf, 1, toRead, fp) == toRead) {
                uint16_t textLen = k93_be16(sampleBuf);
                size_t actualLen = textLen;
                if (actualLen > toRead - 2) actualLen = toRead - 2;
                if (actualLen > 0) {
                    title = k93_mp4_decode_text_bytes(sampleBuf + 2, actualLen);
                }
            }
        }

        if (title.length == 0) {
            title = [NSString stringWithFormat:@"Chapter %u", i + 1];
        }

        K93AudioChapter *ch = [[K93AudioChapter alloc] init];
        ch.index = (NSInteger)i;
        ch.title = title;
        ch.startSeconds = startSecs[i];
        ch.durationSeconds = durSecs[i];
        [chapters addObject:ch];
    }

    free(startSecs);
    free(durSecs);
    free(offsets);
    free(sizes);
    return chapters.count > 0 ? chapters : nil;
}

static NSArray<K93AudioChapter *> *k93_mp4_parse_chpl(FILE *fp, int64_t pStart, int64_t pEnd) {
    int64_t pLen = pEnd - pStart;
    if (pLen < 9 || pLen > 262144) return nil;

    uint8_t *buf = k93_mp4_read_slice(fp, pStart, pLen, 262144);
    if (!buf) return nil;

    uint8_t version = buf[0];
    size_t offset = (version == 1) ? 8 : 4;
    if (offset >= (size_t)pLen) {
        free(buf);
        return nil;
    }

    uint32_t count = buf[offset];
    offset += 1;
    NSMutableArray<K93AudioChapter *> *chapters = [NSMutableArray arrayWithCapacity:count];

    for (uint32_t i = 0; i < count; i++) {
        if (offset + 9 > (size_t)pLen) break;
        uint64_t t100ns = k93_be64(buf + offset);
        offset += 8;
        uint8_t strLen = buf[offset];
        offset += 1;
        if (offset + strLen > (size_t)pLen) break;

        NSString *title = k93_mp4_decode_text_bytes(buf + offset, strLen);
        offset += strLen;
        if (title.length == 0) {
            title = [NSString stringWithFormat:@"Chapter %u", i + 1];
        }

        K93AudioChapter *ch = [[K93AudioChapter alloc] init];
        ch.index = (NSInteger)i;
        ch.title = title;
        ch.startSeconds = (double)t100ns / 10000000.0;
        ch.durationSeconds = 0.0;
        [chapters addObject:ch];
    }

    free(buf);
    return chapters.count > 0 ? chapters : nil;
}

static NSArray<K93AudioChapter *> *k93_mp4_parse_chapters_from_file(NSString *filePath) {
    if (filePath.length == 0) return nil;
    FILE *fp = fopen(filePath.fileSystemRepresentation, "rb");
    if (!fp) return nil;

    if (fseeko(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return nil;
    }
    int64_t fileSize = (int64_t)ftello(fp);
    if (fileSize < 16) {
        fclose(fp);
        return nil;
    }

    /* Locate moov at top level without reading mdat */
    int64_t moovStart = -1, moovEnd = -1;
    int64_t pos = 0;
    while (pos + 8 <= fileSize) {
        uint32_t type = 0;
        int64_t pStart = 0, bEnd = 0;
        if (!k93_mp4_read_box_header(fp, pos, fileSize, &type, &pStart, &bEnd)) break;
        if (type == K93_FOURCC('m','o','o','v')) {
            moovStart = pStart;
            moovEnd = bEnd;
            break;
        }
        pos = bEnd;
    }

    if (moovStart < 0 || moovEnd <= moovStart) {
        fclose(fp);
        return nil;
    }

    enum { kMaxTracks = 32 };
    K93MP4TrackInfo tracks[kMaxTracks];
    int trackCount = 0;
    NSArray<K93AudioChapter *> *neroChapters = nil;

    pos = moovStart;
    while (pos + 8 <= moovEnd) {
        uint32_t type = 0;
        int64_t pStart = 0, bEnd = 0;
        if (!k93_mp4_read_box_header(fp, pos, moovEnd, &type, &pStart, &bEnd)) break;

        if (type == K93_FOURCC('t','r','a','k') && trackCount < kMaxTracks) {
            k93_mp4_parse_trak(fp, pStart, bEnd, &tracks[trackCount]);
            trackCount++;
        } else if (type == K93_FOURCC('u','d','t','a') && !neroChapters) {
            int64_t uPos = pStart;
            while (uPos + 8 <= bEnd) {
                uint32_t uType = 0;
                int64_t uStart = 0, uEnd = 0;
                if (!k93_mp4_read_box_header(fp, uPos, bEnd, &uType, &uStart, &uEnd)) break;
                if (uType == K93_FOURCC('c','h','p','l')) {
                    neroChapters = k93_mp4_parse_chpl(fp, uStart, uEnd);
                    if (neroChapters.count > 0) break;
                }
                uPos = uEnd;
            }
        }
        pos = bEnd;
    }

    /* Pick text/sbtl track referenced by tref/chap first */
    const K93MP4TrackInfo *chapTrack = NULL;
    for (int i = 0; i < trackCount && !chapTrack; i++) {
        for (uint32_t r = 0; r < tracks[i].chapRefCount && !chapTrack; r++) {
            uint32_t refId = tracks[i].chapRefs[r];
            for (int j = 0; j < trackCount; j++) {
                if (tracks[j].trackId == refId &&
                    (tracks[j].handlerType == K93_FOURCC('t','e','x','t') ||
                     tracks[j].handlerType == K93_FOURCC('s','b','t','l'))) {
                    chapTrack = &tracks[j];
                    break;
                }
            }
        }
    }

    /* Fallback: any text/sbtl track with samples if tref/chap wasn't found */
    if (!chapTrack) {
        for (int i = 0; i < trackCount; i++) {
            if ((tracks[i].handlerType == K93_FOURCC('t','e','x','t') ||
                 tracks[i].handlerType == K93_FOURCC('s','b','t','l')) &&
                tracks[i].sampleCount > 0 && tracks[i].timescale > 0) {
                chapTrack = &tracks[i];
                break;
            }
        }
    }

    NSArray<K93AudioChapter *> *result = nil;
    if (chapTrack) {
        result = k93_mp4_extract_qt_chapters(fp, fileSize, chapTrack);
    }
    if (result.count == 0 && neroChapters.count > 0) {
        result = neroChapters;
    }

    for (int i = 0; i < trackCount; i++) {
        k93_mp4_track_free(&tracks[i]);
    }
    fclose(fp);
    return result;
}

#pragma mark - K93AudiobookDocument

@interface K93AudiobookDocument ()
@property (nonatomic, copy, readwrite) NSString *filePath;
@property (nonatomic, strong, readwrite) AVURLAsset *asset;
@property (nonatomic, copy, readwrite) NSString *title;
@property (nonatomic, copy, readwrite) NSString *author;
@property (nonatomic, copy, readwrite) NSString *album;
@property (nonatomic, assign, readwrite) double durationSeconds;
@property (nonatomic, copy, readwrite) NSArray<K93AudioChapter *> *chapters;
@property (nonatomic, strong, readwrite, nullable) NSData *artworkData;
@end

@implementation K93AudiobookDocument

- (nullable instancetype)initWithFilePath:(NSString *)filePath {
    return [self initWithFilePath:filePath loadArtwork:YES];
}

- (nullable instancetype)initWithFilePath:(NSString *)filePath loadArtwork:(BOOL)loadArtwork {
    self = [super init];
    if (!self) return nil;

    if (filePath.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:filePath]) {
        return nil;
    }

    _filePath = [filePath copy];
    _title = @"";
    _author = @"";
    _album = @"";
    _chapters = @[];

    NSURL *url = [NSURL fileURLWithPath:filePath];
    /* PreferPreciseDurationAndTiming = NO avoids scanning the entire file on open (critical for 250+ MB .m4b on iPad 2). */
    NSDictionary *options = @{ AVURLAssetPreferPreciseDurationAndTimingKey: @NO };
    _asset = [AVURLAsset URLAssetWithURL:url options:options];
    if (!_asset) {
        return nil;
    }

    CMTime dur = _asset.duration;
    if (CMTIME_IS_VALID(dur) && !CMTIME_IS_INDEFINITE(dur)) {
        double secs = CMTimeGetSeconds(dur);
        if (!isnan(secs) && !isinf(secs) && secs > 0.0) {
            _durationSeconds = secs;
        }
    }

    [self loadCommonMetadataIncludingArtwork:loadArtwork];
    [self loadChapters];

    if (_title.length == 0) {
        NSString *stem = [filePath.lastPathComponent stringByDeletingPathExtension];
        _title = [stem stringByReplacingOccurrencesOfString:@"_" withString:@" "] ?: @"";
    }

    return self;
}

+ (nullable NSString *)trimmedStringFromMetadataItem:(AVMetadataItem *)item {
    if (!item) return nil;
    NSString *str = item.stringValue;
    if (str.length == 0 && [item.value isKindOfClass:[NSString class]]) {
        str = (NSString *)item.value;
    }
    if (str.length == 0) return nil;
    NSString *trimmed = [str stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}

+ (nullable NSData *)artworkDataFromMetadataItem:(AVMetadataItem *)item {
    if (!item) return nil;
    NSData *data = nil;
    if ([item.value isKindOfClass:[NSData class]]) {
        data = (NSData *)item.value;
    } else if ([item.value isKindOfClass:[NSDictionary class]]) {
        id inner = ((NSDictionary *)item.value)[@"data"];
        if ([inner isKindOfClass:[NSData class]]) {
            data = (NSData *)inner;
        }
    }
    if (data.length == 0 && [item respondsToSelector:@selector(dataValue)]) {
        data = item.dataValue;
    }
    /* Guard against corrupt huge tags blowing up 512 MB RAM */
    if (data.length == 0 || data.length > (6 * 1024 * 1024)) {
        return nil;
    }
    return data;
}

- (void)loadCommonMetadataIncludingArtwork:(BOOL)loadArtwork {
    NSArray<AVMetadataItem *> *common = self.asset.commonMetadata;
    NSString *foundTitle = nil;
    NSString *foundArtist = nil;
    NSString *foundAuthor = nil;
    NSString *foundCreator = nil;
    NSString *foundAlbum = nil;
    NSData *foundArtwork = nil;

    for (AVMetadataItem *item in common) {
        NSString *ckey = item.commonKey;
        if (ckey.length == 0) continue;

        if (!foundTitle && [ckey isEqualToString:AVMetadataCommonKeyTitle]) {
            foundTitle = [[self class] trimmedStringFromMetadataItem:item];
        } else if (!foundArtist && [ckey isEqualToString:AVMetadataCommonKeyArtist]) {
            foundArtist = [[self class] trimmedStringFromMetadataItem:item];
        } else if (!foundAuthor && [ckey isEqualToString:AVMetadataCommonKeyAuthor]) {
            foundAuthor = [[self class] trimmedStringFromMetadataItem:item];
        } else if (!foundCreator && [ckey isEqualToString:AVMetadataCommonKeyCreator]) {
            foundCreator = [[self class] trimmedStringFromMetadataItem:item];
        } else if (!foundAlbum && [ckey isEqualToString:AVMetadataCommonKeyAlbumName]) {
            foundAlbum = [[self class] trimmedStringFromMetadataItem:item];
        } else if (loadArtwork && !foundArtwork && [ckey isEqualToString:AVMetadataCommonKeyArtwork]) {
            foundArtwork = [[self class] artworkDataFromMetadataItem:item];
        }
    }

    if (foundTitle.length > 0) {
        self.title = foundTitle;
    } else if (foundAlbum.length > 0) {
        self.title = foundAlbum;
    }

    if (foundArtist.length > 0) {
        self.author = foundArtist;
    } else if (foundAuthor.length > 0) {
        self.author = foundAuthor;
    } else if (foundCreator.length > 0) {
        self.author = foundCreator;
    }

    if (foundAlbum.length > 0) {
        self.album = foundAlbum;
    }

    if (loadArtwork && foundArtwork.length > 0) {
        self.artworkData = foundArtwork;
    }
}

- (void)finalizeChapterList:(NSMutableArray<K93AudioChapter *> *)parsed {
    if (parsed.count == 0) {
        self.chapters = @[];
        return;
    }

    [parsed sortUsingComparator:^NSComparisonResult(K93AudioChapter *a, K93AudioChapter *b) {
        if (a.startSeconds < b.startSeconds) return NSOrderedAscending;
        if (a.startSeconds > b.startSeconds) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    for (NSUInteger i = 0; i < parsed.count; i++) {
        K93AudioChapter *ch = parsed[i];
        ch.index = (NSInteger)i;
        if (ch.durationSeconds <= 0.0) {
            if (i + 1 < parsed.count) {
                double delta = parsed[i + 1].startSeconds - ch.startSeconds;
                if (delta > 0.0) ch.durationSeconds = delta;
            } else if (self.durationSeconds > ch.startSeconds) {
                ch.durationSeconds = self.durationSeconds - ch.startSeconds;
            }
        }
    }

    self.chapters = [parsed copy];
}

- (void)loadChapters {
    NSArray<AVTimedMetadataGroup *> *groups = nil;

    /* 1. Try AVFoundation preferred-language lookup first */
    if ([self.asset respondsToSelector:@selector(chapterMetadataGroupsBestMatchingPreferredLanguages:)]) {
        groups = [self.asset chapterMetadataGroupsBestMatchingPreferredLanguages:[NSLocale preferredLanguages]];
    }

    /* 2. Try every availableChapterLocale with both @[] and nil commonKeys */
    if (groups.count == 0) {
        NSArray<NSLocale *> *locales = [self.asset availableChapterLocales];
        for (NSLocale *loc in locales) {
            groups = [self.asset chapterMetadataGroupsWithTitleLocale:loc containingItemsWithCommonKeys:@[]];
            if (groups.count > 0) break;
            groups = [self.asset chapterMetadataGroupsWithTitleLocale:loc containingItemsWithCommonKeys:nil];
            if (groups.count > 0) break;
        }
    }

    if (groups.count > 0) {
        NSMutableArray<K93AudioChapter *> *parsed = [NSMutableArray arrayWithCapacity:groups.count];
        NSInteger idx = 0;
        for (AVTimedMetadataGroup *group in groups) {
            CMTimeRange range = group.timeRange;
            double startSec = 0.0;
            double durSec = 0.0;
            if (CMTIME_IS_VALID(range.start) && !CMTIME_IS_INDEFINITE(range.start)) {
                double s = CMTimeGetSeconds(range.start);
                if (!isnan(s) && !isinf(s) && s >= 0.0) {
                    startSec = s;
                }
            }
            if (CMTIME_IS_VALID(range.duration) && !CMTIME_IS_INDEFINITE(range.duration)) {
                double d = CMTimeGetSeconds(range.duration);
                if (!isnan(d) && !isinf(d) && d > 0.0) {
                    durSec = d;
                }
            }

            NSString *chapTitle = nil;
            for (AVMetadataItem *item in group.items) {
                NSString *candidate = [[self class] trimmedStringFromMetadataItem:item];
                if (candidate.length > 0) {
                    chapTitle = candidate;
                    break;
                }
            }
            if (chapTitle.length == 0) {
                chapTitle = [NSString stringWithFormat:@"Chapter %ld", (long)(idx + 1)];
            }

            K93AudioChapter *ch = [[K93AudioChapter alloc] init];
            ch.index = idx;
            ch.title = chapTitle;
            ch.startSeconds = startSec;
            ch.durationSeconds = durSec;
            [parsed addObject:ch];
            idx++;
        }
        [self finalizeChapterList:parsed];
        return;
    }

    /* 3. Fallback: seeking-only MP4/M4B chapter parser (handles QuickTime mdhd lang=0x0000 and Nero chpl) */
    NSArray<K93AudioChapter *> *fallback = k93_mp4_parse_chapters_from_file(self.filePath);
    if (fallback.count > 0) {
        [self finalizeChapterList:[fallback mutableCopy]];
        return;
    }

    self.chapters = @[];
}

- (NSInteger)chapterIndexAtTime:(double)seconds {
    NSArray<K93AudioChapter *> *chs = self.chapters;
    if (chs.count == 0) return -1;
    if (seconds < 0.0) seconds = 0.0;

    NSInteger match = 0;
    for (NSUInteger i = 0; i < chs.count; i++) {
        K93AudioChapter *ch = chs[i];
        if (seconds + 0.05 >= ch.startSeconds) {
            match = (NSInteger)i;
        } else {
            break;
        }
    }
    return match;
}

- (nullable K93AudioChapter *)chapterAtTime:(double)seconds {
    NSInteger idx = [self chapterIndexAtTime:seconds];
    if (idx < 0 || (NSUInteger)idx >= self.chapters.count) {
        return nil;
    }
    return self.chapters[(NSUInteger)idx];
}

- (void)updateDurationSecondsIfNeeded:(double)durationSeconds {
    if (isnan(durationSeconds) || isinf(durationSeconds) || durationSeconds <= 0.0) {
        return;
    }
    if (self.durationSeconds <= 0.0 || durationSeconds > self.durationSeconds + 1.0) {
        self.durationSeconds = durationSeconds;
    }
    if (self.chapters.count > 0) {
        K93AudioChapter *last = self.chapters.lastObject;
        if (last.durationSeconds <= 0.0 && self.durationSeconds > last.startSeconds) {
            last.durationSeconds = self.durationSeconds - last.startSeconds;
        }
    }
}

+ (nullable NSDictionary<NSString *, id> *)extractMetadataAtPath:(NSString *)filePath
                                                     artworkData:(NSData * _Nullable * _Nullable)outArtworkData {
    if (filePath.length == 0) return nil;
    NSDictionary<NSString *, id> *result = nil;
    NSData *art = nil;
    @autoreleasepool {
        K93AudiobookDocument *doc = [[K93AudiobookDocument alloc] initWithFilePath:filePath
                                                                       loadArtwork:(outArtworkData != NULL)];
        if (doc != nil) {
            result = @{
                @"title": doc.title ?: @"",
                @"author": doc.author ?: @"",
                @"album": doc.album ?: @"",
                @"durationSeconds": @(doc.durationSeconds),
                @"chapterCount": @(doc.chapters.count)
            };
            art = doc.artworkData;
        }
    }
    if (outArtworkData != NULL) {
        *outArtworkData = art;
    }
    return result;
}

@end

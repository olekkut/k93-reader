#import "K93Database.h"
#import "K93SQLiteSchema.h"
#import "K93MemoryCoordinator.h"
#import <sqlite3.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <errno.h>

NSString *const K93DefaultDatabasePath = @"/var/mobile/Documents/K93Reader/library.sqlite";

@implementation K93DictionaryCacheRecord

- (id)copyWithZone:(NSZone *)zone {
    K93DictionaryCacheRecord *c = [[K93DictionaryCacheRecord allocWithZone:zone] init];
    c.word = self.word;
    c.lang = self.lang;
    c.phonetic = self.phonetic;
    c.definitionsJSON = self.definitionsJSON;
    c.source = self.source;
    c.updatedAt = self.updatedAt;
    return c;
}

@end

@implementation K93PageDrawing

- (instancetype)init {
    self = [super init];
    if (self) {
        _tool = K93InkToolPen;
        _colorARGB = 0xFF1B1B1DU;
        _widthNorm = 0.0042;
        _pointsBlob = [NSData data];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    K93PageDrawing *c = [[K93PageDrawing allocWithZone:zone] init];
    c.drawingId = self.drawingId;
    c.bookId = self.bookId;
    c.pageIndex = self.pageIndex;
    c.tool = self.tool;
    c.colorARGB = self.colorARGB;
    c.widthNorm = self.widthNorm;
    c.bboxMinX = self.bboxMinX;
    c.bboxMinY = self.bboxMinY;
    c.bboxMaxX = self.bboxMaxX;
    c.bboxMaxY = self.bboxMaxY;
    c.pointsBlob = self.pointsBlob;
    c.createdAt = self.createdAt;
    c.updatedAt = self.updatedAt;
    return c;
}

- (NSDictionary *)toJSONDictionary {
    NSMutableArray *pointsArr = [NSMutableArray array];
    if (self.pointsBlob.length >= K93_INK_BLOB_HEADER_SIZE) {
        size_t ptCount = 0;
        if (k93_ink_blob_point_count((const uint8_t *)self.pointsBlob.bytes,
                                     (size_t)self.pointsBlob.length,
                                     &ptCount) == 0 && ptCount > 0) {
            K93InkPoint *pts = (K93InkPoint *)malloc(ptCount * sizeof(K93InkPoint));
            if (pts != NULL) {
                size_t dec = k93_ink_decode_blob((const uint8_t *)self.pointsBlob.bytes,
                                                 (size_t)self.pointsBlob.length,
                                                 pts,
                                                 ptCount);
                for (size_t i = 0; i < dec; i++) {
                    [pointsArr addObject:@[ @(pts[i].x), @(pts[i].y) ]];
                }
                free(pts);
            }
        }
    }

    char hexBuf[10];
    k93_ink_argb_to_hex(self.colorARGB, hexBuf);
    NSString *colorHex = [NSString stringWithUTF8String:hexBuf] ?: @"#1B1B1D";
    NSString *blobB64 = (self.pointsBlob.length > 0)
        ? [self.pointsBlob base64EncodedStringWithOptions:0]
        : @"";

    CGFloat safeW = isfinite(self.widthNorm) ? self.widthNorm : 0.004;
    CGFloat safeMinX = isfinite(self.bboxMinX) ? self.bboxMinX : 0.0;
    CGFloat safeMinY = isfinite(self.bboxMinY) ? self.bboxMinY : 0.0;
    CGFloat safeMaxX = isfinite(self.bboxMaxX) ? self.bboxMaxX : 0.0;
    CGFloat safeMaxY = isfinite(self.bboxMaxY) ? self.bboxMaxY : 0.0;
    double safeCreated = isfinite(self.createdAt) ? self.createdAt : 0.0;
    double safeUpdated = isfinite(self.updatedAt) ? self.updatedAt : 0.0;

    return @{
        @"id": @(self.drawingId),
        @"book_id": @(self.bookId),
        @"page_index": @(self.pageIndex),
        @"tool": @((NSInteger)self.tool),
        @"color_argb": @((unsigned long long)self.colorARGB),
        @"color_hex": colorHex,
        @"width_norm": @(safeW),
        @"bbox": @{
            @"min_x": @(safeMinX),
            @"min_y": @(safeMinY),
            @"max_x": @(safeMaxX),
            @"max_y": @(safeMaxY)
        },
        @"points": pointsArr,
        @"points_blob_b64": blobB64,
        @"created_at": @(safeCreated),
        @"updated_at": @(safeUpdated)
    };
}

+ (instancetype)drawingFromJSONDictionary:(NSDictionary *)dict
                            defaultBookId:(int64_t)defaultBookId
                         defaultPageIndex:(NSInteger)defaultPageIndex {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return nil;
    }

    K93PageDrawing *d = [[K93PageDrawing alloc] init];

    id idObj = dict[@"id"] ?: dict[@"drawingId"];
    if ([idObj respondsToSelector:@selector(longLongValue)]) {
        d.drawingId = [idObj longLongValue];
    }

    id bookObj = dict[@"book_id"] ?: dict[@"bookId"];
    d.bookId = ([bookObj respondsToSelector:@selector(longLongValue)] && [bookObj longLongValue] > 0)
        ? [bookObj longLongValue] : defaultBookId;

    id pageObj = dict[@"page_index"] ?: dict[@"pageIndex"];
    d.pageIndex = [pageObj respondsToSelector:@selector(integerValue)]
        ? [pageObj integerValue] : defaultPageIndex;
    if (d.pageIndex < 0) {
        return nil;
    }

    id toolObj = dict[@"tool"];
    if ([toolObj isKindOfClass:[NSString class]]) {
        NSString *ts = [(NSString *)toolObj lowercaseString];
        d.tool = ([ts isEqualToString:@"highlighter"] || [ts isEqualToString:@"1"])
            ? K93InkToolHighlighter : K93InkToolPen;
    } else if ([toolObj respondsToSelector:@selector(integerValue)]) {
        NSInteger tv = [toolObj integerValue];
        d.tool = (tv == K93InkToolHighlighter) ? K93InkToolHighlighter : K93InkToolPen;
    }

    uint32_t colorVal = 0xFF1B1B1DU;
    id argbObj = dict[@"color_argb"] ?: dict[@"colorARGB"];
    id hexObj = dict[@"color_hex"] ?: dict[@"colorHex"] ?: dict[@"color"];
    if ([argbObj respondsToSelector:@selector(unsignedLongLongValue)]) {
        colorVal = (uint32_t)([argbObj unsignedLongLongValue] & 0xFFFFFFFFULL);
    } else if ([hexObj isKindOfClass:[NSString class]]) {
        uint32_t parsed = 0;
        if (k93_ink_hex_to_argb([(NSString *)hexObj UTF8String], &parsed)) {
            colorVal = parsed;
        }
    }
    d.colorARGB = colorVal;

    id widthObj = dict[@"width_norm"] ?: dict[@"widthNorm"];
    CGFloat w = [widthObj respondsToSelector:@selector(doubleValue)] ? (CGFloat)[widthObj doubleValue] : 0.0042;
    if (isnan(w) || isinf(w) || w <= 0.0) w = 0.0042;
    if (w < 0.0005) w = 0.0005;
    if (w > 0.15) w = 0.15;
    d.widthNorm = w;

    NSData *blob = nil;
    id b64Obj = dict[@"points_blob_b64"] ?: dict[@"pointsBlob"];
    if ([b64Obj isKindOfClass:[NSString class]] && [(NSString *)b64Obj length] > 0) {
        NSData *cand = [[NSData alloc] initWithBase64EncodedString:(NSString *)b64Obj
                                                           options:NSDataBase64DecodingIgnoreUnknownCharacters];
        size_t cnt = 0;
        if (cand.length >= K93_INK_BLOB_HEADER_SIZE &&
            k93_ink_blob_point_count((const uint8_t *)cand.bytes, (size_t)cand.length, &cnt) == 0) {
            blob = cand;
        }
    }

    if (blob == nil) {
        id hexBlobObj = dict[@"points_blob_hex"];
        if ([hexBlobObj isKindOfClass:[NSString class]] && [(NSString *)hexBlobObj length] >= K93_INK_BLOB_HEADER_SIZE * 2) {
            const char *hs = [(NSString *)hexBlobObj UTF8String];
            size_t cap = strlen(hs) / 2U;
            if (cap <= K93_INK_BLOB_HEADER_SIZE + K93_INK_MAX_POINTS * 4U) {
                uint8_t *tmp = (uint8_t *)malloc(cap);
                if (tmp != NULL) {
                    size_t blen = k93_ink_hex_to_blob(hs, tmp, cap);
                    size_t cnt = 0;
                    if (blen > 0 && k93_ink_blob_point_count(tmp, blen, &cnt) == 0) {
                        blob = [NSData dataWithBytes:tmp length:blen];
                    }
                    free(tmp);
                }
            }
        }
    }

    if (blob == nil) {
        id ptsObj = dict[@"points"];
        if ([ptsObj isKindOfClass:[NSArray class]]) {
            NSArray *arr = (NSArray *)ptsObj;
            NSUInteger count = MIN(arr.count, (NSUInteger)K93_INK_MAX_POINTS);
            if (count > 0) {
                K93InkPoint *pts = (K93InkPoint *)malloc((size_t)count * sizeof(K93InkPoint));
                if (pts != NULL) {
                    size_t validCount = 0;
                    for (NSUInteger i = 0; i < count; i++) {
                        id item = arr[i];
                        if ([item isKindOfClass:[NSArray class]] && [(NSArray *)item count] >= 2) {
                            NSArray *pair = (NSArray *)item;
                            if ([pair[0] respondsToSelector:@selector(floatValue)] &&
                                [pair[1] respondsToSelector:@selector(floatValue)]) {
                                pts[validCount].x = [pair[0] floatValue];
                                pts[validCount].y = [pair[1] floatValue];
                                validCount++;
                            }
                        } else if ([item isKindOfClass:[NSDictionary class]]) {
                            NSDictionary *pd = (NSDictionary *)item;
                            if ([pd[@"x"] respondsToSelector:@selector(floatValue)] &&
                                [pd[@"y"] respondsToSelector:@selector(floatValue)]) {
                                pts[validCount].x = [pd[@"x"] floatValue];
                                pts[validCount].y = [pd[@"y"] floatValue];
                                validCount++;
                            }
                        }
                    }
                    if (validCount > 0) {
                        size_t bsz = k93_ink_blob_size_for_points(validCount);
                        uint8_t *buf = (bsz > 0) ? (uint8_t *)malloc(bsz) : NULL;
                        if (buf != NULL) {
                            size_t written = k93_ink_encode_blob(pts, validCount, buf, bsz);
                            if (written == bsz) {
                                blob = [NSData dataWithBytes:buf length:written];
                                K93InkBBox bb;
                                if (k93_ink_compute_bbox(pts, validCount, &bb)) {
                                    d.bboxMinX = bb.min_x;
                                    d.bboxMinY = bb.min_y;
                                    d.bboxMaxX = bb.max_x;
                                    d.bboxMaxY = bb.max_y;
                                }
                            }
                            free(buf);
                        }
                    }
                    free(pts);
                }
            }
        }
    }

    if (blob == nil || blob.length < K93_INK_BLOB_HEADER_SIZE) {
        return nil;
    }
    d.pointsBlob = blob;

    /* Always guarantee accurate AABB from decoded BLOB if bbox not set yet */
    size_t ptCount = 0;
    if (k93_ink_blob_point_count((const uint8_t *)blob.bytes, (size_t)blob.length, &ptCount) == 0 && ptCount > 0) {
        K93InkPoint *pts = (K93InkPoint *)malloc(ptCount * sizeof(K93InkPoint));
        if (pts != NULL) {
            size_t dec = k93_ink_decode_blob((const uint8_t *)blob.bytes, (size_t)blob.length, pts, ptCount);
            K93InkBBox bb;
            if (dec > 0 && k93_ink_compute_bbox(pts, dec, &bb)) {
                d.bboxMinX = bb.min_x;
                d.bboxMinY = bb.min_y;
                d.bboxMaxX = bb.max_x;
                d.bboxMaxY = bb.max_y;
            }
            free(pts);
        }
    }

    id caObj = dict[@"created_at"] ?: dict[@"createdAt"];
    id uaObj = dict[@"updated_at"] ?: dict[@"updatedAt"];
    d.createdAt = [caObj respondsToSelector:@selector(doubleValue)] ? [caObj doubleValue] : 0.0;
    d.updatedAt = [uaObj respondsToSelector:@selector(doubleValue)] ? [uaObj doubleValue] : d.createdAt;
    return d;
}

- (BOOL)fillCStrokeData:(K93InkStrokeData *)outStroke {
    if (outStroke == NULL || self.pointsBlob.length < K93_INK_BLOB_HEADER_SIZE) {
        return NO;
    }
    memset(outStroke, 0, sizeof(*outStroke));
    size_t len = (size_t)self.pointsBlob.length;
    uint8_t *copy = (uint8_t *)malloc(len);
    if (copy == NULL) {
        return NO;
    }
    memcpy(copy, self.pointsBlob.bytes, len);
    outStroke->id = self.drawingId;
    outStroke->book_id = self.bookId;
    outStroke->page_index = (int32_t)self.pageIndex;
    outStroke->tool = (int32_t)self.tool;
    outStroke->color_argb = self.colorARGB;
    outStroke->width_norm = (float)self.widthNorm;
    outStroke->bbox.min_x = (float)self.bboxMinX;
    outStroke->bbox.min_y = (float)self.bboxMinY;
    outStroke->bbox.max_x = (float)self.bboxMaxX;
    outStroke->bbox.max_y = (float)self.bboxMaxY;
    outStroke->blob = copy;
    outStroke->blob_len = len;
    outStroke->created_at = self.createdAt;
    outStroke->updated_at = self.updatedAt;
    return YES;
}

+ (instancetype)drawingFromCStrokeData:(const K93InkStrokeData *)stroke {
    if (stroke == NULL || stroke->blob == NULL || stroke->blob_len < K93_INK_BLOB_HEADER_SIZE) {
        return nil;
    }
    K93PageDrawing *d = [[K93PageDrawing alloc] init];
    d.drawingId = stroke->id;
    d.bookId = stroke->book_id;
    d.pageIndex = (NSInteger)stroke->page_index;
    d.tool = (stroke->tool == K93InkToolHighlighter) ? K93InkToolHighlighter : K93InkToolPen;
    d.colorARGB = stroke->color_argb;
    d.widthNorm = (CGFloat)stroke->width_norm;
    d.bboxMinX = (CGFloat)stroke->bbox.min_x;
    d.bboxMinY = (CGFloat)stroke->bbox.min_y;
    d.bboxMaxX = (CGFloat)stroke->bbox.max_x;
    d.bboxMaxY = (CGFloat)stroke->bbox.max_y;
    d.pointsBlob = [NSData dataWithBytes:stroke->blob length:stroke->blob_len];
    d.createdAt = stroke->created_at;
    d.updatedAt = stroke->updated_at;
    return d;
}

@end

static NSString *K93ColString(sqlite3_stmt *stmt, int col) {
    const unsigned char *txt = sqlite3_column_text(stmt, col);
    if (txt == NULL) {
        return @"";
    }
    return [NSString stringWithUTF8String:(const char *)txt] ?: @"";
}

static void K93BindString(sqlite3_stmt *stmt, int idx, NSString *str) {
    const char *utf8 = (str != nil) ? str.UTF8String : "";
    sqlite3_bind_text(stmt, idx, utf8 ? utf8 : "", -1, SQLITE_TRANSIENT);
}

static K93Book *K93BookFromStmt(sqlite3_stmt *stmt) {
    K93Book *b = [[K93Book alloc] init];
    b.bookId              = sqlite3_column_int64(stmt, 0);
    b.filePath            = K93ColString(stmt, 1);
    b.fileName            = K93ColString(stmt, 2);
    b.title               = K93ColString(stmt, 3);
    b.author              = K93ColString(stmt, 4);
    b.language            = K93ColString(stmt, 5);
    b.format              = (K93BookFormat)sqlite3_column_int(stmt, 6);
    b.fileSize            = sqlite3_column_int64(stmt, 7);
    b.fileMtime           = sqlite3_column_double(stmt, 8);
    b.partialMD5          = K93ColString(stmt, 9);
    b.coverCachePath      = K93ColString(stmt, 10);
    b.totalPages          = (NSInteger)sqlite3_column_int(stmt, 11);
    b.currentPage         = (NSInteger)sqlite3_column_int(stmt, 12);
    b.currentChapter      = (NSInteger)sqlite3_column_int(stmt, 13);
    b.charOffset          = (NSInteger)sqlite3_column_int(stmt, 14);
    b.progress            = sqlite3_column_double(stmt, 15);
    b.lastOpened          = sqlite3_column_double(stmt, 16);
    b.addedAt             = sqlite3_column_double(stmt, 17);
    b.durationSeconds     = sqlite3_column_double(stmt, 18);
    b.lastPositionSeconds = sqlite3_column_double(stmt, 19);
    double rate           = sqlite3_column_double(stmt, 20);
    b.playbackRate        = (rate >= 0.5 && rate <= 3.0) ? rate : 1.0;
    b.seriesName          = K93ColString(stmt, 21);
    b.seriesIndex         = sqlite3_column_double(stmt, 22);
    NSInteger st          = (NSInteger)sqlite3_column_int(stmt, 23);
    b.readingStatus       = (st >= K93ReadingStatusUnread && st <= K93ReadingStatusFinished)
                            ? (K93ReadingStatus)st : K93ReadingStatusUnread;
    b.tags                = K93ColString(stmt, 24);
    b.folderRelPath       = K93ColString(stmt, 25);
    return b;
}

static const char *const kBookSelectCols =
    "SELECT id, path, filename, title, author, language, format, file_size, file_mtime, "
    "partial_md5, cover_path, total_pages, current_page, current_chapter, char_offset, "
    "progress, last_opened, added_at, duration_sec, last_position_sec, playback_rate, "
    "series_name, series_index, reading_status, tags, folder_relpath FROM books";

static size_t K93FoldNSStringIntoBuffer(NSString *raw, char **outHeapBuf, char stackBuf[4096], const char **outPtr) {
    *outHeapBuf = NULL;
    *outPtr = "";
    if (raw.length == 0) {
        stackBuf[0] = '\0';
        *outPtr = stackBuf;
        return 0;
    }
    const char *utf8 = raw.UTF8String;
    if (utf8 == NULL || utf8[0] == '\0') {
        stackBuf[0] = '\0';
        *outPtr = stackBuf;
        return 0;
    }
    size_t srcLen = strlen(utf8);
    size_t cap = srcLen * 2 + 16;
    if (cap <= 4096) {
        size_t n = k93_fold_utf8(utf8, stackBuf, 4096);
        *outPtr = stackBuf;
        return n;
    }
    char *heap = (char *)malloc(cap);
    if (heap == NULL) {
        size_t n = k93_fold_utf8(utf8, stackBuf, 4096);
        *outPtr = stackBuf;
        return n;
    }
    size_t n = k93_fold_utf8(utf8, heap, cap);
    *outHeapBuf = heap;
    *outPtr = heap;
    return n;
}

@interface K93Database () {
    sqlite3 *_db;
    dispatch_queue_t _queue;
}
@property (nonatomic, readwrite, copy) NSString *databasePath;
@property (nonatomic, readwrite) NSInteger schemaVersion;
@end

@implementation K93Database

+ (instancetype)sharedDatabase {
    static K93Database *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSError *err = nil;
        shared = [[K93Database alloc] initWithPath:K93DefaultDatabasePath error:&err];
    });
    return shared;
}

- (BOOL)openLockedWithError:(NSError **)error {
    if (_db != NULL) {
        sqlite3_close(_db);
        _db = NULL;
    }

    NSString *dir = [_databasePath stringByDeletingLastPathComponent];
    if (dir.length > 0 && ![_databasePath isEqualToString:@":memory:"]) {
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    }

    int rc = sqlite3_open_v2(_databasePath.UTF8String, &_db,
                             SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL);
    if (rc != SQLITE_OK) {
        NSString *msg = _db ? [NSString stringWithUTF8String:sqlite3_errmsg(_db)] : @"sqlite3_open_v2 failed";
        if (_db) {
            sqlite3_close(_db);
            _db = NULL;
        }
        if (error) {
            *error = [NSError errorWithDomain:@"K93Database"
                                         code:rc
                                     userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"DB open error" }];
        }
        return NO;
    }

    /* Enforce 1 MB SQLite page cache cap & file-backed temp store on every opened connection */
    (void)sqlite3_exec(_db, "PRAGMA cache_size = -1024;", NULL, NULL, NULL);
    (void)sqlite3_exec(_db, "PRAGMA temp_store = FILE;", NULL, NULL, NULL);

    char errBuf[256] = {0};
    rc = k93_db_apply_migrations(_db, errBuf, sizeof(errBuf));
    if (rc != SQLITE_OK) {
        sqlite3_close(_db);
        _db = NULL;
        if (error) {
            *error = [NSError errorWithDomain:@"K93Database"
                                         code:rc
                                     userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithUTF8String:errBuf] ?: @"Migration error" }];
        }
        return NO;
    }

    _schemaVersion = k93_db_get_schema_version(_db);
    return YES;
}

- (instancetype)initWithPath:(NSString *)dbPath error:(NSError **)error {
    self = [super init];
    if (!self) {
        return nil;
    }

    _databasePath = [dbPath copy];
    _queue = dispatch_queue_create("org.olekkut.k93reader.sqlite", DISPATCH_QUEUE_SERIAL);

    if (![self openLockedWithError:error]) {
        return nil;
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleMemoryCoordinatorTier:)
                                                 name:K93MemoryCoordinatorDidTriggerTierNotification
                                               object:nil];
    return self;
}

- (void)handleMemoryCoordinatorTier:(NSNotification *)note {
    NSNumber *tierNum = note.userInfo[K93MemoryCoordinatorTierKey];
    K93MemoryTier tier = (K93MemoryTier)tierNum.integerValue;
    if (tier >= K93MemoryTier2) {
        [self purgeActiveBookFTS];
    }
    if (tier >= K93MemoryTier1) {
        [self releaseMemory];
    }
}

- (void)releaseMemory {
    if (_queue == nil) return;
    dispatch_sync(_queue, ^{
        if (self->_db != NULL) {
            (void)sqlite3_db_release_memory(self->_db);
        }
        (void)sqlite3_release_memory(1024 * 1024);
    });
}

- (void)close {
    if (_queue == nil) return;
    dispatch_sync(_queue, ^{
        if (self->_db != NULL) {
            sqlite3_close(self->_db);
            self->_db = NULL;
        }
    });
}

- (BOOL)checkpointWAL {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        int rc = sqlite3_wal_checkpoint_v2(self->_db, NULL, SQLITE_CHECKPOINT_TRUNCATE, NULL, NULL);
        ok = (rc == SQLITE_OK);
    });
    return ok;
}

- (BOOL)reloadFromDiskWithError:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        ok = [self openLockedWithError:&localErr];
    });
    if (error && localErr) {
        *error = localErr;
    }
    return ok;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_db != NULL) {
        sqlite3_close(_db);
        _db = NULL;
    }
}

#pragma mark - Books

- (K93Book *)bookForPathLocked:(NSString *)filePath {
    if (_db == NULL || filePath.length == 0) return nil;
    char sql[512];
    snprintf(sql, sizeof(sql), "%s WHERE path = ? LIMIT 1;", kBookSelectCols);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(_db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        return nil;
    }
    K93BindString(stmt, 1, filePath);
    K93Book *result = nil;
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        result = K93BookFromStmt(stmt);
    }
    sqlite3_finalize(stmt);
    return result;
}

- (K93Book *)bookForPath:(NSString *)filePath {
    __block K93Book *result = nil;
    dispatch_sync(_queue, ^{
        result = [self bookForPathLocked:filePath];
    });
    return result;
}

- (K93Book *)bookForId:(int64_t)bookId {
    __block K93Book *result = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookId <= 0) return;
        char sql[512];
        snprintf(sql, sizeof(sql), "%s WHERE id = ? LIMIT 1;", kBookSelectCols);
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            result = K93BookFromStmt(stmt);
        }
        sqlite3_finalize(stmt);
    });
    return result;
}

- (K93Book *)bookForPartialMD5:(NSString *)partialMD5 {
    NSString *trimmed = [partialMD5 stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return nil;
    __block K93Book *result = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        char sql[512];
        snprintf(sql, sizeof(sql), "%s WHERE LOWER(partial_md5) = LOWER(?) LIMIT 1;", kBookSelectCols);
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        K93BindString(stmt, 1, trimmed);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            result = K93BookFromStmt(stmt);
        }
        sqlite3_finalize(stmt);
    });
    return result;
}

- (K93Book *)upsertBook:(K93Book *)book {
    if (book == nil || book.filePath.length == 0) return nil;
    __block K93Book *saved = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        K93Book *existing = [self bookForPathLocked:book.filePath];
        double now = [[NSDate date] timeIntervalSince1970];

        if (existing != nil) {
            const char *sql =
                "UPDATE books SET filename=?, title=?, author=?, language=?, format=?, "
                "file_size=?, file_mtime=?, partial_md5=?, "
                "cover_path=CASE WHEN ? != '' THEN ? ELSE cover_path END, "
                "total_pages=CASE WHEN ? > 0 THEN ? ELSE total_pages END, "
                "duration_sec=CASE WHEN ? > 0.0 THEN ? ELSE duration_sec END, "
                "last_position_sec=CASE WHEN ? > 0.0 THEN ? ELSE last_position_sec END, "
                "series_name=CASE WHEN ? != '' THEN ? ELSE series_name END, "
                "series_index=CASE WHEN ? > 0.0 THEN ? ELSE series_index END, "
                "tags=CASE WHEN ? != '' THEN ? ELSE tags END, "
                "folder_relpath=CASE WHEN ? != '' THEN ? ELSE folder_relpath END "
                "WHERE id=?;";
            sqlite3_stmt *stmt = NULL;
            if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
                K93BindString(stmt, 1, book.fileName.length ? book.fileName : book.filePath.lastPathComponent);
                K93BindString(stmt, 2, book.title.length ? book.title : existing.title);
                K93BindString(stmt, 3, book.author.length ? book.author : existing.author);
                K93BindString(stmt, 4, book.language.length ? book.language : existing.language);
                sqlite3_bind_int(stmt, 5, (int)book.format);
                sqlite3_bind_int64(stmt, 6, book.fileSize);
                sqlite3_bind_double(stmt, 7, book.fileMtime);
                K93BindString(stmt, 8, book.partialMD5.length ? book.partialMD5 : existing.partialMD5);
                K93BindString(stmt, 9, book.coverCachePath ?: @"");
                K93BindString(stmt, 10, book.coverCachePath ?: @"");
                sqlite3_bind_int(stmt, 11, (int)book.totalPages);
                sqlite3_bind_int(stmt, 12, (int)book.totalPages);
                sqlite3_bind_double(stmt, 13, book.durationSeconds);
                sqlite3_bind_double(stmt, 14, book.durationSeconds);
                sqlite3_bind_double(stmt, 15, book.lastPositionSeconds);
                sqlite3_bind_double(stmt, 16, book.lastPositionSeconds);
                K93BindString(stmt, 17, book.seriesName ?: @"");
                K93BindString(stmt, 18, book.seriesName ?: @"");
                sqlite3_bind_double(stmt, 19, book.seriesIndex);
                sqlite3_bind_double(stmt, 20, book.seriesIndex);
                K93BindString(stmt, 21, book.tags ?: @"");
                K93BindString(stmt, 22, book.tags ?: @"");
                K93BindString(stmt, 23, book.folderRelPath ?: @"");
                K93BindString(stmt, 24, book.folderRelPath ?: @"");
                sqlite3_bind_int64(stmt, 25, existing.bookId);
                sqlite3_step(stmt);
                sqlite3_finalize(stmt);
            }
            saved = [self bookForPathLocked:book.filePath];
        } else {
            const char *sql =
                "INSERT INTO books(path, filename, title, author, language, format, file_size, "
                "file_mtime, partial_md5, cover_path, total_pages, current_page, current_chapter, "
                "char_offset, progress, last_opened, added_at, duration_sec, last_position_sec, playback_rate, "
                "series_name, series_index, reading_status, tags, folder_relpath) "
                "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);";
            sqlite3_stmt *stmt = NULL;
            if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
                K93BindString(stmt, 1, book.filePath);
                K93BindString(stmt, 2, book.fileName.length ? book.fileName : book.filePath.lastPathComponent);
                K93BindString(stmt, 3, book.title.length ? book.title : book.filePath.lastPathComponent.stringByDeletingPathExtension);
                K93BindString(stmt, 4, book.author ?: @"");
                K93BindString(stmt, 5, book.language ?: @"");
                sqlite3_bind_int(stmt, 6, (int)book.format);
                sqlite3_bind_int64(stmt, 7, book.fileSize);
                sqlite3_bind_double(stmt, 8, book.fileMtime);
                K93BindString(stmt, 9, book.partialMD5 ?: @"");
                K93BindString(stmt, 10, book.coverCachePath ?: @"");
                sqlite3_bind_int(stmt, 11, (int)book.totalPages);
                sqlite3_bind_int(stmt, 12, (int)book.currentPage);
                sqlite3_bind_int(stmt, 13, (int)book.currentChapter);
                sqlite3_bind_int(stmt, 14, (int)book.charOffset);
                sqlite3_bind_double(stmt, 15, book.progress);
                sqlite3_bind_double(stmt, 16, book.lastOpened);
                sqlite3_bind_double(stmt, 17, book.addedAt > 0 ? book.addedAt : now);
                sqlite3_bind_double(stmt, 18, book.durationSeconds > 0.0 ? book.durationSeconds : 0.0);
                sqlite3_bind_double(stmt, 19, book.lastPositionSeconds > 0.0 ? book.lastPositionSeconds : 0.0);
                double safeRate = (book.playbackRate >= 0.5 && book.playbackRate <= 3.0) ? book.playbackRate : 1.0;
                sqlite3_bind_double(stmt, 20, safeRate);
                K93BindString(stmt, 21, book.seriesName ?: @"");
                sqlite3_bind_double(stmt, 22, book.seriesIndex);
                K93ReadingStatus initialStatus = book.readingStatus;
                if (initialStatus == K93ReadingStatusUnread) {
                    if (book.progress >= 0.98) initialStatus = K93ReadingStatusFinished;
                    else if (book.progress > 0.0 || book.lastOpened > 0.0) initialStatus = K93ReadingStatusReading;
                }
                sqlite3_bind_int(stmt, 23, (int)initialStatus);
                K93BindString(stmt, 24, book.tags ?: @"");
                K93BindString(stmt, 25, book.folderRelPath ?: @"");
                sqlite3_step(stmt);
                sqlite3_finalize(stmt);
            }
            saved = [self bookForPathLocked:book.filePath];
        }
        if (saved != nil && saved.bookId > 0) {
            [self reindexLibraryFTSLockedForBookId:saved.bookId];
        }
    });
    return saved;
}

- (NSArray<K93Book *> *)allBooksSortedBy:(K93SortOrder)sortOrder searchQuery:(NSString *)query {
    __block NSMutableArray<K93Book *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        NSString *trimmed = [query stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        BOOL hasQuery = (trimmed.length > 0);

        const char *orderClause = "CASE WHEN last_opened > 0 THEN last_opened ELSE added_at END DESC, title COLLATE NOCASE ASC";
        switch (sortOrder) {
            case K93SortOrderTitle:
                orderClause = "title COLLATE NOCASE ASC, filename COLLATE NOCASE ASC";
                break;
            case K93SortOrderAuthor:
                orderClause = "CASE WHEN author = '' THEN 1 ELSE 0 END ASC, author COLLATE NOCASE ASC, title COLLATE NOCASE ASC";
                break;
            case K93SortOrderFormat:
                orderClause = "format ASC, title COLLATE NOCASE ASC";
                break;
            case K93SortOrderSize:
                orderClause = "file_size DESC, title COLLATE NOCASE ASC";
                break;
            case K93SortOrderRecent:
            default:
                break;
        }

        char ftsExpr[512] = {0};
        BOOL useFTS = NO;
        if (hasQuery) {
            size_t ftsLen = k93_fts4_build_prefix_query(trimmed.UTF8String, ftsExpr, sizeof(ftsExpr));
            useFTS = (ftsLen > 0);
        }

        NSString *sqlStr = nil;
        if (useFTS) {
            sqlStr = [NSString stringWithFormat:
                      @"%s WHERE id IN (SELECT CAST(book_id AS INTEGER) FROM library_fts WHERE folded_text MATCH ?) ORDER BY %s;",
                      kBookSelectCols, orderClause];
        } else if (hasQuery) {
            sqlStr = [NSString stringWithFormat:
                      @"%s WHERE (title LIKE ? OR author LIKE ? OR series_name LIKE ? OR filename LIKE ?) ORDER BY %s;",
                      kBookSelectCols, orderClause];
        } else {
            sqlStr = [NSString stringWithFormat:@"%s ORDER BY %s;", kBookSelectCols, orderClause];
        }

        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sqlStr.UTF8String, -1, &stmt, NULL) != SQLITE_OK) {
            return;
        }
        if (useFTS) {
            sqlite3_bind_text(stmt, 1, ftsExpr, -1, SQLITE_TRANSIENT);
        } else if (hasQuery) {
            NSString *pattern = [NSString stringWithFormat:@"%%%@%%", trimmed];
            K93BindString(stmt, 1, pattern);
            K93BindString(stmt, 2, pattern);
            K93BindString(stmt, 3, pattern);
            K93BindString(stmt, 4, pattern);
        }
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93BookFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (BOOL)updateProgressForBookId:(int64_t)bookId
                    currentPage:(NSInteger)currentPage
                     totalPages:(NSInteger)totalPages
                 currentChapter:(NSInteger)currentChapter
                     charOffset:(NSInteger)charOffset
                       progress:(double)progress {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookId <= 0) return;
        double clamped = progress < 0.0 ? 0.0 : (progress > 1.0 ? 1.0 : progress);
        double now = [[NSDate date] timeIntervalSince1970];
        int autoStatus = (clamped >= 0.98) ? (int)K93ReadingStatusFinished
                         : ((clamped > 0.0 || currentPage > 0) ? (int)K93ReadingStatusReading : (int)K93ReadingStatusUnread);
        const char *sql =
            "UPDATE books SET current_page=?, "
            "total_pages=CASE WHEN ? > 0 THEN ? ELSE total_pages END, "
            "current_chapter=?, char_offset=?, progress=?, last_opened=?, "
            "reading_status=CASE WHEN ? > 0 THEN ? ELSE reading_status END "
            "WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int(stmt, 1, (int)currentPage);
            sqlite3_bind_int(stmt, 2, (int)totalPages);
            sqlite3_bind_int(stmt, 3, (int)totalPages);
            sqlite3_bind_int(stmt, 4, (int)currentChapter);
            sqlite3_bind_int(stmt, 5, (int)charOffset);
            sqlite3_bind_double(stmt, 6, clamped);
            sqlite3_bind_double(stmt, 7, now);
            sqlite3_bind_int(stmt, 8, autoStatus);
            sqlite3_bind_int(stmt, 9, autoStatus);
            sqlite3_bind_int64(stmt, 10, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)updateCoverCachePath:(NSString *)coverPath forBookId:(int64_t)bookId {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookId <= 0) return;
        const char *sql = "UPDATE books SET cover_path=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, coverPath ?: @"");
            sqlite3_bind_int64(stmt, 2, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)updateTitle:(NSString *)title forBookId:(int64_t)bookId {
    NSString *trimmed = [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "UPDATE books SET title=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, trimmed);
            sqlite3_bind_int64(stmt, 2, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok) {
            [self reindexLibraryFTSLockedForBookId:bookId];
        }
    });
    return ok;
}

- (BOOL)updateTitle:(NSString *)title author:(NSString *)author forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    NSString *trimmedTitle = title ? [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
    NSString *trimmedAuthor = author ? [author stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
    if (trimmedTitle.length == 0 && trimmedAuthor == nil) return NO;

    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "UPDATE books SET "
            "title = CASE WHEN ? != '' THEN ? ELSE title END, "
            "author = CASE WHEN ? = 1 THEN ? ELSE author END "
            "WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, trimmedTitle ?: @"");
            K93BindString(stmt, 2, trimmedTitle ?: @"");
            sqlite3_bind_int(stmt, 3, (trimmedAuthor != nil) ? 1 : 0);
            K93BindString(stmt, 4, trimmedAuthor ?: @"");
            sqlite3_bind_int64(stmt, 5, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok) {
            [self reindexLibraryFTSLockedForBookId:bookId];
        }
    });
    return ok;
}

- (BOOL)updateSeriesName:(NSString *)seriesName seriesIndex:(double)seriesIndex forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    NSString *cleanSeries = seriesName
        ? [seriesName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    double safeIndex = (isnan(seriesIndex) || isinf(seriesIndex) || seriesIndex < 0.0) ? 0.0 : seriesIndex;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "UPDATE books SET series_name=?, series_index=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, cleanSeries);
            sqlite3_bind_double(stmt, 2, safeIndex);
            sqlite3_bind_int64(stmt, 3, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok) {
            [self reindexLibraryFTSLockedForBookId:bookId];
        }
    });
    return ok;
}

- (BOOL)updateReadingStatus:(K93ReadingStatus)status forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    int st = (status >= K93ReadingStatusUnread && status <= K93ReadingStatusFinished)
             ? (int)status : (int)K93ReadingStatusUnread;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "UPDATE books SET reading_status=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int(stmt, 1, st);
            sqlite3_bind_int64(stmt, 2, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)updateTags:(NSString *)tags forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    NSString *cleanTags = tags
        ? [tags stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "UPDATE books SET tags=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, cleanTags);
            sqlite3_bind_int64(stmt, 2, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok) {
            [self reindexLibraryFTSLockedForBookId:bookId];
        }
    });
    return ok;
}

- (BOOL)updateFolderRelPath:(NSString *)folderRelPath forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    NSString *cleanRel = folderRelPath
        ? [folderRelPath stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "UPDATE books SET folder_relpath=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, cleanRel);
            sqlite3_bind_int64(stmt, 2, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (NSArray<K93Book *> *)booksInSeries:(NSString *)seriesName {
    if (seriesName.length == 0) return @[];
    __block NSMutableArray<K93Book *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        char sql[512];
        snprintf(sql, sizeof(sql),
                 "%s WHERE series_name = ? COLLATE NOCASE "
                 "ORDER BY CASE WHEN series_index > 0.0 THEN 0 ELSE 1 END ASC, "
                 "series_index ASC, title COLLATE NOCASE ASC;",
                 kBookSelectCols);
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        K93BindString(stmt, 1, seriesName);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93BookFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<NSString *> *)allSeriesNames {
    __block NSMutableArray<NSString *> *names = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT DISTINCT series_name FROM books "
            "WHERE series_name != '' ORDER BY series_name COLLATE NOCASE ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *s = K93ColString(stmt, 0);
            if (s.length > 0) [names addObject:s];
        }
        sqlite3_finalize(stmt);
    });
    return names;
}

- (NSArray<NSString *> *)allFolderRelPaths {
    __block NSMutableArray<NSString *> *paths = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT DISTINCT folder_relpath FROM books "
            "WHERE folder_relpath != '' ORDER BY folder_relpath COLLATE NOCASE ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *p = K93ColString(stmt, 0);
            if (p.length > 0) [paths addObject:p];
        }
        sqlite3_finalize(stmt);
    });
    return paths;
}

- (BOOL)resetProgressForBookId:(int64_t)bookId {
    return [self resetProgressForBookId:bookId alsoResetStats:NO];
}

- (BOOL)resetProgressForBook:(int64_t)bookId alsoResetStats:(BOOL)resetStats {
    return [self resetProgressForBookId:bookId alsoResetStats:resetStats];
}

- (BOOL)resetProgressForBookId:(int64_t)bookId alsoResetStats:(BOOL)resetStats {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "UPDATE books SET current_page=0, current_chapter=0, char_offset=0, "
            "progress=0.0, last_opened=0, last_position_sec=0.0, reading_status=0 "
            "WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok && resetStats) {
            ok = (k93_db_reset_reading_stats_for_book(self->_db, bookId, NULL, 0) == SQLITE_OK);
        }
    });
    return ok;
}

- (BOOL)deleteBookWithId:(int64_t)bookId {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookId <= 0) return;
        const char *sql = "DELETE FROM books WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok) {
            [self deleteLibraryFTSLockedForBookId:bookId];
        }
    });
    return ok;
}

- (BOOL)deleteBookAtPath:(NSString *)filePath {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || filePath.length == 0) return;
        K93Book *existing = [self bookForPathLocked:filePath];
        const char *sql = "DELETE FROM books WHERE path=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, filePath);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok && existing != nil && existing.bookId > 0) {
            [self deleteLibraryFTSLockedForBookId:existing.bookId];
        }
    });
    return ok;
}

#pragma mark - Audiobook Progress & Duration (Schema v3)

- (BOOL)updateAudiobookDuration:(double)durationSeconds forBookId:(int64_t)bookId {
    if (bookId <= 0 || durationSeconds < 0.0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "UPDATE books SET duration_sec=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_double(stmt, 1, durationSeconds);
            sqlite3_bind_int64(stmt, 2, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)updateAudiobookPosition:(double)positionSeconds
                       duration:(double)durationSeconds
                 currentChapter:(NSInteger)currentChapter
                       progress:(double)progress
                      forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        double safePos = positionSeconds < 0.0 ? 0.0 : positionSeconds;
        double safeDur = durationSeconds < 0.0 ? 0.0 : durationSeconds;
        double clamped = progress;
        if (clamped < 0.0 && safeDur > 0.0) {
            clamped = safePos / safeDur;
        }
        if (clamped < 0.0) clamped = 0.0;
        if (clamped > 1.0) clamped = 1.0;
        double now = [[NSDate date] timeIntervalSince1970];
        int autoStatus = (clamped >= 0.98) ? (int)K93ReadingStatusFinished
                         : ((clamped > 0.0 || safePos > 0.5) ? (int)K93ReadingStatusReading : (int)K93ReadingStatusUnread);
        const char *sql =
            "UPDATE books SET last_position_sec=?, "
            "duration_sec=CASE WHEN ? > 0.0 THEN ? ELSE duration_sec END, "
            "current_chapter=?, progress=?, last_opened=?, "
            "reading_status=CASE WHEN ? > 0 THEN ? ELSE reading_status END "
            "WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_double(stmt, 1, safePos);
            sqlite3_bind_double(stmt, 2, safeDur);
            sqlite3_bind_double(stmt, 3, safeDur);
            sqlite3_bind_int(stmt, 4, (int)currentChapter);
            sqlite3_bind_double(stmt, 5, clamped);
            sqlite3_bind_double(stmt, 6, now);
            sqlite3_bind_int(stmt, 7, autoStatus);
            sqlite3_bind_int(stmt, 8, autoStatus);
            sqlite3_bind_int64(stmt, 9, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)readAudiobookPosition:(double *)outPositionSeconds
                     duration:(double *)outDurationSeconds
                    forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL found = NO;
    __block double pos = 0.0;
    __block double dur = 0.0;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "SELECT last_position_sec, duration_sec FROM books WHERE id=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                pos = sqlite3_column_double(stmt, 0);
                dur = sqlite3_column_double(stmt, 1);
                found = YES;
            }
            sqlite3_finalize(stmt);
        }
    });
    if (found) {
        if (outPositionSeconds) *outPositionSeconds = pos;
        if (outDurationSeconds) *outDurationSeconds = dur;
    }
    return found;
}

- (BOOL)updateAudiobookPlaybackRate:(double)playbackRate forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    double safeRate = playbackRate;
    if (isnan(safeRate) || isinf(safeRate) || safeRate < 0.5) safeRate = 0.75;
    if (safeRate > 3.0) safeRate = 2.0;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "UPDATE books SET playback_rate=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_double(stmt, 1, safeRate);
            sqlite3_bind_int64(stmt, 2, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (double)audiobookPlaybackRateForBookId:(int64_t)bookId {
    if (bookId <= 0) return 1.0;
    __block double rate = 1.0;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "SELECT playback_rate FROM books WHERE id=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                double r = sqlite3_column_double(stmt, 0);
                if (r >= 0.5 && r <= 3.0) {
                    rate = r;
                }
            }
            sqlite3_finalize(stmt);
        }
    });
    return rate;
}

#pragma mark - Audio Notes (Schema v4)

static K93AudioNote *K93AudioNoteFromStmt(sqlite3_stmt *stmt) {
    K93AudioNote *n = [[K93AudioNote alloc] init];
    n.noteId           = sqlite3_column_int64(stmt, 0);
    n.bookId           = sqlite3_column_int64(stmt, 1);
    n.timestampSeconds = sqlite3_column_double(stmt, 2);
    n.chapterIndex     = (NSInteger)sqlite3_column_int(stmt, 3);
    n.chapterTitle     = K93ColString(stmt, 4);
    n.note             = K93ColString(stmt, 5);
    n.createdAt        = sqlite3_column_double(stmt, 6);
    return n;
}

- (K93AudioNote *)addAudioNote:(K93AudioNote *)audioNote {
    if (audioNote == nil || audioNote.bookId <= 0) return nil;
    __block K93AudioNote *out = [audioNote copy];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) {
            out = nil;
            return;
        }
        double now = out.createdAt > 0.0 ? out.createdAt : [[NSDate date] timeIntervalSince1970];
        out.createdAt = now;
        double safeTs = out.timestampSeconds < 0.0 ? 0.0 : out.timestampSeconds;
        out.timestampSeconds = safeTs;
        const char *sql =
            "INSERT INTO audio_notes(book_id, timestamp_sec, chapter_index, chapter_title, note, created_at) "
            "VALUES(?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, out.bookId);
            sqlite3_bind_double(stmt, 2, safeTs);
            sqlite3_bind_int(stmt, 3, (int)out.chapterIndex);
            K93BindString(stmt, 4, out.chapterTitle ?: @"");
            K93BindString(stmt, 5, out.note ?: @"");
            sqlite3_bind_double(stmt, 6, now);
            if (sqlite3_step(stmt) == SQLITE_DONE) {
                out.noteId = sqlite3_last_insert_rowid(self->_db);
                [self reindexLibraryFTSLockedForBookId:out.bookId];
            } else {
                out = nil;
            }
            sqlite3_finalize(stmt);
        } else {
            out = nil;
        }
    });
    return out;
}

- (BOOL)updateAudioNoteText:(NSString *)note forAudioNoteId:(int64_t)audioNoteId {
    if (audioNoteId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        int64_t ownerBookId = 0;
        sqlite3_stmt *sel = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT book_id FROM audio_notes WHERE id=? LIMIT 1;", -1, &sel, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(sel, 1, audioNoteId);
            if (sqlite3_step(sel) == SQLITE_ROW) ownerBookId = sqlite3_column_int64(sel, 0);
            sqlite3_finalize(sel);
        }
        const char *sql = "UPDATE audio_notes SET note=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, note ?: @"");
            sqlite3_bind_int64(stmt, 2, audioNoteId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok && ownerBookId > 0) {
            [self reindexLibraryFTSLockedForBookId:ownerBookId];
        }
    });
    return ok;
}

- (NSArray<K93AudioNote *> *)audioNotesForBookId:(int64_t)bookId {
    __block NSMutableArray<K93AudioNote *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookId <= 0) return;
        const char *sql =
            "SELECT id, book_id, timestamp_sec, chapter_index, chapter_title, note, created_at "
            "FROM audio_notes WHERE book_id=? ORDER BY timestamp_sec ASC, created_at ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93AudioNoteFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<K93AudioNote *> *)allAudioNotes {
    __block NSMutableArray<K93AudioNote *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT id, book_id, timestamp_sec, chapter_index, chapter_title, note, created_at "
            "FROM audio_notes ORDER BY created_at DESC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93AudioNoteFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (BOOL)deleteAudioNoteWithId:(int64_t)audioNoteId {
    if (audioNoteId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        int64_t ownerBookId = 0;
        sqlite3_stmt *sel = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT book_id FROM audio_notes WHERE id=? LIMIT 1;", -1, &sel, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(sel, 1, audioNoteId);
            if (sqlite3_step(sel) == SQLITE_ROW) ownerBookId = sqlite3_column_int64(sel, 0);
            sqlite3_finalize(sel);
        }
        const char *sql = "DELETE FROM audio_notes WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, audioNoteId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok && ownerBookId > 0) {
            [self reindexLibraryFTSLockedForBookId:ownerBookId];
        }
    });
    return ok;
}

- (K93Bookmark *)upsertRollingSleepBookmarkForBookId:(int64_t)bookId
                                    timestampSeconds:(double)timestampSeconds
                                        chapterIndex:(NSInteger)chapterIndex
                                             excerpt:(NSString *)excerpt {
    if (bookId <= 0) return nil;
    double safeTs = timestampSeconds < 0.0 ? 0.0 : timestampSeconds;
    NSString *label = @"Sleep timer start";
    NSString *safeExcerpt = excerpt.length > 0 ? excerpt : K93FormatDurationSeconds(safeTs);

    __block K93Bookmark *result = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        double now = [[NSDate date] timeIntervalSince1970];
        int64_t existingId = 0;

        const char *findSQL = "SELECT id FROM bookmarks WHERE book_id=? AND label=? LIMIT 1;";
        sqlite3_stmt *findStmt = NULL;
        if (sqlite3_prepare_v2(self->_db, findSQL, -1, &findStmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(findStmt, 1, bookId);
            K93BindString(findStmt, 2, label);
            if (sqlite3_step(findStmt) == SQLITE_ROW) {
                existingId = sqlite3_column_int64(findStmt, 0);
            }
            sqlite3_finalize(findStmt);
        }

        if (existingId > 0) {
            const char *updSQL =
                "UPDATE bookmarks SET page_index=?, chapter_index=?, timestamp_sec=?, excerpt=?, created_at=? "
                "WHERE id=?;";
            sqlite3_stmt *updStmt = NULL;
            if (sqlite3_prepare_v2(self->_db, updSQL, -1, &updStmt, NULL) == SQLITE_OK) {
                sqlite3_bind_int(updStmt, 1, (int)llround(safeTs));
                sqlite3_bind_int(updStmt, 2, (int)chapterIndex);
                sqlite3_bind_double(updStmt, 3, safeTs);
                K93BindString(updStmt, 4, safeExcerpt);
                sqlite3_bind_double(updStmt, 5, now);
                sqlite3_bind_int64(updStmt, 6, existingId);
                if (sqlite3_step(updStmt) == SQLITE_DONE) {
                    K93Bookmark *bm = [[K93Bookmark alloc] init];
                    bm.bookmarkId = existingId;
                    bm.bookId = bookId;
                    bm.pageIndex = (NSInteger)llround(safeTs);
                    bm.chapterIndex = chapterIndex;
                    bm.timestampSeconds = safeTs;
                    bm.label = label;
                    bm.excerpt = safeExcerpt;
                    bm.createdAt = now;
                    result = bm;
                }
                sqlite3_finalize(updStmt);
            }
        } else {
            const char *insSQL =
                "INSERT INTO bookmarks(book_id, page_index, chapter_index, char_offset, timestamp_sec, label, excerpt, created_at) "
                "VALUES(?, ?, ?, 0, ?, ?, ?, ?);";
            sqlite3_stmt *insStmt = NULL;
            if (sqlite3_prepare_v2(self->_db, insSQL, -1, &insStmt, NULL) == SQLITE_OK) {
                sqlite3_bind_int64(insStmt, 1, bookId);
                sqlite3_bind_int(insStmt, 2, (int)llround(safeTs));
                sqlite3_bind_int(insStmt, 3, (int)chapterIndex);
                sqlite3_bind_double(insStmt, 4, safeTs);
                K93BindString(insStmt, 5, label);
                K93BindString(insStmt, 6, safeExcerpt);
                sqlite3_bind_double(insStmt, 7, now);
                if (sqlite3_step(insStmt) == SQLITE_DONE) {
                    K93Bookmark *bm = [[K93Bookmark alloc] init];
                    bm.bookmarkId = sqlite3_last_insert_rowid(self->_db);
                    bm.bookId = bookId;
                    bm.pageIndex = (NSInteger)llround(safeTs);
                    bm.chapterIndex = chapterIndex;
                    bm.timestampSeconds = safeTs;
                    bm.label = label;
                    bm.excerpt = safeExcerpt;
                    bm.createdAt = now;
                    result = bm;
                }
                sqlite3_finalize(insStmt);
            }
        }
    });
    return result;
}

#pragma mark - Atomic Hot Backup, Safe WAL Restore & Study Export Queries (v0.5.0)

- (BOOL)backupDatabaseToPath:(NSString *)destPath error:(NSError **)error {
    if (destPath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93Database"
                                         code:SQLITE_MISUSE
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Backup destination path is empty" }];
        }
        return NO;
    }

    NSString *destDir = [destPath stringByDeletingLastPathComponent];
    if (destDir.length > 0) {
        [[NSFileManager defaultManager] createDirectoryAtPath:destDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    }

    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) {
            localErr = [NSError errorWithDomain:@"K93Database"
                                           code:SQLITE_MISUSE
                                       userInfo:@{ NSLocalizedDescriptionKey: @"Database is not open" }];
            return;
        }
        char errBuf[256] = {0};
        int rc = k93_db_backup_file(self->_db, destPath.UTF8String, errBuf, sizeof(errBuf));
        if (rc == SQLITE_OK) {
            ok = YES;
        } else {
            NSString *msg = errBuf[0] ? [NSString stringWithUTF8String:errBuf] : @"sqlite3_backup failed";
            localErr = [NSError errorWithDomain:@"K93Database"
                                           code:rc
                                       userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"sqlite3_backup failed" }];
        }
    });

    if (!ok && error && localErr) {
        *error = localErr;
    }
    return ok;
}

- (BOOL)restoreDatabaseFromPath:(NSString *)srcPath error:(NSError **)error {
    if (srcPath.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:srcPath]) {
        if (error) {
            *error = [NSError errorWithDomain:@"K93Database"
                                         code:ENOENT
                                     userInfo:@{ NSLocalizedDescriptionKey: @"Restore source database file not found" }];
        }
        return NO;
    }

    __block BOOL ok = NO;
    __block NSError *localErr = nil;
    dispatch_sync(_queue, ^{
        if (self->_databasePath.length == 0 || [self->_databasePath isEqualToString:@":memory:"]) {
            localErr = [NSError errorWithDomain:@"K93Database"
                                           code:SQLITE_MISUSE
                                       userInfo:@{ NSLocalizedDescriptionKey: @"Cannot restore into in-memory database" }];
            return;
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *stagedPath = [self->_databasePath stringByAppendingString:@".restore.tmp"];
        NSString *rollbackPath = [self->_databasePath stringByAppendingString:@".pre-restore.bak"];

        [fm removeItemAtPath:stagedPath error:nil];
        [fm removeItemAtPath:[stagedPath stringByAppendingString:@"-wal"] error:nil];
        [fm removeItemAtPath:[stagedPath stringByAppendingString:@"-shm"] error:nil];
        [fm removeItemAtPath:rollbackPath error:nil];

        NSError *copyErr = nil;
        if (![fm copyItemAtPath:srcPath toPath:stagedPath error:&copyErr]) {
            localErr = copyErr ?: [NSError errorWithDomain:@"K93Database"
                                                      code:EIO
                                                  userInfo:@{ NSLocalizedDescriptionKey: @"Failed to stage restore database" }];
            return;
        }

        /* Validate integrity on staged copy BEFORE touching live database */
        char integrityErr[256] = {0};
        int vrc = k93_db_verify_integrity(stagedPath.UTF8String, integrityErr, sizeof(integrityErr));
        if (vrc != SQLITE_OK) {
            [fm removeItemAtPath:stagedPath error:nil];
            [fm removeItemAtPath:[stagedPath stringByAppendingString:@"-wal"] error:nil];
            [fm removeItemAtPath:[stagedPath stringByAppendingString:@"-shm"] error:nil];
            NSString *msg = integrityErr[0]
                ? [NSString stringWithUTF8String:integrityErr]
                : @"PRAGMA integrity_check failed on restore source";
            localErr = [NSError errorWithDomain:@"K93Database"
                                           code:vrc
                                       userInfo:@{ NSLocalizedDescriptionKey: msg ?: @"Integrity check failed" }];
            return;
        }

        /* Best-effort hot snapshot of current DB for rollback if reopen fails */
        BOOL hasRollback = NO;
        if (self->_db != NULL) {
            if (k93_db_backup_file(self->_db, rollbackPath.UTF8String, NULL, 0) == SQLITE_OK) {
                hasRollback = YES;
            }
            sqlite3_close(self->_db);
            self->_db = NULL;
        }

        /* Unlink old WAL and SHM sidecars before atomic swap */
        NSString *walPath = [self->_databasePath stringByAppendingString:@"-wal"];
        NSString *shmPath = [self->_databasePath stringByAppendingString:@"-shm"];
        (void)unlink(walPath.UTF8String);
        (void)unlink(shmPath.UTF8String);

        if (rename(stagedPath.UTF8String, self->_databasePath.UTF8String) != 0) {
            int savedErrno = errno;
            [fm removeItemAtPath:stagedPath error:nil];
            if (hasRollback) {
                (void)rename(rollbackPath.UTF8String, self->_databasePath.UTF8String);
            }
            [self openLockedWithError:nil];
            localErr = [NSError errorWithDomain:@"K93Database"
                                           code:savedErrno
                                       userInfo:@{ NSLocalizedDescriptionKey: @"Atomic database swap failed" }];
            return;
        }

        /* Ensure no stale WAL/SHM sidecars exist before reopening */
        (void)unlink(walPath.UTF8String);
        (void)unlink(shmPath.UTF8String);

        NSError *openErr = nil;
        if (![self openLockedWithError:&openErr]) {
            if (hasRollback) {
                (void)unlink(walPath.UTF8String);
                (void)unlink(shmPath.UTF8String);
                (void)rename(rollbackPath.UTF8String, self->_databasePath.UTF8String);
                [self openLockedWithError:nil];
            }
            localErr = openErr ?: [NSError errorWithDomain:@"K93Database"
                                                      code:SQLITE_ERROR
                                                  userInfo:@{ NSLocalizedDescriptionKey: @"Failed to reopen restored database" }];
            return;
        }

        [fm removeItemAtPath:rollbackPath error:nil];
        ok = YES;
    });

    if (!ok && error && localErr) {
        *error = localErr;
    }
    return ok;
}

- (NSArray<K93ExportableNote *> *)exportableNotesLockedForBookId:(int64_t)bookId {
    if (_db == NULL) return @[];
    NSMutableArray<K93ExportableNote *> *results = [NSMutableArray array];

    /* 1. Text Highlights & Notes */
    const char *hlSQL = (bookId > 0)
        ? "SELECT h.id, h.book_id, b.title, b.author, b.format, h.chapter_index, h.page_index, "
          "h.selected_text, h.note, h.color_hex, h.created_at "
          "FROM highlights h INNER JOIN books b ON b.id = h.book_id "
          "WHERE h.book_id=? "
          "ORDER BY b.title COLLATE NOCASE ASC, h.chapter_index ASC, h.char_offset ASC, h.created_at ASC;"
        : "SELECT h.id, h.book_id, b.title, b.author, b.format, h.chapter_index, h.page_index, "
          "h.selected_text, h.note, h.color_hex, h.created_at "
          "FROM highlights h INNER JOIN books b ON b.id = h.book_id "
          "ORDER BY b.title COLLATE NOCASE ASC, h.chapter_index ASC, h.char_offset ASC, h.created_at ASC;";

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(_db, hlSQL, -1, &stmt, NULL) == SQLITE_OK) {
        if (bookId > 0) {
            sqlite3_bind_int64(stmt, 1, bookId);
        }
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            K93ExportableNote *item = [[K93ExportableNote alloc] init];
            item.kind = K93ExportableNoteKindHighlight;
            item.recordId = sqlite3_column_int64(stmt, 0);
            item.bookId = sqlite3_column_int64(stmt, 1);
            item.bookTitle = K93ColString(stmt, 2);
            item.bookAuthor = K93ColString(stmt, 3);
            item.bookFormat = K93BookFormatString((K93BookFormat)sqlite3_column_int(stmt, 4));
            item.chapterIndex = (NSInteger)sqlite3_column_int(stmt, 5);
            item.pageIndex = (NSInteger)sqlite3_column_int(stmt, 6);
            item.quoteText = K93ColString(stmt, 7);
            item.noteText = K93ColString(stmt, 8);
            item.colorHex = K93ColString(stmt, 9);
            item.createdAt = sqlite3_column_double(stmt, 10);
            item.timestampSeconds = -1.0;
            item.location = [NSString stringWithFormat:@"Page %ld", (long)(item.pageIndex + 1)];
            item.createdISODate = K93FormatISODate(item.createdAt);
            item.createdISOTimestamp = K93FormatISOTimestamp(item.createdAt);
            [results addObject:item];
        }
        sqlite3_finalize(stmt);
    }

    /* 2. Audiobook Timestamp Notes */
    const char *anSQL = (bookId > 0)
        ? "SELECT a.id, a.book_id, b.title, b.author, b.format, a.timestamp_sec, a.chapter_index, "
          "a.chapter_title, a.note, a.created_at "
          "FROM audio_notes a INNER JOIN books b ON b.id = a.book_id "
          "WHERE a.book_id=? "
          "ORDER BY b.title COLLATE NOCASE ASC, a.timestamp_sec ASC, a.created_at ASC;"
        : "SELECT a.id, a.book_id, b.title, b.author, b.format, a.timestamp_sec, a.chapter_index, "
          "a.chapter_title, a.note, a.created_at "
          "FROM audio_notes a INNER JOIN books b ON b.id = a.book_id "
          "ORDER BY b.title COLLATE NOCASE ASC, a.timestamp_sec ASC, a.created_at ASC;";

    stmt = NULL;
    if (sqlite3_prepare_v2(_db, anSQL, -1, &stmt, NULL) == SQLITE_OK) {
        if (bookId > 0) {
            sqlite3_bind_int64(stmt, 1, bookId);
        }
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            K93ExportableNote *item = [[K93ExportableNote alloc] init];
            item.kind = K93ExportableNoteKindAudioNote;
            item.recordId = sqlite3_column_int64(stmt, 0);
            item.bookId = sqlite3_column_int64(stmt, 1);
            item.bookTitle = K93ColString(stmt, 2);
            item.bookAuthor = K93ColString(stmt, 3);
            item.bookFormat = K93BookFormatString((K93BookFormat)sqlite3_column_int(stmt, 4));
            item.timestampSeconds = sqlite3_column_double(stmt, 5);
            item.chapterIndex = (NSInteger)sqlite3_column_int(stmt, 6);
            NSString *chapTitle = K93ColString(stmt, 7);
            NSString *tsStr = K93FormatDurationSeconds(item.timestampSeconds);
            item.noteText = K93ColString(stmt, 8);
            item.createdAt = sqlite3_column_double(stmt, 9);
            item.pageIndex = (NSInteger)llround(item.timestampSeconds);
            item.location = chapTitle.length > 0
                ? [NSString stringWithFormat:@"%@ (%@)", tsStr, chapTitle]
                : tsStr;
            item.quoteText = chapTitle.length > 0
                ? [NSString stringWithFormat:@"Audio note at %@ in %@", tsStr, chapTitle]
                : [NSString stringWithFormat:@"Audio note at %@", tsStr];
            item.colorHex = @"";
            item.createdISODate = K93FormatISODate(item.createdAt);
            item.createdISOTimestamp = K93FormatISOTimestamp(item.createdAt);
            [results addObject:item];
        }
        sqlite3_finalize(stmt);
    }

    return results;
}

- (NSArray<K93ExportableNote *> *)allExportableNotesAndHighlights {
    __block NSArray<K93ExportableNote *> *out = @[];
    dispatch_sync(_queue, ^{
        out = [self exportableNotesLockedForBookId:0];
    });
    return out;
}

- (NSArray<K93ExportableNote *> *)exportableNotesAndHighlightsForBookId:(int64_t)bookId {
    if (bookId <= 0) return @[];
    __block NSArray<K93ExportableNote *> *out = @[];
    dispatch_sync(_queue, ^{
        out = [self exportableNotesLockedForBookId:bookId];
    });
    return out;
}

#pragma mark - Bookmarks

static K93Bookmark *K93BookmarkFromStmt(sqlite3_stmt *stmt) {
    K93Bookmark *bm = [[K93Bookmark alloc] init];
    bm.bookmarkId       = sqlite3_column_int64(stmt, 0);
    bm.bookId           = sqlite3_column_int64(stmt, 1);
    bm.pageIndex        = (NSInteger)sqlite3_column_int(stmt, 2);
    bm.chapterIndex     = (NSInteger)sqlite3_column_int(stmt, 3);
    bm.charOffset       = (NSInteger)sqlite3_column_int(stmt, 4);
    bm.label            = K93ColString(stmt, 5);
    bm.excerpt          = K93ColString(stmt, 6);
    bm.createdAt        = sqlite3_column_double(stmt, 7);
    bm.timestampSeconds = sqlite3_column_double(stmt, 8);
    return bm;
}

- (K93Bookmark *)addBookmark:(K93Bookmark *)bookmark {
    if (bookmark == nil || bookmark.bookId <= 0) return nil;
    __block K93Bookmark *out = [bookmark copy];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) {
            out = nil;
            return;
        }
        double now = out.createdAt > 0 ? out.createdAt : [[NSDate date] timeIntervalSince1970];
        out.createdAt = now;
        const char *sql =
            "INSERT INTO bookmarks(book_id, page_index, chapter_index, char_offset, timestamp_sec, label, excerpt, created_at) "
            "VALUES(?, ?, ?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, out.bookId);
            sqlite3_bind_int(stmt, 2, (int)out.pageIndex);
            sqlite3_bind_int(stmt, 3, (int)out.chapterIndex);
            sqlite3_bind_int(stmt, 4, (int)out.charOffset);
            sqlite3_bind_double(stmt, 5, out.timestampSeconds);
            K93BindString(stmt, 6, out.label ?: @"");
            K93BindString(stmt, 7, out.excerpt ?: @"");
            sqlite3_bind_double(stmt, 8, now);
            if (sqlite3_step(stmt) == SQLITE_DONE) {
                out.bookmarkId = sqlite3_last_insert_rowid(self->_db);
            } else {
                out = nil;
            }
            sqlite3_finalize(stmt);
        } else {
            out = nil;
        }
    });
    return out;
}

- (NSArray<K93Bookmark *> *)bookmarksForBookId:(int64_t)bookId {
    __block NSMutableArray<K93Bookmark *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookId <= 0) return;
        const char *sql =
            "SELECT id, book_id, page_index, chapter_index, char_offset, label, excerpt, created_at, timestamp_sec "
            "FROM bookmarks WHERE book_id=? ORDER BY created_at DESC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93BookmarkFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<K93Bookmark *> *)allBookmarks {
    __block NSMutableArray<K93Bookmark *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT id, book_id, page_index, chapter_index, char_offset, label, excerpt, created_at, timestamp_sec "
            "FROM bookmarks ORDER BY created_at DESC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93BookmarkFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (BOOL)deleteBookmarkWithId:(int64_t)bookmarkId {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookmarkId <= 0) return;
        const char *sql = "DELETE FROM bookmarks WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookmarkId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

#pragma mark - Highlights

static K93Highlight *K93HighlightFromStmt(sqlite3_stmt *stmt) {
    K93Highlight *hl = [[K93Highlight alloc] init];
    hl.highlightId  = sqlite3_column_int64(stmt, 0);
    hl.bookId       = sqlite3_column_int64(stmt, 1);
    hl.chapterIndex = (NSInteger)sqlite3_column_int(stmt, 2);
    hl.charOffset   = (NSInteger)sqlite3_column_int(stmt, 3);
    hl.charLength   = (NSInteger)sqlite3_column_int(stmt, 4);
    hl.pageIndex    = (NSInteger)sqlite3_column_int(stmt, 5);
    hl.selectedText = K93ColString(stmt, 6);
    hl.note         = K93ColString(stmt, 7);
    hl.colorHex     = K93ColString(stmt, 8);
    hl.createdAt    = sqlite3_column_double(stmt, 9);
    return hl;
}

- (K93Highlight *)addHighlight:(K93Highlight *)highlight {
    if (highlight == nil || highlight.bookId <= 0) return nil;
    __block K93Highlight *out = [highlight copy];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) {
            out = nil;
            return;
        }
        double now = out.createdAt > 0 ? out.createdAt : [[NSDate date] timeIntervalSince1970];
        out.createdAt = now;
        const char *sql =
            "INSERT INTO highlights(book_id, chapter_index, char_offset, char_length, page_index, "
            "selected_text, note, color_hex, created_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, out.bookId);
            sqlite3_bind_int(stmt, 2, (int)out.chapterIndex);
            sqlite3_bind_int(stmt, 3, (int)out.charOffset);
            sqlite3_bind_int(stmt, 4, (int)out.charLength);
            sqlite3_bind_int(stmt, 5, (int)out.pageIndex);
            K93BindString(stmt, 6, out.selectedText ?: @"");
            K93BindString(stmt, 7, out.note ?: @"");
            K93BindString(stmt, 8, out.colorHex.length ? out.colorHex : @"#FFE58F");
            sqlite3_bind_double(stmt, 9, now);
            if (sqlite3_step(stmt) == SQLITE_DONE) {
                out.highlightId = sqlite3_last_insert_rowid(self->_db);
                [self reindexLibraryFTSLockedForBookId:out.bookId];
            } else {
                out = nil;
            }
            sqlite3_finalize(stmt);
        } else {
            out = nil;
        }
    });
    return out;
}

- (BOOL)updateHighlightNote:(NSString *)note forHighlightId:(int64_t)highlightId {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || highlightId <= 0) return;
        int64_t ownerBookId = 0;
        sqlite3_stmt *sel = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT book_id FROM highlights WHERE id=? LIMIT 1;", -1, &sel, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(sel, 1, highlightId);
            if (sqlite3_step(sel) == SQLITE_ROW) ownerBookId = sqlite3_column_int64(sel, 0);
            sqlite3_finalize(sel);
        }
        const char *sql = "UPDATE highlights SET note=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, note ?: @"");
            sqlite3_bind_int64(stmt, 2, highlightId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok && ownerBookId > 0) {
            [self reindexLibraryFTSLockedForBookId:ownerBookId];
        }
    });
    return ok;
}

- (NSArray<K93Highlight *> *)highlightsForBookId:(int64_t)bookId {
    __block NSMutableArray<K93Highlight *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookId <= 0) return;
        const char *sql =
            "SELECT id, book_id, chapter_index, char_offset, char_length, page_index, "
            "selected_text, note, color_hex, created_at "
            "FROM highlights WHERE book_id=? ORDER BY chapter_index ASC, char_offset ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93HighlightFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<K93Highlight *> *)allHighlights {
    __block NSMutableArray<K93Highlight *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT id, book_id, chapter_index, char_offset, char_length, page_index, "
            "selected_text, note, color_hex, created_at "
            "FROM highlights ORDER BY created_at DESC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93HighlightFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (BOOL)deleteHighlightWithId:(int64_t)highlightId {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || highlightId <= 0) return;
        int64_t ownerBookId = 0;
        sqlite3_stmt *sel = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT book_id FROM highlights WHERE id=? LIMIT 1;", -1, &sel, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(sel, 1, highlightId);
            if (sqlite3_step(sel) == SQLITE_ROW) ownerBookId = sqlite3_column_int64(sel, 0);
            sqlite3_finalize(sel);
        }
        const char *sql = "DELETE FROM highlights WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, highlightId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
        if (ok && ownerBookId > 0) {
            [self reindexLibraryFTSLockedForBookId:ownerBookId];
        }
    });
    return ok;
}

#pragma mark - Per-Book Settings

- (K93BookSettings *)settingsForBookIdLocked:(int64_t)bookId {
    K93BookSettings *s = [K93BookSettings defaultSettingsForBookId:bookId];
    if (_db == NULL || bookId <= 0) return s;
    const char *sql =
        "SELECT theme_mode, font_family, font_size, line_height, margin_h, margin_v, "
        "text_alignment, pdf_crop_mode, reading_direction, two_page_spread, show_footer, column_mode, "
        "crop_mode, odd_crop, even_crop, article_flow, zoom_lock, scan_contrast, scan_white_clip, ink_boldness, "
        "hyphenation_enabled, override_publisher_styles, paragraph_spacing, first_line_indent, paired_audio_book_id "
        "FROM book_settings WHERE book_id=? LIMIT 1;";
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(_db, sql, -1, &stmt, NULL) != SQLITE_OK) return s;
    sqlite3_bind_int64(stmt, 1, bookId);
    if (sqlite3_step(stmt) == SQLITE_ROW) {
        s.themeMode        = (K93ThemeMode)sqlite3_column_int(stmt, 0);
        NSString *ff       = K93ColString(stmt, 1);
        s.fontFamily       = ff.length ? ff : @"Literata";
        s.fontSize         = (CGFloat)sqlite3_column_double(stmt, 2);
        s.lineHeight       = (CGFloat)sqlite3_column_double(stmt, 3);
        s.marginHorizontal = (CGFloat)sqlite3_column_double(stmt, 4);
        s.marginVertical   = (CGFloat)sqlite3_column_double(stmt, 5);
        s.textAlignment    = (K93TextAlignment)sqlite3_column_int(stmt, 6);
        NSInteger pdfCm    = (NSInteger)sqlite3_column_int(stmt, 7);
        s.readingDirection = (K93ReadingDirection)sqlite3_column_int(stmt, 8);
        s.twoPageSpread    = (sqlite3_column_int(stmt, 9) != 0);
        s.showFooter       = (sqlite3_column_int(stmt, 10) != 0);
        NSInteger cm       = (NSInteger)sqlite3_column_int(stmt, 11);
        s.columnMode       = (cm >= K93ColumnModeAuto && cm <= K93ColumnModeTwo) ? (K93ColumnMode)cm : K93ColumnModeAuto;
        NSInteger v5Cm     = (NSInteger)sqlite3_column_int(stmt, 12);
        s.pdfCropMode      = (K93PDFCropMode)(v5Cm != 0 ? v5Cm : pdfCm);
        s.oddCrop          = K93ColString(stmt, 13);
        s.evenCrop         = K93ColString(stmt, 14);
        NSInteger af       = (NSInteger)sqlite3_column_int(stmt, 15);
        s.articleFlow      = (af >= K93ArticleFlowModeOff && af <= K93ArticleFlowModeQuadrant)
                             ? (K93ArticleFlowMode)af : K93ArticleFlowModeOff;
        s.zoomLock         = (sqlite3_column_int(stmt, 16) != 0);
        double sc          = sqlite3_column_double(stmt, 17);
        s.scanContrast     = (sc >= 1.0 && sc <= 2.5) ? (CGFloat)sc : 1.0;
        NSInteger wc       = (NSInteger)sqlite3_column_int(stmt, 18);
        s.scanWhiteClip    = (wc >= 180 && wc <= 255) ? wc : 255;
        NSInteger ib       = (NSInteger)sqlite3_column_int(stmt, 19);
        s.inkBoldness      = (ib >= K93InkBoldnessOff && ib <= K93InkBoldnessStrong)
                             ? (K93InkBoldnessMode)ib : K93InkBoldnessOff;
        s.hyphenationEnabled      = (sqlite3_column_int(stmt, 20) != 0);
        s.overridePublisherStyles = (sqlite3_column_int(stmt, 21) != 0);
        double ps                 = sqlite3_column_double(stmt, 22);
        s.paragraphSpacing        = (!isnan(ps) && ps >= 0.0 && ps <= 2.0) ? (CGFloat)ps : 0.4;
        double fi                 = sqlite3_column_double(stmt, 23);
        s.firstLineIndent         = (!isnan(fi) && fi >= 0.0 && fi <= 64.0) ? (CGFloat)fi : 0.0;
        int64_t pab               = sqlite3_column_int64(stmt, 24);
        s.pairedAudioBookId       = (pab > 0) ? pab : 0;
        s.rememberPerBook  = YES;
    }
    sqlite3_finalize(stmt);
    return s;
}

- (K93BookSettings *)settingsForBookId:(int64_t)bookId {
    __block K93BookSettings *s = nil;
    dispatch_sync(_queue, ^{
        s = [self settingsForBookIdLocked:bookId];
    });
    return s ?: [K93BookSettings defaultSettingsForBookId:bookId];
}

- (BOOL)saveSettingsLocked:(K93BookSettings *)settings {
    if (_db == NULL || settings == nil || settings.bookId <= 0) return NO;
    double now = [[NSDate date] timeIntervalSince1970];
    double safeContrast = (settings.scanContrast >= 1.0 && settings.scanContrast <= 2.5) ? (double)settings.scanContrast : 1.0;
    int safeWhiteClip = (settings.scanWhiteClip >= 180 && settings.scanWhiteClip <= 255) ? (int)settings.scanWhiteClip : 255;
    int safeFlow = (settings.articleFlow >= K93ArticleFlowModeOff && settings.articleFlow <= K93ArticleFlowModeQuadrant)
                   ? (int)settings.articleFlow : 0;
    int safeBold = (settings.inkBoldness >= K93InkBoldnessOff && settings.inkBoldness <= K93InkBoldnessStrong)
                   ? (int)settings.inkBoldness : 0;
    int cm = (int)settings.cropMode;
    double safeParaSpacing = (!isnan(settings.paragraphSpacing) && settings.paragraphSpacing >= 0.0 && settings.paragraphSpacing <= 2.0)
                             ? (double)settings.paragraphSpacing : 0.4;
    double safeFirstIndent = (!isnan(settings.firstLineIndent) && settings.firstLineIndent >= 0.0 && settings.firstLineIndent <= 64.0)
                             ? (double)settings.firstLineIndent : 0.0;
    int64_t safePairedAudio = (settings.pairedAudioBookId > 0) ? settings.pairedAudioBookId : 0;
    const char *sql =
        "INSERT OR REPLACE INTO book_settings("
        "book_id, theme_mode, font_family, font_size, line_height, margin_h, margin_v, "
        "text_alignment, pdf_crop_mode, reading_direction, two_page_spread, show_footer, column_mode, updated_at, "
        "crop_mode, odd_crop, even_crop, article_flow, zoom_lock, scan_contrast, scan_white_clip, ink_boldness, "
        "hyphenation_enabled, override_publisher_styles, paragraph_spacing, first_line_indent, paired_audio_book_id) "
        "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);";
    sqlite3_stmt *stmt = NULL;
    BOOL ok = NO;
    if (sqlite3_prepare_v2(_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(stmt, 1, settings.bookId);
        sqlite3_bind_int(stmt, 2, (int)settings.themeMode);
        K93BindString(stmt, 3, settings.fontFamily.length ? settings.fontFamily : @"Literata");
        sqlite3_bind_double(stmt, 4, settings.fontSize);
        sqlite3_bind_double(stmt, 5, settings.lineHeight);
        sqlite3_bind_double(stmt, 6, settings.marginHorizontal);
        sqlite3_bind_double(stmt, 7, settings.marginVertical);
        sqlite3_bind_int(stmt, 8, (int)settings.textAlignment);
        sqlite3_bind_int(stmt, 9, cm);
        sqlite3_bind_int(stmt, 10, (int)settings.readingDirection);
        sqlite3_bind_int(stmt, 11, settings.twoPageSpread ? 1 : 0);
        sqlite3_bind_int(stmt, 12, settings.showFooter ? 1 : 0);
        sqlite3_bind_int(stmt, 13, (int)settings.columnMode);
        sqlite3_bind_double(stmt, 14, now);
        sqlite3_bind_int(stmt, 15, cm);
        K93BindString(stmt, 16, settings.oddCrop ?: @"");
        K93BindString(stmt, 17, settings.evenCrop ?: @"");
        sqlite3_bind_int(stmt, 18, safeFlow);
        sqlite3_bind_int(stmt, 19, settings.zoomLock ? 1 : 0);
        sqlite3_bind_double(stmt, 20, safeContrast);
        sqlite3_bind_int(stmt, 21, safeWhiteClip);
        sqlite3_bind_int(stmt, 22, safeBold);
        sqlite3_bind_int(stmt, 23, settings.hyphenationEnabled ? 1 : 0);
        sqlite3_bind_int(stmt, 24, settings.overridePublisherStyles ? 1 : 0);
        sqlite3_bind_double(stmt, 25, safeParaSpacing);
        sqlite3_bind_double(stmt, 26, safeFirstIndent);
        sqlite3_bind_int64(stmt, 27, safePairedAudio);
        ok = (sqlite3_step(stmt) == SQLITE_DONE);
        sqlite3_finalize(stmt);
    }
    return ok;
}

- (BOOL)saveSettings:(K93BookSettings *)settings {
    if (settings == nil || settings.bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        ok = [self saveSettingsLocked:settings];
    });
    return ok;
}

- (BOOL)updatePDFCropMode:(NSInteger)cropMode
                  oddCrop:(NSString *)oddCrop
                 evenCrop:(NSString *)evenCrop
                forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        K93BookSettings *s = [self settingsForBookIdLocked:bookId];
        s.cropMode = cropMode;
        if (oddCrop != nil) s.oddCrop = oddCrop;
        if (evenCrop != nil) s.evenCrop = evenCrop;
        ok = [self saveSettingsLocked:s];
    });
    return ok;
}

- (BOOL)updateArticleFlow:(K93ArticleFlowMode)articleFlow
                 zoomLock:(BOOL)zoomLock
                forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        K93BookSettings *s = [self settingsForBookIdLocked:bookId];
        s.articleFlow = articleFlow;
        s.zoomLock = zoomLock;
        ok = [self saveSettingsLocked:s];
    });
    return ok;
}

- (BOOL)updateScanContrast:(CGFloat)scanContrast
                 whiteClip:(NSInteger)scanWhiteClip
               inkBoldness:(K93InkBoldnessMode)inkBoldness
                 forBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        K93BookSettings *s = [self settingsForBookIdLocked:bookId];
        s.scanContrast = scanContrast;
        s.scanWhiteClip = scanWhiteClip;
        s.inkBoldness = inkBoldness;
        ok = [self saveSettingsLocked:s];
    });
    return ok;
}

- (BOOL)resetPDFStudySettingsForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        K93BookSettings *s = [self settingsForBookIdLocked:bookId];
        s.pdfCropMode = K93PDFCropModeAutoCrop;
        s.oddCrop = @"";
        s.evenCrop = @"";
        s.articleFlow = K93ArticleFlowModeOff;
        s.zoomLock = NO;
        s.scanContrast = 1.0;
        s.scanWhiteClip = 255;
        s.inkBoldness = K93InkBoldnessOff;
        ok = [self saveSettingsLocked:s];
    });
    return ok;
}

- (BOOL)hasSavedSettingsForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL found = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "SELECT 1 FROM book_settings WHERE book_id=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            found = (sqlite3_step(stmt) == SQLITE_ROW);
            sqlite3_finalize(stmt);
        }
    });
    return found;
}

- (BOOL)deleteSettingsForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM book_settings WHERE book_id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

#pragma mark - Chapter Pagination Cache (Schema v2)

static NSString *K93EncodePageCountsJSON(NSArray<NSNumber *> *counts) {
    if (counts.count == 0) return @"[]";
    NSData *d = [NSJSONSerialization dataWithJSONObject:counts options:0 error:nil];
    if (d.length == 0) return @"[]";
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"[]";
}

static NSArray<NSNumber *> *K93DecodePageCountsJSON(NSString *json) {
    if (json.length == 0) return @[];
    NSData *d = [json dataUsingEncoding:NSUTF8StringEncoding];
    if (d.length == 0) return @[];
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![obj isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:[(NSArray *)obj count]];
    for (id v in (NSArray *)obj) {
        if ([v isKindOfClass:[NSNumber class]]) {
            [out addObject:v];
        }
    }
    return out;
}

- (K93ChapterCacheEntry *)chapterCacheForBookId:(int64_t)bookId
                                      fileMtime:(double)fileMtime
                                       fileSize:(int64_t)fileSize
                                        fontKey:(NSString *)fontKey
                                    viewportKey:(NSString *)viewportKey {
    if (bookId <= 0 || fontKey.length == 0 || viewportKey.length == 0) return nil;
    double normMtime = floor(fileMtime);
    __block K93ChapterCacheEntry *entry = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT chapter_page_counts_json, total_pages, toc_json, updated_at "
            "FROM chapter_cache "
            "WHERE book_id=? AND file_mtime=? AND file_size=? AND font_key=? AND viewport_key=? "
            "LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        sqlite3_bind_double(stmt, 2, normMtime);
        sqlite3_bind_int64(stmt, 3, fileSize);
        K93BindString(stmt, 4, fontKey);
        K93BindString(stmt, 5, viewportKey);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            entry = [[K93ChapterCacheEntry alloc] init];
            entry.bookId = bookId;
            entry.fileMtime = normMtime;
            entry.fileSize = fileSize;
            entry.fontKey = fontKey;
            entry.viewportKey = viewportKey;
            entry.chapterPageCounts = K93DecodePageCountsJSON(K93ColString(stmt, 0));
            entry.totalPages = (NSInteger)sqlite3_column_int(stmt, 1);
            entry.tocJSON = K93ColString(stmt, 2);
            entry.updatedAt = sqlite3_column_double(stmt, 3);
        }
        sqlite3_finalize(stmt);
    });
    return entry;
}

- (BOOL)upsertChapterCache:(K93ChapterCacheEntry *)entry {
    if (entry == nil || entry.bookId <= 0 || entry.fontKey.length == 0 || entry.viewportKey.length == 0) {
        return NO;
    }
    double normMtime = floor(entry.fileMtime);
    NSString *countsJSON = K93EncodePageCountsJSON(entry.chapterPageCounts);
    NSString *tocJSON = entry.tocJSON.length > 0 ? entry.tocJSON : @"[]";
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        double now = entry.updatedAt > 0 ? entry.updatedAt : [[NSDate date] timeIntervalSince1970];
        const char *sql =
            "INSERT OR REPLACE INTO chapter_cache("
            "book_id, file_mtime, file_size, font_key, viewport_key, "
            "chapter_page_counts_json, total_pages, toc_json, updated_at) "
            "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, entry.bookId);
            sqlite3_bind_double(stmt, 2, normMtime);
            sqlite3_bind_int64(stmt, 3, entry.fileSize);
            K93BindString(stmt, 4, entry.fontKey);
            K93BindString(stmt, 5, entry.viewportKey);
            K93BindString(stmt, 6, countsJSON);
            sqlite3_bind_int(stmt, 7, (int)entry.totalPages);
            K93BindString(stmt, 8, tocJSON);
            sqlite3_bind_double(stmt, 9, now);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)invalidateChapterCacheForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM chapter_cache WHERE book_id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)clearChapterCache {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        ok = (sqlite3_exec(self->_db, "DELETE FROM chapter_cache;", NULL, NULL, NULL) == SQLITE_OK);
    });
    return ok;
}

- (NSInteger)chapterCacheCount {
    __block NSInteger count = 0;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT COUNT(*) FROM chapter_cache;", -1, &stmt, NULL) == SQLITE_OK) {
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                count = (NSInteger)sqlite3_column_int(stmt, 0);
            }
            sqlite3_finalize(stmt);
        }
    });
    return count;
}

#pragma mark - Dictionary Cache (Schema v3)

- (K93DictionaryCacheRecord *)dictionaryCacheForWord:(NSString *)word lang:(NSString *)lang {
    if (word.length == 0 || lang.length == 0) return nil;
    NSString *wKey = word.lowercaseString;
    NSString *lKey = lang.lowercaseString;
    __block K93DictionaryCacheRecord *rec = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT word, lang, phonetic, definitions_json, source, updated_at "
            "FROM dictionary_cache WHERE word=? AND lang=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        K93BindString(stmt, 1, wKey);
        K93BindString(stmt, 2, lKey);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            rec = [[K93DictionaryCacheRecord alloc] init];
            rec.word            = K93ColString(stmt, 0);
            rec.lang            = K93ColString(stmt, 1);
            rec.phonetic        = K93ColString(stmt, 2);
            rec.definitionsJSON = K93ColString(stmt, 3);
            rec.source          = K93ColString(stmt, 4);
            rec.updatedAt       = sqlite3_column_double(stmt, 5);
        }
        sqlite3_finalize(stmt);
    });
    return rec;
}

- (BOOL)upsertDictionaryCache:(K93DictionaryCacheRecord *)record {
    if (record == nil || record.word.length == 0 || record.lang.length == 0) return NO;
    NSString *wKey = record.word.lowercaseString;
    NSString *lKey = record.lang.lowercaseString;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        double now = record.updatedAt > 0.0 ? record.updatedAt : [[NSDate date] timeIntervalSince1970];
        const char *sql =
            "INSERT OR REPLACE INTO dictionary_cache("
            "word, lang, phonetic, definitions_json, source, updated_at) "
            "VALUES(?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, wKey);
            K93BindString(stmt, 2, lKey);
            K93BindString(stmt, 3, record.phonetic ?: @"");
            K93BindString(stmt, 4, record.definitionsJSON.length > 0 ? record.definitionsJSON : @"[]");
            K93BindString(stmt, 5, record.source ?: @"");
            sqlite3_bind_double(stmt, 6, now);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)deleteDictionaryCacheForWord:(NSString *)word lang:(NSString *)lang {
    if (word.length == 0 || lang.length == 0) return NO;
    NSString *wKey = word.lowercaseString;
    NSString *lKey = lang.lowercaseString;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM dictionary_cache WHERE word=? AND lang=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, wKey);
            K93BindString(stmt, 2, lKey);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)clearDictionaryCache {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        ok = (sqlite3_exec(self->_db, "DELETE FROM dictionary_cache;", NULL, NULL, NULL) == SQLITE_OK);
    });
    return ok;
}

- (NSInteger)dictionaryCacheCount {
    __block NSInteger count = 0;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT COUNT(*) FROM dictionary_cache;", -1, &stmt, NULL) == SQLITE_OK) {
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                count = (NSInteger)sqlite3_column_int(stmt, 0);
            }
            sqlite3_finalize(stmt);
        }
    });
    return count;
}

#pragma mark - Collections (Schema v5)

- (K93Collection *)createCollectionWithName:(NSString *)name {
    NSString *trimmed = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return nil;
    __block K93Collection *result = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        double now = [[NSDate date] timeIntervalSince1970];
        const char *insSQL = "INSERT OR IGNORE INTO collections(name, created_at) VALUES(?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, insSQL, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, trimmed);
            sqlite3_bind_double(stmt, 2, now);
            (void)sqlite3_step(stmt);
            sqlite3_finalize(stmt);
        }
        const char *selSQL =
            "SELECT c.id, c.name, c.created_at, COUNT(bc.book_id) "
            "FROM collections c LEFT JOIN book_collections bc ON bc.collection_id = c.id "
            "WHERE c.name = ? GROUP BY c.id LIMIT 1;";
        if (sqlite3_prepare_v2(self->_db, selSQL, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, trimmed);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                K93Collection *col = [[K93Collection alloc] init];
                col.collectionId = sqlite3_column_int64(stmt, 0);
                col.name = K93ColString(stmt, 1);
                col.createdAt = sqlite3_column_double(stmt, 2);
                col.bookCount = (NSInteger)sqlite3_column_int(stmt, 3);
                result = col;
            }
            sqlite3_finalize(stmt);
        }
    });
    return result;
}

- (BOOL)renameCollectionId:(int64_t)collectionId toName:(NSString *)name {
    NSString *trimmed = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (collectionId <= 0 || trimmed.length == 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "UPDATE collections SET name=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, trimmed);
            sqlite3_bind_int64(stmt, 2, collectionId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)deleteCollectionWithId:(int64_t)collectionId {
    if (collectionId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM collections WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, collectionId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (NSArray<K93Collection *> *)allCollections {
    __block NSMutableArray<K93Collection *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT c.id, c.name, c.created_at, COUNT(bc.book_id) "
            "FROM collections c LEFT JOIN book_collections bc ON bc.collection_id = c.id "
            "GROUP BY c.id ORDER BY c.name COLLATE NOCASE ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            K93Collection *col = [[K93Collection alloc] init];
            col.collectionId = sqlite3_column_int64(stmt, 0);
            col.name = K93ColString(stmt, 1);
            col.createdAt = sqlite3_column_double(stmt, 2);
            col.bookCount = (NSInteger)sqlite3_column_int(stmt, 3);
            [list addObject:col];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<NSString *> *)allCollectionNames {
    __block NSMutableArray<NSString *> *names = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "SELECT name FROM collections ORDER BY name COLLATE NOCASE ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            NSString *n = K93ColString(stmt, 0);
            if (n.length > 0) [names addObject:n];
        }
        sqlite3_finalize(stmt);
    });
    return names;
}

- (BOOL)addBookId:(int64_t)bookId toCollectionId:(int64_t)collectionId {
    if (bookId <= 0 || collectionId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "INSERT OR IGNORE INTO book_collections(book_id, collection_id) VALUES(?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            sqlite3_bind_int64(stmt, 2, collectionId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)removeBookId:(int64_t)bookId fromCollectionId:(int64_t)collectionId {
    if (bookId <= 0 || collectionId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM book_collections WHERE book_id=? AND collection_id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            sqlite3_bind_int64(stmt, 2, collectionId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (NSArray<K93Book *> *)booksInCollectionId:(int64_t)collectionId {
    if (collectionId <= 0) return @[];
    __block NSMutableArray<K93Book *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT b.id, b.path, b.filename, b.title, b.author, b.language, b.format, b.file_size, b.file_mtime, "
            "b.partial_md5, b.cover_path, b.total_pages, b.current_page, b.current_chapter, b.char_offset, "
            "b.progress, b.last_opened, b.added_at, b.duration_sec, b.last_position_sec, b.playback_rate, "
            "b.series_name, b.series_index, b.reading_status, b.tags, b.folder_relpath "
            "FROM books b INNER JOIN book_collections bc ON bc.book_id = b.id "
            "WHERE bc.collection_id=? ORDER BY b.title COLLATE NOCASE ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, collectionId);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93BookFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<K93Collection *> *)collectionsForBookId:(int64_t)bookId {
    if (bookId <= 0) return @[];
    __block NSMutableArray<K93Collection *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT c.id, c.name, c.created_at, "
            "(SELECT COUNT(*) FROM book_collections bc2 WHERE bc2.collection_id = c.id) "
            "FROM collections c INNER JOIN book_collections bc ON bc.collection_id = c.id "
            "WHERE bc.book_id=? ORDER BY c.name COLLATE NOCASE ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            K93Collection *col = [[K93Collection alloc] init];
            col.collectionId = sqlite3_column_int64(stmt, 0);
            col.name = K93ColString(stmt, 1);
            col.createdAt = sqlite3_column_double(stmt, 2);
            col.bookCount = (NSInteger)sqlite3_column_int(stmt, 3);
            [list addObject:col];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

#pragma mark - Custom Fonts (Schema v5)

static K93CustomFontRecord *K93CustomFontFromStmt(sqlite3_stmt *stmt) {
    K93CustomFontRecord *rec = [[K93CustomFontRecord alloc] init];
    rec.fontId         = sqlite3_column_int64(stmt, 0);
    rec.familyName     = K93ColString(stmt, 1);
    rec.styleName      = K93ColString(stmt, 2);
    rec.postscriptName = K93ColString(stmt, 3);
    rec.filePath       = K93ColString(stmt, 4);
    rec.fileSize       = sqlite3_column_int64(stmt, 5);
    rec.addedAt        = sqlite3_column_double(stmt, 6);
    return rec;
}

- (K93CustomFontRecord *)upsertCustomFont:(K93CustomFontRecord *)record {
    if (record == nil || record.postscriptName.length == 0 || record.filePath.length == 0) return nil;
    __block K93CustomFontRecord *saved = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        double now = record.addedAt > 0.0 ? record.addedAt : [[NSDate date] timeIntervalSince1970];
        const char *delSQL = "DELETE FROM custom_fonts WHERE postscript_name=? OR file_path=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, delSQL, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, record.postscriptName);
            K93BindString(stmt, 2, record.filePath);
            (void)sqlite3_step(stmt);
            sqlite3_finalize(stmt);
        }
        const char *insSQL =
            "INSERT INTO custom_fonts(family_name, style_name, postscript_name, file_path, file_size, added_at) "
            "VALUES(?, ?, ?, ?, ?, ?);";
        if (sqlite3_prepare_v2(self->_db, insSQL, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, record.familyName ?: @"");
            K93BindString(stmt, 2, record.styleName ?: @"Regular");
            K93BindString(stmt, 3, record.postscriptName);
            K93BindString(stmt, 4, record.filePath);
            sqlite3_bind_int64(stmt, 5, record.fileSize);
            sqlite3_bind_double(stmt, 6, now);
            if (sqlite3_step(stmt) == SQLITE_DONE) {
                saved = [record copy];
                saved.fontId = sqlite3_last_insert_rowid(self->_db);
                saved.addedAt = now;
            }
            sqlite3_finalize(stmt);
        }
    });
    return saved;
}

- (NSArray<K93CustomFontRecord *> *)allCustomFonts {
    __block NSMutableArray<K93CustomFontRecord *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT id, family_name, style_name, postscript_name, file_path, file_size, added_at "
            "FROM custom_fonts ORDER BY family_name COLLATE NOCASE ASC, style_name COLLATE NOCASE ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93CustomFontFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<K93CustomFontRecord *> *)customFontsForFamilyName:(NSString *)familyName {
    if (familyName.length == 0) return @[];
    __block NSMutableArray<K93CustomFontRecord *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT id, family_name, style_name, postscript_name, file_path, file_size, added_at "
            "FROM custom_fonts WHERE family_name=? COLLATE NOCASE ORDER BY style_name COLLATE NOCASE ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        K93BindString(stmt, 1, familyName);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93CustomFontFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (K93CustomFontRecord *)customFontForId:(int64_t)fontId {
    if (fontId <= 0) return nil;
    __block K93CustomFontRecord *rec = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT id, family_name, style_name, postscript_name, file_path, file_size, added_at "
            "FROM custom_fonts WHERE id=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, fontId);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            rec = K93CustomFontFromStmt(stmt);
        }
        sqlite3_finalize(stmt);
    });
    return rec;
}

- (K93CustomFontRecord *)customFontForPostscriptName:(NSString *)postscriptName {
    if (postscriptName.length == 0) return nil;
    __block K93CustomFontRecord *rec = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT id, family_name, style_name, postscript_name, file_path, file_size, added_at "
            "FROM custom_fonts WHERE postscript_name=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        K93BindString(stmt, 1, postscriptName);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            rec = K93CustomFontFromStmt(stmt);
        }
        sqlite3_finalize(stmt);
    });
    return rec;
}

- (BOOL)deleteCustomFontWithId:(int64_t)fontId {
    if (fontId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM custom_fonts WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, fontId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)deleteCustomFontAtPath:(NSString *)filePath {
    if (filePath.length == 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM custom_fonts WHERE file_path=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, filePath);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

#pragma mark - Hybrid FTS4 Search (Schema v5)

- (BOOL)deleteLibraryFTSLockedForBookId:(int64_t)bookId {
    if (_db == NULL || bookId <= 0) return NO;
    sqlite3_stmt *stmt = NULL;
    BOOL ok = NO;
    if (sqlite3_prepare_v2(_db, "DELETE FROM library_fts WHERE book_id=?;", -1, &stmt, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(stmt, 1, bookId);
        ok = (sqlite3_step(stmt) == SQLITE_DONE);
        sqlite3_finalize(stmt);
    }
    return ok;
}

- (void)insertLibraryFTSLockedEntity:(const char *)entityType bookId:(int64_t)bookId rawText:(NSString *)rawText {
    if (_db == NULL || rawText.length == 0) return;
    char stackBuf[4096];
    char *heapBuf = NULL;
    const char *folded = NULL;
    size_t flen = K93FoldNSStringIntoBuffer(rawText, &heapBuf, stackBuf, &folded);
    if (flen > 0) {
        sqlite3_stmt *ins = NULL;
        if (sqlite3_prepare_v2(_db,
                               "INSERT INTO library_fts(entity_type, book_id, folded_text) VALUES(?, ?, ?);",
                               -1, &ins, NULL) == SQLITE_OK) {
            sqlite3_bind_text(ins, 1, entityType, -1, SQLITE_STATIC);
            sqlite3_bind_int64(ins, 2, bookId);
            sqlite3_bind_text(ins, 3, folded, (int)flen, SQLITE_TRANSIENT);
            (void)sqlite3_step(ins);
            sqlite3_finalize(ins);
        }
    }
    if (heapBuf != NULL) free(heapBuf);
}

- (BOOL)reindexLibraryFTSLockedForBookId:(int64_t)bookId {
    if (_db == NULL || bookId <= 0) return NO;
    [self deleteLibraryFTSLockedForBookId:bookId];

    /* 1. Book metadata row */
    sqlite3_stmt *sel = NULL;
    if (sqlite3_prepare_v2(_db,
                           "SELECT title, author, series_name, tags, filename FROM books WHERE id=? LIMIT 1;",
                           -1, &sel, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(sel, 1, bookId);
        if (sqlite3_step(sel) == SQLITE_ROW) {
            NSString *combined = [NSString stringWithFormat:@"%@ %@ %@ %@ %@",
                                  K93ColString(sel, 0),
                                  K93ColString(sel, 1),
                                  K93ColString(sel, 2),
                                  K93ColString(sel, 3),
                                  K93ColString(sel, 4)];
            [self insertLibraryFTSLockedEntity:"book" bookId:bookId rawText:combined];
        }
        sqlite3_finalize(sel);
    }

    /* 2. Highlights & notes */
    if (sqlite3_prepare_v2(_db,
                           "SELECT selected_text, note FROM highlights WHERE book_id=?;",
                           -1, &sel, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(sel, 1, bookId);
        while (sqlite3_step(sel) == SQLITE_ROW) {
            NSString *qt = K93ColString(sel, 0);
            NSString *nt = K93ColString(sel, 1);
            if (qt.length > 0) [self insertLibraryFTSLockedEntity:"highlight" bookId:bookId rawText:qt];
            if (nt.length > 0) [self insertLibraryFTSLockedEntity:"note" bookId:bookId rawText:nt];
        }
        sqlite3_finalize(sel);
    }

    /* 3. Audio notes */
    if (sqlite3_prepare_v2(_db,
                           "SELECT chapter_title, note FROM audio_notes WHERE book_id=?;",
                           -1, &sel, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(sel, 1, bookId);
        while (sqlite3_step(sel) == SQLITE_ROW) {
            NSString *ct = K93ColString(sel, 0);
            NSString *nt = K93ColString(sel, 1);
            NSString *combined = [NSString stringWithFormat:@"%@ %@", ct, nt];
            [self insertLibraryFTSLockedEntity:"audio_note" bookId:bookId rawText:combined];
        }
        sqlite3_finalize(sel);
    }
    return YES;
}

- (BOOL)reindexLibraryFTSForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        ok = [self reindexLibraryFTSLockedForBookId:bookId];
    });
    return ok;
}

- (BOOL)rebuildAllLibraryFTS {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        if (sqlite3_exec(self->_db, "BEGIN IMMEDIATE;", NULL, NULL, NULL) != SQLITE_OK) return;
        BOOL stepOK = (sqlite3_exec(self->_db, "DELETE FROM library_fts;", NULL, NULL, NULL) == SQLITE_OK);
        NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
        sqlite3_stmt *sel = NULL;
        if (stepOK && sqlite3_prepare_v2(self->_db, "SELECT id FROM books;", -1, &sel, NULL) == SQLITE_OK) {
            while (sqlite3_step(sel) == SQLITE_ROW) {
                [ids addObject:@(sqlite3_column_int64(sel, 0))];
            }
            sqlite3_finalize(sel);
        } else {
            stepOK = NO;
        }
        if (stepOK) {
            for (NSNumber *num in ids) {
                if (![self reindexLibraryFTSLockedForBookId:num.longLongValue]) {
                    stepOK = NO;
                    break;
                }
            }
        }
        if (stepOK && sqlite3_exec(self->_db, "COMMIT;", NULL, NULL, NULL) == SQLITE_OK) {
            ok = YES;
        } else {
            (void)sqlite3_exec(self->_db, "ROLLBACK;", NULL, NULL, NULL);
        }
    });
    return ok;
}

- (BOOL)deleteLibraryFTSForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        ok = [self deleteLibraryFTSLockedForBookId:bookId];
    });
    return ok;
}

- (NSArray<K93LibraryFTSHit *> *)searchLibraryFTS:(NSString *)query limit:(NSInteger)limit {
    if (query.length == 0) return @[];
    char ftsExpr[512] = {0};
    if (k93_fts4_build_prefix_query(query.UTF8String, ftsExpr, sizeof(ftsExpr)) == 0) {
        return @[];
    }
    NSString *ftsQuery = [NSString stringWithUTF8String:ftsExpr];
    if (ftsQuery.length == 0) return @[];
    NSInteger maxRows = (limit > 0) ? limit : 100;
    __block NSMutableArray<K93LibraryFTSHit *> *hits = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT entity_type, CAST(book_id AS INTEGER), snippet(library_fts, '', '', '...', 2, 16) "
            "FROM library_fts WHERE folded_text MATCH ? LIMIT ?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        K93BindString(stmt, 1, ftsQuery);
        sqlite3_bind_int(stmt, 2, (int)maxRows);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            K93LibraryFTSHit *hit = [[K93LibraryFTSHit alloc] init];
            hit.entityType = K93ColString(stmt, 0);
            hit.bookId     = sqlite3_column_int64(stmt, 1);
            hit.snippet    = K93ColString(stmt, 2);
            [hits addObject:hit];
        }
        sqlite3_finalize(stmt);
    });
    return hits;
}

- (NSArray<NSNumber *> *)searchBookIdsMatchingFTS:(NSString *)query {
    if (query.length == 0) return @[];
    char ftsExpr[512] = {0};
    if (k93_fts4_build_prefix_query(query.UTF8String, ftsExpr, sizeof(ftsExpr)) == 0) {
        return @[];
    }
    NSString *ftsQuery = [NSString stringWithUTF8String:ftsExpr];
    if (ftsQuery.length == 0) return @[];
    __block NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT DISTINCT CAST(book_id AS INTEGER) FROM library_fts WHERE folded_text MATCH ?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        K93BindString(stmt, 1, ftsQuery);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [ids addObject:@(sqlite3_column_int64(stmt, 0))];
        }
        sqlite3_finalize(stmt);
    });
    return ids;
}

- (BOOL)purgeActiveBookFTS {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        ok = (sqlite3_exec(self->_db, "DELETE FROM active_book_fts;", NULL, NULL, NULL) == SQLITE_OK);
    });
    return ok;
}

- (BOOL)indexActiveBookChapterLocked:(NSInteger)chapterIndex plainText:(NSString *)plainText {
    if (_db == NULL || chapterIndex < 0) return NO;
    sqlite3_stmt *del = NULL;
    if (sqlite3_prepare_v2(_db, "DELETE FROM active_book_fts WHERE chapter_idx=?;", -1, &del, NULL) == SQLITE_OK) {
        sqlite3_bind_int(del, 1, (int)chapterIndex);
        (void)sqlite3_step(del);
        sqlite3_finalize(del);
    }
    if (plainText.length == 0) return YES;

    char stackBuf[4096];
    char *heapBuf = NULL;
    const char *folded = NULL;
    size_t flen = K93FoldNSStringIntoBuffer(plainText, &heapBuf, stackBuf, &folded);
    BOOL ok = YES;
    if (flen > 0) {
        sqlite3_stmt *ins = NULL;
        if (sqlite3_prepare_v2(_db,
                               "INSERT INTO active_book_fts(chapter_idx, folded_body) VALUES(?, ?);",
                               -1, &ins, NULL) == SQLITE_OK) {
            sqlite3_bind_int(ins, 1, (int)chapterIndex);
            sqlite3_bind_text(ins, 2, folded, (int)flen, SQLITE_TRANSIENT);
            ok = (sqlite3_step(ins) == SQLITE_DONE);
            sqlite3_finalize(ins);
        } else {
            ok = NO;
        }
    }
    if (heapBuf != NULL) free(heapBuf);
    return ok;
}

- (BOOL)indexActiveBookChapter:(NSInteger)chapterIndex plainText:(NSString *)plainText {
    if (chapterIndex < 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        ok = [self indexActiveBookChapterLocked:chapterIndex plainText:plainText];
    });
    return ok;
}

- (BOOL)indexActiveBookChapters:(NSArray<NSString *> *)chapterTexts {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        if (sqlite3_exec(self->_db, "BEGIN IMMEDIATE;", NULL, NULL, NULL) != SQLITE_OK) return;
        BOOL stepOK = (sqlite3_exec(self->_db, "DELETE FROM active_book_fts;", NULL, NULL, NULL) == SQLITE_OK);
        if (stepOK) {
            for (NSUInteger i = 0; i < chapterTexts.count; i++) {
                NSString *body = chapterTexts[i];
                if (body.length > 0) {
                    if (![self indexActiveBookChapterLocked:(NSInteger)i plainText:body]) {
                        stepOK = NO;
                        break;
                    }
                }
            }
        }
        if (stepOK && sqlite3_exec(self->_db, "COMMIT;", NULL, NULL, NULL) == SQLITE_OK) {
            ok = YES;
        } else {
            (void)sqlite3_exec(self->_db, "ROLLBACK;", NULL, NULL, NULL);
        }
    });
    return ok;
}

- (NSArray<K93ActiveBookFTSHit *> *)searchActiveBookFTS:(NSString *)query limit:(NSInteger)limit {
    if (query.length == 0) return @[];
    char ftsExpr[512] = {0};
    if (k93_fts4_build_prefix_query(query.UTF8String, ftsExpr, sizeof(ftsExpr)) == 0) {
        return @[];
    }
    NSString *ftsQuery = [NSString stringWithUTF8String:ftsExpr];
    if (ftsQuery.length == 0) return @[];
    NSInteger maxRows = (limit > 0) ? limit : 100;
    __block NSMutableArray<K93ActiveBookFTSHit *> *hits = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT CAST(chapter_idx AS INTEGER), snippet(active_book_fts, '', '', '...', 1, 20) "
            "FROM active_book_fts WHERE folded_body MATCH ? ORDER BY CAST(chapter_idx AS INTEGER) ASC LIMIT ?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        K93BindString(stmt, 1, ftsQuery);
        sqlite3_bind_int(stmt, 2, (int)maxRows);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            K93ActiveBookFTSHit *hit = [[K93ActiveBookFTSHit alloc] init];
            hit.chapterIndex = (NSInteger)sqlite3_column_int(stmt, 0);
            hit.snippet      = K93ColString(stmt, 1);
            [hits addObject:hit];
        }
        sqlite3_finalize(stmt);
    });
    return hits;
}

- (NSInteger)activeBookFTSCount {
    __block NSInteger count = 0;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT COUNT(*) FROM active_book_fts;", -1, &stmt, NULL) == SQLITE_OK) {
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                count = (NSInteger)sqlite3_column_int(stmt, 0);
            }
            sqlite3_finalize(stmt);
        }
    });
    return count;
}

#pragma mark - Typography, Hyphenation & Audiobook Pairing (Schema v6)

- (BOOL)updateTypographySettingsForBookId:(int64_t)bookId
                       hyphenationEnabled:(BOOL)hyphenationEnabled
                  overridePublisherStyles:(BOOL)overridePublisherStyles
                         paragraphSpacing:(CGFloat)paragraphSpacing
                          firstLineIndent:(CGFloat)firstLineIndent {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        K93BookSettings *s = [self settingsForBookIdLocked:bookId];
        s.hyphenationEnabled = hyphenationEnabled;
        s.overridePublisherStyles = overridePublisherStyles;
        s.paragraphSpacing = paragraphSpacing;
        s.firstLineIndent = firstLineIndent;
        ok = [self saveSettingsLocked:s];
    });
    return ok;
}

- (BOOL)updatePairedAudioBookId:(int64_t)audioBookId forBookId:(int64_t)bookId {
    return [self setPairedAudioBookId:audioBookId forBookId:bookId];
}

- (BOOL)setPairedAudioBookId:(int64_t)audioBookId forBookId:(int64_t)bookId {
    if (bookId <= 0 && audioBookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        if (audioBookId > 0) {
            sqlite3_stmt *clr = NULL;
            const char *clrSQL = (bookId > 0)
                ? "UPDATE book_settings SET paired_audio_book_id=0 WHERE paired_audio_book_id=? AND book_id!=?;"
                : "UPDATE book_settings SET paired_audio_book_id=0 WHERE paired_audio_book_id=?;";
            if (sqlite3_prepare_v2(self->_db, clrSQL, -1, &clr, NULL) == SQLITE_OK) {
                sqlite3_bind_int64(clr, 1, audioBookId);
                if (bookId > 0) {
                    sqlite3_bind_int64(clr, 2, bookId);
                }
                ok = (sqlite3_step(clr) == SQLITE_DONE);
                sqlite3_finalize(clr);
            }
            if (bookId <= 0) {
                return;
            }
        }
        K93BookSettings *s = [self settingsForBookIdLocked:bookId];
        s.pairedAudioBookId = (audioBookId > 0) ? audioBookId : 0;
        ok = [self saveSettingsLocked:s];
    });
    return ok;
}

- (int64_t)pairedAudioBookIdForBookId:(int64_t)bookId {
    if (bookId <= 0) return 0;
    __block int64_t paired = 0;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "SELECT paired_audio_book_id FROM book_settings WHERE book_id=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                int64_t v = sqlite3_column_int64(stmt, 0);
                paired = (v > 0) ? v : 0;
            }
            sqlite3_finalize(stmt);
        }
    });
    return paired;
}

- (K93Book *)bookPairedWithAudioBookId:(int64_t)audioBookId {
    if (audioBookId <= 0) return nil;
    __block K93Book *result = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT b.id, b.path, b.filename, b.title, b.author, b.language, b.format, b.file_size, b.file_mtime, "
            "b.partial_md5, b.cover_path, b.total_pages, b.current_page, b.current_chapter, b.char_offset, "
            "b.progress, b.last_opened, b.added_at, b.duration_sec, b.last_position_sec, b.playback_rate, "
            "b.series_name, b.series_index, b.reading_status, b.tags, b.folder_relpath "
            "FROM books b INNER JOIN book_settings bs ON bs.book_id = b.id "
            "WHERE bs.paired_audio_book_id = ? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, audioBookId);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                result = K93BookFromStmt(stmt);
            }
            sqlite3_finalize(stmt);
        }
    });
    return result;
}

#pragma mark - Custom OPDS Feeds (Schema v6)

static BOOL K93IsValidOPDSURL(NSString *url) {
    if (url.length < 9) return NO;
    NSString *lower = url.lowercaseString;
    return [lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"];
}

- (NSArray<K93CustomOPDSFeed *> *)allCustomOPDSFeeds {
    __block NSMutableArray<K93CustomOPDSFeed *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "SELECT id, title, url, added_at FROM custom_opds_feeds "
            "ORDER BY added_at ASC, id ASC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            K93CustomOPDSFeed *feed = [[K93CustomOPDSFeed alloc] init];
            feed.feedId  = sqlite3_column_int64(stmt, 0);
            feed.title   = K93ColString(stmt, 1);
            feed.url     = K93ColString(stmt, 2);
            feed.addedAt = sqlite3_column_int64(stmt, 3);
            [list addObject:feed];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (K93CustomOPDSFeed *)addCustomOPDSFeedWithTitle:(NSString *)title url:(NSString *)url {
    NSString *cleanTitle = title ? [title stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    NSString *cleanURL   = url ? [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    if (cleanTitle.length == 0 || !K93IsValidOPDSURL(cleanURL)) {
        return nil;
    }

    __block K93CustomOPDSFeed *result = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        int64_t now = (int64_t)[[NSDate date] timeIntervalSince1970];
        sqlite3_stmt *stmt = NULL;
        const char *insSQL =
            "INSERT OR IGNORE INTO custom_opds_feeds(title, url, added_at) VALUES(?, ?, ?);";
        if (sqlite3_prepare_v2(self->_db, insSQL, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, cleanTitle);
            K93BindString(stmt, 2, cleanURL);
            sqlite3_bind_int64(stmt, 3, now);
            (void)sqlite3_step(stmt);
            sqlite3_finalize(stmt);
        }

        const char *updSQL = "UPDATE custom_opds_feeds SET title=? WHERE url=?;";
        if (sqlite3_prepare_v2(self->_db, updSQL, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, cleanTitle);
            K93BindString(stmt, 2, cleanURL);
            (void)sqlite3_step(stmt);
            sqlite3_finalize(stmt);
        }

        const char *selSQL = "SELECT id, title, url, added_at FROM custom_opds_feeds WHERE url=? LIMIT 1;";
        if (sqlite3_prepare_v2(self->_db, selSQL, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, cleanURL);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                K93CustomOPDSFeed *feed = [[K93CustomOPDSFeed alloc] init];
                feed.feedId  = sqlite3_column_int64(stmt, 0);
                feed.title   = K93ColString(stmt, 1);
                feed.url     = K93ColString(stmt, 2);
                feed.addedAt = sqlite3_column_int64(stmt, 3);
                result = feed;
            }
            sqlite3_finalize(stmt);
        }
    });
    return result;
}

- (BOOL)deleteCustomOPDSFeedWithId:(int64_t)feedId {
    if (feedId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM custom_opds_feeds WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, feedId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)deleteCustomOPDSFeedWithURL:(NSString *)url {
    NSString *cleanURL = url ? [url stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    if (cleanURL.length == 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM custom_opds_feeds WHERE url=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, cleanURL);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

#pragma mark - Batch Book Updates (v0.7.0)

- (NSInteger)batchUpdateBookIds:(NSArray<NSNumber *> *)bookIds
                     seriesName:(NSString *)seriesName
                  readingStatus:(NSNumber *)readingStatus
                 collectionName:(NSString *)collectionName {
    return [self batchUpdateBookIds:bookIds
                         seriesName:seriesName
                      readingStatus:readingStatus
                     collectionName:collectionName
            resetProgressWhenUnread:NO
                     alsoResetStats:NO];
}

- (NSInteger)batchUpdateBookIds:(NSArray<NSNumber *> *)bookIds
                     seriesName:(NSString *)seriesName
                  readingStatus:(NSNumber *)readingStatus
                 collectionName:(NSString *)collectionName
        resetProgressWhenUnread:(BOOL)resetProgressWhenUnread
                 alsoResetStats:(BOOL)alsoResetStats {
    if (bookIds.count == 0) return -1;

    NSMutableOrderedSet<NSNumber *> *uniqueIds = [NSMutableOrderedSet orderedSetWithCapacity:bookIds.count];
    for (id obj in bookIds) {
        if ([obj isKindOfClass:[NSNumber class]]) {
            int64_t bid = [(NSNumber *)obj longLongValue];
            if (bid > 0) {
                [uniqueIds addObject:@(bid)];
            }
        }
    }
    if (uniqueIds.count == 0) return -1;

    NSString *cleanSeries = (seriesName != nil)
        ? [seriesName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    NSString *cleanCollection = (collectionName != nil)
        ? [collectionName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    BOOL hasStatus = (readingStatus != nil);
    int safeStatus = 0;
    if (hasStatus) {
        NSInteger rawSt = readingStatus.integerValue;
        safeStatus = (rawSt >= K93ReadingStatusUnread && rawSt <= K93ReadingStatusFinished)
                     ? (int)rawSt : (int)K93ReadingStatusUnread;
    }
    BOOL shouldResetUnreadProgress = (hasStatus && safeStatus == (int)K93ReadingStatusUnread && resetProgressWhenUnread);
    BOOL shouldResetStats = (shouldResetUnreadProgress && alsoResetStats);

    __block NSInteger updatedCount = -1;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        if (sqlite3_exec(self->_db, "BEGIN IMMEDIATE;", NULL, NULL, NULL) != SQLITE_OK) {
            return;
        }

        int64_t collectionId = 0;
        if (cleanCollection.length > 0) {
            double now = [[NSDate date] timeIntervalSince1970];
            sqlite3_stmt *cstmt = NULL;
            if (sqlite3_prepare_v2(self->_db,
                                   "INSERT OR IGNORE INTO collections(name, created_at) VALUES(?, ?);",
                                   -1, &cstmt, NULL) == SQLITE_OK) {
                K93BindString(cstmt, 1, cleanCollection);
                sqlite3_bind_double(cstmt, 2, now);
                (void)sqlite3_step(cstmt);
                sqlite3_finalize(cstmt);
            }
            if (sqlite3_prepare_v2(self->_db,
                                   "SELECT id FROM collections WHERE name=? LIMIT 1;",
                                   -1, &cstmt, NULL) == SQLITE_OK) {
                K93BindString(cstmt, 1, cleanCollection);
                if (sqlite3_step(cstmt) == SQLITE_ROW) {
                    collectionId = sqlite3_column_int64(cstmt, 0);
                }
                sqlite3_finalize(cstmt);
            }
        }

        sqlite3_stmt *chkStmt = NULL;
        sqlite3_stmt *serStmt = NULL;
        sqlite3_stmt *stStmt  = NULL;
        sqlite3_stmt *colStmt = NULL;
        sqlite3_stmt *rstStmt = NULL;

        BOOL prepOK = (sqlite3_prepare_v2(self->_db, "SELECT 1 FROM books WHERE id=? LIMIT 1;", -1, &chkStmt, NULL) == SQLITE_OK);
        if (prepOK && cleanSeries != nil) {
            prepOK = (sqlite3_prepare_v2(self->_db, "UPDATE books SET series_name=? WHERE id=?;", -1, &serStmt, NULL) == SQLITE_OK);
        }
        if (prepOK && hasStatus) {
            const char *stSQL = shouldResetUnreadProgress
                ? "UPDATE books SET reading_status=?, current_page=0, current_chapter=0, char_offset=0, progress=0.0, last_opened=0, last_position_sec=0.0 WHERE id=?;"
                : "UPDATE books SET reading_status=? WHERE id=?;";
            prepOK = (sqlite3_prepare_v2(self->_db, stSQL, -1, &stStmt, NULL) == SQLITE_OK);
        }
        if (prepOK && shouldResetStats) {
            prepOK = (sqlite3_prepare_v2(self->_db, "DELETE FROM page_stat_data WHERE book_id=?;", -1, &rstStmt, NULL) == SQLITE_OK);
        }
        if (prepOK && collectionId > 0) {
            prepOK = (sqlite3_prepare_v2(self->_db, "INSERT OR IGNORE INTO book_collections(book_id, collection_id) VALUES(?, ?);", -1, &colStmt, NULL) == SQLITE_OK);
        }

        NSInteger count = 0;
        BOOL stepOK = prepOK;
        for (NSNumber *num in uniqueIds) {
            if (!stepOK) break;
            int64_t bid = num.longLongValue;

            sqlite3_reset(chkStmt);
            sqlite3_bind_int64(chkStmt, 1, bid);
            if (sqlite3_step(chkStmt) != SQLITE_ROW) {
                continue;
            }

            if (serStmt != NULL) {
                sqlite3_reset(serStmt);
                K93BindString(serStmt, 1, cleanSeries);
                sqlite3_bind_int64(serStmt, 2, bid);
                if (sqlite3_step(serStmt) != SQLITE_DONE) {
                    stepOK = NO;
                    break;
                }
            }
            if (stStmt != NULL) {
                sqlite3_reset(stStmt);
                sqlite3_bind_int(stStmt, 1, safeStatus);
                sqlite3_bind_int64(stStmt, 2, bid);
                if (sqlite3_step(stStmt) != SQLITE_DONE) {
                    stepOK = NO;
                    break;
                }
            }
            if (rstStmt != NULL) {
                sqlite3_reset(rstStmt);
                sqlite3_bind_int64(rstStmt, 1, bid);
                if (sqlite3_step(rstStmt) != SQLITE_DONE) {
                    stepOK = NO;
                    break;
                }
            }
            if (colStmt != NULL) {
                sqlite3_reset(colStmt);
                sqlite3_bind_int64(colStmt, 1, bid);
                sqlite3_bind_int64(colStmt, 2, collectionId);
                if (sqlite3_step(colStmt) != SQLITE_DONE) {
                    stepOK = NO;
                    break;
                }
            }
            if (cleanSeries != nil) {
                [self reindexLibraryFTSLockedForBookId:bid];
            }
            count++;
        }

        if (chkStmt) sqlite3_finalize(chkStmt);
        if (serStmt) sqlite3_finalize(serStmt);
        if (stStmt)  sqlite3_finalize(stStmt);
        if (rstStmt) sqlite3_finalize(rstStmt);
        if (colStmt) sqlite3_finalize(colStmt);

        if (stepOK && sqlite3_exec(self->_db, "COMMIT;", NULL, NULL, NULL) == SQLITE_OK) {
            updatedCount = count;
        } else {
            (void)sqlite3_exec(self->_db, "ROLLBACK;", NULL, NULL, NULL);
            updatedCount = -1;
        }
    });
    return updatedCount;
}

#pragma mark - Reading Telemetry & 90-Day Stats (Schema v6)

- (BOOL)insertPageStatEntries:(const K93PageStatEntry *)entries count:(NSUInteger)count {
    if (entries == NULL || count == 0) return YES;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        ok = (k93_db_insert_page_stats(self->_db, entries, (size_t)count, NULL, 0) == SQLITE_OK);
    });
    return ok;
}

- (BOOL)insertPageStatForBookId:(int64_t)bookId
                           page:(NSInteger)page
                        startTs:(int64_t)startTs
                      durationS:(NSInteger)durationS
                     totalPages:(NSInteger)totalPages {
    if (bookId <= 0 || durationS <= 0) return NO;
    K93PageStatEntry entry;
    entry.book_id = bookId;
    entry.page = (int32_t)(page >= 0 ? page : 0);
    entry.start_ts = startTs;
    entry.duration_s = (int32_t)durationS;
    entry.total_pages = (int32_t)(totalPages >= 0 ? totalPages : 0);
    return [self insertPageStatEntries:&entry count:1];
}

- (K93ReadingStatsSummary *)readingStatsSummaryAsOf:(int64_t)referenceTimestamp {
    __block K93ReadingStatsSummary *summary = [[K93ReadingStatsSummary alloc] init];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        K93ReadingStatsSummaryC raw;
        if (k93_db_query_reading_stats(self->_db, referenceTimestamp, &raw, NULL, 0) != SQLITE_OK) {
            return;
        }
        summary.todayMinutes = raw.today_minutes;
        summary.last7DaysMinutes = raw.last7_days_minutes;
        summary.totalMinutes = raw.total_minutes;
        summary.todaySeconds = (NSInteger)raw.today_seconds;
        summary.last7DaysSeconds = (NSInteger)raw.last7_days_seconds;
        summary.totalSeconds = raw.total_seconds;
        summary.currentStreakDays = (NSInteger)raw.current_streak_days;
        summary.longestStreakDays = (NSInteger)raw.longest_streak_days;
        summary.booksFinished = (NSInteger)raw.books_finished;

        NSMutableArray<K93DailyReadingBucket *> *daily = [NSMutableArray arrayWithCapacity:raw.daily_count];
        for (size_t i = 0; i < raw.daily_count; i++) {
            K93DailyReadingBucket *b = [[K93DailyReadingBucket alloc] init];
            b.dateISO = [NSString stringWithUTF8String:raw.daily[i].date_iso] ?: @"";
            b.totalSeconds = (NSInteger)raw.daily[i].total_seconds;
            b.minutes = raw.daily[i].minutes;
            b.pages = (NSInteger)raw.daily[i].pages;
            [daily addObject:b];
        }
        summary.dailyBuckets = daily;

        NSMutableArray<K93TopBookReadingStat *> *top = [NSMutableArray arrayWithCapacity:raw.top_book_count];
        for (size_t i = 0; i < raw.top_book_count; i++) {
            K93TopBookReadingStat *tb = [[K93TopBookReadingStat alloc] init];
            tb.bookId = raw.top_books[i].book_id;
            tb.title = [NSString stringWithUTF8String:raw.top_books[i].title] ?: @"";
            tb.author = [NSString stringWithUTF8String:raw.top_books[i].author] ?: @"";
            tb.totalSeconds = (NSInteger)raw.top_books[i].total_seconds;
            tb.minutes = raw.top_books[i].minutes;
            tb.pages = (NSInteger)raw.top_books[i].pages;
            [top addObject:tb];
        }
        summary.topBooks = top;
    });
    return summary;
}

- (K93ReadingStatsSummary *)readingStatsSummary {
    return [self readingStatsSummaryAsOf:0];
}

- (NSInteger)pageStatRowCount {
    __block NSInteger count = 0;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT COUNT(*) FROM page_stat_data;", -1, &stmt, NULL) == SQLITE_OK) {
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                count = (NSInteger)sqlite3_column_int(stmt, 0);
            }
            sqlite3_finalize(stmt);
        }
    });
    return count;
}

- (NSArray<K93DailyReadingBucket *> *)dailyReadingStatEntriesWithLimit:(NSInteger)limit {
    NSInteger clamped = (limit > 0) ? limit : 90;
    if (clamped > 365) clamped = 365;
    __block NSMutableArray<K93DailyReadingBucket *> *entries = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        K93DailyStatBucket *buf = (K93DailyStatBucket *)calloc((size_t)clamped, sizeof(K93DailyStatBucket));
        if (buf == NULL) return;
        size_t count = 0;
        if (k93_db_query_daily_reading_stats(self->_db, (size_t)clamped, buf, &count, NULL, 0) == SQLITE_OK) {
            for (size_t i = 0; i < count; i++) {
                K93DailyReadingBucket *b = [[K93DailyReadingBucket alloc] init];
                b.dateISO = [NSString stringWithUTF8String:buf[i].date_iso] ?: @"";
                b.totalSeconds = (NSInteger)buf[i].total_seconds;
                b.minutes = buf[i].minutes;
                b.pages = (NSInteger)buf[i].pages;
                [entries addObject:b];
            }
        }
        free(buf);
    });
    return entries;
}

- (BOOL)clearPageStats {
    return [self resetAllReadingStats];
}

- (BOOL)resetAllReadingStats {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        ok = (k93_db_reset_all_reading_stats(self->_db, NULL, 0) == SQLITE_OK);
    });
    return ok;
}

- (BOOL)resetReadingStatsForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        ok = (k93_db_reset_reading_stats_for_book(self->_db, bookId, NULL, 0) == SQLITE_OK);
    });
    return ok;
}

- (BOOL)deleteReadingStatsForISODate:(NSString *)isoDate {
    if (isoDate.length != 10) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        ok = (k93_db_delete_reading_stats_for_iso_date(self->_db, isoDate.UTF8String, NULL, NULL, 0) == SQLITE_OK);
    });
    return ok;
}

#pragma mark - Vector Ink Page Drawings (Schema v7 / v1.0.0)

static K93PageDrawing *K93PageDrawingFromStmt(sqlite3_stmt *stmt) {
    K93PageDrawing *d = [[K93PageDrawing alloc] init];
    d.drawingId = sqlite3_column_int64(stmt, 0);
    d.bookId = sqlite3_column_int64(stmt, 1);
    d.pageIndex = (NSInteger)sqlite3_column_int(stmt, 2);
    NSInteger rawTool = (NSInteger)sqlite3_column_int(stmt, 3);
    d.tool = (rawTool == K93InkToolHighlighter) ? K93InkToolHighlighter : K93InkToolPen;
    d.colorARGB = (uint32_t)(uint64_t)sqlite3_column_int64(stmt, 4);
    d.widthNorm = (CGFloat)sqlite3_column_double(stmt, 5);
    d.bboxMinX = (CGFloat)sqlite3_column_double(stmt, 6);
    d.bboxMinY = (CGFloat)sqlite3_column_double(stmt, 7);
    d.bboxMaxX = (CGFloat)sqlite3_column_double(stmt, 8);
    d.bboxMaxY = (CGFloat)sqlite3_column_double(stmt, 9);
    const void *bptr = sqlite3_column_blob(stmt, 10);
    int blen = sqlite3_column_bytes(stmt, 10);
    d.pointsBlob = (bptr != NULL && blen > 0)
        ? [NSData dataWithBytes:bptr length:(NSUInteger)blen]
        : [NSData data];
    d.createdAt = sqlite3_column_double(stmt, 11);
    d.updatedAt = sqlite3_column_double(stmt, 12);
    return d;
}

static const char *const kPageDrawingSelectCols =
    "SELECT id, book_id, page_index, tool, color_argb, width_norm, "
    "bbox_min_x, bbox_min_y, bbox_max_x, bbox_max_y, points_blob, created_at, updated_at "
    "FROM page_drawings";

- (NSArray<K93PageDrawing *> *)drawingsForBookId:(int64_t)bookId pageIndex:(NSInteger)pageIndex {
    if (bookId <= 0 || pageIndex < 0) return @[];
    __block NSMutableArray<K93PageDrawing *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        char sql[384];
        snprintf(sql, sizeof(sql), "%s WHERE book_id = ? AND page_index = ? ORDER BY id ASC;", kPageDrawingSelectCols);
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        sqlite3_bind_int(stmt, 2, (int)pageIndex);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93PageDrawingFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<K93PageDrawing *> *)allDrawingsForBookId:(int64_t)bookId {
    if (bookId <= 0) return @[];
    __block NSMutableArray<K93PageDrawing *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        char sql[384];
        snprintf(sql, sizeof(sql), "%s WHERE book_id = ? ORDER BY page_index ASC, id ASC;", kPageDrawingSelectCols);
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93PageDrawingFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (NSArray<K93PageDrawing *> *)allDrawings {
    __block NSMutableArray<K93PageDrawing *> *list = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        char sql[384];
        snprintf(sql, sizeof(sql), "%s ORDER BY book_id ASC, page_index ASC, id ASC;", kPageDrawingSelectCols);
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            [list addObject:K93PageDrawingFromStmt(stmt)];
        }
        sqlite3_finalize(stmt);
    });
    return list;
}

- (K93PageDrawing *)drawingForId:(int64_t)drawingId {
    if (drawingId <= 0) return nil;
    __block K93PageDrawing *result = nil;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        char sql[384];
        snprintf(sql, sizeof(sql), "%s WHERE id = ? LIMIT 1;", kPageDrawingSelectCols);
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, drawingId);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            result = K93PageDrawingFromStmt(stmt);
        }
        sqlite3_finalize(stmt);
    });
    return result;
}

- (K93PageDrawing *)insertDrawing:(K93PageDrawing *)drawing {
    if (drawing == nil || drawing.bookId <= 0 || drawing.pageIndex < 0) return nil;
    NSData *blob = drawing.pointsBlob;
    size_t ptCount = 0;
    if (blob.length < K93_INK_BLOB_HEADER_SIZE ||
        k93_ink_blob_point_count((const uint8_t *)blob.bytes, (size_t)blob.length, &ptCount) != 0 ||
        ptCount == 0) {
        return nil;
    }

    K93PageDrawing *saved = [drawing copy];
    if (saved.widthNorm <= 0.0 || isnan(saved.widthNorm) || isinf(saved.widthNorm)) {
        saved.widthNorm = 0.0042;
    }

    BOOL bboxEmpty = (saved.bboxMinX == 0.0 && saved.bboxMinY == 0.0 &&
                      saved.bboxMaxX == 0.0 && saved.bboxMaxY == 0.0) ||
                     (saved.bboxMaxX < saved.bboxMinX) ||
                     (saved.bboxMaxY < saved.bboxMinY);
    if (bboxEmpty) {
        K93InkPoint *pts = (K93InkPoint *)malloc(ptCount * sizeof(K93InkPoint));
        if (pts != NULL) {
            size_t dec = k93_ink_decode_blob((const uint8_t *)blob.bytes, (size_t)blob.length, pts, ptCount);
            K93InkBBox bb;
            if (dec > 0 && k93_ink_compute_bbox(pts, dec, &bb)) {
                saved.bboxMinX = bb.min_x;
                saved.bboxMinY = bb.min_y;
                saved.bboxMaxX = bb.max_x;
                saved.bboxMaxY = bb.max_y;
            }
            free(pts);
        }
    }

    double now = [[NSDate date] timeIntervalSince1970];
    if (saved.createdAt <= 0.0) saved.createdAt = now;
    if (saved.updatedAt <= 0.0) saved.updatedAt = now;

    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;

        /* If an explicit drawingId > 0 was supplied (e.g., Undo re-insertion), try preserving it first. */
        if (saved.drawingId > 0) {
            const char *sqlExplicit =
                "INSERT INTO page_drawings("
                "  id, book_id, page_index, tool, color_argb, width_norm, "
                "  bbox_min_x, bbox_min_y, bbox_max_x, bbox_max_y, points_blob, created_at, updated_at"
                ") VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);";
            sqlite3_stmt *stmt = NULL;
            if (sqlite3_prepare_v2(self->_db, sqlExplicit, -1, &stmt, NULL) == SQLITE_OK) {
                sqlite3_bind_int64(stmt, 1, saved.drawingId);
                sqlite3_bind_int64(stmt, 2, saved.bookId);
                sqlite3_bind_int(stmt, 3, (int)saved.pageIndex);
                sqlite3_bind_int(stmt, 4, (int)saved.tool);
                sqlite3_bind_int64(stmt, 5, (sqlite3_int64)(uint64_t)saved.colorARGB);
                sqlite3_bind_double(stmt, 6, (double)saved.widthNorm);
                sqlite3_bind_double(stmt, 7, (double)saved.bboxMinX);
                sqlite3_bind_double(stmt, 8, (double)saved.bboxMinY);
                sqlite3_bind_double(stmt, 9, (double)saved.bboxMaxX);
                sqlite3_bind_double(stmt, 10, (double)saved.bboxMaxY);
                sqlite3_bind_blob(stmt, 11, blob.bytes, (int)blob.length, SQLITE_TRANSIENT);
                sqlite3_bind_double(stmt, 12, saved.createdAt);
                sqlite3_bind_double(stmt, 13, saved.updatedAt);
                if (sqlite3_step(stmt) == SQLITE_DONE) {
                    ok = YES;
                }
                sqlite3_finalize(stmt);
            }
            if (ok) return;
        }

        const char *sqlAuto =
            "INSERT INTO page_drawings("
            "  book_id, page_index, tool, color_argb, width_norm, "
            "  bbox_min_x, bbox_min_y, bbox_max_x, bbox_max_y, points_blob, created_at, updated_at"
            ") VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sqlAuto, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, saved.bookId);
            sqlite3_bind_int(stmt, 2, (int)saved.pageIndex);
            sqlite3_bind_int(stmt, 3, (int)saved.tool);
            sqlite3_bind_int64(stmt, 4, (sqlite3_int64)(uint64_t)saved.colorARGB);
            sqlite3_bind_double(stmt, 5, (double)saved.widthNorm);
            sqlite3_bind_double(stmt, 6, (double)saved.bboxMinX);
            sqlite3_bind_double(stmt, 7, (double)saved.bboxMinY);
            sqlite3_bind_double(stmt, 8, (double)saved.bboxMaxX);
            sqlite3_bind_double(stmt, 9, (double)saved.bboxMaxY);
            sqlite3_bind_blob(stmt, 10, blob.bytes, (int)blob.length, SQLITE_TRANSIENT);
            sqlite3_bind_double(stmt, 11, saved.createdAt);
            sqlite3_bind_double(stmt, 12, saved.updatedAt);
            if (sqlite3_step(stmt) == SQLITE_DONE) {
                saved.drawingId = sqlite3_last_insert_rowid(self->_db);
                ok = YES;
            }
            sqlite3_finalize(stmt);
        }
    });

    return ok ? saved : nil;
}

- (K93PageDrawing *)insertDrawingForBookId:(int64_t)bookId
                                 pageIndex:(NSInteger)pageIndex
                                      tool:(K93InkToolType)tool
                                 colorARGB:(uint32_t)colorARGB
                                 widthNorm:(CGFloat)widthNorm
                                pointsBlob:(NSData *)pointsBlob {
    K93PageDrawing *d = [[K93PageDrawing alloc] init];
    d.bookId = bookId;
    d.pageIndex = pageIndex;
    d.tool = (tool == K93InkToolHighlighter) ? K93InkToolHighlighter : K93InkToolPen;
    d.colorARGB = colorARGB;
    d.widthNorm = widthNorm;
    d.pointsBlob = pointsBlob;
    return [self insertDrawing:d];
}

- (BOOL)deleteDrawingWithId:(int64_t)drawingId {
    if (drawingId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM page_drawings WHERE id = ?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, drawingId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)deleteDrawingWithId:(int64_t)drawingId forBookId:(int64_t)bookId {
    if (drawingId <= 0 || bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM page_drawings WHERE id = ? AND book_id = ?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, drawingId);
            sqlite3_bind_int64(stmt, 2, bookId);
            if (sqlite3_step(stmt) == SQLITE_DONE) {
                ok = (sqlite3_changes(self->_db) > 0);
            }
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)clearDrawingsForBookId:(int64_t)bookId pageIndex:(NSInteger)pageIndex {
    if (bookId <= 0 || pageIndex < 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM page_drawings WHERE book_id = ? AND page_index = ?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            sqlite3_bind_int(stmt, 2, (int)pageIndex);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (BOOL)clearAllDrawingsForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "DELETE FROM page_drawings WHERE book_id = ?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

- (NSInteger)drawingCountForBookId:(int64_t)bookId pageIndex:(NSInteger)pageIndex {
    if (bookId <= 0 || pageIndex < 0) return 0;
    __block NSInteger count = 0;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql = "SELECT COUNT(*) FROM page_drawings WHERE book_id = ? AND page_index = ?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            sqlite3_bind_int(stmt, 2, (int)pageIndex);
            if (sqlite3_step(stmt) == SQLITE_ROW) {
                count = (NSInteger)sqlite3_column_int(stmt, 0);
            }
            sqlite3_finalize(stmt);
        }
    });
    return count;
}

+ (NSData *)serializeDrawingsToJSONData:(NSArray<K93PageDrawing *> *)drawings {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:drawings.count];
    for (K93PageDrawing *d in drawings) {
        if ([d isKindOfClass:[K93PageDrawing class]]) {
            [arr addObject:[d toJSONDictionary]];
        }
    }
    return [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
}

+ (NSString *)serializeDrawingsToJSONString:(NSArray<K93PageDrawing *> *)drawings {
    NSData *data = [self serializeDrawingsToJSONData:drawings];
    if (data.length == 0) return @"[]";
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"[]";
}

+ (NSArray<K93PageDrawing *> *)deserializeDrawingsFromJSONData:(NSData *)jsonData
                                                 defaultBookId:(int64_t)defaultBookId {
    if (jsonData.length == 0) return @[];
    id obj = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
    if (obj == nil) return @[];

    NSArray *rawArray = nil;
    if ([obj isKindOfClass:[NSArray class]]) {
        rawArray = (NSArray *)obj;
    } else if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        if ([dict[@"drawings"] isKindOfClass:[NSArray class]]) {
            rawArray = dict[@"drawings"];
        } else if ([dict[@"page_drawings"] isKindOfClass:[NSArray class]]) {
            rawArray = dict[@"page_drawings"];
        } else {
            rawArray = @[ dict ];
        }
    }
    if (rawArray.count == 0) return @[];

    NSMutableArray<K93PageDrawing *> *out = [NSMutableArray arrayWithCapacity:rawArray.count];
    for (id item in rawArray) {
        if ([item isKindOfClass:[NSDictionary class]]) {
            K93PageDrawing *d = [K93PageDrawing drawingFromJSONDictionary:(NSDictionary *)item
                                                            defaultBookId:defaultBookId
                                                         defaultPageIndex:0];
            if (d != nil) {
                [out addObject:d];
            }
        }
    }
    return out;
}

+ (NSArray<K93PageDrawing *> *)deserializeDrawingsFromJSONString:(NSString *)jsonString
                                                   defaultBookId:(int64_t)defaultBookId {
    if (jsonString.length == 0) return @[];
    NSData *data = [jsonString dataUsingEncoding:NSUTF8StringEncoding];
    return [self deserializeDrawingsFromJSONData:data defaultBookId:defaultBookId];
}

@end

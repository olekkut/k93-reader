#import "K93Database.h"
#import "K93SQLiteSchema.h"
#import <sqlite3.h>
#import <math.h>
#import <stdio.h>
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
    return b;
}

static const char *const kBookSelectCols =
    "SELECT id, path, filename, title, author, language, format, file_size, file_mtime, "
    "partial_md5, cover_path, total_pages, current_page, current_chapter, char_offset, "
    "progress, last_opened, added_at, duration_sec, last_position_sec, playback_rate FROM books";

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

    /* Enforce 1 MB SQLite page cache cap on every opened connection */
    (void)sqlite3_exec(_db, "PRAGMA cache_size = -1024;", NULL, NULL, NULL);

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
    return self;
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
    if (_db != NULL) {
        sqlite3_close(_db);
        _db = NULL;
    }
}

#pragma mark - Books

- (K93Book *)bookForPathLocked:(NSString *)filePath {
    if (_db == NULL || filePath.length == 0) return nil;
    char sql[320];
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
        char sql[320];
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
                "last_position_sec=CASE WHEN ? > 0.0 THEN ? ELSE last_position_sec END "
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
                sqlite3_bind_int64(stmt, 17, existing.bookId);
                sqlite3_step(stmt);
                sqlite3_finalize(stmt);
            }
            saved = [self bookForPathLocked:book.filePath];
        } else {
            const char *sql =
                "INSERT INTO books(path, filename, title, author, language, format, file_size, "
                "file_mtime, partial_md5, cover_path, total_pages, current_page, current_chapter, "
                "char_offset, progress, last_opened, added_at, duration_sec, last_position_sec, playback_rate) "
                "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);";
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
                sqlite3_step(stmt);
                sqlite3_finalize(stmt);
            }
            saved = [self bookForPathLocked:book.filePath];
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

        NSString *sqlStr = hasQuery
            ? [NSString stringWithFormat:@"%s WHERE (title LIKE ? OR author LIKE ? OR filename LIKE ?) ORDER BY %s;",
               kBookSelectCols, orderClause]
            : [NSString stringWithFormat:@"%s ORDER BY %s;", kBookSelectCols, orderClause];

        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sqlStr.UTF8String, -1, &stmt, NULL) != SQLITE_OK) {
            return;
        }
        if (hasQuery) {
            NSString *pattern = [NSString stringWithFormat:@"%%%@%%", trimmed];
            K93BindString(stmt, 1, pattern);
            K93BindString(stmt, 2, pattern);
            K93BindString(stmt, 3, pattern);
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
        const char *sql =
            "UPDATE books SET current_page=?, "
            "total_pages=CASE WHEN ? > 0 THEN ? ELSE total_pages END, "
            "current_chapter=?, char_offset=?, progress=?, last_opened=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int(stmt, 1, (int)currentPage);
            sqlite3_bind_int(stmt, 2, (int)totalPages);
            sqlite3_bind_int(stmt, 3, (int)totalPages);
            sqlite3_bind_int(stmt, 4, (int)currentChapter);
            sqlite3_bind_int(stmt, 5, (int)charOffset);
            sqlite3_bind_double(stmt, 6, clamped);
            sqlite3_bind_double(stmt, 7, now);
            sqlite3_bind_int64(stmt, 8, bookId);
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
    });
    return ok;
}

- (BOOL)resetProgressForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "UPDATE books SET current_page=0, current_chapter=0, char_offset=0, "
            "progress=0.0, last_opened=0, last_position_sec=0.0 "
            "WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, bookId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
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
    });
    return ok;
}

- (BOOL)deleteBookAtPath:(NSString *)filePath {
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || filePath.length == 0) return;
        const char *sql = "DELETE FROM books WHERE path=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, filePath);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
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
        const char *sql =
            "UPDATE books SET last_position_sec=?, "
            "duration_sec=CASE WHEN ? > 0.0 THEN ? ELSE duration_sec END, "
            "current_chapter=?, progress=?, last_opened=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_double(stmt, 1, safePos);
            sqlite3_bind_double(stmt, 2, safeDur);
            sqlite3_bind_double(stmt, 3, safeDur);
            sqlite3_bind_int(stmt, 4, (int)currentChapter);
            sqlite3_bind_double(stmt, 5, clamped);
            sqlite3_bind_double(stmt, 6, now);
            sqlite3_bind_int64(stmt, 7, bookId);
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
        const char *sql = "UPDATE audio_notes SET note=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, note ?: @"");
            sqlite3_bind_int64(stmt, 2, audioNoteId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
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
        const char *sql = "DELETE FROM audio_notes WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, audioNoteId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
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
        const char *sql = "UPDATE highlights SET note=? WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            K93BindString(stmt, 1, note ?: @"");
            sqlite3_bind_int64(stmt, 2, highlightId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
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
        const char *sql = "DELETE FROM highlights WHERE id=?;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, highlightId);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
    });
    return ok;
}

#pragma mark - Per-Book Settings

- (K93BookSettings *)settingsForBookId:(int64_t)bookId {
    __block K93BookSettings *s = [K93BookSettings defaultSettingsForBookId:bookId];
    dispatch_sync(_queue, ^{
        if (self->_db == NULL || bookId <= 0) return;
        const char *sql =
            "SELECT theme_mode, font_family, font_size, line_height, margin_h, margin_v, "
            "text_alignment, pdf_crop_mode, reading_direction, two_page_spread, show_footer, column_mode "
            "FROM book_settings WHERE book_id=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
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
            s.pdfCropMode      = (K93PDFCropMode)sqlite3_column_int(stmt, 7);
            s.readingDirection = (K93ReadingDirection)sqlite3_column_int(stmt, 8);
            s.twoPageSpread    = (sqlite3_column_int(stmt, 9) != 0);
            s.showFooter       = (sqlite3_column_int(stmt, 10) != 0);
            NSInteger cm       = (NSInteger)sqlite3_column_int(stmt, 11);
            s.columnMode       = (cm >= K93ColumnModeAuto && cm <= K93ColumnModeTwo) ? (K93ColumnMode)cm : K93ColumnModeAuto;
            s.rememberPerBook  = YES;
        }
        sqlite3_finalize(stmt);
    });
    return s;
}

- (BOOL)saveSettings:(K93BookSettings *)settings {
    if (settings == nil || settings.bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        double now = [[NSDate date] timeIntervalSince1970];
        const char *sql =
            "INSERT OR REPLACE INTO book_settings("
            "book_id, theme_mode, font_family, font_size, line_height, margin_h, margin_v, "
            "text_alignment, pdf_crop_mode, reading_direction, two_page_spread, show_footer, column_mode, updated_at) "
            "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, settings.bookId);
            sqlite3_bind_int(stmt, 2, (int)settings.themeMode);
            K93BindString(stmt, 3, settings.fontFamily.length ? settings.fontFamily : @"Literata");
            sqlite3_bind_double(stmt, 4, settings.fontSize);
            sqlite3_bind_double(stmt, 5, settings.lineHeight);
            sqlite3_bind_double(stmt, 6, settings.marginHorizontal);
            sqlite3_bind_double(stmt, 7, settings.marginVertical);
            sqlite3_bind_int(stmt, 8, (int)settings.textAlignment);
            sqlite3_bind_int(stmt, 9, (int)settings.pdfCropMode);
            sqlite3_bind_int(stmt, 10, (int)settings.readingDirection);
            sqlite3_bind_int(stmt, 11, settings.twoPageSpread ? 1 : 0);
            sqlite3_bind_int(stmt, 12, settings.showFooter ? 1 : 0);
            sqlite3_bind_int(stmt, 13, (int)settings.columnMode);
            sqlite3_bind_double(stmt, 14, now);
            ok = (sqlite3_step(stmt) == SQLITE_DONE);
            sqlite3_finalize(stmt);
        }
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

@end

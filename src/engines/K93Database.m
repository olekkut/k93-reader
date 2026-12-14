#import "K93Database.h"
#import "K93SQLiteSchema.h"
#import <sqlite3.h>
#import <math.h>

NSString *const K93DefaultDatabasePath = @"/var/mobile/Documents/K93Reader/library.sqlite";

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
    b.bookId         = sqlite3_column_int64(stmt, 0);
    b.filePath       = K93ColString(stmt, 1);
    b.fileName       = K93ColString(stmt, 2);
    b.title          = K93ColString(stmt, 3);
    b.author         = K93ColString(stmt, 4);
    b.language       = K93ColString(stmt, 5);
    b.format         = (K93BookFormat)sqlite3_column_int(stmt, 6);
    b.fileSize       = sqlite3_column_int64(stmt, 7);
    b.fileMtime      = sqlite3_column_double(stmt, 8);
    b.partialMD5     = K93ColString(stmt, 9);
    b.coverCachePath = K93ColString(stmt, 10);
    b.totalPages     = (NSInteger)sqlite3_column_int(stmt, 11);
    b.currentPage    = (NSInteger)sqlite3_column_int(stmt, 12);
    b.currentChapter = (NSInteger)sqlite3_column_int(stmt, 13);
    b.charOffset     = (NSInteger)sqlite3_column_int(stmt, 14);
    b.progress       = sqlite3_column_double(stmt, 15);
    b.lastOpened     = sqlite3_column_double(stmt, 16);
    b.addedAt        = sqlite3_column_double(stmt, 17);
    return b;
}

static const char *const kBookSelectCols =
    "SELECT id, path, filename, title, author, language, format, file_size, file_mtime, "
    "partial_md5, cover_path, total_pages, current_page, current_chapter, char_offset, "
    "progress, last_opened, added_at FROM books";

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

- (instancetype)initWithPath:(NSString *)dbPath error:(NSError **)error {
    self = [super init];
    if (!self) {
        return nil;
    }

    _databasePath = [dbPath copy];
    _queue = dispatch_queue_create("org.olekkut.k93reader.sqlite", DISPATCH_QUEUE_SERIAL);

    NSString *dir = [dbPath stringByDeletingLastPathComponent];
    if (dir.length > 0 && ![dbPath isEqualToString:@":memory:"]) {
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    }

    int rc = sqlite3_open_v2(dbPath.UTF8String, &_db,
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
        return nil;
    }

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
        return nil;
    }

    _schemaVersion = k93_db_get_schema_version(_db);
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

- (void)dealloc {
    if (_db != NULL) {
        sqlite3_close(_db);
        _db = NULL;
    }
}

#pragma mark - Books

- (K93Book *)bookForPathLocked:(NSString *)filePath {
    if (_db == NULL || filePath.length == 0) return nil;
    char sql[256];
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
        char sql[256];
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
                "total_pages=CASE WHEN ? > 0 THEN ? ELSE total_pages END "
                "WHERE id=?;";
            sqlite3_stmt *stmt = NULL;
            if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
                K93BindString(stmt, 1, book.fileName.length ? book.fileName : book.filePath.lastPathComponent);
                K93BindString(stmt, 2, book.title.length ? book.title : existing.title);
                K93BindString(stmt, 3, book.author ?: existing.author);
                K93BindString(stmt, 4, book.language ?: existing.language);
                sqlite3_bind_int(stmt, 5, (int)book.format);
                sqlite3_bind_int64(stmt, 6, book.fileSize);
                sqlite3_bind_double(stmt, 7, book.fileMtime);
                K93BindString(stmt, 8, book.partialMD5.length ? book.partialMD5 : existing.partialMD5);
                K93BindString(stmt, 9, book.coverCachePath ?: @"");
                K93BindString(stmt, 10, book.coverCachePath ?: @"");
                sqlite3_bind_int(stmt, 11, (int)book.totalPages);
                sqlite3_bind_int(stmt, 12, (int)book.totalPages);
                sqlite3_bind_int64(stmt, 13, existing.bookId);
                sqlite3_step(stmt);
                sqlite3_finalize(stmt);
            }
            saved = [self bookForPathLocked:book.filePath];
        } else {
            const char *sql =
                "INSERT INTO books(path, filename, title, author, language, format, file_size, "
                "file_mtime, partial_md5, cover_path, total_pages, current_page, current_chapter, "
                "char_offset, progress, last_opened, added_at) "
                "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);";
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

- (BOOL)resetProgressForBookId:(int64_t)bookId {
    if (bookId <= 0) return NO;
    __block BOOL ok = NO;
    dispatch_sync(_queue, ^{
        if (self->_db == NULL) return;
        const char *sql =
            "UPDATE books SET current_page=0, current_chapter=0, char_offset=0, progress=0.0, last_opened=0 "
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

#pragma mark - Bookmarks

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
            "INSERT INTO bookmarks(book_id, page_index, chapter_index, char_offset, label, excerpt, created_at) "
            "VALUES(?, ?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, out.bookId);
            sqlite3_bind_int(stmt, 2, (int)out.pageIndex);
            sqlite3_bind_int(stmt, 3, (int)out.chapterIndex);
            sqlite3_bind_int(stmt, 4, (int)out.charOffset);
            K93BindString(stmt, 5, out.label ?: @"");
            K93BindString(stmt, 6, out.excerpt ?: @"");
            sqlite3_bind_double(stmt, 7, now);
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
            "SELECT id, book_id, page_index, chapter_index, char_offset, label, excerpt, created_at "
            "FROM bookmarks WHERE book_id=? ORDER BY created_at DESC;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        while (sqlite3_step(stmt) == SQLITE_ROW) {
            K93Bookmark *bm = [[K93Bookmark alloc] init];
            bm.bookmarkId   = sqlite3_column_int64(stmt, 0);
            bm.bookId       = sqlite3_column_int64(stmt, 1);
            bm.pageIndex    = (NSInteger)sqlite3_column_int(stmt, 2);
            bm.chapterIndex = (NSInteger)sqlite3_column_int(stmt, 3);
            bm.charOffset   = (NSInteger)sqlite3_column_int(stmt, 4);
            bm.label        = K93ColString(stmt, 5);
            bm.excerpt      = K93ColString(stmt, 6);
            bm.createdAt    = sqlite3_column_double(stmt, 7);
            [list addObject:bm];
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
            [list addObject:hl];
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
            "text_alignment, pdf_crop_mode, reading_direction, two_page_spread, show_footer "
            "FROM book_settings WHERE book_id=? LIMIT 1;";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) != SQLITE_OK) return;
        sqlite3_bind_int64(stmt, 1, bookId);
        if (sqlite3_step(stmt) == SQLITE_ROW) {
            s.themeMode        = (K93ThemeMode)sqlite3_column_int(stmt, 0);
            NSString *ff       = K93ColString(stmt, 1);
            s.fontFamily       = ff.length ? ff : @"Georgia";
            s.fontSize         = (CGFloat)sqlite3_column_double(stmt, 2);
            s.lineHeight       = (CGFloat)sqlite3_column_double(stmt, 3);
            s.marginHorizontal = (CGFloat)sqlite3_column_double(stmt, 4);
            s.marginVertical   = (CGFloat)sqlite3_column_double(stmt, 5);
            s.textAlignment    = (K93TextAlignment)sqlite3_column_int(stmt, 6);
            s.pdfCropMode      = (K93PDFCropMode)sqlite3_column_int(stmt, 7);
            s.readingDirection = (K93ReadingDirection)sqlite3_column_int(stmt, 8);
            s.twoPageSpread    = (sqlite3_column_int(stmt, 9) != 0);
            s.showFooter       = (sqlite3_column_int(stmt, 10) != 0);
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
            "text_alignment, pdf_crop_mode, reading_direction, two_page_spread, show_footer, updated_at) "
            "VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);";
        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(self->_db, sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(stmt, 1, settings.bookId);
            sqlite3_bind_int(stmt, 2, (int)settings.themeMode);
            K93BindString(stmt, 3, settings.fontFamily.length ? settings.fontFamily : @"Georgia");
            sqlite3_bind_double(stmt, 4, settings.fontSize);
            sqlite3_bind_double(stmt, 5, settings.lineHeight);
            sqlite3_bind_double(stmt, 6, settings.marginHorizontal);
            sqlite3_bind_double(stmt, 7, settings.marginVertical);
            sqlite3_bind_int(stmt, 8, (int)settings.textAlignment);
            sqlite3_bind_int(stmt, 9, (int)settings.pdfCropMode);
            sqlite3_bind_int(stmt, 10, (int)settings.readingDirection);
            sqlite3_bind_int(stmt, 11, settings.twoPageSpread ? 1 : 0);
            sqlite3_bind_int(stmt, 12, settings.showFooter ? 1 : 0);
            sqlite3_bind_double(stmt, 13, now);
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

@end

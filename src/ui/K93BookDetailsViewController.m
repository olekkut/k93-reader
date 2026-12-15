#import "K93BookDetailsViewController.h"
#import "K93BookCoverGenerator.h"
#import "K93LibraryManager.h"
#import "K93Database.h"
#import "K93TextEncoding.h"
#import "K93ModalDismissHelper.h"

static NSString *k93_detailsFormatBytes(int64_t bytes) {
    NSNumberFormatter *nf = [[NSNumberFormatter alloc] init];
    nf.numberStyle = NSNumberFormatterDecimalStyle;
    NSString *exact = [nf stringFromNumber:@(bytes)] ?: [NSString stringWithFormat:@"%lld", bytes];
    if (bytes < 1024) {
        return [NSString stringWithFormat:@"%@ B", exact];
    } else if (bytes < 1024 * 1024) {
        return [NSString stringWithFormat:@"%.1f KB (%@ B)", (double)bytes / 1024.0, exact];
    }
    return [NSString stringWithFormat:@"%.2f MB (%@ B)", (double)bytes / (1024.0 * 1024.0), exact];
}

static NSString *k93_detailsEncodingName(NSStringEncoding enc) {
    if (enc == NSUTF8StringEncoding) return @"UTF-8";
    if (enc == NSUTF16LittleEndianStringEncoding) return @"UTF-16 LE";
    if (enc == NSUTF16BigEndianStringEncoding) return @"UTF-16 BE";
    if (enc == NSUTF16StringEncoding) return @"UTF-16";
    if (enc == NSWindowsCP1251StringEncoding) return @"Windows-1251 (Cyrillic)";
    if (enc == NSWindowsCP1252StringEncoding) return @"Windows-1252 (Western)";
    if (enc == NSWindowsCP1250StringEncoding) return @"Windows-1250 (Central EU)";
    if (enc == NSISOLatin1StringEncoding) return @"ISO-8859-1";
    if (enc == NSISOLatin2StringEncoding) return @"ISO-8859-2";
    CFStringEncoding cfEnc = CFStringConvertNSStringEncodingToEncoding(enc);
    if (cfEnc == kCFStringEncodingKOI8_R) return @"KOI8-R (Cyrillic)";
    NSString *iana = (__bridge NSString *)CFStringConvertEncodingToIANACharSetName(cfEnc);
    return iana.length > 0 ? iana.uppercaseString : @"UTF-8";
}

static NSString *k93_detectBookEncodingDescription(K93Book *book) {
    if (!book || book.filePath.length == 0) return @"Unknown";
    NSString *lower = book.filePath.lowercaseString;
    switch (book.format) {
        case K93BookFormatPDF:  return @"PDF Binary";
        case K93BookFormatDjVu: return @"DjVu IFF/JB2/IW44";
        case K93BookFormatCBZ:  return @"ZIP Image Archive";
        case K93BookFormatEPUB: return @"ZIP / XHTML (UTF-8)";
        case K93BookFormatDOCX: return @"OOXML / ZIP (UTF-8)";
        case K93BookFormatMOBI: return @"PalmDOC / MOBI";
        case K93BookFormatM4B:  return @"AAC / MP4 Audio (M4B)";
        case K93BookFormatMP3:  return @"MPEG Audio (MP3)";
        default: break;
    }
    if (book.format == K93BookFormatFB2 && [lower hasSuffix:@".fb2.zip"]) {
        return @"FB2 ZIP Archive (XML)";
    }

    /* Fast non-blocking 8 KB header sniff for text/markup/RTF/FB2 files */
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:book.filePath];
    if (!fh) return @"UTF-8";
    NSData *head = [fh readDataOfLength:8192];
    [fh closeFile];
    if (head.length == 0) return @"UTF-8";

    if (book.format == K93BookFormatRTF) {
        NSString *ascii = [[NSString alloc] initWithData:head encoding:NSISOLatin1StringEncoding];
        if (ascii.length > 0) {
            NSRange r = [ascii rangeOfString:@"\\ansicpg"];
            if (r.location != NSNotFound) {
                NSInteger cpg = [[ascii substringFromIndex:NSMaxRange(r)] integerValue];
                if (cpg > 0) {
                    return [NSString stringWithFormat:@"RTF (Windows-%ld)", (long)cpg];
                }
            }
        }
        return @"RTF (ANSI / Unicode)";
    }

    NSStringEncoding enc = [K93TextEncoding detectEncodingForData:head];
    return k93_detailsEncodingName(enc);
}

static NSString *k93_detailsFormatDisplayName(K93Book *book) {
    if (book.format == K93BookFormatFB2 && [book.filePath.lowercaseString hasSuffix:@".fb2.zip"]) {
        return @"FB2 (ZIP Compressed)";
    }
    if (book.format == K93BookFormatMOBI) {
        NSString *ext = book.filePath.pathExtension.uppercaseString;
        if (ext.length > 0 && ![ext isEqualToString:@"MOBI"]) {
            return [NSString stringWithFormat:@"MOBI (%@)", ext];
        }
    }
    if (book.format == K93BookFormatM4B) {
        return @"Audiobook (M4B)";
    }
    if (book.format == K93BookFormatMP3) {
        return @"Audiobook (MP3)";
    }
    return K93BookFormatBadgeTitle(book.format);
}

static NSString *k93_detailsDateString(double ts) {
    if (ts <= 1.0) return @"Never";
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateStyle = NSDateFormatterMediumStyle;
        fmt.timeStyle = NSDateFormatterShortStyle;
    });
    return [fmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:ts]];
}

@interface K93BookDetailsViewController ()
@property (nonatomic, strong, readwrite) K93Book *book;
@property (nonatomic, strong, nullable) UIImage *coverImage;
@property (nonatomic, strong) K93Theme *theme;
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, NSString *> *> *metadataRows;
@property (nonatomic, copy) NSString *detectedEncoding;
@end

@implementation K93BookDetailsViewController

- (instancetype)initWithBook:(K93Book *)book
                  coverImage:(nullable UIImage *)coverImage
                       theme:(K93Theme *)theme {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _book = [book copy];
        _coverImage = coverImage;
        _theme = theme ?: [K93Theme themeForMode:K93ThemeModeDay];
        _detectedEncoding = k93_detectBookEncodingDescription(_book);
        self.title = @"Book Details";
    }
    return self;
}

static BOOL k93_bookIsAudio(K93Book *book) {
    if (!book) return NO;
    if (K93BookFormatIsAudiobook(book.format)) return YES;
    NSString *ext = book.filePath.pathExtension.lowercaseString ?: @"";
    return ([ext isEqualToString:@"m4b"] ||
            [ext isEqualToString:@"m4a"] ||
            [ext isEqualToString:@"mp3"]);
}

- (void)viewDidLoad {
    [super viewDidLoad];

    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(dismissSelf)];

    [self applyThemeStyling];
    [self rebuildDataAndHeader];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
}

- (void)applyThemeStyling {
    UIColor *bg = self.theme.libraryBackgroundColor;
    self.view.backgroundColor = bg;
    self.tableView.backgroundColor = bg;
    self.tableView.separatorColor = self.theme.borderColor;

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = self.theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = self.theme.libraryCardColor;
        bar.tintColor = self.theme.accentColor;
        bar.titleTextAttributes = @{ NSForegroundColorAttributeName: self.theme.textColor };
    }
}

- (void)refreshWithBook:(K93Book *)updatedBook {
    if (!updatedBook) return;
    self.book = [updatedBook copy];
    self.detectedEncoding = k93_detectBookEncodingDescription(self.book);
    [self rebuildDataAndHeader];
    [self.tableView reloadData];
}

- (void)rebuildDataAndHeader {
    K93Book *b = self.book;
    BOOL isAudio = k93_bookIsAudio(b);

    NSString *pagesValue = nil;
    if (isAudio) {
        if (b.durationSeconds > 1.0 && b.lastPositionSeconds > 0.5) {
            pagesValue = [NSString stringWithFormat:@"%@ / %@ (%.0f%%)",
                          K93FormatDurationSeconds(b.lastPositionSeconds),
                          K93FormatDurationSeconds(b.durationSeconds),
                          b.progress * 100.0];
        } else if (b.durationSeconds > 1.0) {
            pagesValue = [NSString stringWithFormat:@"Not started (%@)",
                          K93FormatDurationSeconds(b.durationSeconds)];
        } else if (b.progress > 0.0) {
            pagesValue = [NSString stringWithFormat:@"%.0f%% listened", b.progress * 100.0];
        } else {
            pagesValue = @"Not started";
        }
    } else if (b.totalPages > 0) {
        NSInteger dispPage = MIN(b.totalPages, MAX(1, b.currentPage + 1));
        pagesValue = [NSString stringWithFormat:@"Page %ld of %ld (%.0f%%)",
                      (long)dispPage, (long)b.totalPages, b.progress * 100.0];
    } else if (b.progress > 0.0) {
        pagesValue = [NSString stringWithFormat:@"%.0f%% (Chapter %ld)",
                      b.progress * 100.0, (long)(b.currentChapter + 1)];
    } else {
        pagesValue = @"Not started";
    }

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *rows = [NSMutableArray array];
    [rows addObject:@{ @"k": @"Format", @"v": k93_detailsFormatDisplayName(b) }];
    [rows addObject:@{ @"k": @"File Size", @"v": k93_detailsFormatBytes(b.fileSize) }];
    if (isAudio && b.durationSeconds > 1.0) {
        [rows addObject:@{ @"k": @"Duration", @"v": K93FormatDurationSeconds(b.durationSeconds) }];
    }
    [rows addObject:@{ @"k": (isAudio ? @"Listening Progress" : @"Reading Progress"), @"v": pagesValue }];
    [rows addObject:@{ @"k": (isAudio ? @"Audio Format" : @"Encoding"), @"v": self.detectedEncoding ?: @"UTF-8" }];
    if (b.language.length > 0) {
        [rows addObject:@{ @"k": @"Language", @"v": b.language }];
    }
    if (!isAudio && b.bookId > 0) {
        K93Database *db = [K93Database sharedDatabase];
        int64_t pairedId = [db pairedAudioBookIdForBookId:b.bookId];
        NSString *pairedName = @"None";
        if (pairedId > 0) {
            K93Book *audioBook = [db bookForId:pairedId];
            if (audioBook != nil && k93_bookIsAudio(audioBook)) {
                pairedName = (audioBook.title.length > 0) ? audioBook.title : audioBook.fileName;
            }
        }
        [rows addObject:@{ @"k": @"Paired Audiobook", @"v": pairedName, @"pairAudio": @"1" }];
    } else if (isAudio && b.bookId > 0) {
        K93Database *db = [K93Database sharedDatabase];
        K93Book *pairedBook = [db bookPairedWithAudioBookId:b.bookId];
        NSString *pairedName = @"None";
        if (pairedBook != nil && !k93_bookIsAudio(pairedBook)) {
            pairedName = (pairedBook.title.length > 0) ? pairedBook.title : pairedBook.fileName;
        }
        [rows addObject:@{ @"k": @"Paired Book", @"v": pairedName, @"pairBook": @"1" }];
    }
    [rows addObject:@{ @"k": @"Partial MD5", @"v": (b.partialMD5.length > 0 ? b.partialMD5 : @"-"), @"copy": @"1" }];
    [rows addObject:@{ @"k": @"Last Opened", @"v": k93_detailsDateString(b.lastOpened) }];
    [rows addObject:@{ @"k": @"Added", @"v": k93_detailsDateString(b.addedAt) }];
    [rows addObject:@{ @"k": @"File Path", @"v": (b.filePath ?: @""), @"copy": @"1" }];
    self.metadataRows = rows;

    /* Build crisp 2:3 cover header view */
    CGFloat headerH = 148.0;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 500.0, headerH)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    header.backgroundColor = [UIColor clearColor];

    UIView *coverWrap = [[UIView alloc] initWithFrame:CGRectMake(20.0, 20.0, 72.0, 108.0)];
    coverWrap.opaque = YES;
    coverWrap.backgroundColor = self.theme.libraryCardColor;
    [header addSubview:coverWrap];

    UIImageView *coverImgView = [[UIImageView alloc] initWithFrame:coverWrap.bounds];
    coverImgView.contentMode = UIViewContentModeScaleAspectFill;
    coverImgView.clipsToBounds = YES;
    coverImgView.opaque = YES;
    coverImgView.layer.borderWidth = 1.0 / [UIScreen mainScreen].scale;
    coverImgView.layer.borderColor = self.theme.borderColor.CGColor;
    UIImage *displayImg = self.coverImage ?: [[K93BookCoverGenerator sharedGenerator] coverImageForBook:b size:CGSizeMake(144.0, 216.0)];
    coverImgView.image = displayImg;
    [coverWrap addSubview:coverImgView];

    if (!self.coverImage) {
        __weak UIImageView *weakImgView = coverImgView;
        __weak typeof(self) weakSelf = self;
        [[K93LibraryManager sharedManager] coverImageForBook:b
                                                  targetSize:CGSizeMake(144.0, 216.0)
                                                  completion:^(UIImage * _Nullable embedded) {
            if (!embedded) return;
            dispatch_block_t apply = ^{
                weakSelf.coverImage = embedded;
                weakImgView.image = embedded;
            };
            if ([NSThread isMainThread]) apply();
            else dispatch_async(dispatch_get_main_queue(), apply);
        }];
    }

    CGFloat textX = 108.0;
    CGFloat textW = 500.0 - textX - 20.0;

    UILabel *titleLbl = [[UILabel alloc] initWithFrame:CGRectMake(textX, 22.0, textW, 48.0)];
    titleLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    titleLbl.font = [UIFont fontWithName:@"Georgia-Bold" size:18.0] ?: [UIFont boldSystemFontOfSize:18.0];
    titleLbl.textColor = self.theme.textColor;
    titleLbl.numberOfLines = 2;
    titleLbl.text = b.title.length > 0 ? b.title : b.fileName;
    [header addSubview:titleLbl];

    UILabel *authorLbl = [[UILabel alloc] initWithFrame:CGRectMake(textX, 72.0, textW, 20.0)];
    authorLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    authorLbl.font = [UIFont systemFontOfSize:14.0];
    authorLbl.textColor = self.theme.secondaryTextColor;
    authorLbl.text = b.author.length > 0 ? b.author : @"Unknown Author";
    [header addSubview:authorLbl];

    UILabel *badge = [[UILabel alloc] initWithFrame:CGRectMake(textX, 100.0, 50.0, 20.0)];
    badge.font = [UIFont boldSystemFontOfSize:10.5];
    badge.textColor = [UIColor whiteColor];
    badge.textAlignment = NSTextAlignmentCenter;
    badge.backgroundColor = [K93BookCoverGenerator badgeColorForFormat:b.format];
    badge.layer.cornerRadius = 4.0;
    badge.clipsToBounds = YES;
    badge.text = K93BookFormatBadgeTitle(b.format);
    [header addSubview:badge];

    UILabel *progLbl = [[UILabel alloc] initWithFrame:CGRectMake(textX + 60.0, 100.0, textW - 60.0, 20.0)];
    progLbl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    progLbl.font = [UIFont systemFontOfSize:12.5];
    progLbl.textColor = self.theme.secondaryTextColor;
    progLbl.text = [NSString stringWithFormat:@"%.0f%% complete", b.progress * 100.0];
    [header addSubview:progLbl];

    UIView *track = [[UIView alloc] initWithFrame:CGRectMake(textX, 126.0, MIN(240.0, textW), 4.0)];
    track.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    track.backgroundColor = self.theme.progressTrackColor;
    track.layer.cornerRadius = 2.0;
    track.clipsToBounds = YES;
    [header addSubview:track];

    CGFloat pct = (CGFloat)MAX(0.0, MIN(1.0, b.progress));
    UIView *fill = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, CGRectGetWidth(track.bounds) * pct, 4.0)];
    fill.backgroundColor = self.theme.accentColor;
    fill.layer.cornerRadius = 2.0;
    [track addSubview:fill];

    self.tableView.tableHeaderView = header;
}

- (void)dismissSelf {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - UITableViewDataSource

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return self.delegate ? 2 : 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return (NSInteger)self.metadataRows.count;
    return 4;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    return (section == 0) ? @"Metadata" : @"Actions";
}

- (void)tableView:(UITableView *)tableView willDisplayHeaderView:(UIView *)view forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if ([view isKindOfClass:[UITableViewHeaderFooterView class]]) {
        ((UITableViewHeaderFooterView *)view).textLabel.textColor = self.theme.secondaryTextColor;
    }
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (indexPath.section == 0) {
        NSDictionary *row = self.metadataRows[(NSUInteger)indexPath.row];
        if ([row[@"k"] isEqualToString:@"File Path"] || [row[@"k"] isEqualToString:@"Partial MD5"]) {
            return 58.0;
        }
    }
    return 44.0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        NSDictionary *row = self.metadataRows[(NSUInteger)indexPath.row];
        BOOL multiLine = ([row[@"k"] isEqualToString:@"File Path"] || [row[@"k"] isEqualToString:@"Partial MD5"]);
        NSString *reuse = multiLine ? @"MetaSubtitle" : @"MetaValue1";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuse];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:(multiLine ? UITableViewCellStyleSubtitle : UITableViewCellStyleValue1)
                                          reuseIdentifier:reuse];
        }
        cell.backgroundColor = self.theme.libraryCardColor;
        cell.textLabel.text = row[@"k"];
        cell.textLabel.font = [UIFont systemFontOfSize:14.0];
        cell.textLabel.textColor = self.theme.textColor;

        cell.detailTextLabel.text = row[@"v"];
        cell.detailTextLabel.font = multiLine
            ? ([UIFont fontWithName:@"Menlo-Regular" size:11.5] ?: [UIFont systemFontOfSize:11.5])
            : [UIFont systemFontOfSize:14.0];
        BOOL isPairRow = (row[@"pairAudio"] != nil || row[@"pairBook"] != nil);
        cell.detailTextLabel.textColor = isPairRow ? self.theme.accentColor : self.theme.secondaryTextColor;
        cell.detailTextLabel.numberOfLines = multiLine ? 2 : 1;
        cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        cell.accessoryType = isPairRow ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
        cell.selectionStyle = (row[@"copy"] != nil || isPairRow)
            ? UITableViewCellSelectionStyleDefault
            : UITableViewCellSelectionStyleNone;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ActionCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ActionCell"];
    }
    cell.backgroundColor = self.theme.libraryCardColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15.5];
    BOOL isAudio = K93BookFormatIsAudiobook(self.book.format);
    switch (indexPath.row) {
        case 0:
            cell.textLabel.text = isAudio ? @"Listen to Audiobook" : @"Open Book";
            cell.textLabel.textColor = self.theme.accentColor;
            break;
        case 1:
            cell.textLabel.text = @"Rename Display Title...";
            cell.textLabel.textColor = self.theme.textColor;
            break;
        case 2:
            cell.textLabel.text = isAudio ? @"Reset Listening Progress" : @"Reset Reading Progress";
            cell.textLabel.textColor = self.theme.textColor;
            break;
        default:
            cell.textLabel.text = isAudio ? @"Delete Audiobook" : @"Delete Book";
            cell.textLabel.textColor = [UIColor colorWithRed:0.84 green:0.22 blue:0.20 alpha:1.0];
            break;
    }
    return cell;
}

- (void)presentPairedAudiobookPickerFromIndexPath:(NSIndexPath *)indexPath {
    if (self.book.bookId <= 0) return;
    K93Database *db = [K93Database sharedDatabase];
    int64_t currentPairedId = [db pairedAudioBookIdForBookId:self.book.bookId];
    NSArray<K93Book *> *allBooks = [db allBooksSortedBy:K93SortOrderTitle searchQuery:@""] ?: @[];

    NSMutableArray<K93Book *> *audiobooks = [NSMutableArray array];
    for (K93Book *cand in allBooks) {
        if (cand.bookId == self.book.bookId) continue;
        NSString *ext = cand.filePath.pathExtension.lowercaseString ?: @"";
        if (K93BookFormatIsAudiobook(cand.format) ||
            [ext isEqualToString:@"m4b"] ||
            [ext isEqualToString:@"m4a"] ||
            [ext isEqualToString:@"mp3"]) {
            [audiobooks addObject:cand];
        }
    }

    NSString *msg = (audiobooks.count > 0)
        ? @"Select an audiobook (.m4b, .m4a, .mp3) to link to this book."
        : @"No audiobooks (.m4b, .m4a, .mp3) found in your Library.";

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Paired Audiobook"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;

    NSString *noneTitle = (currentPairedId <= 0) ? @"[Current] None" : @"None (Unpair)";
    UIAlertActionStyle noneStyle = (currentPairedId > 0) ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault;
    [sheet addAction:[UIAlertAction actionWithTitle:noneTitle
                                              style:noneStyle
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [[K93Database sharedDatabase] setPairedAudioBookId:0 forBookId:s.book.bookId];
        [s rebuildDataAndHeader];
        [s.tableView reloadData];
    }]];

    for (K93Book *ab in audiobooks) {
        NSString *baseTitle = (ab.title.length > 0) ? ab.title : ab.fileName;
        NSString *extLabel = (ab.filePath.pathExtension.length > 0)
            ? ab.filePath.pathExtension.uppercaseString
            : K93BookFormatBadgeTitle(ab.format);
        NSString *label = nil;
        if (ab.durationSeconds > 1.0) {
            label = [NSString stringWithFormat:@"%@%@ (%@, %@)",
                     (ab.bookId == currentPairedId ? @"[Current] " : @""),
                     baseTitle,
                     extLabel,
                     K93FormatDurationSeconds(ab.durationSeconds)];
        } else {
            label = [NSString stringWithFormat:@"%@%@ (%@)",
                     (ab.bookId == currentPairedId ? @"[Current] " : @""),
                     baseTitle,
                     extLabel];
        }
        int64_t chosenId = ab.bookId;
        [sheet addAction:[UIAlertAction actionWithTitle:label
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [[K93Database sharedDatabase] setPairedAudioBookId:chosenId forBookId:s.book.bookId];
            [s rebuildDataAndHeader];
            [s.tableView reloadData];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (pop) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
        pop.sourceView = cell ?: self.tableView;
        pop.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.tableView.bounds), 180.0, 1.0, 1.0);
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentPairedBookPickerFromIndexPath:(NSIndexPath *)indexPath {
    if (self.book.bookId <= 0) return;
    K93Database *db = [K93Database sharedDatabase];
    K93Book *currentPaired = [db bookPairedWithAudioBookId:self.book.bookId];
    int64_t currentPairedId = currentPaired ? currentPaired.bookId : 0;
    NSArray<K93Book *> *allBooks = [db allBooksSortedBy:K93SortOrderTitle searchQuery:@""] ?: @[];

    NSMutableArray<K93Book *> *ebooks = [NSMutableArray array];
    for (K93Book *cand in allBooks) {
        if (cand.bookId == self.book.bookId) continue;
        if (!k93_bookIsAudio(cand)) {
            [ebooks addObject:cand];
        }
    }

    NSString *msg = (ebooks.count > 0)
        ? @"Select a book from your Library to pair with this audiobook."
        : @"No non-audio books found in your Library.";

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Paired Book"
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;

    NSString *noneTitle = (currentPairedId <= 0) ? @"[Current] None" : @"None (Unpair)";
    UIAlertActionStyle noneStyle = (currentPairedId > 0) ? UIAlertActionStyleDestructive : UIAlertActionStyleDefault;
    [sheet addAction:[UIAlertAction actionWithTitle:noneTitle
                                              style:noneStyle
                                            handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [[K93Database sharedDatabase] setPairedAudioBookId:s.book.bookId forBookId:0];
        [s rebuildDataAndHeader];
        [s.tableView reloadData];
    }]];

    for (K93Book *eb in ebooks) {
        NSString *baseTitle = (eb.title.length > 0) ? eb.title : eb.fileName;
        NSString *fmtLabel = K93BookFormatBadgeTitle(eb.format);
        NSString *label = [NSString stringWithFormat:@"%@%@ (%@)",
                           (eb.bookId == currentPairedId ? @"[Current] " : @""),
                           baseTitle,
                           fmtLabel];
        int64_t chosenBookId = eb.bookId;
        [sheet addAction:[UIAlertAction actionWithTitle:label
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            [[K93Database sharedDatabase] setPairedAudioBookId:s.book.bookId forBookId:chosenBookId];
            [s rebuildDataAndHeader];
            [s.tableView reloadData];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];

    UIPopoverPresentationController *pop = sheet.popoverPresentationController;
    if (pop) {
        UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
        pop.sourceView = cell ?: self.tableView;
        pop.sourceRect = cell ? cell.bounds : CGRectMake(CGRectGetMidX(self.tableView.bounds), 180.0, 1.0, 1.0);
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        NSDictionary *row = self.metadataRows[(NSUInteger)indexPath.row];
        if (row[@"pairAudio"] != nil) {
            [self presentPairedAudiobookPickerFromIndexPath:indexPath];
            return;
        }
        if (row[@"pairBook"] != nil) {
            [self presentPairedBookPickerFromIndexPath:indexPath];
            return;
        }
        if (row[@"copy"] != nil && [row[@"v"] length] > 0 && ![row[@"v"] isEqualToString:@"-"]) {
            [UIPasteboard generalPasteboard].string = row[@"v"];
            NSString *orig = self.title;
            self.title = [NSString stringWithFormat:@"Copied %@", row[@"k"]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                self.title = orig;
            });
        }
        return;
    }

    __weak typeof(self) weakSelf = self;
    K93Book *book = self.book;
    id<K93BookDetailsViewControllerDelegate> del = self.delegate;
    if (indexPath.row == 0) {
        [self dismissViewControllerAnimated:YES completion:^{
            if ([del respondsToSelector:@selector(bookDetails:didRequestOpenBook:)]) {
                [del bookDetails:weakSelf didRequestOpenBook:book];
            }
        }];
    } else if (indexPath.row == 1) {
        if ([del respondsToSelector:@selector(bookDetails:didRequestRenameBook:)]) {
            [del bookDetails:self didRequestRenameBook:book];
        }
    } else if (indexPath.row == 2) {
        if ([del respondsToSelector:@selector(bookDetails:didRequestResetProgressForBook:)]) {
            [del bookDetails:self didRequestResetProgressForBook:book];
        }
    } else if (indexPath.row == 3) {
        if ([del respondsToSelector:@selector(bookDetails:didRequestDeleteBook:)]) {
            [del bookDetails:self didRequestDeleteBook:book];
        }
    }
}

@end

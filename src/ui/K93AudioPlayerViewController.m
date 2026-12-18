#import "K93AudioPlayerViewController.h"
#import "K93AudiobookDocument.h"
#import "K93Database.h"
#import "K93LibraryManager.h"
#import "K93BookCoverGenerator.h"
#import "K93TOCBookmarksViewController.h"
#import "K93TextReaderViewController.h"
#import "K93PDFReaderViewController.h"
#import "K93DjVuReaderViewController.h"
#import "K93CBZReaderViewController.h"
#import "K93MemoryCoordinator.h"
#import "K93ModalDismissHelper.h"
#import "K93OverlayViewController.h"
#import "K93Theme.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#import <MediaPlayer/MediaPlayer.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

NSString *const K93AudiobookSessionStateDidChangeNotification = @"K93AudiobookSessionStateDidChangeNotification";
NSString *const K93AudiobookSessionTimeDidChangeNotification  = @"K93AudiobookSessionTimeDidChangeNotification";

static const double kK93SleepFadeDurationSec = 15.0;
static const double kK93SleepFadeIntervalSec = 0.1;
static NSString *const kK93AudioCustomSleepMinsKey = @"K93AudioLastCustomSleepMinutes";

static __weak K93AudioPlayerViewController *gActiveAudioPlayer = nil;

static UIImage *K93DownsampleAudioArtwork(NSData *data, CGFloat maxPixelSize) {
    if (data.length == 0) return nil;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (src == NULL) return nil;
    NSDictionary *opts = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize: @((NSInteger)ceil(maxPixelSize))
    };
    CGImageRef cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (cgImg == NULL) return nil;
    UIImage *img = [UIImage imageWithCGImage:cgImg];
    CGImageRelease(cgImg);
    return img;
}

#pragma mark - K93AudiobookSession

@interface K93AudiobookSession ()

@property (nonatomic, strong, readwrite, nullable) K93Book *book;
@property (nonatomic, strong, readwrite, nullable) K93AudiobookDocument *document;
@property (nonatomic, strong, readwrite, nullable) AVPlayer *player;
@property (nonatomic, strong, readwrite, nullable) AVPlayerItem *playerItem;
@property (nonatomic, strong, readwrite, nullable) UIImage *coverImage;

@property (nonatomic, assign, readwrite) BOOL isPlaying;
@property (nonatomic, assign, readwrite) float playbackRate;
@property (nonatomic, assign, readwrite) double currentSeconds;
@property (nonatomic, assign, readwrite) double durationSeconds;
@property (nonatomic, assign, readwrite) NSInteger currentChapterIndex;
@property (nonatomic, assign, readwrite) K93AudioSleepTimerMode sleepTimerMode;
@property (nonatomic, assign, readwrite) double sleepTargetEndSeconds;
@property (nonatomic, strong, readwrite, nullable) NSDate *sleepFireDate;
@property (nonatomic, assign, readwrite) BOOL isSleepFading;
@property (nonatomic, assign, readwrite) NSTimeInterval lastPauseTimestamp;
@property (nonatomic, copy, readwrite, nullable) NSString *lastErrorMessage;

@property (nonatomic, strong, nullable) id timeObserver;
@property (nonatomic, assign) NSTimeInterval lastPersistTimestamp;
@property (nonatomic, assign) BOOL wasPlayingBeforeInterruption;
@property (nonatomic, assign) NSInteger sleepTargetChapterIndex;
@property (nonatomic, strong, nullable) dispatch_source_t sleepFadeTimer;
@property (nonatomic, assign) NSInteger sleepFadeStep;
@property (nonatomic, assign) NSInteger sleepFadeTotalSteps;

@property (nonatomic, strong, nullable) MPMediaItemArtwork *nowPlayingArtwork;
@property (nonatomic, strong) NSMutableArray *remoteCommandTargets;
@property (nonatomic, assign) BOOL remoteCommandsRegistered;

@end

@implementation K93AudiobookSession

@synthesize customSleepMinutes = _customSleepMinutes;

+ (instancetype)sharedSession {
    static K93AudiobookSession *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[K93AudiobookSession alloc] init];
    });
    return shared;
}

+ (void)configurePlaybackAudioSession {
    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    [session setCategory:AVAudioSessionCategoryPlayback error:&err];
}

+ (double)smartPauseRewindSecondsForPauseDuration:(NSTimeInterval)pauseDuration {
    if (pauseDuration > 600.0) {
        return 10.0;
    }
    if (pauseDuration >= 30.0) {
        return 3.0;
    }
    return 0.0;
}

+ (float)quadraticFadeVolumeForProgress:(double)progress {
    double t = progress;
    if (isnan(t) || isinf(t) || t <= 0.0) return 1.0f;
    if (t >= 1.0) return 0.0f;
    double rem = 1.0 - t;
    return (float)(rem * rem);
}

+ (double)chapterEndSecondsForChapters:(nullable NSArray *)chapters
                                atTime:(double)currentSeconds
                         trackDuration:(double)trackDuration {
    double safeTime = (isnan(currentSeconds) || isinf(currentSeconds) || currentSeconds < 0.0) ? 0.0 : currentSeconds;
    double safeTrackDur = (isnan(trackDuration) || isinf(trackDuration) || trackDuration < 0.0) ? 0.0 : trackDuration;

    if (chapters.count > 0) {
        NSInteger matchIdx = 0;
        for (NSUInteger i = 0; i < chapters.count; i++) {
            K93AudioChapter *ch = chapters[i];
            if (![ch isKindOfClass:[K93AudioChapter class]]) continue;
            if (safeTime + 0.05 >= ch.startSeconds) {
                matchIdx = (NSInteger)i;
            } else {
                break;
            }
        }
        K93AudioChapter *cur = chapters[(NSUInteger)matchIdx];
        if ([cur isKindOfClass:[K93AudioChapter class]]) {
            if (cur.durationSeconds > 0.05) {
                double endSec = cur.startSeconds + cur.durationSeconds;
                if (safeTrackDur > 0.0 && endSec > safeTrackDur) {
                    endSec = safeTrackDur;
                }
                return endSec;
            }
            if ((NSUInteger)(matchIdx + 1) < chapters.count) {
                K93AudioChapter *next = chapters[(NSUInteger)(matchIdx + 1)];
                if ([next isKindOfClass:[K93AudioChapter class]] && next.startSeconds > cur.startSeconds) {
                    return next.startSeconds;
                }
            }
            if (safeTrackDur > cur.startSeconds) {
                return safeTrackDur;
            }
        }
    }
    return safeTrackDur;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _playbackRate = 1.0f;
        _currentChapterIndex = -1;
        _sleepTargetChapterIndex = -1;
        _remoteCommandTargets = [NSMutableArray array];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self
               selector:@selector(handleAudioSessionInterruption:)
                   name:AVAudioSessionInterruptionNotification
                 object:[AVAudioSession sharedInstance]];
        [nc addObserver:self
               selector:@selector(handleAudioRouteChange:)
                   name:AVAudioSessionRouteChangeNotification
                 object:[AVAudioSession sharedInstance]];
        [nc addObserver:self
               selector:@selector(handleAppWillBackgroundOrTerminate:)
                   name:UIApplicationDidEnterBackgroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleAppWillBackgroundOrTerminate:)
                   name:UIApplicationWillTerminateNotification
                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self closeSession];
}

- (BOOL)hasActiveBook {
    return (self.book != nil && self.player != nil);
}

- (void)postStateChanged {
    dispatch_block_t block = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93AudiobookSessionStateDidChangeNotification
                                                            object:self];
    };
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

- (void)postTimeChanged {
    dispatch_block_t block = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93AudiobookSessionTimeDidChangeNotification
                                                            object:self];
    };
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

- (BOOL)loadBook:(K93Book *)book {
    if (!book || book.filePath.length == 0) {
        self.lastErrorMessage = @"Invalid audiobook path.";
        return NO;
    }

    /* If the same audiobook is already loaded and active, preserve live playback seamlessly */
    if (self.book != nil &&
        self.player != nil &&
        [self.book.filePath isEqualToString:book.filePath]) {
        if (book.title.length > 0) {
            self.book.title = book.title;
        }
        if (book.author.length > 0) {
            self.book.author = book.author;
        }
        self.lastErrorMessage = nil;
        [self postStateChanged];
        return YES;
    }

    /* Tear down any prior audiobook cleanly before loading the new one */
    if (self.player != nil) {
        [self persistCurrentProgress];
        [self teardownPlayerDetachingAudioSession:NO];
    }

    self.lastErrorMessage = nil;
    self.book = [book copy];
    self.currentChapterIndex = -1;
    self.sleepTimerMode = K93AudioSleepTimerOff;
    _customSleepMinutes = 0;
    self.sleepTargetEndSeconds = 0.0;
    self.sleepFireDate = nil;
    self.sleepTargetChapterIndex = -1;
    self.lastPauseTimestamp = 0.0;
    [self cancelSleepFadeOut];

    K93AudiobookDocument *doc = [[K93AudiobookDocument alloc] initWithFilePath:book.filePath loadArtwork:YES];
    if (!doc) {
        self.lastErrorMessage = @"Unable to open audiobook file.";
        self.document = nil;
        [self postStateChanged];
        return NO;
    }

    self.document = doc;
    self.durationSeconds = (doc.durationSeconds > 0.0) ? doc.durationSeconds : self.book.durationSeconds;

    if (doc.title.length > 0 && self.book.title.length == 0) {
        self.book.title = doc.title;
    }
    if (doc.author.length > 0 && self.book.author.length == 0) {
        self.book.author = doc.author;
    }

    /* Artwork: embedded downsampled artwork -> cached library cover -> typographic fallback */
    UIImage *art = nil;
    if (doc.artworkData.length > 0) {
        art = K93DownsampleAudioArtwork(doc.artworkData, 512.0);
    }
    if (!art) {
        art = [[K93LibraryManager sharedManager] coverImageForBook:self.book targetSize:CGSizeMake(320.0, 320.0)];
    }
    if (!art) {
        art = [[K93BookCoverGenerator sharedGenerator] coverImageForBook:self.book size:CGSizeMake(320.0, 320.0)];
    }
    self.coverImage = art;
    self.nowPlayingArtwork = art ? [[MPMediaItemArtwork alloc] initWithImage:art] : nil;

    /* Restore saved position & per-book playback_rate from SQLite v4 */
    double savedPos = self.book.lastPositionSeconds;
    double savedDur = self.book.durationSeconds;
    double savedRate = (self.book.playbackRate >= 0.5 && self.book.playbackRate <= 3.0)
        ? self.book.playbackRate
        : 1.0;

    if (self.book.bookId > 0) {
        K93Database *db = [K93Database sharedDatabase];
        double dbPos = 0.0;
        double dbDur = 0.0;
        if ([db readAudiobookPosition:&dbPos duration:&dbDur forBookId:self.book.bookId]) {
            if (dbPos > 0.0) savedPos = dbPos;
            if (self.durationSeconds <= 0.0 && dbDur > 0.0) self.durationSeconds = dbDur;
        }
        double dbRate = [db audiobookPlaybackRateForBookId:self.book.bookId];
        if (dbRate >= 0.5 && dbRate <= 3.0) {
            savedRate = dbRate;
        }
        if (self.durationSeconds > 0.0 && fabs(savedDur - self.durationSeconds) > 1.0) {
            [db updateAudiobookDuration:self.durationSeconds forBookId:self.book.bookId];
        }
    }

    if (self.durationSeconds > 0.0 && savedPos >= self.durationSeconds - 2.0) {
        savedPos = 0.0;
    }
    self.currentSeconds = fmax(0.0, savedPos);
    self.playbackRate = (float)fmax(0.75, fmin(2.0, savedRate));
    self.book.playbackRate = (double)self.playbackRate;
    self.currentChapterIndex = [doc chapterIndexAtTime:self.currentSeconds];

    /* Configure AVPlayer + AVPlayerItem with TimeDomain pitch algorithm */
    self.playerItem = [AVPlayerItem playerItemWithAsset:doc.asset];
    self.playerItem.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmTimeDomain;
    self.player = [AVPlayer playerWithPlayerItem:self.playerItem];
    self.player.volume = 1.0f;

    if (self.currentSeconds > 0.5) {
        CMTime target = CMTimeMakeWithSeconds(self.currentSeconds, 600);
        [self.player seekToTime:target toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    }

    __weak typeof(self) weakSelf = self;
    CMTime interval = CMTimeMakeWithSeconds(0.5, NSEC_PER_SEC);
    self.timeObserver = [self.player addPeriodicTimeObserverForInterval:interval
                                                                  queue:dispatch_get_main_queue()
                                                             usingBlock:^(CMTime time) {
        [weakSelf handlePeriodicTimeUpdate:time];
    }];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handlePlaybackDidReachEnd:)
                                                 name:AVPlayerItemDidPlayToEndTimeNotification
                                               object:self.playerItem];

    [self registerRemoteCommands];
    [self updateNowPlayingInfo];
    [self postStateChanged];
    return YES;
}

- (void)teardownPlayerDetachingAudioSession:(BOOL)deactivateSession {
    [self cancelSleepFadeOut];

    if (self.playerItem != nil) {
        [[NSNotificationCenter defaultCenter] removeObserver:self
                                                        name:AVPlayerItemDidPlayToEndTimeNotification
                                                      object:self.playerItem];
    }
    if (self.timeObserver != nil && self.player != nil) {
        [self.player removeTimeObserver:self.timeObserver];
        self.timeObserver = nil;
    }

    if (self.player != nil) {
        [self.player pause];
        self.player.volume = 1.0f;
        /* iOS 8 AVAudioSession hygiene: ALWAYS detach AVPlayerItem before setActive:NO */
        [self.player replaceCurrentItemWithPlayerItem:nil];
    }

    self.isPlaying = NO;
    self.playerItem = nil;
    self.player = nil;

    if (deactivateSession) {
        NSError *deactErr = nil;
        [[AVAudioSession sharedInstance] setActive:NO
                                       withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                             error:&deactErr];
    }
}

- (void)closeSession {
    if (self.book != nil) {
        [self persistCurrentProgress];
    }
    [self teardownPlayerDetachingAudioSession:YES];
    [self unregisterRemoteCommands];
    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = nil;

    self.book = nil;
    self.document = nil;
    self.coverImage = nil;
    self.nowPlayingArtwork = nil;
    self.currentSeconds = 0.0;
    self.durationSeconds = 0.0;
    self.currentChapterIndex = -1;
    self.sleepTimerMode = K93AudioSleepTimerOff;
    _customSleepMinutes = 0;
    self.sleepTargetEndSeconds = 0.0;
    self.sleepFireDate = nil;
    self.sleepTargetChapterIndex = -1;
    self.lastPauseTimestamp = 0.0;
    self.lastErrorMessage = nil;
    [self postStateChanged];
}

#pragma mark - Playback & Smart Pause Rewind

- (void)play {
    if (!self.player) return;

    [self cancelSleepFadeOut];
    self.player.volume = 1.0f;

    /* Smart Pause Rewind: 3s after 30s-10m pause, 10s after >10m pause */
    if (!self.isPlaying && self.lastPauseTimestamp > 0.0) {
        NSTimeInterval pauseDuration = [NSDate timeIntervalSinceReferenceDate] - self.lastPauseTimestamp;
        double rewind = [[self class] smartPauseRewindSecondsForPauseDuration:pauseDuration];
        self.lastPauseTimestamp = 0.0;
        if (rewind > 0.0 && self.currentSeconds > 0.5) {
            double target = fmax(0.0, self.currentSeconds - rewind);
            self.currentSeconds = target;
            CMTime cm = CMTimeMakeWithSeconds(target, 600);
            [self.player seekToTime:cm toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        }
    } else {
        self.lastPauseTimestamp = 0.0;
    }

    AVAudioSession *session = [AVAudioSession sharedInstance];
    NSError *err = nil;
    [session setCategory:AVAudioSessionCategoryPlayback error:&err];
    [session setActive:YES error:&err];

    if (self.playerItem) {
        self.playerItem.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmTimeDomain;
    }

    self.isPlaying = YES;
    self.player.rate = self.playbackRate;
    [self updateNowPlayingInfo];
    [self postStateChanged];
}

- (void)pauseAndSave:(BOOL)shouldSave {
    if (!self.player) return;
    [self cancelSleepFadeOut];
    [self.player pause];
    self.player.volume = 1.0f;

    if (self.isPlaying || self.lastPauseTimestamp <= 0.0) {
        self.lastPauseTimestamp = [NSDate timeIntervalSinceReferenceDate];
    }
    self.isPlaying = NO;
    [self updateNowPlayingInfo];
    if (shouldSave) {
        [self persistCurrentProgress];
    }
    [self postStateChanged];
}

- (void)togglePlayPause {
    if (self.isPlaying) {
        [self pauseAndSave:YES];
    } else {
        [self play];
    }
}

- (void)seekToSeconds:(double)targetSeconds persist:(BOOL)shouldPersist {
    if (!self.player) return;
    if (self.isSleepFading) {
        [self cancelSleepFadeOut];
    }
    double dur = self.durationSeconds;
    if (isnan(targetSeconds) || isinf(targetSeconds) || targetSeconds < 0.0) {
        targetSeconds = 0.0;
    }
    if (dur > 0.0 && targetSeconds > dur) {
        targetSeconds = dur;
    }

    self.currentSeconds = targetSeconds;
    if (self.document) {
        self.currentChapterIndex = [self.document chapterIndexAtTime:targetSeconds];
    }

    CMTime cm = CMTimeMakeWithSeconds(targetSeconds, 600);
    __weak typeof(self) weakSelf = self;
    [self.player seekToTime:cm
            toleranceBefore:kCMTimeZero
             toleranceAfter:kCMTimeZero
          completionHandler:^(BOOL finished) {
        (void)finished;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf updateNowPlayingInfo];
            if (shouldPersist) {
                [weakSelf persistCurrentProgress];
            }
            [weakSelf postTimeChanged];
        });
    }];
    [self postTimeChanged];
}

- (void)skipBackward:(double)seconds {
    [self seekToSeconds:(self.currentSeconds - fabs(seconds)) persist:YES];
}

- (void)skipForward:(double)seconds {
    [self seekToSeconds:(self.currentSeconds + fabs(seconds)) persist:YES];
}

- (void)previousChapter {
    NSArray<K93AudioChapter *> *chs = self.document.chapters;
    if (chs.count == 0) return;

    NSInteger curIdx = [self.document chapterIndexAtTime:self.currentSeconds];
    if (curIdx < 0) curIdx = 0;
    K93AudioChapter *curChap = chs[(NSUInteger)curIdx];
    if (self.currentSeconds - curChap.startSeconds > 4.0 || curIdx == 0) {
        [self seekToSeconds:curChap.startSeconds persist:YES];
    } else {
        K93AudioChapter *prevChap = chs[(NSUInteger)(curIdx - 1)];
        [self seekToSeconds:prevChap.startSeconds persist:YES];
    }
}

- (void)nextChapter {
    NSArray<K93AudioChapter *> *chs = self.document.chapters;
    if (chs.count == 0) return;

    NSInteger curIdx = [self.document chapterIndexAtTime:self.currentSeconds];
    if (curIdx < 0) curIdx = 0;
    if ((NSUInteger)(curIdx + 1) < chs.count) {
        K93AudioChapter *nextChap = chs[(NSUInteger)(curIdx + 1)];
        [self seekToSeconds:nextChap.startSeconds persist:YES];
    }
}

- (void)setPlaybackRate:(float)rate persist:(BOOL)shouldPersist {
    float clamped = fmaxf(0.75f, fminf(2.0f, rate));
    self.playbackRate = clamped;
    self.book.playbackRate = (double)clamped;

    if (shouldPersist && self.book.bookId > 0) {
        [[K93Database sharedDatabase] updateAudiobookPlaybackRate:(double)clamped
                                                        forBookId:self.book.bookId];
    }
    if (self.isPlaying && self.player) {
        if (self.playerItem) {
            self.playerItem.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmTimeDomain;
        }
        self.player.rate = clamped;
    }
    [self updateNowPlayingInfo];
    [self postStateChanged];
}

#pragma mark - Sleep Timer, Rolling Pre-Sleep Bookmark & 15s Quadratic Fade-Out

- (void)writeRollingSleepBookmarkAtSeconds:(double)tsSeconds {
    if (self.book.bookId <= 0) return;
    double safeTs = fmax(0.0, tsSeconds);
    NSInteger chapIdx = self.document ? [self.document chapterIndexAtTime:safeTs] : self.currentChapterIndex;
    NSString *chapTitle = @"";
    if (self.document && chapIdx >= 0 && (NSUInteger)chapIdx < self.document.chapters.count) {
        chapTitle = self.document.chapters[(NSUInteger)chapIdx].title ?: @"";
    }
    NSString *tsStr = K93FormatDurationSeconds(safeTs);
    NSString *excerpt = chapTitle.length > 0
        ? [NSString stringWithFormat:@"%@ | %@", tsStr, chapTitle]
        : tsStr;
    [[K93Database sharedDatabase] upsertRollingSleepBookmarkForBookId:self.book.bookId
                                                     timestampSeconds:safeTs
                                                         chapterIndex:MAX(0, chapIdx)
                                                              excerpt:excerpt];
}

- (void)setSleepMode:(K93AudioSleepTimerMode)mode {
    [self cancelSleepFadeOut];
    self.sleepTimerMode = mode;
    _customSleepMinutes = 0;
    self.sleepFireDate = nil;
    self.sleepTargetChapterIndex = -1;
    self.sleepTargetEndSeconds = 0.0;

    switch (mode) {
        case K93AudioSleepTimerOff:
            break;
        case K93AudioSleepTimer10Min:
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:(10.0 * 60.0)];
            break;
        case K93AudioSleepTimer15Min:
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:(15.0 * 60.0)];
            break;
        case K93AudioSleepTimer30Min:
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:(30.0 * 60.0)];
            break;
        case K93AudioSleepTimer45Min:
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:(45.0 * 60.0)];
            break;
        case K93AudioSleepTimer60Min:
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:(60.0 * 60.0)];
            break;
        case K93AudioSleepTimerEndOfChapter: {
            if (self.document) {
                self.currentChapterIndex = [self.document chapterIndexAtTime:self.currentSeconds];
            }
            self.sleepTargetChapterIndex = self.currentChapterIndex;
            self.sleepTargetEndSeconds = [self currentChapterEndSeconds];
            break;
        }
        case K93AudioSleepTimerCustom: {
            NSInteger saved = [[NSUserDefaults standardUserDefaults] integerForKey:kK93AudioCustomSleepMinsKey];
            NSInteger clamped = (saved >= 1 && saved <= 240) ? saved : 20;
            _customSleepMinutes = clamped;
            self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:((double)clamped * 60.0)];
            break;
        }
    }

    /* Write/update rolling "Sleep timer start" bookmark whenever a sleep timer starts */
    if (mode != K93AudioSleepTimerOff) {
        [self writeRollingSleepBookmarkAtSeconds:self.currentSeconds];
    }

    /* If End-of-Chapter has <15s remaining right now while playing, begin fade immediately */
    if (mode == K93AudioSleepTimerEndOfChapter && self.isPlaying && self.sleepTargetEndSeconds > 0.0) {
        double remAudio = self.sleepTargetEndSeconds - self.currentSeconds;
        if (remAudio <= 0.15) {
            [self finishSleepFadeOut];
            return;
        }
        double remWall = remAudio / fmax(0.75, (double)self.playbackRate);
        if (remAudio <= kK93SleepFadeDurationSec || remWall <= kK93SleepFadeDurationSec) {
            double fadeDur = fmax(0.5, fmin(kK93SleepFadeDurationSec, remWall));
            [self startSleepFadeOutWithDuration:fadeDur];
            return;
        }
    }

    [self postStateChanged];
}

- (void)setCustomSleepMinutes:(NSInteger)minutes {
    NSInteger clamped = MAX(1, MIN(240, minutes));
    [self cancelSleepFadeOut];
    self.sleepTimerMode = K93AudioSleepTimerCustom;
    _customSleepMinutes = clamped;
    self.sleepTargetChapterIndex = -1;
    self.sleepTargetEndSeconds = 0.0;
    self.sleepFireDate = [NSDate dateWithTimeIntervalSinceNow:((double)clamped * 60.0)];

    [[NSUserDefaults standardUserDefaults] setInteger:clamped forKey:kK93AudioCustomSleepMinsKey];
    [self writeRollingSleepBookmarkAtSeconds:self.currentSeconds];
    [self postStateChanged];
}

- (void)startSleepFadeOutNow {
    [self startSleepFadeOutWithDuration:kK93SleepFadeDurationSec];
}

- (void)startSleepFadeOutWithDuration:(NSTimeInterval)durationSeconds {
    if (self.isSleepFading || !self.player) return;
    self.isSleepFading = YES;
    self.sleepFadeStep = 0;

    double clampedDur = (durationSeconds > 0.2) ? fmin(kK93SleepFadeDurationSec, durationSeconds) : 0.2;
    NSInteger totalSteps = MAX(2, (NSInteger)llround(clampedDur / kK93SleepFadeIntervalSec));
    self.sleepFadeTotalSteps = totalSteps;

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!timer) {
        [self finishSleepFadeOut];
        return;
    }
    self.sleepFadeTimer = timer;

    uint64_t intervalNs = (uint64_t)(kK93SleepFadeIntervalSec * (double)NSEC_PER_SEC);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), intervalNs, (uint64_t)(20 * NSEC_PER_MSEC));

    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.isSleepFading) return;

        strongSelf.sleepFadeStep++;
        NSInteger steps = MAX(1, strongSelf.sleepFadeTotalSteps);
        double progress = (double)strongSelf.sleepFadeStep / (double)steps;
        float vol = [[strongSelf class] quadraticFadeVolumeForProgress:progress];
        strongSelf.player.volume = vol;

        if (strongSelf.sleepFadeStep >= steps) {
            [strongSelf finishSleepFadeOut];
        }
    });
    dispatch_resume(timer);
    [self postStateChanged];
}

- (void)finishSleepFadeOut {
    if (self.sleepFadeTimer) {
        dispatch_source_cancel(self.sleepFadeTimer);
        self.sleepFadeTimer = nil;
    }
    self.isSleepFading = NO;
    self.sleepTimerMode = K93AudioSleepTimerOff;
    _customSleepMinutes = 0;
    self.sleepFireDate = nil;
    self.sleepTargetChapterIndex = -1;
    self.sleepTargetEndSeconds = 0.0;

    if (self.player) {
        [self.player pause];
        self.isPlaying = NO;
        self.lastPauseTimestamp = [NSDate timeIntervalSinceReferenceDate];

        /* Rewind 15.0s so the listener resumes where the fade began, save pre-sleep bookmark, restore volume = 1.0 */
        double rewindTarget = fmax(0.0, self.currentSeconds - kK93SleepFadeDurationSec);
        self.currentSeconds = rewindTarget;
        if (self.document) {
            self.currentChapterIndex = [self.document chapterIndexAtTime:rewindTarget];
        }
        [self writeRollingSleepBookmarkAtSeconds:rewindTarget];

        CMTime cm = CMTimeMakeWithSeconds(rewindTarget, 600);
        __weak typeof(self) weakSelf = self;
        [self.player seekToTime:cm
                toleranceBefore:kCMTimeZero
                 toleranceAfter:kCMTimeZero
              completionHandler:^(BOOL finished) {
            (void)finished;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (weakSelf.player) {
                    weakSelf.player.volume = 1.0f;
                }
                [weakSelf persistCurrentProgress];
                [weakSelf updateNowPlayingInfo];
                [weakSelf postStateChanged];
            });
        }];
        self.player.volume = 1.0f;
    }
    [self persistCurrentProgress];
    [self updateNowPlayingInfo];
    [self postStateChanged];
}

- (void)cancelSleepFadeOut {
    if (self.sleepFadeTimer) {
        dispatch_source_cancel(self.sleepFadeTimer);
        self.sleepFadeTimer = nil;
    }
    self.isSleepFading = NO;
    self.sleepFadeStep = 0;
    self.sleepFadeTotalSteps = 0;
    if (self.player) {
        self.player.volume = 1.0f;
    }
}

#pragma mark - Timestamped Audio Notes & Chapter Helpers

- (double)currentChapterEndSeconds {
    double dur = self.durationSeconds;
    if (dur <= 0.0 && self.document) {
        dur = self.document.durationSeconds;
    }
    return [[self class] chapterEndSecondsForChapters:self.document.chapters
                                               atTime:self.currentSeconds
                                        trackDuration:dur];
}

- (double)currentChapterRemainingSeconds {
    double cur = self.currentSeconds;
    double endSec = (self.sleepTimerMode == K93AudioSleepTimerEndOfChapter && self.sleepTargetEndSeconds > 0.0)
        ? self.sleepTargetEndSeconds
        : [self currentChapterEndSeconds];
    if (endSec > cur) {
        return endSec - cur;
    }
    return 0.0;
}

- (NSString *)currentChapterTitle {
    if (self.document &&
        self.currentChapterIndex >= 0 &&
        (NSUInteger)self.currentChapterIndex < self.document.chapters.count) {
        K93AudioChapter *ch = self.document.chapters[(NSUInteger)self.currentChapterIndex];
        if (ch.title.length > 0) {
            return ch.title;
        }
    }
    return @"";
}

- (nullable K93AudioNote *)addAudioNoteWithText:(NSString *)noteText {
    return [self addAudioNoteAtSeconds:self.currentSeconds
                          chapterIndex:MAX(0, self.currentChapterIndex)
                          chapterTitle:[self currentChapterTitle]
                                  text:noteText];
}

- (nullable K93AudioNote *)addAudioNoteAtSeconds:(double)timestampSeconds
                                    chapterIndex:(NSInteger)chapterIndex
                                    chapterTitle:(nullable NSString *)chapterTitle
                                            text:(NSString *)noteText {
    if (!self.book || self.book.bookId <= 0) return nil;
    NSString *trimmed = [noteText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    double safeTs = fmax(0.0, timestampSeconds);
    if (trimmed.length == 0) {
        trimmed = [NSString stringWithFormat:@"Audio note at %@", K93FormatDurationSeconds(safeTs)];
    }

    K93AudioNote *note = [[K93AudioNote alloc] init];
    note.bookId = self.book.bookId;
    note.timestampSeconds = safeTs;
    note.chapterIndex = MAX(0, chapterIndex);
    note.chapterTitle = chapterTitle ?: @"";
    note.note = trimmed;
    note.createdAt = [[NSDate date] timeIntervalSince1970];

    K93AudioNote *saved = [[K93Database sharedDatabase] addAudioNote:note];
    if (saved) {
        [self postStateChanged];
    }
    return saved;
}

#pragma mark - Periodic Updates & Audio Session Notifications

- (void)handlePeriodicTimeUpdate:(CMTime)time {
    if (!CMTIME_IS_VALID(time) || CMTIME_IS_INDEFINITE(time)) return;
    double secs = CMTimeGetSeconds(time);
    if (isnan(secs) || isinf(secs) || secs < 0.0) return;

    if (self.durationSeconds <= 0.0 && self.playerItem) {
        CMTime itemDur = self.playerItem.duration;
        if (CMTIME_IS_VALID(itemDur) && !CMTIME_IS_INDEFINITE(itemDur)) {
            double d = CMTimeGetSeconds(itemDur);
            if (!isnan(d) && !isinf(d) && d > 0.0) {
                self.durationSeconds = d;
                [self.document updateDurationSecondsIfNeeded:d];
            }
        }
    }

    self.currentSeconds = secs;
    NSInteger prevChapter = self.currentChapterIndex;
    if (self.document) {
        self.currentChapterIndex = [self.document chapterIndexAtTime:secs];
    }

    /* Check End-of-Chapter sleep timer: fade at end - 15s, pause cleanly at exact chapter boundary */
    if (self.sleepTimerMode == K93AudioSleepTimerEndOfChapter && self.isPlaying) {
        if (self.sleepTargetEndSeconds <= 0.0) {
            self.sleepTargetEndSeconds = [self currentChapterEndSeconds];
        }
        double targetEnd = self.sleepTargetEndSeconds;
        BOOL passedBoundary = ((targetEnd > 0.0 && secs >= targetEnd - 0.15) ||
                               (self.sleepTargetChapterIndex >= 0 &&
                                prevChapter >= 0 &&
                                self.currentChapterIndex > self.sleepTargetChapterIndex));
        if (passedBoundary) {
            [self finishSleepFadeOut];
            return;
        }
        if (!self.isSleepFading && targetEnd > 0.0) {
            double remChapAudio = targetEnd - secs;
            double remWall = remChapAudio / fmax(0.75, (double)self.playbackRate);
            if (remChapAudio <= kK93SleepFadeDurationSec || remWall <= kK93SleepFadeDurationSec) {
                double fadeDur = fmax(0.5, fmin(kK93SleepFadeDurationSec, remWall));
                [self startSleepFadeOutWithDuration:fadeDur];
            }
        }
    }

    /* Check chapter change */
    if (self.currentChapterIndex != prevChapter && prevChapter >= 0) {
        [self persistCurrentProgress];
        [self updateNowPlayingInfo];
    }

    /* Check timed sleep timer: begin 15s quadratic fade when <= 15s remain */
    if (self.sleepFireDate != nil && !self.isSleepFading) {
        NSTimeInterval remaining = [self.sleepFireDate timeIntervalSinceNow];
        if (remaining <= kK93SleepFadeDurationSec) {
            if (self.isPlaying) {
                [self startSleepFadeOutNow];
            } else if (remaining <= 0.0) {
                self.sleepTimerMode = K93AudioSleepTimerOff;
                self.sleepFireDate = nil;
                [self postStateChanged];
            }
        }
    }

    /* Persist every 10 seconds while playing */
    if (self.isPlaying) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (now - self.lastPersistTimestamp >= 10.0) {
            [self persistCurrentProgress];
        }
    }

    [self postTimeChanged];
}

- (void)handlePlaybackDidReachEnd:(NSNotification *)note {
    (void)note;
    [self cancelSleepFadeOut];
    self.isPlaying = NO;
    self.currentSeconds = self.durationSeconds;
    self.lastPauseTimestamp = [NSDate timeIntervalSinceReferenceDate];
    [self persistCurrentProgress];
    [self updateNowPlayingInfo];
    [self postStateChanged];
}

- (void)handleAudioSessionInterruption:(NSNotification *)note {
    NSDictionary *info = [note.userInfo copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || !s.hasActiveBook) return;
        NSUInteger type = [info[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
        if (type == AVAudioSessionInterruptionTypeBegan) {
            s.wasPlayingBeforeInterruption = s.isPlaying;
            [s pauseAndSave:YES];
        } else if (type == AVAudioSessionInterruptionTypeEnded) {
            NSUInteger options = [info[AVAudioSessionInterruptionOptionKey] unsignedIntegerValue];
            if (s.wasPlayingBeforeInterruption && (options & AVAudioSessionInterruptionOptionShouldResume)) {
                [s play];
            }
            s.wasPlayingBeforeInterruption = NO;
        }
    });
}

- (void)handleAudioRouteChange:(NSNotification *)note {
    if (!self.hasActiveBook) return;
    NSUInteger reason = [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
    if (reason == AVAudioSessionRouteChangeReasonOldDeviceUnavailable) {
        /* Headphone unplug: immediately pause and flush last_position_sec to SQLite */
        dispatch_async(dispatch_get_main_queue(), ^{
            [self pauseAndSave:YES];
        });
    }
}

- (void)handleAppWillBackgroundOrTerminate:(NSNotification *)note {
    (void)note;
    if (self.hasActiveBook) {
        [self persistCurrentProgress];
    }
}

#pragma mark - SQLite Progress Persistence

- (void)persistCurrentProgress {
    if (!self.book) return;
    self.lastPersistTimestamp = [NSDate timeIntervalSinceReferenceDate];

    double pos = self.currentSeconds;
    double dur = self.durationSeconds;
    double prog = (dur > 0.0) ? fmin(1.0, fmax(0.0, pos / dur)) : 0.0;
    NSInteger chap = (self.currentChapterIndex >= 0) ? self.currentChapterIndex : 0;

    self.book.lastPositionSeconds = pos;
    self.book.durationSeconds = dur;
    self.book.currentChapter = chap;
    self.book.progress = prog;

    if (self.book.bookId > 0) {
        [[K93Database sharedDatabase] updateAudiobookPosition:pos
                                                     duration:dur
                                               currentChapter:chap
                                                     progress:prog
                                                    forBookId:self.book.bookId];
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification
                                                                object:nil];
        });
    }
}

#pragma mark - Lock-Screen Now Playing & Remote Commands

- (void)updateNowPlayingInfo {
    if (!self.document || !self.book) return;

    NSMutableDictionary<NSString *, id> *info = [NSMutableDictionary dictionary];
    NSString *bookTitle = self.book.title.length > 0 ? self.book.title : self.document.title;
    NSString *trackTitle = bookTitle ?: @"Audiobook";

    if (self.currentChapterIndex >= 0 && (NSUInteger)self.currentChapterIndex < self.document.chapters.count) {
        K93AudioChapter *ch = self.document.chapters[(NSUInteger)self.currentChapterIndex];
        if (ch.title.length > 0) {
            trackTitle = ch.title;
        }
        info[MPNowPlayingInfoPropertyChapterNumber] = @((NSUInteger)self.currentChapterIndex);
        info[MPNowPlayingInfoPropertyChapterCount] = @(self.document.chapters.count);
    }

    info[MPMediaItemPropertyTitle] = trackTitle;
    if (bookTitle.length > 0) {
        info[MPMediaItemPropertyAlbumTitle] = bookTitle;
    }
    if (self.book.author.length > 0) {
        info[MPMediaItemPropertyArtist] = self.book.author;
    }
    if (self.durationSeconds > 0.0) {
        info[MPMediaItemPropertyPlaybackDuration] = @(self.durationSeconds);
    }
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(self.currentSeconds);
    info[MPNowPlayingInfoPropertyPlaybackRate] = @(self.isPlaying ? (double)self.playbackRate : 0.0);
    info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = @((double)self.playbackRate);
    if (self.nowPlayingArtwork) {
        info[MPMediaItemPropertyArtwork] = self.nowPlayingArtwork;
    }

    [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo = info;
}

- (void)registerRemoteCommands {
    MPRemoteCommandCenter *cc = [MPRemoteCommandCenter sharedCommandCenter];
    if (!cc) return;
    BOOL hasChapters = (self.document.chapters.count > 0);
    cc.previousTrackCommand.enabled = hasChapters;
    cc.nextTrackCommand.enabled = hasChapters;
    if (self.remoteCommandsRegistered) return;

    __weak typeof(self) weakSelf = self;

    cc.playCommand.enabled = YES;
    id t1 = [cc.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf play];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.pauseCommand.enabled = YES;
    id t2 = [cc.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf pauseAndSave:YES];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.togglePlayPauseCommand.enabled = YES;
    id t3 = [cc.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf togglePlayPause];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.skipBackwardCommand.enabled = YES;
    cc.skipBackwardCommand.preferredIntervals = @[@15];
    id t4 = [cc.skipBackwardCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        double interval = 15.0;
        if ([event isKindOfClass:[MPSkipIntervalCommandEvent class]]) {
            interval = ((MPSkipIntervalCommandEvent *)event).interval;
        }
        [weakSelf skipBackward:interval];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.skipForwardCommand.enabled = YES;
    cc.skipForwardCommand.preferredIntervals = @[@30];
    id t5 = [cc.skipForwardCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        double interval = 30.0;
        if ([event isKindOfClass:[MPSkipIntervalCommandEvent class]]) {
            interval = ((MPSkipIntervalCommandEvent *)event).interval;
        }
        [weakSelf skipForward:interval];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.previousTrackCommand.enabled = hasChapters;
    id t6 = [cc.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf previousChapter];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    cc.nextTrackCommand.enabled = hasChapters;
    id t7 = [cc.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
        (void)event;
        [weakSelf nextChapter];
        return MPRemoteCommandHandlerStatusSuccess;
    }];

    [self.remoteCommandTargets removeAllObjects];
    if (t1) [self.remoteCommandTargets addObject:@[cc.playCommand, t1]];
    if (t2) [self.remoteCommandTargets addObject:@[cc.pauseCommand, t2]];
    if (t3) [self.remoteCommandTargets addObject:@[cc.togglePlayPauseCommand, t3]];
    if (t4) [self.remoteCommandTargets addObject:@[cc.skipBackwardCommand, t4]];
    if (t5) [self.remoteCommandTargets addObject:@[cc.skipForwardCommand, t5]];
    if (t6) [self.remoteCommandTargets addObject:@[cc.previousTrackCommand, t6]];
    if (t7) [self.remoteCommandTargets addObject:@[cc.nextTrackCommand, t7]];
    self.remoteCommandsRegistered = YES;
}

- (void)unregisterRemoteCommands {
    if (!self.remoteCommandsRegistered) return;
    for (NSArray *pair in self.remoteCommandTargets) {
        MPRemoteCommand *cmd = pair[0];
        id token = pair[1];
        [cmd removeTarget:token];
    }
    [self.remoteCommandTargets removeAllObjects];
    self.remoteCommandsRegistered = NO;
}

- (void)handleRemoteControlEvent:(UIEvent *)event {
    if (event.type != UIEventTypeRemoteControl) return;
    switch (event.subtype) {
        case UIEventSubtypeRemoteControlPlay:
            [self play];
            break;
        case UIEventSubtypeRemoteControlPause:
        case UIEventSubtypeRemoteControlStop:
            [self pauseAndSave:YES];
            break;
        case UIEventSubtypeRemoteControlTogglePlayPause:
            [self togglePlayPause];
            break;
        case UIEventSubtypeRemoteControlNextTrack:
            [self nextChapter];
            break;
        case UIEventSubtypeRemoteControlPreviousTrack:
            [self previousChapter];
            break;
        default:
            break;
    }
}

@end

#pragma mark - K93AudioPlayerViewController

@interface K93AudioPlayerViewController () <UITableViewDataSource, UITableViewDelegate>

@property (nonatomic, strong, readwrite) K93Book *book;
@property (nonatomic, strong, nullable) K93Book *pairedBook;
@property (nonatomic, assign) BOOL isScrubbing;

@property (nonatomic, strong, nullable) UIBarButtonItem *doneBarItem;
@property (nonatomic, strong) UIBarButtonItem *pairedBookBarItem;
@property (nonatomic, strong) UIBarButtonItem *chaptersBarItem;
@property (nonatomic, strong) UIBarButtonItem *notesBarItem;

/* UI components (solid elevated theme surfaces, >= 44pt targets) */
@property (nonatomic, strong) UIView *contentContainer;
@property (nonatomic, strong) UIView *coverShadowView;
@property (nonatomic, strong) UIImageView *coverImageView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *authorLabel;
@property (nonatomic, strong) UIButton *chapterPillButton;
@property (nonatomic, strong) UISlider *scrubberSlider;
@property (nonatomic, strong) UILabel *elapsedLabel;
@property (nonatomic, strong) UILabel *remainingLabel;
@property (nonatomic, strong) UILabel *progressMetaLabel;

@property (nonatomic, strong) UIButton *prevChapterButton;
@property (nonatomic, strong) UIButton *skipBackButton;
@property (nonatomic, strong) UIButton *playPauseButton;
@property (nonatomic, strong) UIButton *skipForwardButton;
@property (nonatomic, strong) UIButton *nextChapterButton;

@property (nonatomic, strong) UIButton *speedButton;
@property (nonatomic, strong) UIButton *sleepButton;
@property (nonatomic, strong) UIButton *addNoteButton;
@property (nonatomic, strong) UIButton *notesListButton;

/* Slide-over chapter drawer */
@property (nonatomic, strong) UIView *drawerBackdropView;
@property (nonatomic, strong) UIView *drawerPanelView;
@property (nonatomic, strong) UILabel *drawerHeaderLabel;
@property (nonatomic, strong) UIButton *drawerCloseButton;
@property (nonatomic, strong) UITableView *chapterTableView;
@property (nonatomic, assign) BOOL drawerVisible;
@property (nonatomic, assign) NSInteger lastHighlightedChapterIndex;

@property (nonatomic, strong) UILabel *errorLabel;

@end

@implementation K93AudioPlayerViewController

+ (nullable instancetype)activePlayer {
    return gActiveAudioPlayer;
}

+ (void)configurePlaybackAudioSession {
    [K93AudiobookSession configurePlaybackAudioSession];
}

+ (UINavigationController *)modalSheetNavigationControllerForBook:(K93Book *)book {
    K93AudioPlayerViewController *playerVC = [[K93AudioPlayerViewController alloc] initWithBook:book];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:playerVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    nav.preferredContentSize = CGSizeMake(540.0, 680.0);
    return nav;
}

- (instancetype)initWithBook:(K93Book *)book {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;

    _book = [book copy];
    _lastHighlightedChapterIndex = -2;
    self.preferredContentSize = CGSizeMake(540.0, 680.0);
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (gActiveAudioPlayer == self) {
        gActiveAudioPlayer = nil;
    }
}

- (K93AudiobookSession *)session {
    return [K93AudiobookSession sharedSession];
}

- (BOOL)isPlaying {
    return self.session.isPlaying;
}

- (float)playbackRate {
    return self.session.playbackRate;
}

- (K93AudioSleepTimerMode)sleepTimerMode {
    return self.session.sleepTimerMode;
}

#pragma mark - View Lifecycle

- (void)viewDidLoad {
    [super viewDidLoad];

    self.title = @"Audiobook";
    if (self.presentingViewController != nil || self.navigationController.presentingViewController != nil) {
        self.doneBarItem = [[UIBarButtonItem alloc] initWithTitle:@"Done"
                                                            style:UIBarButtonItemStyleDone
                                                           target:self
                                                           action:@selector(closeSheetTapped)];
    }

    self.pairedBookBarItem = [[UIBarButtonItem alloc] initWithTitle:@"Book"
                                                              style:UIBarButtonItemStylePlain
                                                             target:self
                                                             action:@selector(openPairedBookTapped)];
    self.chaptersBarItem = [[UIBarButtonItem alloc] initWithTitle:@"Chapters"
                                                            style:UIBarButtonItemStylePlain
                                                           target:self
                                                           action:@selector(toggleChapterDrawer)];
    self.notesBarItem = [[UIBarButtonItem alloc] initWithTitle:@"Notes"
                                                         style:UIBarButtonItemStylePlain
                                                        target:self
                                                        action:@selector(openNotesAndBookmarksSheet)];
    [self refreshPairedBookNavigationItems];

    [self buildUI];
    [self applyTheme];

    BOOL loaded = [self.session loadBook:self.book];
    if (!loaded) {
        self.errorLabel.text = self.session.lastErrorMessage ?: @"Unable to open audiobook file.";
        self.errorLabel.hidden = NO;
        self.titleLabel.text = self.book.title.length > 0 ? self.book.title : @"Audiobook";
        self.authorLabel.text = self.book.author ?: @"";
        self.playPauseButton.enabled = NO;
    } else {
        self.errorLabel.hidden = YES;
        self.book = [self.session.book copy];
    }

    [self syncFullUIFromSession];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self
           selector:@selector(handleThemeChanged:)
               name:K93ThemeDidChangeNotification
             object:nil];
    [nc addObserver:self
           selector:@selector(handleSessionStateChanged:)
               name:K93AudiobookSessionStateDidChangeNotification
             object:self.session];
    [nc addObserver:self
           selector:@selector(handleSessionTimeChanged:)
               name:K93AudiobookSessionTimeDidChangeNotification
             object:self.session];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    gActiveAudioPlayer = self;
    [self applyTheme];
    [self syncFullUIFromSession];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [[UIApplication sharedApplication] beginReceivingRemoteControlEvents];
    [self becomeFirstResponder];
    [K93ModalDismissHelper attachTapOutsideToDismissForViewController:self];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [K93ModalDismissHelper detachTapOutsideToDismissForViewController:self];
    /* Persist progress, but keep audio playing seamlessly for the Library Mini-Bar! */
    [self.session persistCurrentProgress];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) {
        if (gActiveAudioPlayer == self) {
            gActiveAudioPlayer = nil;
        }
    }
}

- (BOOL)canBecomeFirstResponder {
    return YES;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return [K93Theme currentGlobalTheme].statusBarStyle;
}

- (void)closeSheetTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)refreshPairedBookNavigationItems {
    K93Book *activeBook = self.session.book ?: self.book;
    K93Book *paired = nil;
    if (activeBook.bookId > 0) {
        K93Book *candidate = [[K93Database sharedDatabase] bookPairedWithAudioBookId:activeBook.bookId];
        if (candidate != nil &&
            !K93BookFormatIsAudiobook(candidate.format) &&
            candidate.filePath.length > 0 &&
            [[NSFileManager defaultManager] fileExistsAtPath:candidate.filePath]) {
            paired = candidate;
        }
    }
    self.pairedBook = paired;

    if (self.doneBarItem != nil) {
        self.navigationItem.leftBarButtonItems = paired
            ? @[self.doneBarItem, self.pairedBookBarItem]
            : @[self.doneBarItem];
        self.navigationItem.rightBarButtonItems = @[self.chaptersBarItem, self.notesBarItem];
    } else {
        self.navigationItem.rightBarButtonItems = paired
            ? @[self.chaptersBarItem, self.notesBarItem, self.pairedBookBarItem]
            : @[self.chaptersBarItem, self.notesBarItem];
    }
}

- (void)openPairedBookTapped {
    if (!self.pairedBook) {
        [self refreshPairedBookNavigationItems];
        if (!self.pairedBook) return;
    }
    [self.session persistCurrentProgress];

    K93Book *freshBook = [[K93Database sharedDatabase] bookForId:self.pairedBook.bookId] ?: self.pairedBook;
    UIViewController *presenter = self.navigationController.presentingViewController ?: self.presentingViewController;
    UINavigationController *hostNav = [presenter isKindOfClass:[UINavigationController class]]
        ? (UINavigationController *)presenter
        : presenter.navigationController;
    if (!hostNav && presenter) {
        for (UIViewController *child in presenter.childViewControllers) {
            if ([child isKindOfClass:[UINavigationController class]]) {
                hostNav = (UINavigationController *)child;
                break;
            }
        }
    }

    void (^openReaderBlock)(void) = ^{
        if (!hostNav || !freshBook) return;
        UIViewController *topVC = hostNav.topViewController;
        BOOL topIsReader = ([topVC isKindOfClass:[K93TextReaderViewController class]] ||
                            [topVC isKindOfClass:[K93PDFReaderViewController class]] ||
                            [topVC isKindOfClass:[K93DjVuReaderViewController class]] ||
                            [topVC isKindOfClass:[K93CBZReaderViewController class]]);
        if (topIsReader) {
            id topBookObj = nil;
            @try {
                topBookObj = [topVC valueForKey:@"book"];
            } @catch (NSException *ex) {
                (void)ex;
            }
            if ([topBookObj isKindOfClass:[K93Book class]] &&
                ((K93Book *)topBookObj).bookId == freshBook.bookId) {
                return;
            }
            [hostNav popToRootViewControllerAnimated:NO];
        }

        [[K93MemoryCoordinator sharedCoordinator] notifyDidEnterReader];
        UIViewController *readerVC = nil;
        if (freshBook.format == K93BookFormatPDF) {
            readerVC = [[K93PDFReaderViewController alloc] initWithBook:freshBook];
        } else if (freshBook.format == K93BookFormatDjVu) {
#if defined(HAVE_DJVULIBRE) && HAVE_DJVULIBRE
            readerVC = [[K93DjVuReaderViewController alloc] initWithBook:freshBook];
#else
            readerVC = nil;
#endif
        } else if (freshBook.format == K93BookFormatCBZ) {
            readerVC = [[K93CBZReaderViewController alloc] initWithBook:freshBook];
        } else {
            readerVC = [[K93TextReaderViewController alloc] initWithBook:freshBook];
        }
        if (readerVC) {
            [hostNav pushViewController:readerVC animated:YES];
        }
    };

    if (presenter != nil) {
        [self dismissViewControllerAnimated:YES completion:openReaderBlock];
    } else {
        openReaderBlock();
    }
}

#pragma mark - UI Construction

- (UIButton *)makeSecondaryPillButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    btn.titleLabel.adjustsFontSizeToFitWidth = YES;
    btn.titleLabel.minimumScaleFactor = 0.8;
    btn.layer.cornerRadius = 8.0;
    btn.layer.borderWidth = 1.0;
    btn.contentEdgeInsets = UIEdgeInsetsMake(8.0, 8.0, 8.0, 8.0);
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (UIButton *)makeTransportButtonWithTitle:(NSString *)title fontSize:(CGFloat)fontSize action:(SEL)action {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    [btn setTitle:title forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:fontSize weight:UIFontWeightSemibold];
    btn.layer.cornerRadius = 10.0;
    btn.layer.borderWidth = 1.0;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)buildUI {
    self.contentContainer = [[UIView alloc] initWithFrame:CGRectZero];
    [self.view addSubview:self.contentContainer];

    self.coverShadowView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.contentContainer addSubview:self.coverShadowView];

    self.coverImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
    self.coverImageView.contentMode = UIViewContentModeScaleAspectFill;
    self.coverImageView.clipsToBounds = YES;
    self.coverImageView.opaque = YES;
    self.coverImageView.layer.borderWidth = 1.0;
    [self.coverShadowView addSubview:self.coverImageView];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
    self.titleLabel.textAlignment = NSTextAlignmentCenter;
    self.titleLabel.numberOfLines = 2;
    self.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.contentContainer addSubview:self.titleLabel];

    self.authorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.authorLabel.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightRegular];
    self.authorLabel.textAlignment = NSTextAlignmentCenter;
    self.authorLabel.numberOfLines = 1;
    self.authorLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.contentContainer addSubview:self.authorLabel];

    self.chapterPillButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.chapterPillButton.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    self.chapterPillButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    self.chapterPillButton.layer.cornerRadius = 8.0;
    self.chapterPillButton.layer.borderWidth = 1.0;
    self.chapterPillButton.contentEdgeInsets = UIEdgeInsetsMake(8.0, 14.0, 8.0, 14.0);
    [self.chapterPillButton addTarget:self action:@selector(toggleChapterDrawer) forControlEvents:UIControlEventTouchUpInside];
    [self.contentContainer addSubview:self.chapterPillButton];

    self.scrubberSlider = [[UISlider alloc] initWithFrame:CGRectZero];
    self.scrubberSlider.minimumValue = 0.0f;
    self.scrubberSlider.maximumValue = 1.0f;
    self.scrubberSlider.value = 0.0f;
    self.scrubberSlider.continuous = YES;
    [self.scrubberSlider addTarget:self action:@selector(scrubberTouchDown:) forControlEvents:UIControlEventTouchDown];
    [self.scrubberSlider addTarget:self action:@selector(scrubberValueChanged:) forControlEvents:UIControlEventValueChanged];
    [self.scrubberSlider addTarget:self action:@selector(scrubberTouchUp:) forControlEvents:UIControlEventTouchUpInside];
    [self.scrubberSlider addTarget:self action:@selector(scrubberTouchUp:) forControlEvents:UIControlEventTouchUpOutside];
    [self.scrubberSlider addTarget:self action:@selector(scrubberTouchUp:) forControlEvents:UIControlEventTouchCancel];
    [self.contentContainer addSubview:self.scrubberSlider];

    self.elapsedLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.elapsedLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:12.0] ?: [UIFont systemFontOfSize:12.0];
    self.elapsedLabel.textAlignment = NSTextAlignmentLeft;
    self.elapsedLabel.text = @"0:00";
    [self.contentContainer addSubview:self.elapsedLabel];

    self.progressMetaLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.progressMetaLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    self.progressMetaLabel.textAlignment = NSTextAlignmentCenter;
    self.progressMetaLabel.text = @"0%";
    [self.contentContainer addSubview:self.progressMetaLabel];

    self.remainingLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.remainingLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:12.0] ?: [UIFont systemFontOfSize:12.0];
    self.remainingLabel.textAlignment = NSTextAlignmentRight;
    self.remainingLabel.text = @"-0:00";
    [self.contentContainer addSubview:self.remainingLabel];

    self.prevChapterButton = [self makeTransportButtonWithTitle:@"Prev" fontSize:13.0 action:@selector(previousChapterTapped)];
    self.skipBackButton = [self makeTransportButtonWithTitle:@"-15s" fontSize:15.0 action:@selector(skipBackTapped)];

    self.playPauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.playPauseButton setTitle:@"Play" forState:UIControlStateNormal];
    self.playPauseButton.titleLabel.font = [UIFont systemFontOfSize:18.0 weight:UIFontWeightBold];
    self.playPauseButton.layer.cornerRadius = 30.0;
    [self.playPauseButton addTarget:self action:@selector(playPauseTapped) forControlEvents:UIControlEventTouchUpInside];

    self.skipForwardButton = [self makeTransportButtonWithTitle:@"+30s" fontSize:15.0 action:@selector(skipForwardTapped)];
    self.nextChapterButton = [self makeTransportButtonWithTitle:@"Next" fontSize:13.0 action:@selector(nextChapterTapped)];

    [self.contentContainer addSubview:self.prevChapterButton];
    [self.contentContainer addSubview:self.skipBackButton];
    [self.contentContainer addSubview:self.playPauseButton];
    [self.contentContainer addSubview:self.skipForwardButton];
    [self.contentContainer addSubview:self.nextChapterButton];

    self.speedButton = [self makeSecondaryPillButtonWithTitle:@"1.0x" action:@selector(speedButtonTapped:)];
    self.sleepButton = [self makeSecondaryPillButtonWithTitle:@"Sleep: Off" action:@selector(sleepButtonTapped:)];
    self.addNoteButton = [self makeSecondaryPillButtonWithTitle:@"+ 0:00" action:@selector(addAudioNoteTapped)];
    self.notesListButton = [self makeSecondaryPillButtonWithTitle:@"Notes" action:@selector(openNotesAndBookmarksSheet)];

    [self.contentContainer addSubview:self.speedButton];
    [self.contentContainer addSubview:self.sleepButton];
    [self.contentContainer addSubview:self.addNoteButton];
    [self.contentContainer addSubview:self.notesListButton];

    self.errorLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.errorLabel.font = [UIFont systemFontOfSize:13.5];
    self.errorLabel.textAlignment = NSTextAlignmentCenter;
    self.errorLabel.numberOfLines = 0;
    self.errorLabel.hidden = YES;
    [self.contentContainer addSubview:self.errorLabel];

    /* Slide-over Chapter Drawer (solid elevated theme surface + 1px hairline, ZERO blur) */
    self.drawerBackdropView = [[UIView alloc] initWithFrame:CGRectZero];
    self.drawerBackdropView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    self.drawerBackdropView.alpha = 0.0;
    self.drawerBackdropView.hidden = YES;
    UITapGestureRecognizer *dismissTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hideChapterDrawer)];
    [self.drawerBackdropView addGestureRecognizer:dismissTap];
    [self.view addSubview:self.drawerBackdropView];

    self.drawerPanelView = [[UIView alloc] initWithFrame:CGRectZero];
    self.drawerPanelView.layer.borderWidth = 1.0;
    self.drawerPanelView.hidden = YES;
    [self.view addSubview:self.drawerPanelView];

    self.drawerHeaderLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.drawerHeaderLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    self.drawerHeaderLabel.text = @"Chapters";
    [self.drawerPanelView addSubview:self.drawerHeaderLabel];

    self.drawerCloseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.drawerCloseButton setTitle:@"Close" forState:UIControlStateNormal];
    self.drawerCloseButton.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    [self.drawerCloseButton addTarget:self action:@selector(hideChapterDrawer) forControlEvents:UIControlEventTouchUpInside];
    [self.drawerPanelView addSubview:self.drawerCloseButton];

    self.chapterTableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.chapterTableView.dataSource = self;
    self.chapterTableView.delegate = self;
    self.chapterTableView.rowHeight = 52.0;
    self.chapterTableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectZero];
    [self.drawerPanelView addSubview:self.chapterTableView];
}

- (void)handleThemeChanged:(NSNotification *)note {
    (void)note;
    [self applyTheme];
}

- (void)applyTheme {
    K93Theme *theme = [K93Theme currentGlobalTheme];
    self.view.backgroundColor = theme.canvasColor;
    self.contentContainer.backgroundColor = [UIColor clearColor];

    if (self.navigationController) {
        UINavigationBar *bar = self.navigationController.navigationBar;
        bar.barStyle = theme.isDark ? UIBarStyleBlack : UIBarStyleDefault;
        bar.barTintColor = theme.elevatedColor;
        bar.tintColor = theme.accentColor;
        bar.translucent = NO;
        bar.titleTextAttributes = @{
            NSForegroundColorAttributeName: theme.inkColor
        };
    }

    self.coverImageView.layer.borderColor = theme.hairlineColor.CGColor;
    self.coverImageView.backgroundColor = theme.elevatedColor;

    self.titleLabel.textColor = theme.inkColor;
    self.authorLabel.textColor = theme.mutedColor;

    self.chapterPillButton.backgroundColor = theme.elevatedColor;
    self.chapterPillButton.layer.borderColor = theme.hairlineColor.CGColor;
    [self.chapterPillButton setTitleColor:theme.inkColor forState:UIControlStateNormal];

    self.scrubberSlider.minimumTrackTintColor = theme.accentColor;
    self.scrubberSlider.maximumTrackTintColor = theme.progressTrackColor;

    self.elapsedLabel.textColor = theme.mutedColor;
    self.remainingLabel.textColor = theme.mutedColor;
    self.progressMetaLabel.textColor = theme.mutedColor;

    NSArray<UIButton *> *transportBtns = @[self.prevChapterButton, self.skipBackButton, self.skipForwardButton, self.nextChapterButton];
    for (UIButton *b in transportBtns) {
        b.backgroundColor = theme.elevatedColor;
        b.layer.borderColor = theme.hairlineColor.CGColor;
        [b setTitleColor:theme.inkColor forState:UIControlStateNormal];
        [b setTitleColor:theme.hairlineColor forState:UIControlStateDisabled];
    }

    self.playPauseButton.backgroundColor = theme.accentColor;
    [self.playPauseButton setTitleColor:theme.libraryChipSelectedTextColor forState:UIControlStateNormal];

    NSArray<UIButton *> *secondaryBtns = @[self.speedButton, self.sleepButton, self.addNoteButton, self.notesListButton];
    for (UIButton *b in secondaryBtns) {
        b.backgroundColor = theme.elevatedColor;
        b.layer.borderColor = theme.hairlineColor.CGColor;
        [b setTitleColor:theme.inkColor forState:UIControlStateNormal];
    }
    /* Subtle accent border on + MM:SS one-tap note button */
    self.addNoteButton.layer.borderColor = theme.accentColor.CGColor;
    [self.addNoteButton setTitleColor:theme.accentColor forState:UIControlStateNormal];

    self.errorLabel.textColor = [UIColor colorWithRed:0.78 green:0.20 blue:0.18 alpha:1.0];

    self.drawerPanelView.backgroundColor = theme.elevatedColor;
    self.drawerPanelView.layer.borderColor = theme.hairlineColor.CGColor;
    self.drawerHeaderLabel.textColor = theme.inkColor;
    [self.drawerCloseButton setTitleColor:theme.accentColor forState:UIControlStateNormal];
    self.chapterTableView.backgroundColor = theme.elevatedColor;
    self.chapterTableView.separatorColor = theme.hairlineColor;
    [self.chapterTableView reloadData];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGRect bounds = self.view.bounds;
    CGFloat topInset = self.topLayoutGuide.length;
    CGFloat safeW = bounds.size.width;
    CGFloat safeH = bounds.size.height - topInset;
    BOOL isWideLandscape = (safeW > safeH && safeW >= 720.0);

    self.contentContainer.frame = CGRectMake(0.0, topInset, safeW, safeH);

    if (isWideLandscape) {
        CGFloat padX = 40.0;
        CGFloat colGap = 36.0;
        CGFloat coverSide = floor(fmin(300.0, fmin(safeH - 88.0, safeW * 0.35)));
        CGFloat leftX = padX;
        CGFloat coverY = floor((safeH - coverSide) * 0.5);
        self.coverShadowView.frame = CGRectMake(leftX, coverY, coverSide, coverSide);
        self.coverImageView.frame = self.coverShadowView.bounds;

        CGFloat rightX = leftX + coverSide + colGap;
        CGFloat rightW = safeW - rightX - padX;
        CGFloat blockH = 356.0;
        CGFloat y = floor(fmax(20.0, (safeH - blockH) * 0.5));

        self.titleLabel.textAlignment = NSTextAlignmentLeft;
        self.authorLabel.textAlignment = NSTextAlignmentLeft;

        self.titleLabel.frame = CGRectMake(rightX, y, rightW, 50.0);
        y += 54.0;
        self.authorLabel.frame = CGRectMake(rightX, y, rightW, 20.0);
        y += 28.0;
        self.chapterPillButton.frame = CGRectMake(rightX, y, rightW, 44.0);
        y += 54.0;

        self.scrubberSlider.frame = CGRectMake(rightX, y, rightW, 32.0);
        y += 32.0;
        self.elapsedLabel.frame = CGRectMake(rightX, y, 86.0, 18.0);
        self.remainingLabel.frame = CGRectMake(rightX + rightW - 86.0, y, 86.0, 18.0);
        self.progressMetaLabel.frame = CGRectMake(rightX + 88.0, y, rightW - 176.0, 18.0);
        y += 32.0;

        [self layoutTransportRowInRect:CGRectMake(rightX, y, rightW, 60.0)];
        y += 74.0;
        [self layoutSecondaryRowInRect:CGRectMake(rightX, y, rightW, 44.0)];

        self.errorLabel.frame = CGRectMake(rightX, y + 52.0, rightW, 40.0);
    } else {
        /* Centered vertical studio layout tuned for the 540x680 sheet and Portrait iPad */
        CGFloat padX = (safeW <= 560.0) ? 28.0 : 40.0;
        CGFloat maxW = fmin(484.0, safeW - padX * 2.0);
        CGFloat x = floor((safeW - maxW) * 0.5);
        CGFloat coverSide = floor(fmin(220.0, fmin(maxW * 0.52, safeH * 0.32)));
        if (coverSide < 140.0) coverSide = 140.0;

        self.titleLabel.textAlignment = NSTextAlignmentCenter;
        self.authorLabel.textAlignment = NSTextAlignmentCenter;

        CGFloat totalBlockH = coverSide + 356.0;
        CGFloat y = floor(fmax(16.0, (safeH - totalBlockH) * 0.44));

        self.coverShadowView.frame = CGRectMake(floor((safeW - coverSide) * 0.5), y, coverSide, coverSide);
        self.coverImageView.frame = self.coverShadowView.bounds;
        y += coverSide + 18.0;

        self.titleLabel.frame = CGRectMake(x, y, maxW, 50.0);
        y += 52.0;
        self.authorLabel.frame = CGRectMake(x, y, maxW, 20.0);
        y += 28.0;

        CGFloat pillW = fmin(maxW, 380.0);
        self.chapterPillButton.frame = CGRectMake(floor((safeW - pillW) * 0.5), y, pillW, 44.0);
        y += 54.0;

        self.scrubberSlider.frame = CGRectMake(x, y, maxW, 32.0);
        y += 32.0;
        self.elapsedLabel.frame = CGRectMake(x, y, 88.0, 18.0);
        self.remainingLabel.frame = CGRectMake(x + maxW - 88.0, y, 88.0, 18.0);
        self.progressMetaLabel.frame = CGRectMake(x + 90.0, y, maxW - 180.0, 18.0);
        y += 32.0;

        [self layoutTransportRowInRect:CGRectMake(x, y, maxW, 60.0)];
        y += 74.0;
        [self layoutSecondaryRowInRect:CGRectMake(x, y, maxW, 44.0)];

        self.errorLabel.frame = CGRectMake(x, y + 52.0, maxW, 40.0);
    }

    /* Chapter Drawer layout */
    self.drawerBackdropView.frame = bounds;
    CGFloat drawerW = fmin(360.0, floor(bounds.size.width * 0.78));
    CGFloat drawerX = self.drawerVisible ? (bounds.size.width - drawerW) : bounds.size.width;
    self.drawerPanelView.frame = CGRectMake(drawerX, topInset, drawerW, safeH);
    self.drawerHeaderLabel.frame = CGRectMake(16.0, 8.0, drawerW - 96.0, 44.0);
    self.drawerCloseButton.frame = CGRectMake(drawerW - 76.0, 8.0, 64.0, 44.0);
    self.chapterTableView.frame = CGRectMake(0.0, 56.0, drawerW, MAX(0.0, safeH - 56.0));
}

- (void)layoutTransportRowInRect:(CGRect)rect {
    CGFloat centerX = CGRectGetMidX(rect);
    CGFloat centerY = CGRectGetMidY(rect);
    CGFloat playW = 104.0;
    CGFloat playH = 60.0;
    CGFloat skipW = 68.0;
    CGFloat skipH = 46.0;
    CGFloat chapW = 56.0;
    CGFloat chapH = 44.0;
    CGFloat gap = 10.0;

    if (rect.size.width < 410.0) {
        playW = 88.0;
        skipW = 58.0;
        chapW = 48.0;
        gap = 8.0;
    }

    self.playPauseButton.frame = CGRectMake(floor(centerX - playW * 0.5), floor(centerY - playH * 0.5), playW, playH);
    self.playPauseButton.layer.cornerRadius = floor(playH * 0.5);

    self.skipBackButton.frame = CGRectMake(CGRectGetMinX(self.playPauseButton.frame) - gap - skipW,
                                           floor(centerY - skipH * 0.5), skipW, skipH);
    self.prevChapterButton.frame = CGRectMake(CGRectGetMinX(self.skipBackButton.frame) - gap - chapW,
                                              floor(centerY - chapH * 0.5), chapW, chapH);

    self.skipForwardButton.frame = CGRectMake(CGRectGetMaxX(self.playPauseButton.frame) + gap,
                                              floor(centerY - skipH * 0.5), skipW, skipH);
    self.nextChapterButton.frame = CGRectMake(CGRectGetMaxX(self.skipForwardButton.frame) + gap,
                                              floor(centerY - chapH * 0.5), chapW, chapH);
}

- (void)layoutSecondaryRowInRect:(CGRect)rect {
    CGFloat gap = 8.0;
    CGFloat h = fmax(44.0, rect.size.height);
    CGFloat btnW = floor((rect.size.width - gap * 3.0) / 4.0);
    self.speedButton.frame     = CGRectMake(rect.origin.x, rect.origin.y, btnW, h);
    self.sleepButton.frame     = CGRectMake(rect.origin.x + (btnW + gap), rect.origin.y, btnW, h);
    self.addNoteButton.frame   = CGRectMake(rect.origin.x + (btnW + gap) * 2.0, rect.origin.y, btnW, h);
    self.notesListButton.frame = CGRectMake(rect.origin.x + (btnW + gap) * 3.0, rect.origin.y,
                                            rect.size.width - (btnW + gap) * 3.0, h);
}

#pragma mark - Sync UI From Shared Session

- (void)handleSessionStateChanged:(NSNotification *)note {
    (void)note;
    [self syncFullUIFromSession];
}

- (void)handleSessionTimeChanged:(NSNotification *)note {
    (void)note;
    if (!self.isScrubbing) {
        [self updateTimeAndChapterUIWithSeconds:self.session.currentSeconds];
    }
    [self updateSleepButtonTitle];
}

- (void)syncFullUIFromSession {
    K93AudiobookSession *s = self.session;
    K93Book *b = s.book ?: self.book;
    K93AudiobookDocument *doc = s.document;

    self.titleLabel.text = b.title.length > 0 ? b.title : (doc.title.length > 0 ? doc.title : @"Audiobook");
    self.authorLabel.text = b.author.length > 0
        ? b.author
        : (doc.author.length > 0 ? doc.author : K93BookFormatBadgeTitle(b.format));
    self.coverImageView.image = s.coverImage;

    BOOL hasChapters = (doc.chapters.count > 0);
    self.prevChapterButton.enabled = hasChapters;
    self.nextChapterButton.enabled = hasChapters;
    self.chaptersBarItem.enabled = hasChapters;
    [self refreshPairedBookNavigationItems];

    if (hasChapters) {
        self.drawerHeaderLabel.text = [NSString stringWithFormat:@"Chapters (%lu)", (unsigned long)doc.chapters.count];
    } else {
        self.drawerHeaderLabel.text = @"Chapters";
    }

    self.playPauseButton.enabled = s.hasActiveBook;
    [self.playPauseButton setTitle:(s.isPlaying ? @"Pause" : @"Play") forState:UIControlStateNormal];

    [self updateSpeedButtonTitle];
    [self updateSleepButtonTitle];
    [self updateNotesButtonTitle];
    [self updateTimeAndChapterUIWithSeconds:s.currentSeconds];
    [self.chapterTableView reloadData];
}

- (void)updateSpeedButtonTitle {
    NSString *title = [NSString stringWithFormat:@"%.2gx", self.session.playbackRate];
    [self.speedButton setTitle:title forState:UIControlStateNormal];
}

- (void)updateSleepButtonTitle {
    K93AudiobookSession *s = self.session;
    NSString *title = @"Sleep: Off";
    if (s.isSleepFading) {
        title = @"Fading...";
    } else if (s.sleepTimerMode == K93AudioSleepTimerEndOfChapter) {
        double rem = [s currentChapterRemainingSeconds];
        title = (rem > 0.5)
            ? [NSString stringWithFormat:@"Ch %@", K93FormatDurationSeconds(rem)]
            : @"End Ch.";
    } else if (s.sleepFireDate != nil) {
        NSTimeInterval rem = [s.sleepFireDate timeIntervalSinceNow];
        if (rem < 0.0) rem = 0.0;
        title = [NSString stringWithFormat:@"%@", K93FormatDurationSeconds(rem)];
    }
    [self.sleepButton setTitle:title forState:UIControlStateNormal];
}

- (void)updateNotesButtonTitle {
    NSUInteger count = 0;
    if (self.session.book.bookId > 0) {
        count = [[K93Database sharedDatabase] audioNotesForBookId:self.session.book.bookId].count;
    }
    NSString *title = (count > 0)
        ? [NSString stringWithFormat:@"Notes (%lu)", (unsigned long)count]
        : @"Notes";
    [self.notesListButton setTitle:title forState:UIControlStateNormal];
}

- (void)updateTimeAndChapterUIWithSeconds:(double)seconds {
    double dur = self.session.durationSeconds;
    double clamped = fmax(0.0, (dur > 0.0) ? fmin(seconds, dur) : seconds);
    double rem = (dur > clamped) ? (dur - clamped) : 0.0;
    double pct = (dur > 0.0) ? (clamped / dur) : 0.0;

    if (!self.isScrubbing) {
        self.scrubberSlider.value = (float)pct;
    }
    NSString *tsStr = K93FormatDurationSeconds(clamped);
    self.elapsedLabel.text = tsStr;
    self.remainingLabel.text = [NSString stringWithFormat:@"-%@", K93FormatDurationSeconds(rem)];
    self.progressMetaLabel.text = [NSString stringWithFormat:@"%.0f%% | %@",
                                   pct * 100.0, K93FormatDurationSeconds(dur)];

    /* One-tap timestamped audio note button dynamically displays "+ MM:SS" */
    [self.addNoteButton setTitle:[NSString stringWithFormat:@"+ %@", tsStr] forState:UIControlStateNormal];

    K93AudiobookDocument *doc = self.session.document;
    NSInteger chapIdx = doc ? [doc chapterIndexAtTime:clamped] : -1;
    if (chapIdx >= 0 && (NSUInteger)chapIdx < doc.chapters.count) {
        K93AudioChapter *ch = doc.chapters[(NSUInteger)chapIdx];
        NSString *pill = [NSString stringWithFormat:@"%ld/%lu  %@",
                          (long)(chapIdx + 1),
                          (unsigned long)doc.chapters.count,
                          ch.title ?: @"Chapter"];
        [self.chapterPillButton setTitle:pill forState:UIControlStateNormal];
    } else {
        [self.chapterPillButton setTitle:@"Full Audiobook" forState:UIControlStateNormal];
    }

    if (self.drawerVisible && chapIdx != self.lastHighlightedChapterIndex) {
        self.lastHighlightedChapterIndex = chapIdx;
        [self.chapterTableView reloadData];
    }
}

#pragma mark - Transport & Action Handlers

- (void)playPauseTapped {
    [self.session togglePlayPause];
}

- (void)skipBackTapped {
    [self.session skipBackward:15.0];
}

- (void)skipForwardTapped {
    [self.session skipForward:30.0];
}

- (void)previousChapterTapped {
    [self.session previousChapter];
}

- (void)nextChapterTapped {
    [self.session nextChapter];
}

- (void)scrubberTouchDown:(UISlider *)sender {
    (void)sender;
    self.isScrubbing = YES;
}

- (void)scrubberValueChanged:(UISlider *)sender {
    double secs = (double)sender.value * self.session.durationSeconds;
    [self updateTimeAndChapterUIWithSeconds:secs];
}

- (void)scrubberTouchUp:(UISlider *)sender {
    double secs = (double)sender.value * self.session.durationSeconds;
    self.isScrubbing = NO;
    [self.session seekToSeconds:secs persist:YES];
}

- (void)speedButtonTapped:(UIButton *)sender {
    K93Theme *theme = [K93Theme currentGlobalTheme];
    NSArray<NSNumber *> *rates = @[@0.75f, @1.0f, @1.25f, @1.5f, @1.75f, @2.0f];
    float current = self.session.playbackRate;
    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;
    for (NSNumber *r in rates) {
        float val = r.floatValue;
        NSString *label = [NSString stringWithFormat:@"%.2gx", val];
        BOOL isCur = (fabsf(val - current) < 0.01f);
        [actions addObject:[K93MenuAction actionWithTitle:label
                                                 subtitle:nil
                                               detailText:nil
                                                 iconName:@"clock"
                                                    style:K93MenuActionStyleDefault
                                                  checked:isCur
                                                  handler:^{
            [weakSelf.session setPlaybackRate:val persist:YES];
        }]];
    }
    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];
    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"Playback Speed"
                                     message:@"Saved per audiobook (TimeDomain voice pitch)"
                                     actions:actions
                                  sourceView:sender
                                  sourceRect:sender.bounds
                                       theme:theme];
}

- (void)sleepButtonTapped:(UIButton *)sender {
    K93Theme *theme = [K93Theme currentGlobalTheme];
    K93AudioSleepTimerMode curMode = self.session.sleepTimerMode;
    NSMutableArray<K93MenuAction *> *actions = [NSMutableArray array];
    __weak typeof(self) weakSelf = self;

    [actions addObject:[K93MenuAction actionWithTitle:@"Off"
                                             subtitle:nil
                                           detailText:nil
                                             iconName:@"close"
                                                style:K93MenuActionStyleDefault
                                              checked:(curMode == K93AudioSleepTimerOff)
                                              handler:^{
        [weakSelf.session setSleepMode:K93AudioSleepTimerOff];
    }]];
    [actions addObject:[K93MenuAction actionWithTitle:@"10 minutes"
                                             subtitle:nil
                                           detailText:nil
                                             iconName:@"clock"
                                                style:K93MenuActionStyleDefault
                                              checked:(curMode == K93AudioSleepTimer10Min)
                                              handler:^{
        [weakSelf.session setSleepMode:K93AudioSleepTimer10Min];
    }]];
    [actions addObject:[K93MenuAction actionWithTitle:@"15 minutes"
                                             subtitle:nil
                                           detailText:nil
                                             iconName:@"clock"
                                                style:K93MenuActionStyleDefault
                                              checked:(curMode == K93AudioSleepTimer15Min)
                                              handler:^{
        [weakSelf.session setSleepMode:K93AudioSleepTimer15Min];
    }]];
    [actions addObject:[K93MenuAction actionWithTitle:@"30 minutes"
                                             subtitle:nil
                                           detailText:nil
                                             iconName:@"clock"
                                                style:K93MenuActionStyleDefault
                                              checked:(curMode == K93AudioSleepTimer30Min)
                                              handler:^{
        [weakSelf.session setSleepMode:K93AudioSleepTimer30Min];
    }]];
    [actions addObject:[K93MenuAction actionWithTitle:@"45 minutes"
                                             subtitle:nil
                                           detailText:nil
                                             iconName:@"clock"
                                                style:K93MenuActionStyleDefault
                                              checked:(curMode == K93AudioSleepTimer45Min)
                                              handler:^{
        [weakSelf.session setSleepMode:K93AudioSleepTimer45Min];
    }]];
    [actions addObject:[K93MenuAction actionWithTitle:@"60 minutes"
                                             subtitle:nil
                                           detailText:nil
                                             iconName:@"clock"
                                                style:K93MenuActionStyleDefault
                                              checked:(curMode == K93AudioSleepTimer60Min)
                                              handler:^{
        [weakSelf.session setSleepMode:K93AudioSleepTimer60Min];
    }]];
    if (self.session.document.chapters.count > 0 || self.session.durationSeconds > 1.0) {
        NSString *eocTitle = (self.session.document.chapters.count > 0) ? @"End of chapter" : @"End of track";
        [actions addObject:[K93MenuAction actionWithTitle:eocTitle
                                                 subtitle:nil
                                               detailText:nil
                                                 iconName:@"chapters"
                                                    style:K93MenuActionStyleDefault
                                                  checked:(curMode == K93AudioSleepTimerEndOfChapter)
                                                  handler:^{
            [weakSelf.session setSleepMode:K93AudioSleepTimerEndOfChapter];
        }]];
    }
    [actions addObject:[K93MenuAction actionWithTitle:@"Custom..."
                                             subtitle:(curMode == K93AudioSleepTimerCustom && self.session.customSleepMinutes > 0)
                                                 ? [NSString stringWithFormat:@"%ld minutes", (long)self.session.customSleepMinutes]
                                                 : nil
                                           detailText:nil
                                             iconName:@"moon"
                                                style:K93MenuActionStyleDefault
                                              checked:(curMode == K93AudioSleepTimerCustom)
                                              handler:^{
        [weakSelf promptCustomSleepMinutes];
    }]];
    [actions addObject:[K93MenuAction cancelActionWithTitle:@"Cancel" handler:nil]];

    [K93ThemedMenuController presentMenuFrom:self
                                       title:@"Sleep Timer"
                                     message:@"Saves a Sleep timer start bookmark and fades out over the final 15 seconds."
                                     actions:actions
                                  sourceView:sender
                                  sourceRect:sender.bounds
                                       theme:theme];
}

- (void)promptCustomSleepMinutes {
    NSInteger lastCustom = [[NSUserDefaults standardUserDefaults] integerForKey:kK93AudioCustomSleepMinsKey];
    if (lastCustom < 1 || lastCustom > 240) {
        lastCustom = (self.session.customSleepMinutes >= 1 && self.session.customSleepMinutes <= 240)
            ? self.session.customSleepMinutes
            : 20;
    }

    K93Theme *theme = [K93Theme currentGlobalTheme];
    __weak typeof(self) weakSelf = self;
    [K93ThemedNumberPickerController presentNumberPickerFrom:self
                                                       title:@"Custom Sleep Timer"
                                                     message:@"Select duration (1 to 240 minutes). Fades over final 15s."
                                                minimumValue:1
                                                maximumValue:240
                                                initialValue:lastCustom
                                                 stepperStep:5
                                                   unitLabel:@"minutes"
                                                confirmTitle:@"Start"
                                                       theme:theme
                                                   onConfirm:^(NSInteger mins) {
        NSInteger clamped = MAX(1, MIN(240, mins));
        [weakSelf.session setCustomSleepMinutes:clamped];
    }];
}

- (void)addAudioNoteTapped {
    if (!self.session.hasActiveBook || self.session.book.bookId <= 0) return;

    double capturedTs = self.session.currentSeconds;
    NSInteger capturedChap = MAX(0, self.session.currentChapterIndex);
    NSString *capturedChapTitle = [self.session currentChapterTitle];
    NSString *tsStr = K93FormatDurationSeconds(capturedTs);

    NSString *msg = capturedChapTitle.length > 0
        ? [NSString stringWithFormat:@"%@ | %@", tsStr, capturedChapTitle]
        : [NSString stringWithFormat:@"Timestamp %@", tsStr];

    K93Theme *theme = [K93Theme currentGlobalTheme];
    K93PromptFieldConfig *cfg = [K93PromptFieldConfig fieldWithPlaceholder:@"Type note (leave blank for quick timestamp)..."
                                                               initialText:nil
                                                              keyboardType:UIKeyboardTypeDefault];
    cfg.autocapitalizationType = UITextAutocapitalizationTypeSentences;
    cfg.clearButtonMode = UITextFieldViewModeWhileEditing;

    K93ThemedPromptController *prompt = [[K93ThemedPromptController alloc] initWithTitle:@"Add Audio Note"
                                                                                 message:msg
                                                                                  fields:@[cfg]
                                                                            confirmTitle:@"Save"
                                                                             cancelTitle:@"Cancel"
                                                                                   theme:theme];
    __weak typeof(self) weakSelf = self;
    prompt.onSubmit = ^(NSArray<NSString *> *values) {
        NSString *text = values.firstObject ?: @"";
        [weakSelf.session addAudioNoteAtSeconds:capturedTs
                                   chapterIndex:capturedChap
                                   chapterTitle:capturedChapTitle
                                           text:text];
        [weakSelf updateNotesButtonTitle];
    };
    [prompt presentFromViewController:self];
}

- (void)openNotesAndBookmarksSheet {
    K93AudiobookSession *s = self.session;
    K93Book *b = s.book ?: self.book;
    K93Database *db = [K93Database sharedDatabase];

    NSMutableArray<K93TOCItem *> *tocItems = [NSMutableArray array];
    for (K93AudioChapter *ch in s.document.chapters) {
        K93TOCItem *item = [[K93TOCItem alloc] init];
        item.title = ch.title.length > 0 ? ch.title : [NSString stringWithFormat:@"Chapter %ld", (long)(ch.index + 1)];
        item.chapterIndex = ch.index;
        item.pageIndex = (NSInteger)llround(ch.startSeconds);
        item.level = 0;
        [tocItems addObject:item];
    }

    NSArray<K93Bookmark *> *bms = (b.bookId > 0) ? [db bookmarksForBookId:b.bookId] : @[];
    NSArray<K93AudioNote *> *notes = (b.bookId > 0) ? [db audioNotesForBookId:b.bookId] : @[];

    K93TOCBookmarksViewController *vc =
        [[K93TOCBookmarksViewController alloc] initWithTOCItems:tocItems
                                                      bookmarks:bms
                                                     highlights:@[]
                                                     audioNotes:notes
                                                  searchEnabled:NO];
    vc.isAudiobookMode = YES;
    vc.theme = [K93Theme currentGlobalTheme];
    vc.currentChapterIndex = s.currentChapterIndex;
    vc.initialSegmentIndex = (notes.count > 0) ? 2 : (bms.count > 0 ? 1 : 0);

    __weak typeof(self) weakSelf = self;
    vc.onSelectTOCItem = ^(K93TOCItem *item) {
        if (item.chapterIndex >= 0 && (NSUInteger)item.chapterIndex < s.document.chapters.count) {
            K93AudioChapter *ch = s.document.chapters[(NSUInteger)item.chapterIndex];
            [s seekToSeconds:ch.startSeconds persist:YES];
        } else if (item.pageIndex >= 0) {
            [s seekToSeconds:(double)item.pageIndex persist:YES];
        }
    };
    vc.onSelectBookmark = ^(K93Bookmark *bm) {
        double target = (bm.timestampSeconds >= 0.0) ? bm.timestampSeconds : (double)bm.pageIndex;
        [s seekToSeconds:target persist:YES];
    };
    vc.onDeleteBookmark = ^(K93Bookmark *bm) {
        [db deleteBookmarkWithId:bm.bookmarkId];
    };
    vc.onSelectAudioNote = ^(K93AudioNote *an) {
        [s seekToSeconds:an.timestampSeconds persist:YES];
    };
    vc.onDeleteAudioNote = ^(K93AudioNote *an) {
        [db deleteAudioNoteWithId:an.noteId];
        [weakSelf updateNotesButtonTitle];
    };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Remote Controls & Lifecycle Forwarding

- (void)remoteControlReceivedWithEvent:(UIEvent *)event {
    [self handleRemoteControlEvent:event];
}

- (void)handleRemoteControlEvent:(UIEvent *)event {
    [self.session handleRemoteControlEvent:event];
}

- (void)persistCurrentProgress {
    [self.session persistCurrentProgress];
}

#pragma mark - Chapter Drawer

- (void)toggleChapterDrawer {
    if (self.session.document.chapters.count == 0) return;
    if (self.drawerVisible) {
        [self hideChapterDrawer];
    } else {
        [self showChapterDrawer];
    }
}

- (void)showChapterDrawer {
    if (self.drawerVisible) return;
    self.drawerVisible = YES;
    self.drawerBackdropView.hidden = NO;
    self.drawerPanelView.hidden = NO;
    [self.chapterTableView reloadData];

    NSInteger curIdx = self.session.currentChapterIndex;
    if (curIdx >= 0 && (NSUInteger)curIdx < self.session.document.chapters.count) {
        NSIndexPath *ip = [NSIndexPath indexPathForRow:curIdx inSection:0];
        [self.chapterTableView scrollToRowAtIndexPath:ip
                                     atScrollPosition:UITableViewScrollPositionMiddle
                                             animated:NO];
    }

    [UIView animateWithDuration:0.24 animations:^{
        self.drawerBackdropView.alpha = 1.0;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    }];
}

- (void)hideChapterDrawer {
    if (!self.drawerVisible) return;
    self.drawerVisible = NO;
    [UIView animateWithDuration:0.22 animations:^{
        self.drawerBackdropView.alpha = 0.0;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    } completion:^(BOOL finished) {
        (void)finished;
        if (!self.drawerVisible) {
            self.drawerBackdropView.hidden = YES;
            self.drawerPanelView.hidden = YES;
        }
    }];
}

#pragma mark - UITableViewDataSource & UITableViewDelegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)self.session.document.chapters.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *const cellId = @"K93AudioChapterCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellId];
    }

    K93Theme *theme = [K93Theme currentGlobalTheme];
    K93AudioChapter *ch = self.session.document.chapters[(NSUInteger)indexPath.row];
    BOOL isCurrent = (indexPath.row == self.session.currentChapterIndex);

    cell.backgroundColor = isCurrent ? theme.libraryChipBackgroundColor : theme.elevatedColor;
    cell.textLabel.text = [NSString stringWithFormat:@"%ld. %@", (long)(indexPath.row + 1), ch.title ?: @"Chapter"];
    cell.textLabel.font = [UIFont systemFontOfSize:14.0 weight:(isCurrent ? UIFontWeightSemibold : UIFontWeightRegular)];
    cell.textLabel.textColor = isCurrent ? theme.accentColor : theme.inkColor;

    NSString *startStr = K93FormatDurationSeconds(ch.startSeconds);
    NSString *durStr = K93FormatDurationSeconds(ch.durationSeconds);
    cell.detailTextLabel.text = [NSString stringWithFormat:@"Start %@ | Length %@", startStr, durStr];
    cell.detailTextLabel.font = [UIFont fontWithName:@"Menlo-Regular" size:11.0] ?: [UIFont systemFontOfSize:11.0];
    cell.detailTextLabel.textColor = theme.mutedColor;
    cell.accessoryType = isCurrent ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.tintColor = theme.accentColor;

    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ((NSUInteger)indexPath.row < self.session.document.chapters.count) {
        K93AudioChapter *ch = self.session.document.chapters[(NSUInteger)indexPath.row];
        [self.session seekToSeconds:ch.startSeconds persist:YES];
        if (!self.session.isPlaying) {
            [self.session play];
        }
        [self hideChapterDrawer];
    }
}

@end

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import "K93BookModel.h"

@class K93AudiobookDocument;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const K93AudiobookSessionStateDidChangeNotification;
FOUNDATION_EXPORT NSString *const K93AudiobookSessionTimeDidChangeNotification;

typedef NS_ENUM(NSInteger, K93AudioSleepTimerMode) {
    K93AudioSleepTimerOff          = 0,
    K93AudioSleepTimer10Min        = 1,
    K93AudioSleepTimer15Min        = 2,
    K93AudioSleepTimer30Min        = 3,
    K93AudioSleepTimer45Min        = 4,
    K93AudioSleepTimer60Min        = 5,
    K93AudioSleepTimerEndOfChapter = 6,
    K93AudioSleepTimerCustom       = 7
};

/*
 * Persistent singleton audiobook playback engine powered by AVPlayer + AVPlayerItem
 * with AVAudioTimePitchAlgorithmTimeDomain, per-book SQLite playback_rate,
 * 15s quadratic dispatch_source_t sleep timer fade + rolling pre-sleep bookmark,
 * smart pause rewind (3s for 30s-10m, 10s for >10m), timestamped audio notes,
 * and iOS 8 AVAudioSession hygiene (detach AVPlayerItem before setActive:NO).
 */
@interface K93AudiobookSession : NSObject

@property (nonatomic, strong, readonly, nullable) K93Book *book;
@property (nonatomic, strong, readonly, nullable) K93AudiobookDocument *document;
@property (nonatomic, strong, readonly, nullable) AVPlayer *player;
@property (nonatomic, strong, readonly, nullable) AVPlayerItem *playerItem;
@property (nonatomic, strong, readonly, nullable) UIImage *coverImage;

@property (nonatomic, assign, readonly) BOOL hasActiveBook;
@property (nonatomic, assign, readonly) BOOL isPlaying;
@property (nonatomic, assign, readonly) float playbackRate;
@property (nonatomic, assign, readonly) double currentSeconds;
@property (nonatomic, assign, readonly) double durationSeconds;
@property (nonatomic, assign, readonly) NSInteger currentChapterIndex;
@property (nonatomic, assign, readonly) K93AudioSleepTimerMode sleepTimerMode;
@property (nonatomic, assign, readonly) NSInteger customSleepMinutes;
@property (nonatomic, assign, readonly) double sleepTargetEndSeconds;
@property (nonatomic, strong, readonly, nullable) NSDate *sleepFireDate;
@property (nonatomic, assign, readonly) BOOL isSleepFading;
@property (nonatomic, assign, readonly) NSTimeInterval lastPauseTimestamp;
@property (nonatomic, copy, readonly, nullable) NSString *lastErrorMessage;

+ (instancetype)sharedSession;
+ (void)configurePlaybackAudioSession;

/* Pure math helpers (also verifiable in --self-test) */
+ (double)smartPauseRewindSecondsForPauseDuration:(NSTimeInterval)pauseDuration;
+ (float)quadraticFadeVolumeForProgress:(double)progress;
+ (double)chapterEndSecondsForChapters:(nullable NSArray *)chapters
                                atTime:(double)currentSeconds
                         trackDuration:(double)trackDuration;

- (BOOL)loadBook:(K93Book *)book;
- (void)play;
- (void)pauseAndSave:(BOOL)shouldSave;
- (void)togglePlayPause;
- (void)seekToSeconds:(double)targetSeconds persist:(BOOL)shouldPersist;
- (void)skipBackward:(double)seconds;
- (void)skipForward:(double)seconds;
- (void)previousChapter;
- (void)nextChapter;
- (void)setPlaybackRate:(float)rate persist:(BOOL)shouldPersist;
- (void)setSleepMode:(K93AudioSleepTimerMode)mode;
- (void)setCustomSleepMinutes:(NSInteger)minutes;
- (void)startSleepFadeOutNow;
- (void)startSleepFadeOutWithDuration:(NSTimeInterval)durationSeconds;
- (void)cancelSleepFadeOut;

- (nullable K93AudioNote *)addAudioNoteWithText:(NSString *)noteText;
- (nullable K93AudioNote *)addAudioNoteAtSeconds:(double)timestampSeconds
                                    chapterIndex:(NSInteger)chapterIndex
                                    chapterTitle:(nullable NSString *)chapterTitle
                                            text:(NSString *)noteText;
- (double)currentChapterEndSeconds;
- (double)currentChapterRemainingSeconds;
- (NSString *)currentChapterTitle;

- (void)handleRemoteControlEvent:(UIEvent *)event;
- (void)persistCurrentProgress;
- (void)closeSession;

@end

@interface K93AudioPlayerViewController : UIViewController

@property (nonatomic, strong, readonly) K93Book *book;
@property (nonatomic, assign, readonly) BOOL isPlaying;
@property (nonatomic, assign, readonly) float playbackRate;
@property (nonatomic, assign, readonly) K93AudioSleepTimerMode sleepTimerMode;

- (instancetype)initWithBook:(K93Book *)book;
+ (UINavigationController *)modalSheetNavigationControllerForBook:(K93Book *)book;

+ (nullable instancetype)activePlayer;
+ (void)configurePlaybackAudioSession;

- (void)handleRemoteControlEvent:(UIEvent *)event;
- (void)persistCurrentProgress;
- (void)promptCustomSleepMinutes;

@end

NS_ASSUME_NONNULL_END

#import <UIKit/UIKit.h>
#import "K93BookModel.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, K93AudioSleepTimerMode) {
    K93AudioSleepTimerOff          = 0,
    K93AudioSleepTimer15Min        = 1,
    K93AudioSleepTimer30Min        = 2,
    K93AudioSleepTimer60Min        = 3,
    K93AudioSleepTimerEndOfChapter = 4
};

@interface K93AudioPlayerViewController : UIViewController

@property (nonatomic, strong, readonly) K93Book *book;
@property (nonatomic, assign, readonly) BOOL isPlaying;
@property (nonatomic, assign, readonly) float playbackRate;
@property (nonatomic, assign, readonly) K93AudioSleepTimerMode sleepTimerMode;

- (instancetype)initWithBook:(K93Book *)book;

+ (nullable instancetype)activePlayer;
+ (void)configurePlaybackAudioSession;

- (void)handleRemoteControlEvent:(UIEvent *)event;
- (void)persistCurrentProgress;

@end

NS_ASSUME_NONNULL_END

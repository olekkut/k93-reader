#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface K93AudioChapter : NSObject <NSCopying>
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) double startSeconds;
@property (nonatomic, assign) double durationSeconds;
@property (nonatomic, assign, readonly) double endSeconds;
@end

/*
 * Native AVFoundation audiobook reader for .m4b and .mp3 files.
 * Uses AVURLAsset with AVURLAssetPreferPreciseDurationAndTimingKey:@NO so even
 * large audiobooks (250+ MB .m4b) open with minimal RAM and zero full-file buffering.
 */
@interface K93AudiobookDocument : NSObject

@property (nonatomic, copy, readonly) NSString *filePath;
@property (nonatomic, strong, readonly) AVURLAsset *asset;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *author;
@property (nonatomic, copy, readonly) NSString *album;
@property (nonatomic, assign, readonly) double durationSeconds;
@property (nonatomic, copy, readonly) NSArray<K93AudioChapter *> *chapters;
@property (nonatomic, strong, readonly, nullable) NSData *artworkData;

- (nullable instancetype)initWithFilePath:(NSString *)filePath;
- (nullable instancetype)initWithFilePath:(NSString *)filePath loadArtwork:(BOOL)loadArtwork;

- (nullable K93AudioChapter *)chapterAtTime:(double)seconds;
- (NSInteger)chapterIndexAtTime:(double)seconds;

/* Updates track duration & last chapter's duration when AVPlayerItem reports duration lazily. */
- (void)updateDurationSecondsIfNeeded:(double)durationSeconds;

/* Fast metadata + optional embedded artwork extraction for library indexing. */
+ (nullable NSDictionary<NSString *, id> *)extractMetadataAtPath:(NSString *)filePath
                                                     artworkData:(NSData * _Nullable * _Nullable)outArtworkData;

@end

NS_ASSUME_NONNULL_END

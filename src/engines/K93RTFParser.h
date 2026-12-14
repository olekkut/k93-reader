#import <Foundation/Foundation.h>
#import "K93BookModel.h"

/*
 * Low-RAM streaming RTF parser backed by pure C99 K93RTFCore.
 * Reads files strictly in 64 KB chunks via fread(), skipping \pict/\object/\fonttbl/
 * \stylesheet in O(1) RAM and splitting long books into ~32 KB virtual K93TextChapters
 * so CoreText pagination stays instant and Peak RSS remains low on iPad 2 (512 MB RAM).
 */
@interface K93RTFParser : NSObject

+ (K93TextDocument *)parseRTFAtPath:(NSString *)filePath error:(NSError **)error;
+ (K93TextDocument *)parseRTFAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error;

/*
 * Fast metadata-only scan (stops early after \info or 256 KB).
 * Returned dictionary keys: @"title", @"author", @"language".
 */
+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData;

@end

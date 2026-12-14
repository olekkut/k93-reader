#import <Foundation/Foundation.h>
#import "K93BookModel.h"

/*
 * Native HTML / HTM parser for K93Reader.
 * Uses K93TextEncoding for automatic charset detection (UTF-8, Windows-1251,
 * Windows-1250, KOI8-R, Windows-1252, ISO-8859-1/2, <meta charset>).
 * Also provides parseHTMLFragment:baseHref: for reuse by K93MOBIParser.
 */
@interface K93HTMLParser : NSObject

+ (K93TextDocument *)parseHTMLAtPath:(NSString *)filePath error:(NSError **)error;
+ (K93TextDocument *)parseHTMLAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error;
+ (K93TextDocument *)parseHTMLString:(NSString *)html title:(NSString *)title;
+ (NSArray<K93TextBlock *> *)parseHTMLFragment:(NSString *)html baseHref:(NSString *)baseHref;

/*
 * Fast metadata extraction for library indexing.
 * Returned dictionary keys: @"title", @"author", @"language".
 */
+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData;

@end

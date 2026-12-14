#import <Foundation/Foundation.h>
#import "K93BookModel.h"

/*
 * Native FictionBook2 (.fb2 and .fb2.zip) parser.
 * Supports UTF-8, Windows-1251 (Cyrillic), KOI8-R, Windows-1250 (Polish),
 * UTF-16LE/BE via K93TextEncoding, <description><title-info> metadata,
 * memory-conscious lazy <binary> base64 cover & inline image decoding,
 * nested <section> TOC & chapters, and automatic chunking of huge sections.
 */
@interface K93FB2Parser : NSObject

+ (K93TextDocument *)parseFB2AtPath:(NSString *)filePath error:(NSError **)error;
+ (K93TextDocument *)parseFB2AtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error;

/*
 * Fast metadata + cover-only extraction for library indexing.
 * Returned dictionary keys: @"title", @"author", @"language".
 */
+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData;

@end

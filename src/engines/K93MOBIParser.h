#import <Foundation/Foundation.h>
#import "K93BookModel.h"

/*
 * Native MOBI / PRC / AZW parser powered by K93MOBICore (C99) and K93HTMLParser.
 * Supports PalmDB/PalmDOC uncompressed, PalmDOC LZ77, and HuffCDIC compression,
 * EXTH metadata & cover image extraction, trailing extra_data_flags stripping,
 * UTF-8 / Windows-1252 / auto-detected Windows-1251 Cyrillic text, chapter splitting,
 * TOC generation, and lazy inline image loading from PDB image records.
 */
@interface K93MOBIParser : NSObject

+ (K93TextDocument *)parseMOBIAtPath:(NSString *)filePath error:(NSError **)error;
+ (K93TextDocument *)parseMOBIAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error;

/*
 * Fast header + EXTH + cover-only extraction for library indexing (does not decompress text).
 * Returned dictionary keys: @"title", @"author", @"language".
 */
+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData;

@end

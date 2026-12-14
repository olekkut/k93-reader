#import <Foundation/Foundation.h>
#import "K93BookModel.h"

/*
 * Native OOXML (.docx) parser powered by embedded miniz.
 * Extracts docProps/core.xml metadata, docProps/thumbnail.* cover (if present),
 * word/styles.xml heading mappings, word/_rels/document.xml.rels relationships,
 * and word/document.xml paragraphs, headings, bold/italic/underline/code runs,
 * line breaks, tabs, list items, hyperlinks, and lazy-loaded inline images.
 */
@interface K93DOCXParser : NSObject

+ (K93TextDocument *)parseDOCXAtPath:(NSString *)filePath error:(NSError **)error;
+ (K93TextDocument *)parseDOCXAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error;

/*
 * Fast metadata + thumbnail extraction for library indexing.
 * Returned dictionary keys: @"title", @"author", @"language".
 */
+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData;

@end

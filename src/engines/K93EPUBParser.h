#import <Foundation/Foundation.h>
#import "K93BookModel.h"

/*
 * Native EPUB2 / EPUB3 parser powered by embedded miniz.
 * Parses META-INF/container.xml -> OPF metadata/manifest/spine/cover ->
 * NCX (toc.ncx) & EPUB3 nav.xhtml TOC -> structured XHTML chapters
 * (headings, paragraphs, bold/italic, blockquotes, lists, code/pre, inline images,
 * HTML entities, full UTF-8 including Polish/European diacritics).
 */
@interface K93EPUBParser : NSObject

+ (K93TextDocument *)parseEPUBAtPath:(NSString *)filePath error:(NSError **)error;
+ (K93TextDocument *)parseEPUBAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error;

/*
 * Fast metadata + cover-only extraction for library indexing (does not parse all chapters).
 * Returned dictionary keys: @"title", @"author", @"language".
 */
+ (NSDictionary *)extractMetadataAtPath:(NSString *)filePath coverData:(NSData **)outCoverData;

@end

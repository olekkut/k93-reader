#import <Foundation/Foundation.h>
#import "K93BookModel.h"

/*
 * Markdown and plain-text parser producing the unified K93TextDocument model
 * for K93CoreTextPaginator. Supports UTF-8 with automatic Windows-1250 fallback.
 */
@interface K93MarkupParser : NSObject

+ (K93TextDocument *)parseMarkdownAtPath:(NSString *)filePath error:(NSError **)error;
+ (K93TextDocument *)parseMarkdownAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error;
+ (K93TextDocument *)parseMarkdownString:(NSString *)markdown title:(NSString *)title;

+ (K93TextDocument *)parsePlainTextAtPath:(NSString *)filePath error:(NSError **)error;
+ (K93TextDocument *)parsePlainTextAtPath:(NSString *)filePath targetChapter:(NSInteger)targetChapter error:(NSError **)error;
+ (K93TextDocument *)parsePlainTextString:(NSString *)text title:(NSString *)title;

/* Decodes raw bytes as UTF-8 if valid, otherwise falls back to Windows-1250. */
+ (NSString *)decodeTextDataWithUTF8OrWin1250:(NSData *)data;

@end

#import <Foundation/Foundation.h>
#include <stddef.h>
#include <stdint.h>

/*
 * Shared text encoding detection & decoding engine for K93Reader.
 * Supports UTF-8 (with/without BOM), UTF-16LE/BE, XML <?xml encoding="..."?>,
 * HTML <meta charset=...> / http-equiv, plus byte-frequency heuristics for
 * Windows-1251 (Cyrillic), KOI8-R (Cyrillic), Windows-1250 (Polish/Central European),
 * Windows-1252 (Western European), ISO-8859-1, and ISO-8859-2.
 */
@interface K93TextEncoding : NSObject

+ (NSStringEncoding)detectEncodingForData:(NSData *)data;
+ (NSString *)decodeData:(NSData *)data declaredCharset:(NSString *)charsetName;
+ (NSString *)decodeData:(NSData *)data;
+ (NSStringEncoding)encodingFromCharsetName:(NSString *)charsetName;
+ (NSString *)decodeBytes:(const uint8_t *)bytes length:(size_t)length codepage:(int)codepage; /* 65001, 1251, 1250, 1252, 20866 (KOI8-R), 28591, 28592 */

@end

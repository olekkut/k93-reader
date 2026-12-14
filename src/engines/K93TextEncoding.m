#import "K93TextEncoding.h"
#import "K93TextEncodingCore.h"
#import <CoreFoundation/CoreFoundation.h>
#import <stdlib.h>

@implementation K93TextEncoding

+ (NSStringEncoding)nsEncodingFromCodepage:(int)codepage {
    switch (codepage) {
        case K93CodepageUTF8:
            return NSUTF8StringEncoding;
        case K93CodepageUTF16LE:
            return NSUTF16LittleEndianStringEncoding;
        case K93CodepageUTF16BE:
            return NSUTF16BigEndianStringEncoding;
        case K93CodepageWindows1250:
            return NSWindowsCP1250StringEncoding;
        case K93CodepageWindows1251:
            return NSWindowsCP1251StringEncoding;
        case K93CodepageWindows1252:
            return NSWindowsCP1252StringEncoding;
        case K93CodepageKOI8R:
            return CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingKOI8_R);
        case K93CodepageISO8859_1:
            return NSISOLatin1StringEncoding;
        case K93CodepageISO8859_2:
            return NSISOLatin2StringEncoding;
        default:
            return NSUTF8StringEncoding;
    }
}

+ (NSStringEncoding)detectEncodingForData:(NSData *)data {
    if (data.length == 0) return NSUTF8StringEncoding;
    int cp = k93_detect_codepage((const uint8_t *)data.bytes, data.length);
    return [self nsEncodingFromCodepage:cp];
}

+ (NSStringEncoding)encodingFromCharsetName:(NSString *)charsetName {
    if (charsetName.length == 0) return 0;
    int cp = k93_codepage_from_charset_name(charsetName.UTF8String);
    if (cp == K93CodepageUnknown) return 0;
    return [self nsEncodingFromCodepage:cp];
}

+ (NSString *)decodeBytes:(const uint8_t *)bytes length:(size_t)length codepage:(int)codepage {
    if (bytes == NULL || length == 0) return @"";
    size_t outLen = 0;
    char *utf8 = k93_decode_bytes_to_utf8(bytes, length, codepage, &outLen);
    if (utf8 == NULL) return @"";
    NSString *result = [[NSString alloc] initWithBytesNoCopy:utf8
                                                      length:outLen
                                                    encoding:NSUTF8StringEncoding
                                                freeWhenDone:YES];
    if (result == nil) {
        free(utf8);
        return @"";
    }
    return result;
}

+ (NSString *)decodeData:(NSData *)data declaredCharset:(NSString *)charsetName {
    if (data.length == 0) return @"";
    size_t outLen = 0;
    const char *cs = (charsetName.length > 0) ? charsetName.UTF8String : NULL;
    char *utf8 = k93_decode_data_to_utf8((const uint8_t *)data.bytes, data.length, cs, &outLen);
    if (utf8 == NULL) return @"";
    NSString *result = [[NSString alloc] initWithBytesNoCopy:utf8
                                                      length:outLen
                                                    encoding:NSUTF8StringEncoding
                                                freeWhenDone:YES];
    if (result == nil) {
        free(utf8);
        return @"";
    }
    return result;
}

+ (NSString *)decodeData:(NSData *)data {
    return [self decodeData:data declaredCharset:nil];
}

@end

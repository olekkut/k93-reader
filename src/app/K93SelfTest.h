#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface K93SelfTest : NSObject

/* Runs the full on-device silicon self-test suite. Returns 0 on 100% pass, non-zero on failure. */
+ (int)runSelfTestWithBooksDir:(nullable NSString *)booksDir
                      wifiPort:(uint16_t)wifiPort;

/* Runs the full on-device silicon self-test suite, additionally exercising all real-world book
 * formats present in realBooksDir (PDF 4x CATiledLayer, DjVu, FB2, MOBI, RTF, HTML, DOCX, EPUB). */
+ (int)runSelfTestWithBooksDir:(nullable NSString *)booksDir
                  realBooksDir:(nullable NSString *)realBooksDir
                      wifiPort:(uint16_t)wifiPort;

/* Runs K93WiFiServer on the given port for serveSeconds (or until SIGINT/SIGTERM)
 * so external host tests can curl GET /, POST /upload, GET /books, DELETE /books/<name> over iproxy. */
+ (int)runWiFiServerModeWithBooksDir:(nullable NSString *)booksDir
                                port:(uint16_t)port
                        serveSeconds:(NSInteger)serveSeconds;

@end

NS_ASSUME_NONNULL_END

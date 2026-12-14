#import <UIKit/UIKit.h>
#import <stdlib.h>
#import <string.h>
#import "K93AppDelegate.h"
#import "K93SelfTest.h"

int main(int argc, char *argv[]) {
    @autoreleasepool {
        BOOL selfTestMode = NO;
        BOOL wifiServeMode = NO;
        uint16_t wifiPort = 0;
        NSInteger serveSeconds = 30;
        NSString *booksDir = nil;
        NSString *realBooksDir = nil;

        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--self-test") == 0) {
                selfTestMode = YES;
            } else if (strcmp(argv[i], "--books-dir") == 0 && i + 1 < argc) {
                booksDir = [NSString stringWithUTF8String:argv[++i]];
            } else if (strcmp(argv[i], "--real-books-dir") == 0 && i + 1 < argc) {
                realBooksDir = [NSString stringWithUTF8String:argv[++i]];
            } else if (strcmp(argv[i], "--wifi-port") == 0 && i + 1 < argc) {
                wifiPort = (uint16_t)atoi(argv[++i]);
            } else if (strcmp(argv[i], "--wifi-selftest-port") == 0 && i + 1 < argc) {
                wifiServeMode = YES;
                wifiPort = (uint16_t)atoi(argv[++i]);
            } else if (strcmp(argv[i], "--serve-seconds") == 0 && i + 1 < argc) {
                serveSeconds = (NSInteger)atoi(argv[++i]);
            }
        }

        if (wifiServeMode) {
            return [K93SelfTest runWiFiServerModeWithBooksDir:booksDir
                                                         port:(wifiPort > 0 ? wifiPort : 8080)
                                                 serveSeconds:serveSeconds];
        }

        if (selfTestMode) {
            return [K93SelfTest runSelfTestWithBooksDir:booksDir
                                           realBooksDir:realBooksDir
                                               wifiPort:wifiPort];
        }

        return UIApplicationMain(argc, argv, nil, NSStringFromClass([K93AppDelegate class]));
    }
}

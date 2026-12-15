#import "K93WiFiServer.h"
#import "K93CenterHTML.h"
#import "K93CenterSecurity.h"
#import "K93ExportFormatter.h"
#import "K93MultipartParser.h"
#import "K93BookModel.h"
#import "K93Database.h"
#import "K93LibraryManager.h"
#import "K93ModuleRegistry.h"
#import "K93OPDSClient.h"
#import "K93KoSyncClient.h"
#import "K93Theme.h"
#import "K93CoreTextPaginator.h"
#import "K93BookCoverGenerator.h"
#import "K93FontManager.h"
#import "K93SFNTValidator.h"
#import "K93StarDictManager.h"
#import "K93HTTPClient.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Security/SecRandom.h>
#import <mach/mach.h>
#import <sys/mount.h>
#import <sys/resource.h>

#include "miniz.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#define K93_HTTP_MAX_HEADER_SIZE   16384
#define K93_HTTP_MAX_JSON_BODY     262144
#define K93_HTTP_MAX_RESTORE_BYTES (64LL * 1024LL * 1024LL)
#define K93_HTTP_MAX_FONT_BYTES    (32LL * 1024LL * 1024LL)
#define K93_HTTP_MAX_DICT_BYTES    (256LL * 1024LL * 1024LL)
#define K93_HTTP_MAX_COVER_BYTES   (2LL * 1024LL * 1024LL)
#define K93_HTTP_IO_CHUNK_SIZE     65536
#define K93_MAX_RECENT_UPLOADS     50
#define K93_MAX_SESSION_TOKENS     16
#define K93_BG_TASK_CUTOFF_SEC     150.0

NSString * const K93WiFiServerDidUploadFileNotification = @"K93WiFiServerDidUploadFileNotification";
NSString * const K93WiFiServerDidDeleteFileNotification = @"K93WiFiServerDidDeleteFileNotification";
NSString * const K93WiFiServerStateDidChangeNotification = @"K93WiFiServerStateDidChangeNotification";

NSString * const K93WiFiServerFilenameKey = @"filename";
NSString * const K93WiFiServerFilePathKey = @"filePath";
NSString * const K93WiFiServerBytesKey = @"bytes";
NSString * const K93WiFiServerUploadCountKey = @"uploadCount";
NSString * const K93WiFiServerModeKey = @"serverMode";

NSString * const K93DefaultFontFamilyKey      = @"K93DefaultFontFamily";
NSString * const K93DefaultFontSizeKey        = @"K93DefaultFontSize";
NSString * const K93DefaultLineHeightKey      = @"K93DefaultLineHeight";
NSString * const K93DefaultMarginHorizontalKey = @"K93DefaultMarginHorizontal";
NSString * const K93DefaultMarginVerticalKey  = @"K93DefaultMarginVertical";
NSString * const K93DefaultTextAlignmentKey   = @"K93DefaultTextAlignment";
NSString * const K93DefaultTapZonePresetKey   = @"K93DefaultTapZonePreset";
NSString * const K93DefaultShowProgressBarKey = @"K93TextShowProgressBar";

static NSString * const kK93WiFiErrorDomain     = @"org.olekkut.k93reader.wifi";
static NSString * const kK93ServerModePrefKey   = @"K93ControlCenterServerMode";
static NSString * const kK93PinEnabledPrefKey   = @"K93ControlCenterPinEnabled";
static NSString * const kK93PinCodePrefKey      = @"K93ControlCenterPinCode";

#pragma mark - Low-Level HTTP & Telemetry Helpers

static BOOL k93_send_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, p + sent, len - sent, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        if (n == 0) return NO;
        sent += (size_t)n;
    }
    return YES;
}

static void k93_send_response_extra(int fd, int statusCode, const char *statusText,
                                    const char *contentType, const char *extraHeaders,
                                    const void *body, size_t bodyLen) {
    char header[1024];
    int hlen = snprintf(header, sizeof(header),
                        "HTTP/1.1 %d %s\r\n"
                        "Content-Type: %s\r\n"
                        "Content-Length: %zu\r\n"
                        "Connection: close\r\n"
                        "Cache-Control: no-store\r\n"
                        "%s"
                        "\r\n",
                        statusCode, statusText, contentType, bodyLen,
                        extraHeaders ? extraHeaders : "");
    if (hlen > 0) {
        k93_send_all(fd, header, (size_t)hlen);
    }
    if (body && bodyLen > 0) {
        k93_send_all(fd, body, bodyLen);
    }
}

static void k93_send_response(int fd, int statusCode, const char *statusText,
                              const char *contentType, const void *body, size_t bodyLen) {
    k93_send_response_extra(fd, statusCode, statusText, contentType, NULL, body, bodyLen);
}

static void k93_send_json_extra(int fd, int statusCode, const char *statusText,
                                const char *extraHeaders, id jsonObject) {
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:jsonObject options:0 error:&err];
    if (!data) {
        const char *fallback = "{\"ok\":false,\"error\":\"json encode error\"}";
        k93_send_response_extra(fd, 500, "Internal Server Error",
                                "application/json; charset=utf-8", extraHeaders,
                                fallback, strlen(fallback));
        return;
    }
    k93_send_response_extra(fd, statusCode, statusText,
                            "application/json; charset=utf-8", extraHeaders,
                            data.bytes, data.length);
}

static void k93_send_json_obj(int fd, int statusCode, const char *statusText, id jsonObject) {
    k93_send_json_extra(fd, statusCode, statusText, NULL, jsonObject);
}

static void k93_send_error(int fd, int statusCode, const char *statusText, NSString *message) {
    k93_send_json_obj(fd, statusCode, statusText, @{
        @"ok": @NO,
        @"error": message ?: @"error"
    });
}

static BOOL k93_stream_file_fd(int clientFD, NSString *filePath,
                               const char *contentType, NSString *downloadFilename) {
    int fileFD = open(filePath.UTF8String, O_RDONLY);
    if (fileFD < 0) return NO;

    struct stat st;
    if (fstat(fileFD, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fileFD);
        return NO;
    }

    NSString *dispName = [downloadFilename stringByReplacingOccurrencesOfString:@"\"" withString:@"'"];
    char header[1024];
    int hlen = snprintf(header, sizeof(header),
                        "HTTP/1.1 200 OK\r\n"
                        "Content-Type: %s\r\n"
                        "Content-Length: %llu\r\n"
                        "Content-Disposition: attachment; filename=\"%s\"\r\n"
                        "Connection: close\r\n"
                        "Cache-Control: no-store\r\n"
                        "\r\n",
                        contentType,
                        (unsigned long long)st.st_size,
                        dispName.UTF8String);
    if (hlen <= 0 || !k93_send_all(clientFD, header, (size_t)hlen)) {
        close(fileFD);
        return NO;
    }

    uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
    if (ioBuf) {
        for (;;) {
            ssize_t n = read(fileFD, ioBuf, K93_HTTP_IO_CHUNK_SIZE);
            if (n < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (n == 0) break;
            if (!k93_send_all(clientFD, ioBuf, (size_t)n)) break;
        }
        free(ioBuf);
    }
    close(fileFD);
    return YES;
}

static BOOL k93_const_time_equal(NSString *a, NSString *b) {
    if (!a || !b) return NO;
    NSData *da = [a dataUsingEncoding:NSUTF8StringEncoding];
    NSData *db = [b dataUsingEncoding:NSUTF8StringEncoding];
    if (da.length == 0 || da.length != db.length) return NO;
    const uint8_t *pa = (const uint8_t *)da.bytes;
    const uint8_t *pb = (const uint8_t *)db.bytes;
    uint8_t diff = 0;
    for (NSUInteger i = 0; i < da.length; i++) {
        diff |= (pa[i] ^ pb[i]);
    }
    return (diff == 0);
}

static NSDictionary<NSString *, NSString *> *k93_parse_query_string(NSString *query) {
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    if (query.length == 0) return out;
    NSArray<NSString *> *pairs = [query componentsSeparatedByString:@"&"];
    for (NSString *pair in pairs) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[pair substringToIndex:eq.location] stringByReplacingOccurrencesOfString:@"+" withString:@" "];
        NSString *v = [[pair substringFromIndex:eq.location + 1] stringByReplacingOccurrencesOfString:@"+" withString:@" "];
        k = [k stringByRemovingPercentEncoding] ?: k;
        v = [v stringByRemovingPercentEncoding] ?: v;
        if (k.length > 0) out[k] = v ?: @"";
    }
    return out;
}

static NSString * _Nullable k93_extract_cookie(NSString *cookieHeader, NSString *name) {
    if (cookieHeader.length == 0 || name.length == 0) return nil;
    NSArray<NSString *> *parts = [cookieHeader componentsSeparatedByString:@";"];
    for (NSString *part in parts) {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        NSRange eq = [trimmed rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *k = [[trimmed substringToIndex:eq.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if ([k isEqualToString:name]) {
            return [[trimmed substringFromIndex:eq.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }
    }
    return nil;
}

static void k93_query_rss(uint64_t *outCurrent, uint64_t *outPeak) {
    uint64_t cur = 0, peak = 0;
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS) {
        cur = (uint64_t)info.resident_size;
        peak = (uint64_t)info.resident_size_max;
    }
    struct rusage ru;
    if (getrusage(RUSAGE_SELF, &ru) == 0) {
        uint64_t rPeak = (uint64_t)ru.ru_maxrss;
        if (rPeak > peak) peak = rPeak;
    }
    if (outCurrent) *outCurrent = cur;
    if (outPeak) *outPeak = peak;
}

static void k93_query_fs_space(const char *path, uint64_t *outFree, uint64_t *outTotal) {
    uint64_t freeB = 0, totalB = 0;
    struct statfs st;
    if (path && statfs(path, &st) == 0) {
        freeB = (uint64_t)st.f_bavail * (uint64_t)st.f_bsize;
        totalB = (uint64_t)st.f_blocks * (uint64_t)st.f_bsize;
    }
    if (outFree) *outFree = freeB;
    if (outTotal) *outTotal = totalB;
}

static NSString *k93_app_version(void) {
    NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if ([ver isKindOfClass:[NSString class]] && ver.length > 0) {
        return ver;
    }
    return @"0.8.0";
}

static BOOL k93_is_supported_book_filename(NSString *name) {
    if (name.length == 0 || [name hasPrefix:@"."]) return NO;
    return (K93BookFormatFromPath(name) != K93BookFormatUnknown);
}

static NSString * _Nullable k93_validate_book_url_name(NSString *encodedName) {
    NSString *decoded = [encodedName stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 512) return nil;

    if ([decoded hasPrefix:@"/"] ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@"\0"].location != NSNotFound) {
        return nil;
    }

    NSArray<NSString *> *parts = [decoded componentsSeparatedByString:@"/"];
    if (parts.count == 0 || parts.count > 9) {
        return nil;
    }

    NSMutableArray<NSString *> *cleanParts = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *part in parts) {
        if (part.length == 0 || [part isEqualToString:@"."] || [part isEqualToString:@".."] || [part hasPrefix:@"."]) {
            return nil;
        }
        char sanitized[K93_MULTIPART_MAX_FILENAME];
        if (k93_multipart_sanitize_filename(part.UTF8String, sanitized, sizeof(sanitized)) != K93_MP_OK) {
            return nil;
        }
        NSString *safePart = [NSString stringWithUTF8String:sanitized];
        if (![safePart isEqualToString:part]) {
            return nil;
        }
        [cleanParts addObject:safePart];
    }

    NSString *leaf = cleanParts.lastObject;
    if (!k93_is_supported_book_filename(leaf)) {
        return nil;
    }
    return [cleanParts componentsJoinedByString:@"/"];
}

static NSArray<NSString *> *k93_enumerate_book_relpaths(NSString *rootDir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator<NSString *> *en = [fm enumeratorAtPath:rootDir];
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    NSString *rel = nil;
    while ((rel = [en nextObject]) != nil) {
        NSString *last = rel.lastPathComponent;
        if (last.length == 0 || [last hasPrefix:@"."]) {
            if ([en.fileAttributes[NSFileType] isEqualToString:NSFileTypeDirectory]) {
                [en skipDescendants];
            }
            continue;
        }
        if ([en.fileAttributes[NSFileType] isEqualToString:NSFileTypeRegular] &&
            k93_is_supported_book_filename(last)) {
            [found addObject:rel];
        }
    }
    [found sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    return found;
}

typedef struct {
    NSMutableArray<NSDictionary *> *__unsafe_unretained files;
} k93_upload_ctx_t;

static int k93_on_dict_file_begin(const char *field_name,
                                  const char *sanitized_filename,
                                  const char *content_type,
                                  void *user_data) {
    (void)field_name;
    (void)content_type;
    (void)user_data;
    if (!sanitized_filename || !sanitized_filename[0]) return -1;
    NSString *name = [NSString stringWithUTF8String:sanitized_filename];
    if (![K93WiFiServer sanitizeDictionaryFilename:name]) {
        return -1;
    }
    return 0;
}

static int k93_on_upload_file_end(const char *sanitized_filename,
                                  const char *saved_path,
                                  uint64_t total_bytes,
                                  void *user_data) {
    k93_upload_ctx_t *ctx = (k93_upload_ctx_t *)user_data;
    if (!ctx || !ctx->files) return 0;
    NSString *name = sanitized_filename ? [NSString stringWithUTF8String:sanitized_filename] : @"";
    NSString *path = saved_path ? [NSString stringWithUTF8String:saved_path] : @"";
    [ctx->files addObject:@{
        @"filename": name ?: @"",
        @"path": path ?: @"",
        @"bytes": @(total_bytes)
    }];
    return 0;
}

#pragma mark - K93WiFiServer Implementation

@interface K93WiFiServer () {
    int _listenFD;
    dispatch_queue_t _acceptQueue;
    dispatch_queue_t _clientQueue;
    dispatch_queue_t _statsQueue;
    NSUInteger _uploadedCount;
    uint64_t _uploadedBytes;
    NSMutableArray<NSString *> *_recentUploads;
    K93ServerMode _serverMode;
    BOOL _pinEnabled;
    NSString *_pinCode;
    k93_rate_limiter_t _authRateLimiter;
    NSMutableArray<NSString *> *_sessionTokens;
    NSUInteger _activeConnections;
    BOOL _isBackgrounded;
    BOOL _acceptPausedForBackground;
    UIBackgroundTaskIdentifier _bgTaskId;
    dispatch_source_t _bgCutoffTimer;
}
@property (nonatomic, assign, readwrite) uint16_t boundPort;
@property (nonatomic, assign, readwrite, getter=isRunning) BOOL running;
@property (nonatomic, assign) BOOL loopbackOnly;
@end

@implementation K93WiFiServer

#pragma mark - Persisted Preferences & Helpers

+ (K93ServerMode)savedServerMode {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if (![ud objectForKey:kK93ServerModePrefKey]) {
        return K93ServerModeOff;
    }
    NSInteger raw = [ud integerForKey:kK93ServerModePrefKey];
    if (raw < K93ServerModeOff || raw > K93ServerModeFullControl) {
        return K93ServerModeOff;
    }
    return (K93ServerMode)raw;
}

+ (void)setSavedServerMode:(K93ServerMode)mode {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setInteger:(NSInteger)mode forKey:kK93ServerModePrefKey];
    [ud synchronize];
}

+ (BOOL)savedPinEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kK93PinEnabledPrefKey];
}

+ (void)setSavedPinEnabled:(BOOL)enabled {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:enabled forKey:kK93PinEnabledPrefKey];
    [ud synchronize];
}

+ (NSString *)savedPinCode {
    NSString *pin = [[NSUserDefaults standardUserDefaults] stringForKey:kK93PinCodePrefKey];
    return pin ?: @"";
}

+ (void)setSavedPinCode:(NSString *)pin {
    NSString *clean = [pin stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setObject:clean forKey:kK93PinCodePrefKey];
    [ud synchronize];
}

+ (NSString *)generateRandomPin {
    uint32_t v = arc4random_uniform(10000);
    return [NSString stringWithFormat:@"%04u", (unsigned)v];
}

+ (NSString *)modeIdentifier:(K93ServerMode)mode {
    switch (mode) {
        case K93ServerModeOff:          return @"off";
        case K93ServerModeReadOnly:     return @"readonly";
        case K93ServerModeSimpleUpload: return @"simple";
        case K93ServerModeFullControl:  return @"full";
    }
    return @"off";
}

+ (NSString *)displayNameForMode:(K93ServerMode)mode {
    switch (mode) {
        case K93ServerModeOff:          return @"Off";
        case K93ServerModeReadOnly:     return @"Read-Only";
        case K93ServerModeSimpleUpload: return @"Simple Upload";
        case K93ServerModeFullControl:  return @"Full Control";
    }
    return @"Off";
}

+ (NSString *)shortNameForMode:(K93ServerMode)mode {
    switch (mode) {
        case K93ServerModeOff:          return @"Off";
        case K93ServerModeReadOnly:     return @"Read-Only";
        case K93ServerModeSimpleUpload: return @"Simple";
        case K93ServerModeFullControl:  return @"Full";
    }
    return @"Off";
}

#pragma mark - Lifecycle

- (instancetype)initWithRootDirectory:(NSString *)rootDirectory {
    self = [super init];
    if (self) {
        _rootDirectory = [rootDirectory copy];
        _listenFD = -1;
        _acceptQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.accept", DISPATCH_QUEUE_SERIAL);
        _clientQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.client", DISPATCH_QUEUE_CONCURRENT);
        _statsQueue = dispatch_queue_create("org.olekkut.k93reader.wifi.stats", DISPATCH_QUEUE_SERIAL);
        _recentUploads = [NSMutableArray array];
        _serverMode = K93ServerModeFullControl;
        _pinEnabled = NO;
        _pinCode = @"";
        k93_rate_limiter_init(&_authRateLimiter);
        _sessionTokens = [NSMutableArray array];
        _activeConnections = 0;
        _isBackgrounded = NO;
        _acceptPausedForBackground = NO;
        _bgTaskId = UIBackgroundTaskInvalid;
        _bgCutoffTimer = nil;

        if ([NSThread isMainThread]) {
            [UIDevice currentDevice].batteryMonitoringEnabled = YES;
        }

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self
               selector:@selector(handleModuleRegistryDidChange:)
                   name:K93ModuleRegistryDidChangeNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleAppDidEnterBackground:)
                   name:UIApplicationDidEnterBackgroundNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(handleAppWillEnterForeground:)
                   name:UIApplicationWillEnterForegroundNotification
                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self endBackgroundTaskSafely];
    [self stop];
}

#pragma mark - iOS 8 Background Hygiene (150s Cutoff before 180s Limit)

- (BOOL)hasActiveBackgroundTask {
    __block BOOL active = NO;
    dispatch_sync(_statsQueue, ^{
        active = (self->_bgTaskId != UIBackgroundTaskInvalid);
    });
    return active;
}

- (NSUInteger)activeConnectionCount {
    __block NSUInteger cnt = 0;
    dispatch_sync(_statsQueue, ^{
        cnt = self->_activeConnections;
    });
    return cnt;
}

- (void)cancelBackgroundCutoffTimerLocked {
    if (_bgCutoffTimer) {
        dispatch_source_cancel(_bgCutoffTimer);
        _bgCutoffTimer = nil;
    }
}

- (void)endBackgroundTaskSafely {
    __block UIBackgroundTaskIdentifier tid = UIBackgroundTaskInvalid;
    dispatch_sync(_statsQueue, ^{
        [self cancelBackgroundCutoffTimerLocked];
        tid = self->_bgTaskId;
        self->_bgTaskId = UIBackgroundTaskInvalid;
    });
    if (tid != UIBackgroundTaskInvalid) {
        if ([NSThread isMainThread]) {
            [[UIApplication sharedApplication] endBackgroundTask:tid];
        } else {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[UIApplication sharedApplication] endBackgroundTask:tid];
            });
        }
    }
}

- (void)handleBackgroundTaskExpired {
    /* Cleanly close listening socket on expiration before iOS 8's 180s hard kill. */
    dispatch_sync(_statsQueue, ^{
        self->_acceptPausedForBackground = NO;
    });
    [self stop];
    [self endBackgroundTaskSafely];
}

- (void)finishBackgroundDrainIfNeeded {
    __block BOOL shouldStop = NO;
    dispatch_sync(_statsQueue, ^{
        if (self->_isBackgrounded &&
            self->_bgTaskId != UIBackgroundTaskInvalid &&
            self->_activeConnections == 0) {
            self->_acceptPausedForBackground = NO;
            shouldStop = YES;
        }
    });
    if (shouldStop) {
        [self stop];
        [self endBackgroundTaskSafely];
    }
}

- (void)handleAppDidEnterBackground:(NSNotification *)note {
    (void)note;
    __block BOOL hasInFlight = NO;
    dispatch_sync(_statsQueue, ^{
        self->_isBackgrounded = YES;
        hasInFlight = (self->_activeConnections > 0);
        if (hasInFlight) {
            self->_acceptPausedForBackground = YES;
        }
    });

    if (!self.running || !hasInFlight) {
        return;
    }

    UIApplication *app = [UIApplication sharedApplication];
    if (!app) {
        [self stop];
        return;
    }

    __weak typeof(self) weakSelf = self;
    UIBackgroundTaskIdentifier tid = [app beginBackgroundTaskWithExpirationHandler:^{
        [weakSelf handleBackgroundTaskExpired];
    }];
    if (tid == UIBackgroundTaskInvalid) {
        [self stop];
        return;
    }

    __block UIBackgroundTaskIdentifier prevTid = UIBackgroundTaskInvalid;
    __block BOOL alreadyDrained = NO;
    dispatch_sync(_statsQueue, ^{
        prevTid = self->_bgTaskId;
        self->_bgTaskId = tid;
        [self cancelBackgroundCutoffTimerLocked];

        if (self->_activeConnections == 0) {
            alreadyDrained = YES;
            self->_acceptPausedForBackground = NO;
        } else {
            dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            if (timer) {
                dispatch_source_set_timer(timer,
                                          dispatch_time(DISPATCH_TIME_NOW, (int64_t)(K93_BG_TASK_CUTOFF_SEC * NSEC_PER_SEC)),
                                          DISPATCH_TIME_FOREVER,
                                          (uint64_t)(1 * NSEC_PER_SEC));
                dispatch_source_set_event_handler(timer, ^{
                    [weakSelf handleBackgroundTaskExpired];
                });
                self->_bgCutoffTimer = timer;
                dispatch_resume(timer);
            }
        }
    });

    if (prevTid != UIBackgroundTaskInvalid) {
        [app endBackgroundTask:prevTid];
    }
    if (alreadyDrained) {
        [self stop];
        [self endBackgroundTaskSafely];
    }
}

- (void)handleAppWillEnterForeground:(NSNotification *)note {
    (void)note;
    dispatch_sync(_statsQueue, ^{
        self->_isBackgrounded = NO;
        self->_acceptPausedForBackground = NO;
    });
    [self endBackgroundTaskSafely];
}

- (void)handleModuleRegistryDidChange:(NSNotification *)note {
    (void)note;
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter]) {
        if (self.running) {
            [self stop];
        }
    }
}

- (K93ServerMode)serverMode {
    __block K93ServerMode mode = K93ServerModeOff;
    dispatch_sync(_statsQueue, ^{
        mode = self->_serverMode;
    });
    return mode;
}

- (void)setServerMode:(K93ServerMode)serverMode {
    dispatch_sync(_statsQueue, ^{
        self->_serverMode = serverMode;
    });
    if (serverMode == K93ServerModeOff && self.running) {
        [self stop];
    } else if (self.running) {
        [self notifyStateChangeOnMain];
    }
}

- (BOOL)isPinEnabled {
    __block BOOL en = NO;
    dispatch_sync(_statsQueue, ^{
        en = self->_pinEnabled;
    });
    return en;
}

- (void)setPinEnabled:(BOOL)pinEnabled {
    dispatch_sync(_statsQueue, ^{
        self->_pinEnabled = pinEnabled;
        [self->_sessionTokens removeAllObjects];
        k93_rate_limiter_reset(&self->_authRateLimiter);
    });
}

- (NSString *)pinCode {
    __block NSString *code = @"";
    dispatch_sync(_statsQueue, ^{
        code = [self->_pinCode copy] ?: @"";
    });
    return code;
}

- (void)setPinCode:(NSString *)pinCode {
    NSString *clean = [pinCode stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    dispatch_sync(_statsQueue, ^{
        self->_pinCode = [clean copy];
        [self->_sessionTokens removeAllObjects];
        k93_rate_limiter_reset(&self->_authRateLimiter);
    });
}

- (void)loadSavedPreferences {
    K93ServerMode savedMode = [K93WiFiServer savedServerMode];
    BOOL savedPin = [K93WiFiServer savedPinEnabled];
    NSString *savedCode = [K93WiFiServer savedPinCode];
    dispatch_sync(_statsQueue, ^{
        self->_serverMode = savedMode;
        self->_pinEnabled = savedPin;
        self->_pinCode = [savedCode copy];
    });
}

- (void)savePreferences {
    [K93WiFiServer setSavedServerMode:self.serverMode];
    [K93WiFiServer setSavedPinEnabled:self.pinEnabled];
    [K93WiFiServer setSavedPinCode:self.pinCode];
}

- (NSUInteger)uploadedFileCount {
    __block NSUInteger val = 0;
    dispatch_sync(_statsQueue, ^{
        val = self->_uploadedCount;
    });
    return val;
}

- (uint64_t)totalUploadedBytes {
    __block uint64_t val = 0;
    dispatch_sync(_statsQueue, ^{
        val = self->_uploadedBytes;
    });
    return val;
}

- (NSArray<NSString *> *)recentUploadedFilenames {
    __block NSArray<NSString *> *copy = nil;
    dispatch_sync(_statsQueue, ^{
        copy = [self->_recentUploads copy];
    });
    return copy ?: @[];
}

- (void)resetUploadStats {
    dispatch_sync(_statsQueue, ^{
        self->_uploadedCount = 0;
        self->_uploadedBytes = 0;
        [self->_recentUploads removeAllObjects];
    });
}

- (void)notifyStateChangeOnMain {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        id<K93WiFiServerDelegate> del = strongSelf.delegate;
        if ([del respondsToSelector:@selector(wifiServerDidChangeState:)]) {
            [del wifiServerDidChangeState:strongSelf];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerStateDidChangeNotification
                                                            object:strongSelf
                                                          userInfo:@{K93WiFiServerModeKey: @(strongSelf.serverMode)}];
    });
}

- (BOOL)startWithMode:(K93ServerMode)mode
                 port:(uint16_t)port
         loopbackOnly:(BOOL)loopbackOnly
                error:(NSError **)error {
    if (mode == K93ServerModeOff) {
        self.serverMode = K93ServerModeOff;
        [self stop];
        return YES;
    }

    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter]) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:-10
                                     userInfo:@{NSLocalizedDescriptionKey: @"Control Center module is disabled in Modules & Extensions."}];
        }
        return NO;
    }

    dispatch_sync(_statsQueue, ^{
        self->_serverMode = mode;
    });

    if (self.running) {
        [self notifyStateChangeOnMain];
        return YES;
    }
    return [self startOnPort:port loopbackOnly:loopbackOnly error:error];
}

- (BOOL)startOnPort:(uint16_t)port error:(NSError **)error {
    return [self startOnPort:port loopbackOnly:NO error:error];
}

- (BOOL)startOnPort:(uint16_t)port
       loopbackOnly:(BOOL)loopbackOnly
              error:(NSError **)error {
    if (![[K93ModuleRegistry sharedRegistry] isModuleEnabled:K93ModuleIdControlCenter]) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:-10
                                     userInfo:@{NSLocalizedDescriptionKey: @"Control Center module is disabled in Modules & Extensions."}];
        }
        return NO;
    }

    if (self.serverMode == K93ServerModeOff) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:-11
                                     userInfo:@{NSLocalizedDescriptionKey: @"Server mode is set to Off."}];
        }
        return NO;
    }

    if (self.running) {
        return YES;
    }

    NSError *dirErr = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:self.rootDirectory
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirErr]) {
        if (error) *error = dirErr;
        return NO;
    }

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:errno
                                     userInfo:@{NSLocalizedDescriptionKey: @"Failed to create server socket"}];
        }
        return NO;
    }

    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = loopbackOnly ? htonl(INADDR_LOOPBACK) : htonl(INADDR_ANY);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        int saved = errno;
        close(fd);
        if (error) {
            NSString *msg = [NSString stringWithFormat:@"bind() failed on port %u: %s",
                             (unsigned)port, strerror(saved)];
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:saved
                                     userInfo:@{NSLocalizedDescriptionKey: msg}];
        }
        return NO;
    }

    if (listen(fd, 16) < 0) {
        int saved = errno;
        close(fd);
        if (error) {
            *error = [NSError errorWithDomain:kK93WiFiErrorDomain
                                         code:saved
                                     userInfo:@{NSLocalizedDescriptionKey: @"listen() failed"}];
        }
        return NO;
    }

    struct sockaddr_in actual;
    socklen_t actualLen = sizeof(actual);
    if (getsockname(fd, (struct sockaddr *)&actual, &actualLen) == 0) {
        self.boundPort = ntohs(actual.sin_port);
    } else {
        self.boundPort = port;
    }

    [self resetUploadStats];

    _listenFD = fd;
    self.loopbackOnly = loopbackOnly;
    self.running = YES;

    __weak typeof(self) weakSelf = self;
    dispatch_async(_acceptQueue, ^{
        [weakSelf acceptLoopWithFD:fd];
    });

    [self notifyStateChangeOnMain];
    return YES;
}

- (void)stop {
    BOOL wasRunning = self.running;
    self.running = NO;
    int fd = _listenFD;
    _listenFD = -1;
    if (fd >= 0) {
        shutdown(fd, SHUT_RDWR);
        close(fd);
    }
    self.boundPort = 0;
    dispatch_sync(_statsQueue, ^{
        self->_acceptPausedForBackground = NO;
        [self->_sessionTokens removeAllObjects];
        k93_rate_limiter_reset(&self->_authRateLimiter);
    });
    [self endBackgroundTaskSafely];
    if (wasRunning) {
        [self notifyStateChangeOnMain];
    }
}

#pragma mark - Socket Accept & Request Dispatch

- (void)acceptLoopWithFD:(int)listenFD {
    while (self.running) {
        struct sockaddr_in clientAddr;
        socklen_t clientLen = sizeof(clientAddr);
        int clientFD = accept(listenFD, (struct sockaddr *)&clientAddr, &clientLen);
        if (clientFD < 0) {
            if (errno == EINTR && self.running) continue;
            break;
        }

        __block BOOL acceptPaused = NO;
        dispatch_sync(_statsQueue, ^{
            acceptPaused = self->_acceptPausedForBackground;
        });
        if (acceptPaused) {
            static const char kDrainBody[] = "{\"ok\":false,\"error\":\"Server draining for background\"}";
            k93_send_response(clientFD, 503, "Service Unavailable",
                              "application/json; charset=utf-8",
                              kDrainBody, sizeof(kDrainBody) - 1);
            close(clientFD);
            continue;
        }

        int one = 1;
#ifdef SO_NOSIGPIPE
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
        struct timeval tv;
        tv.tv_sec = 30;
        tv.tv_usec = 0;
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

        __weak typeof(self) weakSelf = self;
        dispatch_async(_clientQueue, ^{
            @autoreleasepool {
                [weakSelf handleClientFD:clientFD];
            }
        });
    }
}

- (NSString *)issueSessionToken {
    uint8_t raw[16];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(raw), raw) != errSecSuccess) {
        arc4random_buf(raw, sizeof(raw));
    }
    char hex[33];
    k93_sec_format_token_hex(raw, hex);
    NSString *token = [NSString stringWithUTF8String:hex];
    dispatch_sync(_statsQueue, ^{
        [self->_sessionTokens addObject:token];
        while (self->_sessionTokens.count > K93_MAX_SESSION_TOKENS) {
            [self->_sessionTokens removeObjectAtIndex:0];
        }
        k93_rate_limiter_reset(&self->_authRateLimiter);
    });
    return token;
}

- (BOOL)isValidSessionToken:(NSString *)token {
    if (token.length != 32) return NO;
    __block BOOL matched = NO;
    dispatch_sync(_statsQueue, ^{
        for (NSString *candidate in self->_sessionTokens) {
            if (k93_const_time_equal(token, candidate)) {
                matched = YES;
                break;
            }
        }
    });
    return matched;
}

- (void)revokeSessionToken:(nullable NSString *)token {
    if (token.length == 0) return;
    dispatch_sync(_statsQueue, ^{
        NSIndexSet *matches = [self->_sessionTokens indexesOfObjectsPassingTest:^BOOL(NSString *cand, NSUInteger idx, BOOL *stop) {
            (void)idx; (void)stop;
            return k93_const_time_equal(token, cand);
        }];
        if (matches.count > 0) {
            [self->_sessionTokens removeObjectsAtIndexes:matches];
        }
    });
}

- (BOOL)isRequestAuthorizedWithHeaders:(NSDictionary<NSString *, NSString *> *)headers
                           queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    (void)queryParams;
    K93ServerMode mode = self.serverMode;
    if (mode != K93ServerModeFullControl) {
        return YES;
    }
    if (!self.pinEnabled) {
        return YES;
    }
    NSString *expected = self.pinCode;
    if (expected.length == 0) {
        return YES;
    }

    NSString *hdrPin = headers[@"x-k93-pin"];
    if (hdrPin.length > 0 && k93_const_time_equal(hdrPin, expected)) {
        return YES;
    }
    NSString *sessionToken = k93_extract_cookie(headers[@"cookie"], @"k93_session");
    if (sessionToken.length > 0 && [self isValidSessionToken:sessionToken]) {
        return YES;
    }
    return NO;
}

- (nullable NSData *)readSmallBodyFromFD:(int)fd
                                 headers:(NSDictionary<NSString *, NSString *> *)headers
                             initialBody:(const uint8_t *)initialBody
                          initialBodyLen:(size_t)initialBodyLen
                                maxBytes:(size_t)maxBytes
                              statusCode:(int *)outErrorCode {
    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        if (initialBodyLen > 0) {
            size_t take = MIN(initialBodyLen, maxBytes);
            return [NSData dataWithBytes:initialBody length:take];
        }
        return [NSData data];
    }
    long long cl = [clStr longLongValue];
    if (cl < 0 || (size_t)cl > maxBytes) {
        if (outErrorCode) *outErrorCode = 413;
        return nil;
    }
    if (cl == 0) {
        return [NSData data];
    }

    NSMutableData *buf = [NSMutableData dataWithCapacity:(NSUInteger)cl];
    if (initialBodyLen > 0) {
        size_t take = MIN(initialBodyLen, (size_t)cl);
        [buf appendBytes:initialBody length:take];
    }

    uint8_t chunk[4096];
    while ((long long)buf.length < cl) {
        size_t want = MIN(sizeof(chunk), (size_t)(cl - (long long)buf.length));
        ssize_t n = recv(fd, chunk, want, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (outErrorCode) *outErrorCode = 400;
            return nil;
        }
        if (n == 0) break;
        [buf appendBytes:chunk length:(size_t)n];
    }
    return buf;
}

- (nullable NSDictionary *)readJSONDictionaryFromFD:(int)fd
                                            headers:(NSDictionary<NSString *, NSString *> *)headers
                                        initialBody:(const uint8_t *)initialBody
                                     initialBodyLen:(size_t)initialBodyLen {
    int errCode = 0;
    NSData *body = [self readSmallBodyFromFD:fd
                                     headers:headers
                                 initialBody:initialBody
                              initialBodyLen:initialBodyLen
                                    maxBytes:K93_HTTP_MAX_JSON_BODY
                                  statusCode:&errCode];
    if (!body) {
        if (errCode == 413) {
            k93_send_error(fd, 413, "Payload Too Large", @"Request body too large");
        } else {
            k93_send_error(fd, 400, "Bad Request", @"Failed to read request body");
        }
        return nil;
    }
    if (body.length == 0) {
        return @{};
    }
    NSError *jsonErr = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:body options:0 error:&jsonErr];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid JSON object");
        return nil;
    }
    return (NSDictionary *)obj;
}

- (void)handleClientFD:(int)fd {
    dispatch_sync(_statsQueue, ^{
        self->_activeConnections++;
    });
    [self processClientFD:fd];
    __block BOOL triggerDrainFinish = NO;
    dispatch_sync(_statsQueue, ^{
        if (self->_activeConnections > 0) {
            self->_activeConnections--;
        }
        if (self->_activeConnections == 0 &&
            self->_isBackgrounded &&
            self->_bgTaskId != UIBackgroundTaskInvalid) {
            triggerDrainFinish = YES;
        }
    });
    if (triggerDrainFinish) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf finishBackgroundDrainIfNeeded];
        });
    }
}

- (void)processClientFD:(int)fd {
    uint8_t headerBuf[K93_HTTP_MAX_HEADER_SIZE + 1];
    size_t received = 0;
    size_t headerEnd = 0;
    BOOL foundHeaders = NO;

    while (received < K93_HTTP_MAX_HEADER_SIZE) {
        ssize_t n = recv(fd, headerBuf + received, K93_HTTP_MAX_HEADER_SIZE - received, 0);
        if (n <= 0) {
            close(fd);
            return;
        }
        received += (size_t)n;
        headerBuf[received] = '\0';

        for (size_t i = 0; i + 3 < received; i++) {
            if (headerBuf[i] == '\r' && headerBuf[i + 1] == '\n' &&
                headerBuf[i + 2] == '\r' && headerBuf[i + 3] == '\n') {
                headerEnd = i + 4;
                foundHeaders = YES;
                break;
            }
        }
        if (foundHeaders) break;
    }

    if (!foundHeaders) {
        k93_send_error(fd, 431, "Request Header Fields Too Large", @"headers too large");
        close(fd);
        return;
    }

    NSString *headerStr = [[NSString alloc] initWithBytes:headerBuf
                                                   length:headerEnd
                                                 encoding:NSUTF8StringEncoding];
    if (!headerStr) {
        headerStr = [[NSString alloc] initWithBytes:headerBuf
                                             length:headerEnd
                                           encoding:NSISOLatin1StringEncoding];
    }
    NSArray<NSString *> *lines = [headerStr componentsSeparatedByString:@"\r\n"];
    if (lines.count == 0) {
        k93_send_error(fd, 400, "Bad Request", @"empty request");
        close(fd);
        return;
    }

    NSArray<NSString *> *reqParts = [lines[0] componentsSeparatedByString:@" "];
    if (reqParts.count < 2) {
        k93_send_error(fd, 400, "Bad Request", @"malformed request line");
        close(fd);
        return;
    }

    NSString *method = reqParts[0].uppercaseString;
    NSString *rawPath = reqParts[1];
    NSRange qRange = [rawPath rangeOfString:@"?"];
    NSString *path = (qRange.location != NSNotFound) ? [rawPath substringToIndex:qRange.location] : rawPath;
    NSString *queryStr = (qRange.location != NSNotFound) ? [rawPath substringFromIndex:qRange.location + 1] : @"";
    NSDictionary<NSString *, NSString *> *queryParams = k93_parse_query_string(queryStr);

    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location != NSNotFound) {
            NSString *k = [[line substringToIndex:colon.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
            NSString *v = [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (k.length > 0) headers[k] = v;
        }
    }

    const uint8_t *initialBody = headerBuf + headerEnd;
    size_t initialBodyLen = received - headerEnd;
    K93ServerMode mode = self.serverMode;

    /* 0a. Strict Host Header Allowlist (blocks DNS rebinding) */
    NSString *en0IP = [K93WiFiServer deviceWiFiIPAddress];
    NSString *hostHeader = headers[@"host"];
    uint16_t activePort = self.boundPort;
    if (!k93_sec_validate_host(hostHeader.UTF8String, en0IP.UTF8String, activePort)) {
        static const char kInvalidHostBody[] = "{\"error\":\"Invalid Host header\"}";
        k93_send_response(fd, 403, "Forbidden", "application/json; charset=utf-8",
                          kInvalidHostBody, sizeof(kInvalidHostBody) - 1);
        close(fd);
        return;
    }

    /* 0b. CSRF / Origin Guard on ALL mutating routes (POST/PUT/DELETE/PATCH) */
    k93_csrf_result_t csrfRes = k93_sec_check_csrf(method.UTF8String,
                                                   headers[@"x-k93-csrf"].UTF8String,
                                                   headers[@"origin"].UTF8String,
                                                   hostHeader.UTF8String,
                                                   en0IP.UTF8String,
                                                   activePort);
    if (csrfRes != K93_CSRF_OK) {
        NSString *msg = (csrfRes == K93_CSRF_ERR_ORIGIN_MISMATCH)
            ? @"Origin header mismatch"
            : @"Missing or invalid X-K93-CSRF header";
        k93_send_error(fd, 403, "Forbidden", msg);
        close(fd);
        return;
    }

    /* 1. Public shell / health / auth status routes */
    if ([method isEqualToString:@"GET"] && ([path isEqualToString:@"/"] || [path isEqualToString:@"/index.html"])) {
        size_t htmlLen = 0;
        const char *html = (mode == K93ServerModeSimpleUpload)
            ? k93_center_simple_html(&htmlLen)
            : k93_center_full_html(&htmlLen);
        k93_send_response(fd, 200, "OK", "text/html; charset=utf-8", html, htmlLen);
        close(fd);
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/k93center.js"] &&
        mode != K93ServerModeSimpleUpload) {
        size_t jsLen = 0;
        const char *js = k93_center_js(&jsLen);
        k93_send_response(fd, 200, "OK", "application/javascript; charset=utf-8", js, jsLen);
        close(fd);
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/health"]) {
        BOOL pinReq = (mode == K93ServerModeFullControl && self.pinEnabled && self.pinCode.length > 0);
        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"app": @"K93Reader",
            @"version": k93_app_version(),
            @"mode": [K93WiFiServer modeIdentifier:mode],
            @"pinRequired": @(pinReq),
            @"uploads": @([self uploadedFileCount])
        });
        close(fd);
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/auth/status"]) {
        BOOL pinReq = (mode == K93ServerModeFullControl && self.pinEnabled && self.pinCode.length > 0);
        BOOL authed = [self isRequestAuthorizedWithHeaders:headers queryParams:queryParams];
        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"mode": [K93WiFiServer modeIdentifier:mode],
            @"pinRequired": @(pinReq),
            @"authenticated": @(authed)
        });
        close(fd);
        return;
    }

    /* 2. Mode enforcement: Read-Only blocks ALL non-GET mutations */
    if (mode == K93ServerModeReadOnly && ![method isEqualToString:@"GET"] && ![method isEqualToString:@"HEAD"]) {
        k93_send_error(fd, 403, "Forbidden", @"Server is in Read-Only mode");
        close(fd);
        return;
    }

    /* 3. Mode enforcement: Simple Upload ONLY permits GET /books, GET /api/books, POST /upload, POST /api/upload */
    if (mode == K93ServerModeSimpleUpload) {
        BOOL isList = ([method isEqualToString:@"GET"] && ([path isEqualToString:@"/books"] || [path isEqualToString:@"/api/books"]));
        BOOL isUpload = ([method isEqualToString:@"POST"] && ([path isEqualToString:@"/upload"] || [path isEqualToString:@"/api/upload"]));
        if (!isList && !isUpload) {
            k93_send_error(fd, 403, "Forbidden", @"Endpoint disabled in Simple Upload mode");
            close(fd);
            return;
        }
    }

    /* 4. Auth endpoints (Full Control PIN login / logout) */
    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/auth"]) {
        [self handleAuthLoginFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
        close(fd);
        return;
    }
    if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/auth/logout"]) {
        NSString *tok = k93_extract_cookie(headers[@"cookie"], @"k93_session");
        [self revokeSessionToken:tok];
        k93_send_json_extra(fd, 200, "OK",
                            "Set-Cookie: k93_session=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict\r\n",
                            @{@"ok": @YES, @"authenticated": @NO});
        close(fd);
        return;
    }

    /* 5. PIN enforcement for Full Control mode */
    if (![self isRequestAuthorizedWithHeaders:headers queryParams:queryParams]) {
        k93_send_error(fd, 401, "Unauthorized", @"PIN required");
        close(fd);
        return;
    }

    /* 6. Route dispatch */
    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/status"]) {
        [self handleGetStatusFD:fd];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/backup"]) {
        [self handleBackupFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/restore"]) {
        [self handleRestoreFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && ([path isEqualToString:@"/books"] || [path isEqualToString:@"/api/books"])) {
        [self handleGetBooksFD:fd];
    } else if ([method isEqualToString:@"GET"] && [path hasPrefix:@"/books/"]) {
        [self handleDownloadBookFD:fd encodedName:[path substringFromIndex:7]];
    } else if ([method isEqualToString:@"GET"] && [path hasPrefix:@"/api/books/"] && [path hasSuffix:@"/download"]) {
        NSString *mid = [path substringWithRange:NSMakeRange(11, path.length - 11 - 9)];
        [self handleDownloadBookFD:fd encodedName:mid];
    } else if ([method isEqualToString:@"POST"] && ([path isEqualToString:@"/upload"] || [path isEqualToString:@"/api/upload"])) {
        [self handleUploadFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/collections"]) {
        [self handleGetCollectionsFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/books/batch"]) {
        [self handleBatchUpdateBooksFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path hasPrefix:@"/api/books/"] && [path hasSuffix:@"/reset-progress"]) {
        NSString *mid = [path substringWithRange:NSMakeRange(11, path.length - 11 - 15)];
        [self handleResetProgressFD:fd encodedName:mid headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"PUT"] && [path hasPrefix:@"/api/books/"] && [path hasSuffix:@"/cover"]) {
        NSString *mid = [path substringWithRange:NSMakeRange(11, path.length - 11 - 6)];
        [self handleUpdateBookCoverFD:fd bookIdentifier:mid headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if (([method isEqualToString:@"PUT"] && [path hasPrefix:@"/api/books/"]) ||
               ([method isEqualToString:@"POST"] && [path hasPrefix:@"/api/books/"] && [path hasSuffix:@"/metadata"])) {
        NSString *mid = [path hasSuffix:@"/metadata"]
            ? [path substringWithRange:NSMakeRange(11, path.length - 11 - 9)]
            : [path substringFromIndex:11];
        [self handleEditBookMetadataFD:fd encodedName:mid headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/books/"]) {
        [self handleDeleteBookFD:fd encodedName:[path substringFromIndex:7]];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/api/books/"]) {
        [self handleDeleteBookFD:fd encodedName:[path substringFromIndex:11]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/fonts"]) {
        [self handleGetFontsFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/fonts/import"]) {
        [self handleImportCuratedFontFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/fonts"]) {
        [self handleUploadFontFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && ([path isEqualToString:@"/api/fonts"] || [path hasPrefix:@"/api/fonts/"])) {
        NSString *ident = (path.length > 11) ? [path substringFromIndex:11] : nil;
        [self handleDeleteFontFD:fd identifier:ident queryParams:queryParams];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/dicts"]) {
        [self handleGetDictsFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/dicts/wikdict"]) {
        [self handleDownloadWikDictFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/dicts"]) {
        [self handleUploadDictsFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && ([path isEqualToString:@"/api/dicts"] || [path hasPrefix:@"/api/dicts/"])) {
        NSString *ident = (path.length > 11) ? [path substringFromIndex:11] : nil;
        [self handleDeleteDictFD:fd basename:ident queryParams:queryParams];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/stats"]) {
        [self handleGetStatsFD:fd queryParams:queryParams];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/stats/reset"]) {
        [self handleResetStatsFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/api/stats/day/"]) {
        [self handleDeleteStatsDayFD:fd isoDate:[path substringFromIndex:15]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/bookmarks"]) {
        [self handleGetBookmarksFD:fd query:queryParams[@"q"]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/bookmarks/export"]) {
        [self handleExportBookmarksFD:fd format:queryParams[@"format"]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/export/highlights"]) {
        [self handleExportHighlightsFD:fd format:queryParams[@"format"]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/opds"]) {
        [self handleGetOPDSFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/opds"]) {
        [self handleAddOPDSFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"PUT"] && [path hasPrefix:@"/api/opds/"]) {
        [self handleEditOPDSFD:fd indexStr:[path substringFromIndex:10] headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"DELETE"] && [path hasPrefix:@"/api/opds/"]) {
        [self handleDeleteOPDSFD:fd indexStr:[path substringFromIndex:10]];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/kosync"]) {
        [self handleGetKoSyncFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/kosync"]) {
        [self handleUpdateKoSyncFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/modules"]) {
        [self handleGetModulesFD:fd];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/modules"]) {
        [self handleUpdateModuleFD:fd moduleId:nil headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"PUT"] && [path hasPrefix:@"/api/modules/"]) {
        [self handleUpdateModuleFD:fd moduleId:[path substringFromIndex:13] headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/api/settings"]) {
        [self handleGetSettingsFD:fd];
    } else if (([method isEqualToString:@"POST"] || [method isEqualToString:@"PUT"]) && [path isEqualToString:@"/api/settings"]) {
        [self handleUpdateSettingsFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    } else if ([method isEqualToString:@"POST"] && [path isEqualToString:@"/api/cache/clear"]) {
        [self handleClearCachesFD:fd];
    } else {
        k93_send_error(fd, 404, "Not Found", @"not found");
    }

    close(fd);
}

#pragma mark - Auth Endpoint

- (void)handleAuthLoginFD:(int)fd
                  headers:(NSDictionary<NSString *, NSString *> *)headers
              initialBody:(const uint8_t *)initialBody
           initialBodyLen:(size_t)initialBodyLen {
    NSString *expected = self.pinCode;
    if (!self.pinEnabled || expected.length == 0) {
        k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"authenticated": @YES});
        return;
    }

    __block BOOL allowed = YES;
    __block int retryAfter = 0;
    double nowSec = CACurrentMediaTime();
    dispatch_sync(_statsQueue, ^{
        allowed = k93_rate_limiter_allow(&self->_authRateLimiter, nowSec, &retryAfter);
    });
    if (!allowed) {
        char extra[64];
        snprintf(extra, sizeof(extra), "Retry-After: %d\r\n", retryAfter);
        k93_send_json_extra(fd, 429, "Too Many Requests", extra, @{
            @"ok": @NO,
            @"error": @"Too many failed PIN attempts. Wait 60 seconds.",
            @"retryAfter": @(retryAfter)
        });
        return;
    }

    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *supplied = [body[@"pin"] isKindOfClass:[NSString class]] ? body[@"pin"] : [body[@"pin"] description];
    if (!supplied || !k93_const_time_equal(supplied, expected)) {
        double failSec = CACurrentMediaTime();
        dispatch_sync(_statsQueue, ^{
            k93_rate_limiter_record_failure(&self->_authRateLimiter, failSec);
        });
        k93_send_error(fd, 401, "Unauthorized", @"Invalid PIN");
        return;
    }

    NSString *sessionToken = [self issueSessionToken];
    NSString *cookieHdr = [NSString stringWithFormat:@"Set-Cookie: k93_session=%@; Path=/; HttpOnly; SameSite=Strict\r\n",
                           sessionToken];
    k93_send_json_extra(fd, 200, "OK", cookieHdr.UTF8String, @{@"ok": @YES, @"authenticated": @YES});
}

#pragma mark - Overview & Telemetry

- (void)handleGetStatusFD:(int)fd {
    UIDevice *dev = [UIDevice currentDevice];
    NSString *iosVersion = dev.systemVersion ?: @"8.4.1";
    NSString *devModel = dev.model ?: @"iPad";
    NSString *devName = dev.name ?: @"iPad";

    int batteryPct = -1;
    NSString *batteryStateStr = @"unknown";
    float rawBat = dev.batteryLevel;
    if (rawBat >= 0.0f && rawBat <= 1.0f) {
        batteryPct = (int)lroundf(rawBat * 100.0f);
    }
    switch (dev.batteryState) {
        case UIDeviceBatteryStateUnplugged: batteryStateStr = @"unplugged"; break;
        case UIDeviceBatteryStateCharging:  batteryStateStr = @"charging"; break;
        case UIDeviceBatteryStateFull:      batteryStateStr = @"full"; break;
        default:                            batteryStateStr = @"unknown"; break;
    }

    uint64_t rootFree = 0, rootTotal = 0, varFree = 0, varTotal = 0;
    k93_query_fs_space("/", &rootFree, &rootTotal);
    k93_query_fs_space("/var", &varFree, &varTotal);
    if (varTotal == 0 && self.rootDirectory.length > 0) {
        k93_query_fs_space(self.rootDirectory.UTF8String, &varFree, &varTotal);
    }

    uint64_t curRSS = 0, peakRSS = 0;
    k93_query_rss(&curRSS, &peakRSS);

    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *items = k93_enumerate_book_relpaths(self.rootDirectory);
    NSMutableDictionary<NSString *, NSNumber *> *countsByFmt = [NSMutableDictionary dictionary];
    NSUInteger totalBooks = 0;
    uint64_t totalBytes = 0;
    for (NSString *relPath in items) {
        NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:relPath];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
        if (!attrs || ![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;
        totalBooks++;
        totalBytes += [attrs[NSFileSize] unsignedLongLongValue];
        NSString *badge = K93BookFormatCategoryBadgeTitle(K93BookFormatFromPath(relPath));
        countsByFmt[badge] = @([countsByFmt[badge] unsignedIntegerValue] + 1);
    }

    K93CacheStats *cacheStats = [[K93LibraryManager sharedManager] cacheStats];
    NSInteger schemaVer = [self activeDatabase].schemaVersion;

    NSDictionary *payload = @{
        @"ok": @YES,
        @"app": @"K93Reader",
        @"version": k93_app_version(),
        @"iosVersion": iosVersion,
        @"deviceModel": devModel,
        @"deviceName": devName,
        @"batteryLevel": @(batteryPct),
        @"batteryState": batteryStateStr,
        @"storageRootFreeBytes": @(rootFree),
        @"storageRootTotalBytes": @(rootTotal),
        @"storageVarFreeBytes": @(varFree),
        @"storageVarTotalBytes": @(varTotal),
        @"rssMB": @((double)curRSS / (1024.0 * 1024.0)),
        @"peakRssMB": @((double)peakRSS / (1024.0 * 1024.0)),
        @"mode": [K93WiFiServer modeIdentifier:self.serverMode],
        @"pinEnabled": @(self.pinEnabled),
        @"uploadsSessionCount": @([self uploadedFileCount]),
        @"uploadsSessionBytes": @([self totalUploadedBytes]),
        @"library": @{
            @"totalBooks": @(totalBooks),
            @"totalBytes": @(totalBytes),
            @"countsByFormat": countsByFmt,
            @"coverCacheCount": @(cacheStats ? cacheStats.coverDiskFileCount : 0),
            @"coverCacheBytes": @(cacheStats ? cacheStats.coverDiskBytes : 0),
            @"chapterCacheCount": @(cacheStats ? cacheStats.chapterCacheEntryCount : 0),
            @"schemaVersion": @(schemaVer)
        }
    };
    k93_send_json_obj(fd, 200, "OK", payload);
}

#pragma mark - Backup & Restore (miniz ZIP)

- (NSDictionary *)currentPreferencesDictionary {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    K93BookSettings *def = [K93BookSettings defaultSettingsForBookId:0];

    NSString *fontFamily = [ud stringForKey:K93DefaultFontFamilyKey] ?: def.fontFamily;
    double fontSize = [ud objectForKey:K93DefaultFontSizeKey] ? [ud doubleForKey:K93DefaultFontSizeKey] : def.fontSize;
    double lineHeight = [ud objectForKey:K93DefaultLineHeightKey] ? [ud doubleForKey:K93DefaultLineHeightKey] : def.lineHeight;
    double marginH = [ud objectForKey:K93DefaultMarginHorizontalKey] ? [ud doubleForKey:K93DefaultMarginHorizontalKey] : def.marginHorizontal;
    double marginV = [ud objectForKey:K93DefaultMarginVerticalKey] ? [ud doubleForKey:K93DefaultMarginVerticalKey] : def.marginVertical;
    NSInteger align = [ud objectForKey:K93DefaultTextAlignmentKey] ? [ud integerForKey:K93DefaultTextAlignmentKey] : (NSInteger)def.textAlignment;
    NSString *tapZone = [ud stringForKey:K93DefaultTapZonePresetKey] ?: @"standard";
    BOOL showProg = [ud objectForKey:K93DefaultShowProgressBarKey] ? [ud boolForKey:K93DefaultShowProgressBarKey] : YES;

    NSMutableArray *opdsArr = [NSMutableArray array];
    for (K93OPDSCatalog *cat in [[K93OPDSClient sharedClient] savedCatalogs]) {
        [opdsArr addObject:[cat toDictionaryIncludePassword:YES]];
    }

    K93KoSyncClient *ks = [K93KoSyncClient sharedClient];
    return @{
        @"version": k93_app_version(),
        @"themeMode": @((NSInteger)[K93Theme savedGlobalThemeMode]),
        @"fontFamily": fontFamily,
        @"fontSize": @(fontSize),
        @"lineHeight": @(lineHeight),
        @"marginHorizontal": @(marginH),
        @"marginVertical": @(marginV),
        @"textAlignment": @(align),
        @"tapZonePreset": tapZone,
        @"showProgressBar": @(showProg),
        @"modules": [[K93ModuleRegistry sharedRegistry] serializedState] ?: @{},
        @"opdsCatalogs": opdsArr,
        @"kosync": @{
            @"serverURL": ks.serverURL ?: @"",
            @"username": ks.username ?: @""
        }
    };
}

- (void)applyPreferencesDictionary:(NSDictionary *)prefs preserveControlCenter:(BOOL)preserveCC {
    if (![prefs isKindOfClass:[NSDictionary class]]) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    if ([prefs[@"themeMode"] isKindOfClass:[NSNumber class]]) {
        NSInteger tm = [prefs[@"themeMode"] integerValue];
        if (tm >= K93ThemeModeDay && tm <= K93ThemeModeWarmNight) {
            [K93Theme setSavedGlobalThemeMode:(K93ThemeMode)tm];
        }
    }
    if ([prefs[@"fontFamily"] isKindOfClass:[NSString class]] && [prefs[@"fontFamily"] length] > 0) {
        [ud setObject:prefs[@"fontFamily"] forKey:K93DefaultFontFamilyKey];
    }
    if ([prefs[@"fontSize"] isKindOfClass:[NSNumber class]]) {
        double v = MIN(34.0, MAX(12.0, [prefs[@"fontSize"] doubleValue]));
        [ud setDouble:v forKey:K93DefaultFontSizeKey];
    }
    if ([prefs[@"lineHeight"] isKindOfClass:[NSNumber class]]) {
        double v = MIN(1.8, MAX(1.1, [prefs[@"lineHeight"] doubleValue]));
        [ud setDouble:v forKey:K93DefaultLineHeightKey];
    }
    if ([prefs[@"marginHorizontal"] isKindOfClass:[NSNumber class]]) {
        double v = MIN(96.0, MAX(16.0, [prefs[@"marginHorizontal"] doubleValue]));
        [ud setDouble:v forKey:K93DefaultMarginHorizontalKey];
    }
    if ([prefs[@"marginVertical"] isKindOfClass:[NSNumber class]]) {
        double v = MIN(80.0, MAX(16.0, [prefs[@"marginVertical"] doubleValue]));
        [ud setDouble:v forKey:K93DefaultMarginVerticalKey];
    }
    if ([prefs[@"textAlignment"] isKindOfClass:[NSNumber class]]) {
        NSInteger a = [prefs[@"textAlignment"] integerValue];
        [ud setInteger:(a == 0 ? 0 : 1) forKey:K93DefaultTextAlignmentKey];
    }
    if ([prefs[@"tapZonePreset"] isKindOfClass:[NSString class]]) {
        NSString *tz = prefs[@"tapZonePreset"];
        if ([tz isEqualToString:@"standard"] || [tz isEqualToString:@"left_next"] ||
            [tz isEqualToString:@"right_only"] || [tz isEqualToString:@"vertical"]) {
            [ud setObject:tz forKey:K93DefaultTapZonePresetKey];
        }
    }
    if ([prefs[@"showProgressBar"] isKindOfClass:[NSNumber class]]) {
        [ud setBool:[prefs[@"showProgressBar"] boolValue] forKey:K93DefaultShowProgressBarKey];
    }
    [ud synchronize];

    if ([prefs[@"modules"] isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *mods = [prefs[@"modules"] mutableCopy];
        if (preserveCC) {
            mods[K93ModuleIdControlCenter] = @YES;
        }
        [[K93ModuleRegistry sharedRegistry] applyModuleStatesFromDictionary:mods];
    }

    if ([prefs[@"opdsCatalogs"] isKindOfClass:[NSArray class]]) {
        NSArray *saved = prefs[@"opdsCatalogs"];
        K93OPDSClient *opds = [K93OPDSClient sharedClient];
        while ([opds savedCatalogs].count > 0) {
            [opds removeCatalogAtIndex:0];
        }
        for (id item in saved) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *c = (NSDictionary *)item;
            NSString *name = [c[@"name"] isKindOfClass:[NSString class]] ? c[@"name"] : @"";
            NSString *url = [c[@"url"] isKindOfClass:[NSString class]] ? c[@"url"] :
                            ([c[@"urlString"] isKindOfClass:[NSString class]] ? c[@"urlString"] : @"");
            NSString *user = [c[@"username"] isKindOfClass:[NSString class]] ? c[@"username"] : nil;
            NSString *pass = [c[@"password"] isKindOfClass:[NSString class]] ? c[@"password"] : nil;
            if (name.length > 0 && url.length > 0) {
                [opds addCatalogWithName:name urlString:url username:user password:pass];
            }
        }
    }

    if ([prefs[@"kosync"] isKindOfClass:[NSDictionary class]]) {
        NSDictionary *ksDict = prefs[@"kosync"];
        NSString *url = [ksDict[@"serverURL"] isKindOfClass:[NSString class]] ? ksDict[@"serverURL"] : @"";
        NSString *user = [ksDict[@"username"] isKindOfClass:[NSString class]] ? ksDict[@"username"] : @"";
        if (url.length > 0) {
            [[K93KoSyncClient sharedClient] configureServerURL:url username:user plainPassword:nil];
        }
    }
}

- (void)handleBackupFD:(int)fd {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_backup_%d_%u", getpid(), arc4random()]];
    [fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *snapPath = [tmpDir stringByAppendingPathComponent:@"library.sqlite"];
    NSString *zipPath = [tmpDir stringByAppendingPathComponent:@"K93Reader-Backup.zip"];

    K93Database *db = [self activeDatabase];
    NSError *bkErr = nil;
    BOOL hasDB = [db backupDatabaseToPath:snapPath error:&bkErr];
    if (!hasDB) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 500, "Internal Server Error",
                       bkErr.localizedDescription ?: @"Atomic SQLite hot backup failed");
        return;
    }

    NSDictionary *prefs = [self currentPreferencesDictionary];
    NSData *prefsData = [NSJSONSerialization dataWithJSONObject:prefs options:NSJSONWritingPrettyPrinted error:nil] ?: [NSData data];

    NSDictionary *manifest = @{
        @"app": @"K93Reader",
        @"version": k93_app_version(),
        @"schemaVersion": @(db.schemaVersion),
        @"createdAt": @((long long)[[NSDate date] timeIntervalSince1970]),
        @"includesDatabase": @(hasDB)
    };
    NSData *manData = [NSJSONSerialization dataWithJSONObject:manifest options:NSJSONWritingPrettyPrinted error:nil] ?: [NSData data];

    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_writer_init_file(&zip, zipPath.UTF8String, 0)) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to initialize backup ZIP");
        return;
    }

    BOOL zipOK = YES;
    if (hasDB) {
        zipOK = zipOK && mz_zip_writer_add_file(&zip, "library.sqlite", snapPath.UTF8String, NULL, 0, MZ_DEFAULT_COMPRESSION);
    }
    zipOK = zipOK && mz_zip_writer_add_mem(&zip, "preferences.json", prefsData.bytes, prefsData.length, MZ_DEFAULT_COMPRESSION);
    zipOK = zipOK && mz_zip_writer_add_mem(&zip, "manifest.json", manData.bytes, manData.length, MZ_DEFAULT_COMPRESSION);
    zipOK = zipOK && mz_zip_writer_finalize_archive(&zip);
    mz_zip_writer_end(&zip);
    [fm removeItemAtPath:snapPath error:nil];

    if (!zipOK) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to write backup ZIP");
        return;
    }

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *dlName = [NSString stringWithFormat:@"K93Reader-Backup-%@.zip", [df stringFromDate:[NSDate date]]];
    k93_stream_file_fd(fd, zipPath, "application/zip", dlName);
    [fm removeItemAtPath:tmpDir error:nil];
}

- (void)handleRestoreFD:(int)fd
                headers:(NSDictionary<NSString *, NSString *> *)headers
            initialBody:(const uint8_t *)initialBody
         initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    long long contentLength = [clStr longLongValue];
    if (contentLength <= 0 || contentLength > K93_HTTP_MAX_RESTORE_BYTES) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid backup size");
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_restore_%d_%u", getpid(), arc4random()]];
    [fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *zipPath = nil;
    NSString *ct = headers[@"content-type"] ?: @"";
    char boundary[K93_MULTIPART_MAX_BOUNDARY];
    if (k93_multipart_extract_boundary(ct.UTF8String, boundary, sizeof(boundary)) == K93_MP_OK) {
        k93_multipart_parser_t *parser = k93_multipart_create(boundary, tmpDir.UTF8String, NULL);
        if (!parser) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Restore parser init failed");
            return;
        }
        k93_mp_status_t status = K93_MP_OK;
        long long remaining = contentLength;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            status = k93_multipart_feed(parser, initialBody, take);
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && remaining > 0 && status == K93_MP_OK) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; status = K93_MP_ERR_IO; break; }
            if (n == 0) break;
            remaining -= n;
            status = k93_multipart_feed(parser, ioBuf, (size_t)n);
        }
        free(ioBuf);
        if (status == K93_MP_OK) status = k93_multipart_finish(parser);
        if (status == K93_MP_DONE && k93_multipart_files_completed(parser) > 0) {
            const char *saved = k93_multipart_last_saved_path(parser);
            if (saved && saved[0]) zipPath = [NSString stringWithUTF8String:saved];
        }
        k93_multipart_destroy(parser);
    } else {
        zipPath = [tmpDir stringByAppendingPathComponent:@"restore.zip"];
        int outFD = open(zipPath.UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (outFD < 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Could not write temp backup file");
            return;
        }
        long long remaining = contentLength;
        BOOL writeOK = YES;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            if (write(outFD, initialBody, take) != (ssize_t)take) writeOK = NO;
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && writeOK && remaining > 0) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; writeOK = NO; break; }
            if (n == 0) break;
            if (write(outFD, ioBuf, (size_t)n) != n) { writeOK = NO; break; }
            remaining -= n;
        }
        free(ioBuf);
        close(outFD);
        if (!writeOK || remaining != 0) zipPath = nil;
    }

    if (!zipPath || ![fm fileExistsAtPath:zipPath]) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 400, "Bad Request", @"Backup file upload incomplete");
        return;
    }

    mz_zip_archive zip;
    memset(&zip, 0, sizeof(zip));
    if (!mz_zip_reader_init_file(&zip, zipPath.UTF8String, 0)) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 400, "Bad Request", @"Invalid ZIP backup archive");
        return;
    }

    int dbIdx = mz_zip_reader_locate_file(&zip, "library.sqlite", NULL, 0);
    int prefIdx = mz_zip_reader_locate_file(&zip, "preferences.json", NULL, 0);
    if (dbIdx < 0 && prefIdx < 0) {
        mz_zip_reader_end(&zip);
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 400, "Bad Request", @"Backup archive missing library.sqlite and preferences.json");
        return;
    }

    BOOL restoredDB = NO;
    BOOL restoredPrefs = NO;

    if (dbIdx >= 0) {
        NSString *extractedDB = [tmpDir stringByAppendingPathComponent:@"extracted.sqlite"];
        if (!mz_zip_reader_extract_to_file(&zip, (mz_uint)dbIdx, extractedDB.UTF8String, 0)) {
            mz_zip_reader_end(&zip);
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request", @"Failed to extract library.sqlite from backup");
            return;
        }

        NSError *rstErr = nil;
        BOOL restored = [[self activeDatabase] restoreDatabaseFromPath:extractedDB error:&rstErr];
        if (!restored) {
            mz_zip_reader_end(&zip);
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request",
                           rstErr.localizedDescription ?: @"Corrupt or invalid library.sqlite in backup");
            return;
        }
        restoredDB = YES;
    }

    if (prefIdx >= 0) {
        size_t prefSz = 0;
        void *prefMem = mz_zip_reader_extract_to_heap(&zip, (mz_uint)prefIdx, &prefSz, 0);
        if (prefMem && prefSz > 0 && prefSz <= 2 * 1024 * 1024) {
            NSData *pd = [NSData dataWithBytes:prefMem length:prefSz];
            id obj = [NSJSONSerialization JSONObjectWithData:pd options:0 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                [self applyPreferencesDictionary:(NSDictionary *)obj preserveControlCenter:YES];
                restoredPrefs = YES;
            }
        }
        if (prefMem) mz_free(prefMem);
    }

    mz_zip_reader_end(&zip);
    [fm removeItemAtPath:tmpDir error:nil];

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"restoredDatabase": @(restoredDB),
        @"restoredPreferences": @(restoredPrefs)
    });

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.onBooksChanged) strongSelf.onBooksChanged(nil);
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

#pragma mark - Library Endpoints

- (void)handleGetBooksFD:(int)fd {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *sorted = k93_enumerate_book_relpaths(self.rootDirectory);

    NSMutableDictionary<NSString *, K93Book *> *dbByPath = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, K93Book *> *dbByName = [NSMutableDictionary dictionary];
    NSArray<K93Book *> *dbBooks = [[self activeDatabase] allBooksSortedBy:K93SortOrderTitle searchQuery:nil];
    for (K93Book *b in dbBooks) {
        if (b.filePath.length > 0) dbByPath[b.filePath] = b;
        NSString *fn = b.fileName.length > 0 ? b.fileName : b.filePath.lastPathComponent;
        if (fn.length > 0 && !dbByName[fn]) dbByName[fn] = b;
    }

    NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
    for (NSString *relPath in sorted) {
        NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:relPath];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
        if (!attrs || ![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;

        unsigned long long sz = [attrs[NSFileSize] unsignedLongLongValue];
        NSDate *modDate = attrs[NSFileModificationDate];
        long long mtime = modDate ? (long long)[modDate timeIntervalSince1970] : 0;
        NSString *leafName = relPath.lastPathComponent;
        NSString *dirRel = [relPath stringByDeletingLastPathComponent];
        if ([dirRel isEqualToString:@"."]) dirRel = @"";
        K93BookFormat fmt = K93BookFormatFromPath(leafName);
        NSString *fmtBadge = K93BookFormatBadgeTitle(fmt);
        K93Book *meta = dbByPath[fullPath] ?: dbByName[leafName];

        [result addObject:@{
            @"id": @(meta ? meta.bookId : 0),
            @"name": relPath,
            @"fileName": leafName,
            @"folderRelPath": (meta && meta.folderRelPath.length > 0) ? meta.folderRelPath : (dirRel ?: @""),
            @"seriesName": (meta && meta.seriesName.length > 0) ? meta.seriesName : @"",
            @"readingStatus": @(meta ? meta.readingStatus : K93ReadingStatusUnread),
            @"title": (meta && meta.title.length > 0) ? meta.title : [leafName stringByDeletingPathExtension],
            @"author": (meta && meta.author.length > 0) ? meta.author : @"",
            @"format": fmtBadge,
            @"size": @(sz),
            @"mtime": @(mtime),
            @"progress": @(meta ? meta.progress : 0.0),
            @"currentPage": @(meta ? meta.currentPage : 0),
            @"totalPages": @(meta ? meta.totalPages : 0),
            @"durationSec": @(meta ? meta.durationSeconds : 0.0),
            @"lastPositionSec": @(meta ? meta.lastPositionSeconds : 0.0),
            @"lastOpened": @(meta ? meta.lastOpened : 0.0)
        }];
    }
    k93_send_json_obj(fd, 200, "OK", result);
}

- (void)handleDownloadBookFD:(int)fd encodedName:(NSString *)encodedName {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"invalid or unsafe filename");
        return;
    }
    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    if (!k93_stream_file_fd(fd, fullPath, "application/octet-stream", safeName.lastPathComponent)) {
        k93_send_error(fd, 404, "Not Found", @"book not found");
    }
}

- (void)handleEditBookMetadataFD:(int)fd
                     encodedName:(NSString *)encodedName
                         headers:(NSDictionary<NSString *, NSString *> *)headers
                     initialBody:(const uint8_t *)initialBody
                  initialBodyLen:(size_t)initialBodyLen {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"invalid or unsafe filename");
        return;
    }
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    if (![[NSFileManager defaultManager] fileExistsAtPath:fullPath]) {
        k93_send_error(fd, 404, "Not Found", @"book not found");
        return;
    }

    K93Database *db = [self activeDatabase];
    K93Book *book = [db bookForPath:fullPath];
    if (!book) {
        book = [[K93LibraryManager sharedManager] refreshBookAtPath:fullPath];
    }
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"book not indexed in database");
        return;
    }

    NSString *newTitle = [body[@"title"] isKindOfClass:[NSString class]]
        ? [body[@"title"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : book.title;
    NSString *newAuthor = [body[@"author"] isKindOfClass:[NSString class]]
        ? [body[@"author"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : book.author;
    if (newTitle.length == 0) newTitle = [safeName stringByDeletingPathExtension];

    BOOL ok = [db updateTitle:newTitle author:newAuthor ?: @"" forBookId:book.bookId];
    if (!ok) {
        k93_send_error(fd, 500, "Internal Server Error", @"failed to update metadata");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"name": safeName,
        @"title": newTitle,
        @"author": newAuthor ?: @""
    });

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

- (void)handleResetProgressFD:(int)fd
                  encodedName:(NSString *)encodedName
                      headers:(NSDictionary<NSString *, NSString *> *)headers
                  initialBody:(const uint8_t *)initialBody
               initialBodyLen:(size_t)initialBodyLen {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"invalid or unsafe filename");
        return;
    }
    BOOL alsoResetStats = NO;
    if (headers[@"content-length"] && [headers[@"content-length"] longLongValue] > 0) {
        NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
        if (!body) return;
        id rawRS = body[@"alsoResetStats"] ?: body[@"resetStats"];
        if ([rawRS isKindOfClass:[NSNumber class]]) {
            alsoResetStats = [(NSNumber *)rawRS boolValue];
        }
    }
    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    K93Database *db = [self activeDatabase];
    K93Book *book = [db bookForPath:fullPath];
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"book not found in database");
        return;
    }
    if (![db resetProgressForBookId:book.bookId alsoResetStats:alsoResetStats]) {
        k93_send_error(fd, 500, "Internal Server Error", @"failed to reset progress");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"name": safeName, @"alsoResetStats": @(alsoResetStats)});
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

- (void)handleUploadFD:(int)fd
               headers:(NSDictionary<NSString *, NSString *> *)headers
           initialBody:(const uint8_t *)initialBody
        initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *rawRelPath = headers[@"x-k93-relative-path"];
    NSString *derivedSeries = @"";
    NSString *relDir = @"";
    if (rawRelPath.length > 0) {
        NSString *sanitizedRel = [K93WiFiServer sanitizeRelativeUploadPath:rawRelPath
                                                             derivedSeries:&derivedSeries];
        if (!sanitizedRel) {
            k93_send_error(fd, 400, "Bad Request", @"Invalid X-K93-Relative-Path header (path traversal rejected)");
            return;
        }
        relDir = sanitizedRel;
    }

    NSString *contentType = headers[@"content-type"];
    if (!contentType) {
        k93_send_error(fd, 400, "Bad Request", @"missing Content-Type");
        return;
    }

    char boundary[K93_MULTIPART_MAX_BOUNDARY];
    if (k93_multipart_extract_boundary(contentType.UTF8String, boundary, sizeof(boundary)) != K93_MP_OK) {
        k93_send_error(fd, 400, "Bad Request", @"missing multipart boundary");
        return;
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    long long contentLength = [clStr longLongValue];
    if (contentLength <= 0) {
        k93_send_error(fd, 400, "Bad Request", @"invalid Content-Length");
        return;
    }

    NSString *destDir = self.rootDirectory;
    if (relDir.length > 0) {
        NSString *stdRoot = [self.rootDirectory stringByStandardizingPath];
        NSString *candidateDir = [[self.rootDirectory stringByAppendingPathComponent:relDir] stringByStandardizingPath];
        NSString *rootPrefix = [stdRoot hasSuffix:@"/"] ? stdRoot : [stdRoot stringByAppendingString:@"/"];
        if (![candidateDir hasPrefix:rootPrefix]) {
            k93_send_error(fd, 400, "Bad Request", @"Invalid relative destination directory");
            return;
        }
        NSError *mkdirErr = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:candidateDir
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&mkdirErr]) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to create relative upload directory");
            return;
        }
        destDir = candidateDir;
    }

    NSMutableArray<NSDictionary *> *completedFiles = [NSMutableArray array];
    k93_upload_ctx_t uploadCtx = { .files = completedFiles };
    k93_mp_callbacks_t cbs;
    memset(&cbs, 0, sizeof(cbs));
    cbs.on_file_end = k93_on_upload_file_end;
    cbs.user_data = &uploadCtx;

    k93_multipart_parser_t *parser = k93_multipart_create(boundary, destDir.UTF8String, &cbs);
    if (!parser) {
        k93_send_error(fd, 500, "Internal Server Error", @"parser init failed");
        return;
    }

    k93_mp_status_t status = K93_MP_OK;
    long long remaining = contentLength;

    if (initialBodyLen > 0) {
        size_t take = initialBodyLen;
        if ((long long)take > remaining) take = (size_t)remaining;
        status = k93_multipart_feed(parser, initialBody, take);
        remaining -= (long long)take;
    }

    uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
    if (!ioBuf) {
        k93_multipart_destroy(parser);
        k93_send_error(fd, 500, "Internal Server Error", @"out of memory");
        return;
    }

    while (remaining > 0 && status == K93_MP_OK) {
        size_t want = K93_HTTP_IO_CHUNK_SIZE;
        if ((long long)want > remaining) want = (size_t)remaining;
        ssize_t n = recv(fd, ioBuf, want, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            status = K93_MP_ERR_IO;
            break;
        }
        if (n == 0) break;
        remaining -= n;
        status = k93_multipart_feed(parser, ioBuf, (size_t)n);
    }

    free(ioBuf);

    if (status == K93_MP_OK) {
        status = k93_multipart_finish(parser);
    }

    if (status != K93_MP_DONE || k93_multipart_files_completed(parser) == 0) {
        k93_multipart_destroy(parser);
        k93_send_error(fd, 400, "Bad Request", @"multipart upload failed");
        return;
    }

    NSString *lastName = [NSString stringWithUTF8String:k93_multipart_last_filename(parser)] ?: @"";
    NSString *lastPath = [NSString stringWithUTF8String:k93_multipart_last_saved_path(parser)] ?: @"";
    uint64_t lastBytes = k93_multipart_last_file_bytes(parser);
    k93_multipart_destroy(parser);

    if (completedFiles.count == 0) {
        [completedFiles addObject:@{@"filename": lastName, @"path": lastPath, @"bytes": @(lastBytes)}];
    }

    /* Populate folder_relpath and derived series_name in SQLite for uploaded books. */
    K93Database *db = [self activeDatabase];
    BOOL isSharedLibraryRoot = [[self.rootDirectory stringByStandardizingPath]
                                isEqualToString:[[K93LibraryManager sharedManager].rootDirectory stringByStandardizingPath]];
    for (NSDictionary *entry in completedFiles) {
        NSString *fp = entry[@"path"];
        if (fp.length == 0 || !k93_is_supported_book_filename(fp.lastPathComponent)) continue;
        K93Book *bk = nil;
        if (isSharedLibraryRoot) {
            bk = [[K93LibraryManager sharedManager] refreshBookAtPath:fp];
        } else {
            bk = [db bookForPath:fp];
        }
        if (bk && bk.bookId > 0) {
            if (relDir.length > 0) {
                [db updateFolderRelPath:relDir forBookId:bk.bookId];
            }
            if (derivedSeries.length > 0 && bk.seriesName.length == 0) {
                [db updateSeriesName:derivedSeries seriesIndex:bk.seriesIndex forBookId:bk.bookId];
            }
        }
    }

    __block NSUInteger newCount = 0;
    dispatch_sync(_statsQueue, ^{
        for (NSDictionary *entry in completedFiles) {
            NSString *fn = entry[@"filename"];
            uint64_t b = [entry[@"bytes"] unsignedLongLongValue];
            self->_uploadedCount += 1;
            self->_uploadedBytes += b;
            if (fn.length > 0) {
                [self->_recentUploads insertObject:fn atIndex:0];
                if (self->_recentUploads.count > K93_MAX_RECENT_UPLOADS) {
                    [self->_recentUploads removeLastObject];
                }
            }
        }
        newCount = self->_uploadedCount;
    });

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"filename": lastName,
        @"bytes": @(lastBytes),
        @"filesCount": @(completedFiles.count),
        @"folderRelPath": relDir ?: @"",
        @"seriesName": derivedSeries ?: @""
    });

    NSArray<NSDictionary *> *uploadedSnapshot = [completedFiles copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        for (NSDictionary *entry in uploadedSnapshot) {
            NSString *fn = entry[@"filename"];
            NSString *fp = entry[@"path"];
            uint64_t b = [entry[@"bytes"] unsignedLongLongValue];
            K93WiFiServerChangeBlock cb = strongSelf.onBooksChanged;
            if (cb) cb(fp);
            id<K93WiFiServerDelegate> del = strongSelf.delegate;
            if ([del respondsToSelector:@selector(wifiServer:didUploadFile:path:bytes:)]) {
                [del wifiServer:strongSelf didUploadFile:fn path:fp bytes:b];
            }
            [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerDidUploadFileNotification
                                                                object:strongSelf
                                                              userInfo:@{
                                                                  K93WiFiServerFilenameKey: fn,
                                                                  K93WiFiServerFilePathKey: fp,
                                                                  K93WiFiServerBytesKey: @(b),
                                                                  K93WiFiServerUploadCountKey: @(newCount)
                                                              }];
        }
    });
}

#pragma mark - Client-Side Cover Replacement (PUT /api/books/{id}/cover)

- (void)handleUpdateBookCoverFD:(int)fd
                 bookIdentifier:(NSString *)bookIdentifier
                        headers:(NSDictionary<NSString *, NSString *> *)headers
                    initialBody:(const uint8_t *)initialBody
                 initialBodyLen:(size_t)initialBodyLen {
    if (bookIdentifier.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"Missing book identifier");
        return;
    }

    K93Database *db = [self activeDatabase];
    K93Book *book = nil;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    if ([bookIdentifier rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
        int64_t bid = [bookIdentifier longLongValue];
        if (bid > 0) {
            book = [db bookForId:bid];
        }
    }
    if (!book) {
        NSString *safeRel = k93_validate_book_url_name(bookIdentifier);
        if (safeRel) {
            NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeRel];
            book = [db bookForPath:fullPath];
        }
    }
    if (!book || book.bookId <= 0) {
        k93_send_error(fd, 404, "Not Found", @"Book not found");
        return;
    }

    int errCode = 0;
    NSData *jpegData = [self readSmallBodyFromFD:fd
                                         headers:headers
                                     initialBody:initialBody
                                  initialBodyLen:initialBodyLen
                                        maxBytes:(size_t)K93_HTTP_MAX_COVER_BYTES
                                      statusCode:&errCode];
    if (!jpegData) {
        if (errCode == 413) {
            k93_send_error(fd, 413, "Payload Too Large", @"Cover JPEG exceeds 2 MB limit");
        } else {
            k93_send_error(fd, 400, "Bad Request", @"Failed to read cover image body");
        }
        return;
    }

    /* Validate JPEG SOI header (0xFF 0xD8 0xFF) without decoding pixels on iPad. */
    if (jpegData.length < 16) {
        k93_send_error(fd, 400, "Bad Request", @"Cover payload too small");
        return;
    }
    const uint8_t *bytes = (const uint8_t *)jpegData.bytes;
    if (!(bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF)) {
        k93_send_error(fd, 400, "Bad Request", @"Cover payload must be a downscaled JPEG image");
        return;
    }

    NSString *coversDir = [self.rootDirectory stringByAppendingPathComponent:@".covers"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:coversDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create .covers directory");
        return;
    }

    NSString *stem = (book.partialMD5.length == 32)
        ? book.partialMD5
        : [NSString stringWithFormat:@"book_%lld", book.bookId];
    NSString *coverPath = [coversDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jpg", stem]];

    NSError *writeErr = nil;
    if (![jpegData writeToFile:coverPath options:NSDataWritingAtomic error:&writeErr]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to write cover JPEG");
        return;
    }

    [db updateCoverCachePath:coverPath forBookId:book.bookId];
    [[K93LibraryManager sharedManager] clearMemoryCache];

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"bookId": @(book.bookId),
        @"coverPath": coverPath,
        @"bytes": @(jpegData.length)
    });

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

- (K93Database *)activeDatabase {
    return self.database ?: [K93Database sharedDatabase];
}

- (K93StarDictManager *)activeStarDictManager {
    return self.starDictManager ?: [K93StarDictManager sharedManager];
}

#pragma mark - Collections & Batch Book Updates (/api/collections, /api/books/batch)

- (void)handleGetCollectionsFD:(int)fd {
    K93Database *db = [self activeDatabase];
    NSArray<NSString *> *names = [db allCollectionNames] ?: @[];
    NSArray<K93Collection *> *cols = [db allCollections] ?: @[];
    NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:cols.count];
    for (K93Collection *c in cols) {
        [items addObject:@{
            @"id": @(c.collectionId),
            @"name": c.name ?: @"",
            @"bookCount": @(c.bookCount)
        }];
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"collections": names,
        @"items": items
    });
}

- (void)handleBatchUpdateBooksFD:(int)fd
                         headers:(NSDictionary<NSString *, NSString *> *)headers
                     initialBody:(const uint8_t *)initialBody
                  initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    id rawIds = body[@"ids"];
    if (![rawIds isKindOfClass:[NSArray class]] || [(NSArray *)rawIds count] == 0) {
        k93_send_error(fd, 400, "Bad Request", @"ids must be a non-empty array of book IDs");
        return;
    }
    NSArray *rawIdArray = (NSArray *)rawIds;
    if (rawIdArray.count > 5000) {
        k93_send_error(fd, 400, "Bad Request", @"Too many book IDs in batch request");
        return;
    }

    NSMutableArray<NSNumber *> *bookIds = [NSMutableArray arrayWithCapacity:rawIdArray.count];
    for (id item in rawIdArray) {
        int64_t bid = 0;
        if ([item isKindOfClass:[NSNumber class]]) {
            bid = [(NSNumber *)item longLongValue];
        } else if ([item isKindOfClass:[NSString class]]) {
            bid = [(NSString *)item longLongValue];
        }
        if (bid <= 0) {
            k93_send_error(fd, 400, "Bad Request", @"All book IDs must be positive integers");
            return;
        }
        [bookIds addObject:@(bid)];
    }

    NSString *seriesName = nil;
    id rawSeries = body[@"series_name"];
    if (rawSeries != nil && rawSeries != [NSNull null]) {
        if (![rawSeries isKindOfClass:[NSString class]]) {
            k93_send_error(fd, 400, "Bad Request", @"series_name must be a string");
            return;
        }
        seriesName = [(NSString *)rawSeries stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }

    NSNumber *readingStatus = nil;
    id rawStatus = body[@"reading_status"];
    if (rawStatus != nil && rawStatus != [NSNull null]) {
        if ([rawStatus isKindOfClass:[NSNumber class]]) {
            NSInteger st = [(NSNumber *)rawStatus integerValue];
            if (st < K93ReadingStatusUnread || st > K93ReadingStatusFinished) {
                k93_send_error(fd, 400, "Bad Request", @"reading_status must be 0, 1, or 2");
                return;
            }
            readingStatus = @(st);
        } else if ([rawStatus isKindOfClass:[NSString class]]) {
            NSString *s = [[(NSString *)rawStatus stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
            if ([s isEqualToString:@"0"] || [s isEqualToString:@"unread"]) {
                readingStatus = @(K93ReadingStatusUnread);
            } else if ([s isEqualToString:@"1"] || [s isEqualToString:@"reading"]) {
                readingStatus = @(K93ReadingStatusReading);
            } else if ([s isEqualToString:@"2"] || [s isEqualToString:@"finished"]) {
                readingStatus = @(K93ReadingStatusFinished);
            } else {
                k93_send_error(fd, 400, "Bad Request", @"Invalid reading_status value");
                return;
            }
        } else {
            k93_send_error(fd, 400, "Bad Request", @"reading_status must be integer or status name");
            return;
        }
    }

    NSString *collectionName = nil;
    id rawCol = body[@"collection"];
    if (rawCol != nil && rawCol != [NSNull null]) {
        if (![rawCol isKindOfClass:[NSString class]]) {
            k93_send_error(fd, 400, "Bad Request", @"collection must be a string");
            return;
        }
        NSString *trimmedCol = [(NSString *)rawCol stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmedCol.length > 0) {
            collectionName = trimmedCol;
        }
    }

    if (seriesName == nil && readingStatus == nil && collectionName == nil) {
        k93_send_error(fd, 400, "Bad Request", @"Provide series_name, reading_status, or collection");
        return;
    }

    BOOL isSettingUnread = (readingStatus != nil && readingStatus.integerValue == K93ReadingStatusUnread);
    BOOL resetProgress = isSettingUnread;
    id rawResetProg = body[@"resetProgress"] ?: body[@"reset_progress"];
    if ([rawResetProg isKindOfClass:[NSNumber class]]) {
        resetProgress = [(NSNumber *)rawResetProg boolValue];
    }
    BOOL alsoResetStats = NO;
    id rawResetStats = body[@"alsoResetStats"] ?: body[@"resetStats"] ?: body[@"also_reset_stats"];
    if ([rawResetStats isKindOfClass:[NSNumber class]]) {
        alsoResetStats = [(NSNumber *)rawResetStats boolValue];
    }

    NSInteger updated = [[self activeDatabase] batchUpdateBookIds:bookIds
                                                       seriesName:seriesName
                                                    readingStatus:readingStatus
                                                   collectionName:collectionName
                                          resetProgressWhenUnread:resetProgress
                                                   alsoResetStats:alsoResetStats];
    if (updated < 0) {
        k93_send_error(fd, 500, "Internal Server Error", @"Batch update transaction failed");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"updatedCount": @(updated),
        @"resetProgress": @(isSettingUnread && resetProgress),
        @"alsoResetStats": @(isSettingUnread && resetProgress && alsoResetStats)
    });

    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:K93LibraryDidChangeNotification object:nil];
    });
}

#pragma mark - Offline StarDict Dictionary Endpoints (/api/dicts)

- (void)handleGetDictsFD:(int)fd {
    K93StarDictManager *mgr = [self activeStarDictManager];
    NSArray<NSDictionary<NSString *, id> *> *dicts = [mgr dictionariesJSONArray] ?: @[];
    NSArray<NSDictionary<NSString *, id> *> *wikdict = [mgr wikDictCatalogWithStatus] ?: @[];
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"dictsDir": mgr.dictionariesDirectory ?: @"",
        @"totalResidentBytes": @([mgr totalResidentBytes]),
        @"dictionaries": dicts,
        @"wikdictCatalog": wikdict
    });
}

- (void)handleDownloadWikDictFD:(int)fd
                        headers:(NSDictionary<NSString *, NSString *> *)headers
                    initialBody:(const uint8_t *)initialBody
                 initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *rawPair = [body[@"pair"] isKindOfClass:[NSString class]] ? body[@"pair"] : @"";
    NSString *pair = [[rawPair stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (pair.length == 0 || ![K93StarDictManager wikDictURLStringForPair:pair]) {
        k93_send_error(fd, 400, "Bad Request", @"Unsupported WikDict language pair");
        return;
    }

    struct timeval tv;
    tv.tv_sec = 180;
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    K93StarDictManager *mgr = [self activeStarDictManager];
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block BOOL dlOK = NO;
    __block NSString *dlBase = nil;
    __block NSError *dlErr = nil;

    [mgr downloadWikDictPair:pair completion:^(BOOL success, NSString * _Nullable installedBasename, NSError * _Nullable error) {
        dlOK = success;
        dlBase = [installedBasename copy];
        dlErr = error;
        dispatch_semaphore_signal(sem);
    }];

    long waitRes = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(180.0 * NSEC_PER_SEC)));
    if (waitRes != 0) {
        k93_send_error(fd, 504, "Gateway Timeout", @"WikDict download timed out");
        return;
    }
    if (!dlOK) {
        k93_send_error(fd, 502, "Bad Gateway", dlErr.localizedDescription ?: @"WikDict download failed");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"pair": pair,
        @"basename": dlBase ?: @"",
        @"totalResidentBytes": @([mgr totalResidentBytes]),
        @"dictionaries": [mgr dictionariesJSONArray] ?: @[],
        @"wikdictCatalog": [mgr wikDictCatalogWithStatus] ?: @[]
    });
}

- (void)handleUploadDictsFD:(int)fd
                    headers:(NSDictionary<NSString *, NSString *> *)headers
                initialBody:(const uint8_t *)initialBody
             initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    long long contentLength = [clStr longLongValue];
    if (contentLength <= 0 || contentLength > K93_HTTP_MAX_DICT_BYTES) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid dictionary upload size (max 256 MB)");
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_dict_%d_%u", getpid(), arc4random()]];
    if (![fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create dictionary staging directory");
        return;
    }

    NSMutableArray<NSDictionary *> *stagedFiles = [NSMutableArray array];
    NSString *ct = headers[@"content-type"] ?: @"";
    char boundary[K93_MULTIPART_MAX_BOUNDARY];

    if (k93_multipart_extract_boundary(ct.UTF8String, boundary, sizeof(boundary)) == K93_MP_OK) {
        k93_upload_ctx_t uploadCtx = { .files = stagedFiles };
        k93_mp_callbacks_t cbs;
        memset(&cbs, 0, sizeof(cbs));
        cbs.on_file_begin = k93_on_dict_file_begin;
        cbs.on_file_end = k93_on_upload_file_end;
        cbs.user_data = &uploadCtx;

        k93_multipart_parser_t *parser = k93_multipart_create(boundary, tmpDir.UTF8String, &cbs);
        if (!parser) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Dictionary multipart parser init failed");
            return;
        }
        k93_mp_status_t status = K93_MP_OK;
        long long remaining = contentLength;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            status = k93_multipart_feed(parser, initialBody, take);
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && remaining > 0 && status == K93_MP_OK) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; status = K93_MP_ERR_IO; break; }
            if (n == 0) break;
            remaining -= n;
            status = k93_multipart_feed(parser, ioBuf, (size_t)n);
        }
        free(ioBuf);
        if (status == K93_MP_OK) status = k93_multipart_finish(parser);
        BOOL mpOK = (status == K93_MP_DONE && k93_multipart_files_completed(parser) > 0);
        k93_multipart_destroy(parser);

        if (!mpOK || stagedFiles.count == 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request",
                           @"Invalid or unsupported dictionary file (.ifo, .idx, .idx.gz, .dict, .dict.dz, .syn required)");
            return;
        }
    } else {
        NSString *rawName = headers[@"x-k93-filename"];
        NSString *safeName = [K93WiFiServer sanitizeDictionaryFilename:rawName];
        if (!safeName) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request",
                           @"Invalid or unsafe X-K93-Filename (.ifo, .idx, .idx.gz, .dict, .dict.dz, .syn required)");
            return;
        }

        NSString *stagedPath = [tmpDir stringByAppendingPathComponent:safeName];
        int outFD = open(stagedPath.UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (outFD < 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Could not write staged dictionary file");
            return;
        }
        long long remaining = contentLength;
        BOOL writeOK = YES;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            if (write(outFD, initialBody, take) != (ssize_t)take) writeOK = NO;
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && writeOK && remaining > 0) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; writeOK = NO; break; }
            if (n == 0) break;
            if (write(outFD, ioBuf, (size_t)n) != n) { writeOK = NO; break; }
            remaining -= n;
        }
        free(ioBuf);
        close(outFD);

        if (!writeOK || remaining != 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request", @"Dictionary file upload incomplete");
            return;
        }
        [stagedFiles addObject:@{
            @"filename": safeName,
            @"path": stagedPath,
            @"bytes": @(contentLength)
        }];
    }

    K93StarDictManager *mgr = [self activeStarDictManager];
    NSString *dictsDir = mgr.dictionariesDirectory;
    if (dictsDir.length == 0) {
        dictsDir = [K93StarDictManager defaultDictionariesDirectory];
    }
    NSError *dirErr = nil;
    if (![fm createDirectoryAtPath:dictsDir withIntermediateDirectories:YES attributes:nil error:&dirErr]) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create dictionaries directory");
        return;
    }

    NSString *stdDictsDir = [dictsDir stringByStandardizingPath];
    NSString *dictsPrefix = [stdDictsDir hasSuffix:@"/"] ? stdDictsDir : [stdDictsDir stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *uploadedNames = [NSMutableArray arrayWithCapacity:stagedFiles.count];

    for (NSDictionary *entry in stagedFiles) {
        NSString *safeName = [K93WiFiServer sanitizeDictionaryFilename:entry[@"filename"]];
        NSString *srcPath = entry[@"path"];
        if (!safeName || srcPath.length == 0 || ![fm fileExistsAtPath:srcPath]) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request", @"Unsafe or unsupported dictionary filename");
            return;
        }
        NSString *destPath = [[dictsDir stringByAppendingPathComponent:safeName] stringByStandardizingPath];
        if (![destPath hasPrefix:dictsPrefix]) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 400, "Bad Request", @"Path traversal rejected");
            return;
        }
        [fm removeItemAtPath:destPath error:nil];
        NSError *mvErr = nil;
        if (![fm moveItemAtPath:srcPath toPath:destPath error:&mvErr]) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to save dictionary file");
            return;
        }
        [uploadedNames addObject:safeName];
    }

    [fm removeItemAtPath:tmpDir error:nil];
    [mgr reloadDictionariesSync];

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"uploaded": uploadedNames,
        @"dictsDir": dictsDir,
        @"totalResidentBytes": @([mgr totalResidentBytes]),
        @"dictionaries": [mgr dictionariesJSONArray] ?: @[]
    });
}

- (void)handleDeleteDictFD:(int)fd
                  basename:(nullable NSString *)basename
               queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    NSString *target = basename.length > 0 ? basename : queryParams[@"basename"];
    NSString *safeBase = [K93WiFiServer sanitizeDictionaryBasename:target];
    if (!safeBase) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid or unsafe dictionary basename");
        return;
    }

    K93StarDictManager *mgr = [self activeStarDictManager];
    NSError *err = nil;
    if (![mgr deleteDictionaryWithBasename:safeBase error:&err]) {
        k93_send_error(fd, 404, "Not Found", err.localizedDescription ?: @"Dictionary not found");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"deleted": safeBase,
        @"totalResidentBytes": @([mgr totalResidentBytes]),
        @"dictionaries": [mgr dictionariesJSONArray] ?: @[]
    });
}

#pragma mark - Reading Stats Endpoints (/api/stats, /api/stats/reset, /api/stats/day/:date)

+ (BOOL)isValidISODateString:(nullable NSString *)dateStr {
    if (!dateStr || dateStr.length != 10) return NO;
    const char *s = dateStr.UTF8String;
    if (!s || strlen(s) != 10) return NO;
    if (s[4] != '-' || s[7] != '-') return NO;
    for (int i = 0; i < 10; i++) {
        if (i == 4 || i == 7) continue;
        if (s[i] < '0' || s[i] > '9') return NO;
    }
    int year = (s[0] - '0') * 1000 + (s[1] - '0') * 100 + (s[2] - '0') * 10 + (s[3] - '0');
    int month = (s[5] - '0') * 10 + (s[6] - '0');
    int day = (s[8] - '0') * 10 + (s[9] - '0');
    if (year < 1970 || year > 2100 || month < 1 || month > 12 || day < 1 || day > 31) {
        return NO;
    }
    return YES;
}

- (void)handleGetStatsFD:(int)fd queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    (void)queryParams;
    K93Database *db = [self activeDatabase];
    K93ReadingStatsSummary *summary = [db readingStatsSummary];
    NSMutableDictionary *payload = summary
        ? [[summary toJSONDictionary] mutableCopy]
        : [@{
            @"todayMinutes": @(0),
            @"last7DaysMinutes": @(0),
            @"totalMinutes": @(0),
            @"currentStreakDays": @(0),
            @"longestStreakDays": @(0),
            @"booksFinished": @(0),
            @"daily": @[],
            @"topBooks": @[]
        } mutableCopy];
    NSArray<K93DailyReadingBucket *> *history = [db dailyReadingStatEntriesWithLimit:90] ?: @[];
    NSMutableArray<NSDictionary *> *histJSON = [NSMutableArray arrayWithCapacity:history.count];
    for (K93DailyReadingBucket *b in history) {
        [histJSON addObject:[b toJSONDictionary]];
    }
    payload[@"dailyHistory"] = histJSON;
    payload[@"ok"] = @YES;
    k93_send_json_obj(fd, 200, "OK", payload);
}

- (void)handleResetStatsFD:(int)fd
                   headers:(NSDictionary<NSString *, NSString *> *)headers
               initialBody:(const uint8_t *)initialBody
            initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    K93Database *db = [self activeDatabase];
    id rawBookId = body[@"bookId"] ?: body[@"book_id"];
    int64_t bookId = 0;
    if ([rawBookId isKindOfClass:[NSNumber class]]) {
        bookId = [(NSNumber *)rawBookId longLongValue];
    } else if ([rawBookId isKindOfClass:[NSString class]]) {
        bookId = [(NSString *)rawBookId longLongValue];
    }

    if (bookId > 0) {
        if (![db resetReadingStatsForBookId:bookId]) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to reset reading stats for book");
            return;
        }
        k93_send_json_obj(fd, 200, "OK", @{
            @"ok": @YES,
            @"scope": @"book",
            @"bookId": @(bookId)
        });
        return;
    }

    if (![db resetAllReadingStats]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to reset all reading stats");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"scope": @"all"
    });
}

- (void)handleDeleteStatsDayFD:(int)fd isoDate:(NSString *)rawDate {
    NSString *decoded = [[rawDate stringByRemovingPercentEncoding] ?: rawDate
                         stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![K93WiFiServer isValidISODateString:decoded]) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid ISO date (expected YYYY-MM-DD)");
        return;
    }
    if (![[self activeDatabase] deleteReadingStatsForISODate:decoded]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to delete reading stats for date");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"deletedDate": decoded
    });
}

#pragma mark - Custom Fonts & Curated Static Google Fonts (/api/fonts, /api/fonts/import)

+ (NSArray<NSDictionary<NSString *, id> *> *)curatedStaticFontCatalog {
    static NSArray<NSDictionary<NSString *, id> *> *sCatalog = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sCatalog = @[
            @{
                @"id": @"ptserif",
                @"name": @"PT Serif",
                @"category": @"Serif",
                @"scripts": @"Latin / Cyrillic / Polish",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptserif/PT_Serif-Web-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptserif/PT_Serif-Web-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptserif/PT_Serif-Web-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptserif/PT_Serif-Web-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"ibmplexserif",
                @"name": @"IBM Plex Serif",
                @"category": @"Editorial Serif",
                @"scripts": @"Latin / Polish",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexserif/IBMPlexSerif-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexserif/IBMPlexSerif-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexserif/IBMPlexSerif-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexserif/IBMPlexSerif-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"gentiumbookplus",
                @"name": @"Gentium Book Plus",
                @"category": @"Book Serif",
                @"scripts": @"Latin / Cyrillic / Greek",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/gentiumbookplus/GentiumBookPlus-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/gentiumbookplus/GentiumBookPlus-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/gentiumbookplus/GentiumBookPlus-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/gentiumbookplus/GentiumBookPlus-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"spectral",
                @"name": @"Spectral",
                @"category": @"Screen Serif",
                @"scripts": @"Latin / Cyrillic / Polish",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/spectral/Spectral-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/spectral/Spectral-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/spectral/Spectral-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/spectral/Spectral-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"crimsontext",
                @"name": @"Crimson Text",
                @"category": @"Old-Style Serif",
                @"scripts": @"Latin",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/crimsontext/CrimsonText-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/crimsontext/CrimsonText-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/crimsontext/CrimsonText-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/crimsontext/CrimsonText-BoldItalic.ttf"
                ]
            },
            @{
                @"id": @"ptsans",
                @"name": @"PT Sans",
                @"category": @"Humanist Sans",
                @"scripts": @"Latin / Cyrillic / Polish",
                @"license": @"OFL",
                @"urls": @[
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptsans/PT_Sans-Web-Regular.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptsans/PT_Sans-Web-Bold.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptsans/PT_Sans-Web-Italic.ttf",
                    @"https://raw.githubusercontent.com/google/fonts/main/ofl/ptsans/PT_Sans-Web-BoldItalic.ttf"
                ]
            }
        ];
    });
    return sCatalog;
}

- (void)handleGetFontsFD:(int)fd {
    NSArray<K93CustomFontRecord *> *records = [K93FontManager installedCustomFontRecords];
    NSSet<NSURL *> *regSet = [NSSet setWithArray:[K93FontManager registeredCustomFontURLs]];
    NSArray<NSString *> *customFams = [K93FontManager customFontFamilies] ?: @[];
    NSMutableSet<NSString *> *installedLower = [NSMutableSet setWithCapacity:customFams.count];
    for (NSString *cf in customFams) {
        [installedLower addObject:cf.lowercaseString];
    }

    NSMutableArray<NSDictionary *> *arr = [NSMutableArray arrayWithCapacity:records.count];
    for (K93CustomFontRecord *r in records) {
        NSURL *u = r.filePath.length > 0 ? [[NSURL fileURLWithPath:r.filePath] URLByStandardizingPath] : nil;
        [arr addObject:@{
            @"id": @(r.fontId),
            @"familyName": r.familyName ?: @"",
            @"styleName": r.styleName ?: @"Regular",
            @"postscriptName": r.postscriptName ?: @"",
            @"fileName": r.filePath.lastPathComponent ?: @"",
            @"fileSize": @(r.fileSize),
            @"addedAt": @(r.addedAt),
            @"registered": @(u != nil && [regSet containsObject:u])
        }];
    }

    NSArray<NSDictionary<NSString *, id> *> *catalog = [K93WiFiServer curatedStaticFontCatalog];
    NSMutableArray<NSDictionary *> *curatedOut = [NSMutableArray arrayWithCapacity:catalog.count];
    for (NSDictionary *entry in catalog) {
        NSString *name = entry[@"name"] ?: @"";
        NSArray *urls = entry[@"urls"];
        [curatedOut addObject:@{
            @"id": entry[@"id"] ?: @"",
            @"name": name,
            @"category": entry[@"category"] ?: @"",
            @"scripts": entry[@"scripts"] ?: @"",
            @"license": entry[@"license"] ?: @"OFL",
            @"weightsCount": @(urls.count),
            @"installed": @([installedLower containsObject:name.lowercaseString])
        }];
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"activeCustomFamily": [K93FontManager activeCustomFontFamily] ?: @"",
        @"bundled": [K93FontManager bundledFontFamilies] ?: @[],
        @"customFamilies": customFams,
        @"fonts": arr,
        @"curatedCatalog": curatedOut
    });
}

- (void)handleImportCuratedFontFD:(int)fd
                          headers:(NSDictionary<NSString *, NSString *> *)headers
                      initialBody:(const uint8_t *)initialBody
                   initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *fontId = [body[@"id"] isKindOfClass:[NSString class]]
        ? [[body[@"id"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString]
        : @"";
    NSString *directURL = [body[@"url"] isKindOfClass:[NSString class]]
        ? [body[@"url"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";

    NSArray<NSString *> *urlsToFetch = nil;
    NSString *displayFamily = @"";

    if (fontId.length > 0) {
        for (NSDictionary *entry in [K93WiFiServer curatedStaticFontCatalog]) {
            if ([entry[@"id"] isEqualToString:fontId]) {
                urlsToFetch = entry[@"urls"];
                displayFamily = entry[@"name"] ?: fontId;
                break;
            }
        }
        if (urlsToFetch.count == 0) {
            k93_send_error(fd, 400, "Bad Request", @"Unknown curated font id");
            return;
        }
    } else if (directURL.length > 0) {
        NSString *lower = directURL.lowercaseString;
        BOOL allowedPrefix = [directURL hasPrefix:@"https://raw.githubusercontent.com/google/fonts/"];
        BOOL allowedExt = ([lower hasSuffix:@".ttf"] || [lower hasSuffix:@".otf"]);
        if (!allowedPrefix || !allowedExt ||
            [directURL rangeOfString:@".."].location != NSNotFound ||
            [directURL rangeOfString:@"?"].location != NSNotFound) {
            k93_send_error(fd, 400, "Bad Request", @"Only verified static .ttf/.otf files from raw.githubusercontent.com/google/fonts/ are allowed");
            return;
        }
        urlsToFetch = @[directURL];
        displayFamily = directURL.lastPathComponent;
    } else {
        k93_send_error(fd, 400, "Bad Request", @"Provide curated font id or allowed static font url");
        return;
    }

    struct timeval tv;
    tv.tv_sec = 180;
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_gfont_%d_%u", getpid(), arc4random()]];
    if (![fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create temp font directory");
        return;
    }

    NSMutableArray<NSDictionary *> *installed = [NSMutableArray array];
    NSString *firstError = nil;
    int firstStatusCode = 502;

    for (NSString *urlStr in urlsToFetch) {
        NSString *fname = urlStr.lastPathComponent ?: @"font.ttf";
        NSString *stagedPath = [tmpDir stringByAppendingPathComponent:fname];
        [fm removeItemAtPath:stagedPath error:nil];

        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block BOOL dlOK = NO;
        __block NSInteger httpCode = 0;
        __block NSError *dlErr = nil;

        [[K93HTTPClient sharedClient] downloadURLString:urlStr
                                             toFilePath:stagedPath
                                                headers:nil
                                               progress:nil
                                             completion:^(BOOL success, NSInteger statusCode, NSError * _Nullable error) {
            dlOK = success;
            httpCode = statusCode;
            dlErr = error;
            dispatch_semaphore_signal(sem);
        }];

        long waitRes = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45.0 * NSEC_PER_SEC)));
        if (waitRes != 0 || !dlOK || ![fm fileExistsAtPath:stagedPath]) {
            if (!firstError) {
                firstError = dlErr.localizedDescription ?:
                    [NSString stringWithFormat:@"Failed to download %@ (HTTP %ld)", fname, (long)httpCode];
                firstStatusCode = (waitRes != 0) ? 504 : 502;
            }
            [fm removeItemAtPath:stagedPath error:nil];
            continue;
        }

        /* Strict K93SFNTValidator check before installation (rejects variable fvar / WOFF / WOFF2). */
        k93_sfnt_info_t sfntInfo;
        char errBuf[256];
        memset(&sfntInfo, 0, sizeof(sfntInfo));
        errBuf[0] = '\0';
        k93_sfnt_status_t valSt = k93_sfnt_validate_file(stagedPath.UTF8String, &sfntInfo, errBuf, sizeof(errBuf));
        if (valSt != K93_SFNT_OK) {
            if (!firstError) {
                firstError = errBuf[0] ? [NSString stringWithUTF8String:errBuf] : @"Rejected non-static or corrupt font file";
                firstStatusCode = 400;
            }
            [fm removeItemAtPath:stagedPath error:nil];
            continue;
        }

        NSError *installErr = nil;
        K93CustomFontRecord *saved = [K93FontManager installCustomFontFromPath:stagedPath
                                                              originalFilename:fname
                                                                         error:&installErr];
        [fm removeItemAtPath:stagedPath error:nil];
        if (!saved) {
            if (!firstError) {
                firstError = installErr.localizedDescription ?: @"Font installation rejected";
                firstStatusCode = 400;
            }
            continue;
        }

        [installed addObject:@{
            @"id": @(saved.fontId),
            @"familyName": saved.familyName ?: @"",
            @"styleName": saved.styleName ?: @"Regular",
            @"postscriptName": saved.postscriptName ?: @"",
            @"fileSize": @(saved.fileSize)
        }];
    }

    [fm removeItemAtPath:tmpDir error:nil];

    if (installed.count == 0) {
        const char *stText = (firstStatusCode == 400) ? "Bad Request" :
                             (firstStatusCode == 504) ? "Gateway Timeout" : "Bad Gateway";
        k93_send_error(fd, firstStatusCode, stText, firstError ?: @"Unable to import static font");
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"familyName": displayFamily,
        @"installedCount": @(installed.count),
        @"installed": installed
    });
}

- (void)handleUploadFontFD:(int)fd
                   headers:(NSDictionary<NSString *, NSString *> *)headers
               initialBody:(const uint8_t *)initialBody
            initialBodyLen:(size_t)initialBodyLen {
    NSString *expect = headers[@"expect"];
    if (expect && [expect.lowercaseString rangeOfString:@"100-continue"].location != NSNotFound) {
        const char *cont = "HTTP/1.1 100 Continue\r\n\r\n";
        k93_send_all(fd, cont, strlen(cont));
    }

    NSString *clStr = headers[@"content-length"];
    if (!clStr) {
        k93_send_error(fd, 411, "Length Required", @"Content-Length required");
        return;
    }
    long long contentLength = [clStr longLongValue];
    if (contentLength <= 0 || contentLength > K93_HTTP_MAX_FONT_BYTES) {
        k93_send_error(fd, 400, "Bad Request", @"Invalid font upload size (max 32 MB)");
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"k93_font_%d_%u", getpid(), arc4random()]];
    if (![fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil]) {
        k93_send_error(fd, 500, "Internal Server Error", @"Failed to create font staging directory");
        return;
    }

    NSString *stagedPath = nil;
    NSString *origFilename = nil;
    NSString *ct = headers[@"content-type"] ?: @"";
    char boundary[K93_MULTIPART_MAX_BOUNDARY];

    if (k93_multipart_extract_boundary(ct.UTF8String, boundary, sizeof(boundary)) == K93_MP_OK) {
        k93_multipart_parser_t *parser = k93_multipart_create(boundary, tmpDir.UTF8String, NULL);
        if (!parser) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Font multipart parser init failed");
            return;
        }
        k93_mp_status_t status = K93_MP_OK;
        long long remaining = contentLength;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            status = k93_multipart_feed(parser, initialBody, take);
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && remaining > 0 && status == K93_MP_OK) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; status = K93_MP_ERR_IO; break; }
            if (n == 0) break;
            remaining -= n;
            status = k93_multipart_feed(parser, ioBuf, (size_t)n);
        }
        free(ioBuf);
        if (status == K93_MP_OK) status = k93_multipart_finish(parser);
        if (status == K93_MP_DONE && k93_multipart_files_completed(parser) > 0) {
            const char *saved = k93_multipart_last_saved_path(parser);
            const char *fname = k93_multipart_last_filename(parser);
            if (saved && saved[0]) stagedPath = [NSString stringWithUTF8String:saved];
            if (fname && fname[0]) origFilename = [NSString stringWithUTF8String:fname];
        }
        k93_multipart_destroy(parser);
    } else {
        origFilename = headers[@"x-k93-filename"] ?: @"upload.ttf";
        stagedPath = [tmpDir stringByAppendingPathComponent:@"upload.font"];
        int outFD = open(stagedPath.UTF8String, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (outFD < 0) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Could not write staged font file");
            return;
        }
        long long remaining = contentLength;
        BOOL writeOK = YES;
        if (initialBodyLen > 0) {
            size_t take = (size_t)MIN((long long)initialBodyLen, remaining);
            if (write(outFD, initialBody, take) != (ssize_t)take) writeOK = NO;
            remaining -= (long long)take;
        }
        uint8_t *ioBuf = (uint8_t *)malloc(K93_HTTP_IO_CHUNK_SIZE);
        while (ioBuf && writeOK && remaining > 0) {
            size_t want = (size_t)MIN((long long)K93_HTTP_IO_CHUNK_SIZE, remaining);
            ssize_t n = recv(fd, ioBuf, want, 0);
            if (n < 0) { if (errno == EINTR) continue; writeOK = NO; break; }
            if (n == 0) break;
            if (write(outFD, ioBuf, (size_t)n) != n) { writeOK = NO; break; }
            remaining -= n;
        }
        free(ioBuf);
        close(outFD);
        if (!writeOK || remaining != 0) stagedPath = nil;
    }

    if (!stagedPath || ![fm fileExistsAtPath:stagedPath]) {
        [fm removeItemAtPath:tmpDir error:nil];
        k93_send_error(fd, 400, "Bad Request", @"Font upload incomplete");
        return;
    }

    NSError *installErr = nil;
    K93CustomFontRecord *saved = [K93FontManager installCustomFontFromPath:stagedPath
                                                          originalFilename:origFilename
                                                                     error:&installErr];
    [fm removeItemAtPath:tmpDir error:nil];

    if (!saved) {
        NSString *msg = installErr.localizedDescription ?: @"Invalid font file (static .ttf or .otf required)";
        k93_send_error(fd, 400, "Bad Request", msg);
        return;
    }

    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"font": @{
            @"id": @(saved.fontId),
            @"familyName": saved.familyName ?: @"",
            @"styleName": saved.styleName ?: @"Regular",
            @"postscriptName": saved.postscriptName ?: @"",
            @"fileName": saved.filePath.lastPathComponent ?: @"",
            @"fileSize": @(saved.fileSize),
            @"addedAt": @(saved.addedAt)
        }
    });
}

- (void)handleDeleteFontFD:(int)fd
                identifier:(nullable NSString *)identifier
               queryParams:(NSDictionary<NSString *, NSString *> *)queryParams {
    NSString *target = identifier.length > 0 ? identifier : (queryParams[@"id"] ?: queryParams[@"postscript"]);
    target = [target stringByRemovingPercentEncoding] ?: target;
    if (target.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"Missing font id or postscript name");
        return;
    }

    NSError *err = nil;
    BOOL deleted = NO;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    if ([target rangeOfCharacterFromSet:nonDigits].location == NSNotFound && [target longLongValue] > 0) {
        deleted = [K93FontManager deleteCustomFontWithId:[target longLongValue] error:&err];
    } else {
        deleted = [K93FontManager deleteCustomFontWithPostScriptName:target error:&err];
    }

    if (!deleted) {
        k93_send_error(fd, 404, "Not Found", err.localizedDescription ?: @"Custom font not found");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"deleted": target});
}

- (void)handleDeleteBookFD:(int)fd encodedName:(NSString *)encodedName {
    NSString *safeName = k93_validate_book_url_name(encodedName);
    if (!safeName) {
        k93_send_error(fd, 400, "Bad Request", @"unsupported or unsafe filename");
        return;
    }

    NSString *fullPath = [self.rootDirectory stringByAppendingPathComponent:safeName];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:fullPath]) {
        k93_send_error(fd, 404, "Not Found", @"book not found");
        return;
    }

    NSError *rmErr = nil;
    if (![fm removeItemAtPath:fullPath error:&rmErr]) {
        k93_send_error(fd, 500, "Internal Server Error", @"delete failed");
        return;
    }

    [[self activeDatabase] deleteBookAtPath:fullPath];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"deleted": safeName});

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        K93WiFiServerChangeBlock cb = strongSelf.onBooksChanged;
        if (cb) cb(nil);
        id<K93WiFiServerDelegate> del = strongSelf.delegate;
        if ([del respondsToSelector:@selector(wifiServer:didDeleteFile:)]) {
            [del wifiServer:strongSelf didDeleteFile:safeName];
        }
        [[NSNotificationCenter defaultCenter] postNotificationName:K93WiFiServerDidDeleteFileNotification
                                                            object:strongSelf
                                                          userInfo:@{K93WiFiServerFilenameKey: safeName}];
    });
}

#pragma mark - Bookmarks & Notes Endpoints

- (NSDictionary *)collectBookmarksAndHighlightsFilteredBy:(nullable NSString *)query {
    K93Database *db = [self activeDatabase];
    NSArray<K93Book *> *books = [db allBooksSortedBy:K93SortOrderTitle searchQuery:nil];
    NSMutableDictionary<NSNumber *, K93Book *> *bookById = [NSMutableDictionary dictionary];
    for (K93Book *b in books) {
        bookById[@(b.bookId)] = b;
    }

    NSString *lq = query.length > 0 ? query.lowercaseString : nil;
    NSMutableArray<NSDictionary *> *bmOut = [NSMutableArray array];
    for (K93Bookmark *bm in [db allBookmarks]) {
        K93Book *bk = bookById[@(bm.bookId)];
        NSString *bTitle = bk.title.length > 0 ? bk.title : (bk.fileName ?: @"Unknown Book");
        NSString *bAuthor = bk.author ?: @"";
        if (lq) {
            NSString *hay = [[NSString stringWithFormat:@"%@ %@ %@ %@", bTitle, bAuthor, bm.label ?: @"", bm.excerpt ?: @""] lowercaseString];
            if ([hay rangeOfString:lq].location == NSNotFound) continue;
        }
        [bmOut addObject:@{
            @"id": @(bm.bookmarkId),
            @"bookId": @(bm.bookId),
            @"bookTitle": bTitle,
            @"bookAuthor": bAuthor,
            @"bookFileName": bk.fileName ?: @"",
            @"pageIndex": @(bm.pageIndex),
            @"chapterIndex": @(bm.chapterIndex),
            @"label": bm.label ?: @"",
            @"excerpt": bm.excerpt ?: @"",
            @"createdAt": @(bm.createdAt)
        }];
    }

    NSMutableArray<NSDictionary *> *hlOut = [NSMutableArray array];
    for (K93Highlight *hl in [db allHighlights]) {
        K93Book *bk = bookById[@(hl.bookId)];
        NSString *bTitle = bk.title.length > 0 ? bk.title : (bk.fileName ?: @"Unknown Book");
        NSString *bAuthor = bk.author ?: @"";
        if (lq) {
            NSString *hay = [[NSString stringWithFormat:@"%@ %@ %@ %@", bTitle, bAuthor, hl.selectedText ?: @"", hl.note ?: @""] lowercaseString];
            if ([hay rangeOfString:lq].location == NSNotFound) continue;
        }
        [hlOut addObject:@{
            @"id": @(hl.highlightId),
            @"bookId": @(hl.bookId),
            @"bookTitle": bTitle,
            @"bookAuthor": bAuthor,
            @"bookFileName": bk.fileName ?: @"",
            @"pageIndex": @(hl.pageIndex),
            @"chapterIndex": @(hl.chapterIndex),
            @"selectedText": hl.selectedText ?: @"",
            @"note": hl.note ?: @"",
            @"colorHex": hl.colorHex ?: @"#FFE58F",
            @"createdAt": @(hl.createdAt)
        }];
    }

    NSMutableArray<NSDictionary *> *anOut = [NSMutableArray array];
    for (K93AudioNote *an in [db allAudioNotes]) {
        K93Book *bk = bookById[@(an.bookId)];
        NSString *bTitle = bk.title.length > 0 ? bk.title : (bk.fileName ?: @"Unknown Audiobook");
        NSString *bAuthor = bk.author ?: @"";
        NSString *locStr = K93FormatDurationSeconds(an.timestampSeconds);
        if (an.chapterTitle.length > 0) {
            locStr = [NSString stringWithFormat:@"%@ (%@)", locStr, an.chapterTitle];
        }
        if (lq) {
            NSString *hay = [[NSString stringWithFormat:@"%@ %@ %@ %@", bTitle, bAuthor, an.note ?: @"", locStr] lowercaseString];
            if ([hay rangeOfString:lq].location == NSNotFound) continue;
        }
        [anOut addObject:@{
            @"id": @(an.noteId),
            @"bookId": @(an.bookId),
            @"bookTitle": bTitle,
            @"bookAuthor": bAuthor,
            @"bookFileName": bk.fileName ?: @"",
            @"timestampSec": @(an.timestampSeconds),
            @"chapterIndex": @(an.chapterIndex),
            @"chapterTitle": an.chapterTitle ?: @"",
            @"location": locStr,
            @"note": an.note ?: @"",
            @"createdAt": @(an.createdAt)
        }];
    }

    return @{
        @"ok": @YES,
        @"bookmarks": bmOut,
        @"highlights": hlOut,
        @"audioNotes": anOut
    };
}

- (void)handleGetBookmarksFD:(int)fd query:(nullable NSString *)query {
    k93_send_json_obj(fd, 200, "OK", [self collectBookmarksAndHighlightsFilteredBy:query]);
}

- (void)handleExportHighlightsFD:(int)fd format:(nullable NSString *)format {
    NSString *fmt = format.lowercaseString.length > 0 ? format.lowercaseString : @"json";
    NSArray<K93ExportableNote *> *notes = [[self activeDatabase] allExportableNotesAndHighlights] ?: @[];
    double nowEpoch = [[NSDate date] timeIntervalSince1970];

    if ([fmt isEqualToString:@"json"]) {
        NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:notes.count];
        for (K93ExportableNote *n in notes) {
            [items addObject:@{
                @"kind": (n.kind == K93ExportableNoteKindAudioNote) ? @"audio_note" : @"highlight",
                @"id": @(n.recordId),
                @"bookId": @(n.bookId),
                @"title": n.bookTitle ?: @"",
                @"author": n.bookAuthor ?: @"",
                @"format": n.bookFormat ?: @"",
                @"quote": n.quoteText ?: @"",
                @"note": n.noteText ?: @"",
                @"location": n.location ?: @"",
                @"color": n.colorHex ?: @"",
                @"pageIndex": @(n.pageIndex),
                @"chapterIndex": @(n.chapterIndex),
                @"timestampSeconds": @(n.timestampSeconds),
                @"createdAt": @(n.createdAt),
                @"date": n.createdISODate ?: K93FormatISODate(n.createdAt),
                @"timestamp": n.createdISOTimestamp ?: K93FormatISOTimestamp(n.createdAt)
            }];
        }
        NSDictionary *payload = @{
            @"ok": @YES,
            @"exportedAt": K93FormatISOTimestamp(nowEpoch),
            @"count": @(items.count),
            @"items": items
        };
        NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingPrettyPrinted error:nil] ?: [NSData data];
        k93_send_response_extra(fd, 200, "OK",
                                "application/json; charset=utf-8",
                                "Content-Disposition: attachment; filename=\"K93Reader-Highlights.json\"\r\n",
                                json.bytes, json.length);
        return;
    }

    if ([fmt isEqualToString:@"readwise_csv"]) {
        size_t count = notes.count;
        k93_export_entry_t *cEntries = count > 0 ? (k93_export_entry_t *)calloc(count, sizeof(k93_export_entry_t)) : NULL;
        for (size_t i = 0; i < count; i++) {
            K93ExportableNote *n = notes[i];
            cEntries[i].book_title = n.bookTitle.UTF8String;
            cEntries[i].book_author = n.bookAuthor.UTF8String;
            cEntries[i].book_format = n.bookFormat.UTF8String;
            cEntries[i].quote = n.quoteText.UTF8String;
            cEntries[i].note = n.noteText.UTF8String;
            cEntries[i].location = n.location.UTF8String;
            cEntries[i].color = n.colorHex.UTF8String;
            cEntries[i].url = "";
            cEntries[i].created_at = n.createdAt;
            cEntries[i].is_audio_note = (n.kind == K93ExportableNoteKindAudioNote);
        }
        size_t csvLen = 0;
        char *csvBuf = k93_export_format_readwise_csv(cEntries, count, &csvLen);
        free(cEntries);
        if (!csvBuf) {
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to format Readwise CSV");
            return;
        }
        k93_send_response_extra(fd, 200, "OK",
                                "text/csv; charset=utf-8",
                                "Content-Disposition: attachment; filename=\"K93Reader-Readwise.csv\"\r\n",
                                csvBuf, csvLen);
        free(csvBuf);
        return;
    }

    if ([fmt isEqualToString:@"obsidian_zip"]) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                            [NSString stringWithFormat:@"k93_obsidian_%d_%u", getpid(), arc4random()]];
        [fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *zipPath = [tmpDir stringByAppendingPathComponent:@"K93Reader-Obsidian.zip"];

        mz_zip_archive zip;
        memset(&zip, 0, sizeof(zip));
        if (!mz_zip_writer_init_file(&zip, zipPath.UTF8String, 0)) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to initialize Obsidian ZIP");
            return;
        }

        NSMutableArray<NSNumber *> *orderedBookIds = [NSMutableArray array];
        NSMutableDictionary<NSNumber *, NSMutableArray<K93ExportableNote *> *> *byBook = [NSMutableDictionary dictionary];
        for (K93ExportableNote *n in notes) {
            NSNumber *key = @(n.bookId);
            NSMutableArray<K93ExportableNote *> *arr = byBook[key];
            if (!arr) {
                arr = [NSMutableArray array];
                byBook[key] = arr;
                [orderedBookIds addObject:key];
            }
            [arr addObject:n];
        }

        BOOL zipOK = YES;
        if (orderedBookIds.count == 0) {
            size_t mdLen = 0;
            char *emptyMd = k93_export_format_obsidian_md("K93Reader Highlights", "K93Reader", "ARCHIVE",
                                                          nowEpoch, NULL, 0, &mdLen);
            if (emptyMd) {
                zipOK = zipOK && mz_zip_writer_add_mem(&zip, "K93Reader-Highlights.md",
                                                       emptyMd, mdLen, MZ_DEFAULT_COMPRESSION);
                free(emptyMd);
            }
        } else {
            NSMutableSet<NSString *> *usedNames = [NSMutableSet set];
            for (NSNumber *bookKey in orderedBookIds) {
                NSArray<K93ExportableNote *> *bookNotes = byBook[bookKey];
                K93ExportableNote *first = bookNotes.firstObject;
                NSString *bTitle = first.bookTitle.length > 0 ? first.bookTitle : @"Untitled";
                NSString *bAuthor = first.bookAuthor ?: @"";
                NSString *bFormat = first.bookFormat ?: @"BOOK";

                size_t cnt = bookNotes.count;
                k93_export_entry_t *cEntries = (k93_export_entry_t *)calloc(cnt, sizeof(k93_export_entry_t));
                for (size_t i = 0; i < cnt; i++) {
                    K93ExportableNote *n = bookNotes[i];
                    cEntries[i].book_title = n.bookTitle.UTF8String;
                    cEntries[i].book_author = n.bookAuthor.UTF8String;
                    cEntries[i].book_format = n.bookFormat.UTF8String;
                    cEntries[i].quote = n.quoteText.UTF8String;
                    cEntries[i].note = n.noteText.UTF8String;
                    cEntries[i].location = n.location.UTF8String;
                    cEntries[i].color = n.colorHex.UTF8String;
                    cEntries[i].url = "";
                    cEntries[i].created_at = n.createdAt;
                    cEntries[i].is_audio_note = (n.kind == K93ExportableNoteKindAudioNote);
                }

                size_t mdLen = 0;
                char *mdBuf = k93_export_format_obsidian_md(bTitle.UTF8String,
                                                            bAuthor.UTF8String,
                                                            bFormat.UTF8String,
                                                            nowEpoch,
                                                            cEntries,
                                                            cnt,
                                                            &mdLen);
                free(cEntries);
                if (!mdBuf) {
                    zipOK = NO;
                    break;
                }

                char fnameBuf[128];
                k93_export_obsidian_filename(bTitle.UTF8String, fnameBuf, sizeof(fnameBuf));
                NSString *candidate = [NSString stringWithUTF8String:fnameBuf] ?: @"Untitled.md";
                NSString *finalName = candidate;
                NSUInteger suffix = 2;
                while ([usedNames containsObject:finalName.lowercaseString]) {
                    NSString *base = [candidate stringByDeletingPathExtension];
                    finalName = [NSString stringWithFormat:@"%@_%lu.md", base, (unsigned long)suffix++];
                }
                [usedNames addObject:finalName.lowercaseString];

                zipOK = zipOK && mz_zip_writer_add_mem(&zip, finalName.UTF8String,
                                                       mdBuf, mdLen, MZ_DEFAULT_COMPRESSION);
                free(mdBuf);
                if (!zipOK) break;
            }
        }

        zipOK = zipOK && mz_zip_writer_finalize_archive(&zip);
        mz_zip_writer_end(&zip);

        if (!zipOK) {
            [fm removeItemAtPath:tmpDir error:nil];
            k93_send_error(fd, 500, "Internal Server Error", @"Failed to write Obsidian ZIP archive");
            return;
        }

        k93_stream_file_fd(fd, zipPath, "application/zip", @"K93Reader-Obsidian.zip");
        [fm removeItemAtPath:tmpDir error:nil];
        return;
    }

    k93_send_error(fd, 400, "Bad Request", @"Unsupported export format. Use obsidian_zip, readwise_csv, or json.");
}

- (void)handleExportBookmarksFD:(int)fd format:(nullable NSString *)format {
    NSDictionary *data = [self collectBookmarksAndHighlightsFilteredBy:nil];
    NSString *fmt = format.lowercaseString ?: @"md";
    if ([fmt isEqualToString:@"json"]) {
        NSData *json = [NSJSONSerialization dataWithJSONObject:data options:NSJSONWritingPrettyPrinted error:nil] ?: [NSData data];
        k93_send_response_extra(fd, 200, "OK",
                                "application/json; charset=utf-8",
                                "Content-Disposition: attachment; filename=\"K93Reader-Bookmarks-Notes.json\"\r\n",
                                json.bytes, json.length);
        return;
    }

    NSMutableString *md = [NSMutableString stringWithString:@"# K93Reader Bookmarks and Notes\n\n"];
    NSArray<NSDictionary *> *highlights = data[@"highlights"];
    NSArray<NSDictionary *> *bookmarks = data[@"bookmarks"];

    [md appendFormat:@"## Highlights and Notes (%lu)\n\n", (unsigned long)highlights.count];
    if (highlights.count == 0) {
        [md appendString:@"No highlights recorded.\n\n"];
    } else {
        for (NSDictionary *h in highlights) {
            NSString *author = [h[@"bookAuthor"] length] > 0 ? [NSString stringWithFormat:@" (%@)", h[@"bookAuthor"]] : @"";
            [md appendFormat:@"### %@%@ - Page %ld\n\n",
             h[@"bookTitle"], author, (long)([h[@"pageIndex"] integerValue] + 1)];
            [md appendFormat:@"> %@\n\n", h[@"selectedText"] ?: @""];
            if ([h[@"note"] length] > 0) {
                [md appendFormat:@"Note: %@\n\n", h[@"note"]];
            }
        }
    }

    [md appendFormat:@"## Bookmarks (%lu)\n\n", (unsigned long)bookmarks.count];
    if (bookmarks.count == 0) {
        [md appendString:@"No bookmarks recorded.\n"];
    } else {
        for (NSDictionary *b in bookmarks) {
            [md appendFormat:@"- **%@** (Page %ld): %@\n",
             b[@"bookTitle"], (long)([b[@"pageIndex"] integerValue] + 1),
             [b[@"label"] length] > 0 ? b[@"label"] : @"Bookmark"];
            if ([b[@"excerpt"] length] > 0) {
                [md appendFormat:@"  Excerpt: %@\n", b[@"excerpt"]];
            }
        }
    }

    NSData *mdData = [md dataUsingEncoding:NSUTF8StringEncoding];
    k93_send_response_extra(fd, 200, "OK",
                            "text/markdown; charset=utf-8",
                            "Content-Disposition: attachment; filename=\"K93Reader-Bookmarks-Notes.md\"\r\n",
                            mdData.bytes, mdData.length);
}

#pragma mark - OPDS & KOReader Sync Endpoints

- (void)handleGetOPDSFD:(int)fd {
    NSArray<K93OPDSCatalog *> *cats = [[K93OPDSClient sharedClient] savedCatalogs];
    NSMutableArray<NSDictionary *> *arr = [NSMutableArray arrayWithCapacity:cats.count];
    for (NSUInteger i = 0; i < cats.count; i++) {
        K93OPDSCatalog *c = cats[i];
        [arr addObject:@{
            @"index": @(i),
            @"name": c.name ?: @"",
            @"url": c.urlString ?: @"",
            @"username": c.username ?: @"",
            @"hasPassword": @(c.password.length > 0),
            @"requiresAuth": @(c.requiresAuth)
        }];
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"catalogs": arr});
}

- (void)handleAddOPDSFD:(int)fd
                headers:(NSDictionary<NSString *, NSString *> *)headers
            initialBody:(const uint8_t *)initialBody
         initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;
    NSString *name = [body[@"name"] isKindOfClass:[NSString class]] ? body[@"name"] : @"";
    NSString *url = [body[@"url"] isKindOfClass:[NSString class]] ? body[@"url"] : @"";
    NSString *user = [body[@"username"] isKindOfClass:[NSString class]] ? body[@"username"] : nil;
    NSString *pass = [body[@"password"] isKindOfClass:[NSString class]] ? body[@"password"] : nil;

    if (name.length == 0 || url.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"name and url are required");
        return;
    }
    [[K93OPDSClient sharedClient] addCatalogWithName:name urlString:url username:user password:pass];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES});
}

- (void)handleEditOPDSFD:(int)fd
                indexStr:(NSString *)indexStr
                 headers:(NSDictionary<NSString *, NSString *> *)headers
             initialBody:(const uint8_t *)initialBody
          initialBodyLen:(size_t)initialBodyLen {
    NSInteger idx = [indexStr integerValue];
    if (idx < 0 || indexStr.length == 0) {
        k93_send_error(fd, 400, "Bad Request", @"invalid catalog index");
        return;
    }
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSArray<K93OPDSCatalog *> *cats = [[K93OPDSClient sharedClient] savedCatalogs];
    if ((NSUInteger)idx >= cats.count) {
        k93_send_error(fd, 404, "Not Found", @"catalog index out of range");
        return;
    }
    K93OPDSCatalog *existing = cats[(NSUInteger)idx];
    NSString *name = [body[@"name"] isKindOfClass:[NSString class]] && [body[@"name"] length] > 0 ? body[@"name"] : existing.name;
    NSString *url = [body[@"url"] isKindOfClass:[NSString class]] && [body[@"url"] length] > 0 ? body[@"url"] : existing.urlString;
    NSString *user = [body[@"username"] isKindOfClass:[NSString class]] ? body[@"username"] : existing.username;
    NSString *passInput = [body[@"password"] isKindOfClass:[NSString class]] ? body[@"password"] : @"";
    NSString *finalPass = (passInput.length > 0) ? passInput : existing.password;
    if (user.length == 0) finalPass = @"";

    BOOL ok = [[K93OPDSClient sharedClient] updateCatalogAtIndex:(NSUInteger)idx
                                                            name:name
                                                       urlString:url
                                                        username:user
                                                        password:finalPass];
    if (!ok) {
        k93_send_error(fd, 400, "Bad Request", @"failed to update catalog");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES});
}

- (void)handleDeleteOPDSFD:(int)fd indexStr:(NSString *)indexStr {
    NSInteger idx = [indexStr integerValue];
    NSArray<K93OPDSCatalog *> *cats = [[K93OPDSClient sharedClient] savedCatalogs];
    if (idx < 0 || indexStr.length == 0 || (NSUInteger)idx >= cats.count) {
        k93_send_error(fd, 404, "Not Found", @"catalog index out of range");
        return;
    }
    [[K93OPDSClient sharedClient] removeCatalogAtIndex:(NSUInteger)idx];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES});
}

- (void)handleGetKoSyncFD:(int)fd {
    K93KoSyncClient *ks = [K93KoSyncClient sharedClient];
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"serverURL": ks.serverURL ?: @"",
        @"username": ks.username ?: @"",
        @"configured": @(ks.isConfigured),
        @"deviceId": ks.deviceId ?: @"",
        @"lastSyncStatus": ks.lastSyncStatusMessage ?: @"",
        @"lastSyncDate": @(ks.lastSyncDate ? [ks.lastSyncDate timeIntervalSince1970] : 0)
    });
}

- (void)handleUpdateKoSyncFD:(int)fd
                     headers:(NSDictionary<NSString *, NSString *> *)headers
                 initialBody:(const uint8_t *)initialBody
              initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    K93KoSyncClient *ks = [K93KoSyncClient sharedClient];
    if ([body[@"clear"] boolValue]) {
        [ks clearCredentials];
        k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"configured": @NO});
        return;
    }

    NSString *url = [body[@"serverURL"] isKindOfClass:[NSString class]] ? body[@"serverURL"] : ks.serverURL;
    NSString *user = [body[@"username"] isKindOfClass:[NSString class]] ? body[@"username"] : ks.username;
    NSString *pass = [body[@"password"] isKindOfClass:[NSString class]] ? body[@"password"] : nil;
    [ks configureServerURL:url ?: @"" username:user ?: @"" plainPassword:pass];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"configured": @(ks.isConfigured)});
}

#pragma mark - Modules, Settings & Cache Maintenance Endpoints

- (void)handleGetModulesFD:(int)fd {
    NSArray *mods = [[K93ModuleRegistry sharedRegistry] serializedModules] ?: @[];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"modules": mods});
}

- (void)handleUpdateModuleFD:(int)fd
                    moduleId:(nullable NSString *)pathModuleId
                     headers:(NSDictionary<NSString *, NSString *> *)headers
                 initialBody:(const uint8_t *)initialBody
              initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;

    NSString *modId = pathModuleId.length > 0
        ? [pathModuleId stringByRemovingPercentEncoding]
        : ([body[@"id"] isKindOfClass:[NSString class]] ? body[@"id"] : nil);
    if (modId.length == 0 || ![body[@"enabled"] isKindOfClass:[NSNumber class]]) {
        k93_send_error(fd, 400, "Bad Request", @"id and enabled boolean required");
        return;
    }

    BOOL enabled = [body[@"enabled"] boolValue];
    BOOL stoppingSelf = ([modId isEqualToString:K93ModuleIdControlCenter] && !enabled);

    if (stoppingSelf) {
        /* Send HTTP 200 before disabling control_center (which stops our listening socket). */
        k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"id": modId, @"enabled": @NO});
        dispatch_async(dispatch_get_main_queue(), ^{
            [[K93ModuleRegistry sharedRegistry] setModule:modId enabled:NO];
        });
        return;
    }

    BOOL ok = [[K93ModuleRegistry sharedRegistry] setModule:modId enabled:enabled];
    if (!ok) {
        k93_send_error(fd, 404, "Not Found", @"unknown module id");
        return;
    }
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES, @"id": modId, @"enabled": @(enabled)});
}

- (void)handleGetSettingsFD:(int)fd {
    NSMutableDictionary *d = [[self currentPreferencesDictionary] mutableCopy];
    d[@"ok"] = @YES;
    d[@"availableFonts"] = [K93FontManager availableFontFamilies] ?: @[@"Literata", @"Atkinson Hyperlegible Next", @"Georgia", @"Palatino", @"Verdana"];
    k93_send_json_obj(fd, 200, "OK", d);
}

- (void)handleUpdateSettingsFD:(int)fd
                       headers:(NSDictionary<NSString *, NSString *> *)headers
                   initialBody:(const uint8_t *)initialBody
                initialBodyLen:(size_t)initialBodyLen {
    NSDictionary *body = [self readJSONDictionaryFromFD:fd headers:headers initialBody:initialBody initialBodyLen:initialBodyLen];
    if (!body) return;
    [self applyPreferencesDictionary:body preserveControlCenter:YES];
    k93_send_json_obj(fd, 200, "OK", @{@"ok": @YES});
}

- (void)handleClearCachesFD:(int)fd {
    [[K93LibraryManager sharedManager] clearAllCaches];
    [[K93BookCoverGenerator sharedGenerator] clearCache];
    K93CacheStats *stats = [[K93LibraryManager sharedManager] cacheStats];
    k93_send_json_obj(fd, 200, "OK", @{
        @"ok": @YES,
        @"coverCacheCount": @(stats ? stats.coverDiskFileCount : 0),
        @"coverCacheBytes": @(stats ? stats.coverDiskBytes : 0),
        @"chapterCacheCount": @(stats ? stats.chapterCacheEntryCount : 0)
    });
}

#pragma mark - Network Address Helpers

- (NSString *)serverURLString {
    NSString *host = self.loopbackOnly ? @"127.0.0.1" : ([K93WiFiServer deviceWiFiIPAddress] ?: @"127.0.0.1");
    return [NSString stringWithFormat:@"http://%@:%u", host, (unsigned)self.boundPort];
}

+ (nullable NSString *)deviceWiFiIPAddress {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0 || !interfaces) {
        return nil;
    }

    NSString *en0Addr = nil;
    NSString *fallbackAddr = nil;

    for (struct ifaddrs *cur = interfaces; cur != NULL; cur = cur->ifa_next) {
        if (!cur->ifa_addr || cur->ifa_addr->sa_family != AF_INET) continue;
        if (!(cur->ifa_flags & IFF_UP) || (cur->ifa_flags & IFF_LOOPBACK)) continue;

        char ipBuf[INET_ADDRSTRLEN];
        const struct sockaddr_in *sin = (const struct sockaddr_in *)cur->ifa_addr;
        if (!inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf))) continue;

        NSString *ifName = [NSString stringWithUTF8String:cur->ifa_name ?: ""];
        NSString *ipStr = [NSString stringWithUTF8String:ipBuf];
        if ([ifName isEqualToString:@"en0"]) {
            en0Addr = ipStr;
            break;
        } else if (!fallbackAddr && [ifName hasPrefix:@"en"]) {
            fallbackAddr = ipStr;
        }
    }

    freeifaddrs(interfaces);
    return en0Addr ?: fallbackAddr;
}

+ (nullable NSString *)sanitizeRelativeUploadPath:(nullable NSString *)rawPath
                                    derivedSeries:(NSString * _Nullable * _Nullable)outSeriesName {
    if (outSeriesName) *outSeriesName = @"";
    if (!rawPath || rawPath.length == 0) {
        return @"";
    }

    NSString *trimmed = [rawPath stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return @"";
    }
    if (trimmed.length > 512) {
        return nil;
    }

    /* Decode percent-encoding once; reject invalid percent sequences. */
    NSString *decoded = [trimmed stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 512) {
        return nil;
    }

    /* Reject absolute paths, home-relative paths, drive prefixes, and control characters. */
    if ([trimmed hasPrefix:@"/"] || [trimmed hasPrefix:@"\\"] || [trimmed hasPrefix:@"~"] ||
        [decoded hasPrefix:@"/"] || [decoded hasPrefix:@"\\"] || [decoded hasPrefix:@"~"] ||
        [decoded rangeOfString:@":"].location != NSNotFound) {
        return nil;
    }
    for (NSUInteger i = 0; i < decoded.length; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (c < 0x20 || c == 0x7F) {
            return nil;
        }
    }

    NSString *normalized = [decoded stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    NSArray<NSString *> *rawParts = [normalized componentsSeparatedByString:@"/"];
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:rawParts.count];
    for (NSString *p in rawParts) {
        if (p.length == 0) continue;
        if ([p isEqualToString:@"."] || [p isEqualToString:@".."] || [p hasPrefix:@"."]) {
            return nil;
        }
        [parts addObject:p];
    }

    if (parts.count == 0) {
        return @"";
    }
    if (parts.count > 9) {
        return nil;
    }

    /* If the trailing component is a supported book filename (e.g. webkitRelativePath), strip it to keep directory path. */
    NSString *lastComp = parts.lastObject;
    if (K93BookFormatFromPath(lastComp) != K93BookFormatUnknown) {
        [parts removeLastObject];
    }
    if (parts.count == 0) {
        return @"";
    }

    NSMutableArray<NSString *> *cleanDirs = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *dir in parts) {
        char san[K93_MULTIPART_MAX_FILENAME];
        if (k93_multipart_sanitize_filename(dir.UTF8String, san, sizeof(san)) != K93_MP_OK) {
            return nil;
        }
        NSString *safeDir = [NSString stringWithUTF8String:san];
        if (safeDir.length == 0 || [safeDir isEqualToString:@"."] || [safeDir isEqualToString:@".."] || [safeDir hasPrefix:@"."]) {
            return nil;
        }
        [cleanDirs addObject:safeDir];
    }

    if (outSeriesName) {
        *outSeriesName = cleanDirs.lastObject ?: @"";
    }
    return [cleanDirs componentsJoinedByString:@"/"];
}

+ (nullable NSString *)sanitizeDictionaryFilename:(nullable NSString *)rawFilename {
    if (!rawFilename || rawFilename.length == 0 || rawFilename.length > 200) {
        return nil;
    }
    NSString *decoded = [rawFilename stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 200) {
        return nil;
    }
    if ([rawFilename hasPrefix:@"."] || [decoded hasPrefix:@"."] ||
        [rawFilename rangeOfString:@"/"].location != NSNotFound ||
        [rawFilename rangeOfString:@"\\"].location != NSNotFound ||
        [rawFilename rangeOfString:@".."].location != NSNotFound ||
        [decoded rangeOfString:@"/"].location != NSNotFound ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@".."].location != NSNotFound ||
        [decoded rangeOfString:@":"].location != NSNotFound) {
        return nil;
    }
    for (NSUInteger i = 0; i < decoded.length; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (c < 0x20 || c == 0x7F) {
            return nil;
        }
    }

    char san[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(decoded.UTF8String, san, sizeof(san)) != K93_MP_OK) {
        return nil;
    }
    NSString *safeName = [NSString stringWithUTF8String:san];
    if (safeName.length == 0 || ![safeName isEqualToString:decoded] || [safeName hasPrefix:@"."]) {
        return nil;
    }
    if (![K93StarDictManager isAllowedDictionaryFilename:safeName]) {
        return nil;
    }
    return safeName;
}

+ (nullable NSString *)sanitizeDictionaryBasename:(nullable NSString *)rawBasename {
    if (!rawBasename || rawBasename.length == 0 || rawBasename.length > 180) {
        return nil;
    }
    NSString *decoded = [rawBasename stringByRemovingPercentEncoding];
    if (!decoded || decoded.length == 0 || decoded.length > 180) {
        return nil;
    }
    if ([decoded hasPrefix:@"."] ||
        [decoded rangeOfString:@"/"].location != NSNotFound ||
        [decoded rangeOfString:@"\\"].location != NSNotFound ||
        [decoded rangeOfString:@".."].location != NSNotFound ||
        [decoded rangeOfString:@":"].location != NSNotFound) {
        return nil;
    }
    for (NSUInteger i = 0; i < decoded.length; i++) {
        unichar c = [decoded characterAtIndex:i];
        if (c < 0x20 || c == 0x7F) {
            return nil;
        }
    }

    char san[K93_MULTIPART_MAX_FILENAME];
    if (k93_multipart_sanitize_filename(decoded.UTF8String, san, sizeof(san)) != K93_MP_OK) {
        return nil;
    }
    NSString *safeBase = [NSString stringWithUTF8String:san];
    if (safeBase.length == 0 || ![safeBase isEqualToString:decoded] || [safeBase hasPrefix:@"."]) {
        return nil;
    }
    return safeBase;
}

@end

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class K93WiFiServer;
@class K93Database;
@class K93StarDictManager;

typedef NS_ENUM(NSInteger, K93ServerMode) {
    K93ServerModeOff          = 0, /* Server completely stopped (0 RAM, 0 open sockets/ports) */
    K93ServerModeReadOnly     = 1, /* GET Overview, Browser Reader, downloads, exports, Backup; 403 on mutations */
    K93ServerModeSimpleUpload = 2, /* Minimal UI and API: drag-and-drop upload and file list only; 403 on all else */
    K93ServerModeFullControl  = 3  /* Full Web Server management with optional 4-digit PIN */
};

extern NSString * const K93WiFiServerDidUploadFileNotification;
extern NSString * const K93WiFiServerDidDeleteFileNotification;
extern NSString * const K93WiFiServerStateDidChangeNotification;

extern NSString * const K93WiFiServerFilenameKey;
extern NSString * const K93WiFiServerFilePathKey;
extern NSString * const K93WiFiServerBytesKey;
extern NSString * const K93WiFiServerUploadCountKey;
extern NSString * const K93WiFiServerModeKey;

/* Global default reader preference keys shared between Web Server and reader settings. */
extern NSString * const K93DefaultFontFamilyKey;
extern NSString * const K93DefaultFontSizeKey;
extern NSString * const K93DefaultLineHeightKey;
extern NSString * const K93DefaultMarginHorizontalKey;
extern NSString * const K93DefaultMarginVerticalKey;
extern NSString * const K93DefaultTextAlignmentKey;
extern NSString * const K93DefaultTapZonePresetKey;
extern NSString * const K93DefaultShowProgressBarKey;

typedef void (^K93WiFiServerChangeBlock)(NSString * _Nullable affectedFilePath);

@protocol K93WiFiServerDelegate <NSObject>
@optional
- (void)wifiServer:(K93WiFiServer *)server
     didUploadFile:(NSString *)filename
              path:(NSString *)filePath
             bytes:(uint64_t)bytes;
- (void)wifiServer:(K93WiFiServer *)server didDeleteFile:(NSString *)filename;
- (void)wifiServerDidChangeState:(K93WiFiServer *)server;
@end

@interface K93WiFiServer : NSObject

@property (nonatomic, copy, readonly) NSString *rootDirectory;
@property (nonatomic, assign, readonly) uint16_t boundPort;
@property (nonatomic, assign, readonly, getter=isRunning) BOOL running;
@property (nonatomic, assign) K93ServerMode serverMode;
@property (nonatomic, assign, getter=isPinEnabled) BOOL pinEnabled;
@property (nonatomic, copy) NSString *pinCode;
@property (nonatomic, assign, getter=isLocalKOReaderSyncEnabled) BOOL localKOReaderSyncEnabled;

@property (nonatomic, copy, nullable) K93WiFiServerChangeBlock onBooksChanged;
@property (nonatomic, weak, nullable) id<K93WiFiServerDelegate> delegate;

/* Optional dependency overrides (nil defaults to sharedDatabase / sharedManager). */
@property (nonatomic, strong, nullable) K93Database *database;
@property (nonatomic, strong, nullable) K93StarDictManager *starDictManager;

/* Thread-safe upload session metrics (reset on start or resetUploadStats). */
@property (nonatomic, assign, readonly) NSUInteger uploadedFileCount;
@property (nonatomic, assign, readonly) uint64_t totalUploadedBytes;
@property (nonatomic, copy, readonly) NSArray<NSString *> *recentUploadedFilenames;

/* Background transfer hygiene metrics (v0.5.0). */
@property (nonatomic, assign, readonly) BOOL hasActiveBackgroundTask;
@property (nonatomic, assign, readonly) NSUInteger activeConnectionCount;

- (instancetype)initWithRootDirectory:(NSString *)rootDirectory;

/* Start listening on the given port (pass 0 for an ephemeral port, 8080 for default).
 * If loopbackOnly is YES, binds to 127.0.0.1 instead of 0.0.0.0.
 * Respects K93ModuleRegistry ("control_center") and rejects start if serverMode == K93ServerModeOff. */
- (BOOL)startOnPort:(uint16_t)port
       loopbackOnly:(BOOL)loopbackOnly
              error:(NSError * _Nullable * _Nullable)error;

- (BOOL)startOnPort:(uint16_t)port error:(NSError * _Nullable * _Nullable)error;

/* Sets serverMode and starts or stops the server accordingly.
 * Passing K93ServerModeOff stops the server cleanly and returns YES. */
- (BOOL)startWithMode:(K93ServerMode)mode
                 port:(uint16_t)port
         loopbackOnly:(BOOL)loopbackOnly
                error:(NSError * _Nullable * _Nullable)error;

- (void)stop;
- (void)resetUploadStats;

/* Load/save serverMode, pinEnabled, pinCode, and localKOReaderSyncEnabled from/to NSUserDefaults. */
- (void)loadSavedPreferences;
- (void)savePreferences;

/* Persisted NSUserDefaults configuration helpers. */
+ (K93ServerMode)savedServerMode;
+ (void)setSavedServerMode:(K93ServerMode)mode;
+ (BOOL)savedPinEnabled;
+ (void)setSavedPinEnabled:(BOOL)enabled;
+ (NSString *)savedPinCode;
+ (void)setSavedPinCode:(NSString *)pin;
+ (BOOL)savedLocalKOReaderSyncEnabled;
+ (void)setSavedLocalKOReaderSyncEnabled:(BOOL)enabled;
+ (NSString *)generateRandomPin;

+ (NSString *)modeIdentifier:(K93ServerMode)mode;
+ (NSString *)displayNameForMode:(K93ServerMode)mode;
+ (NSString *)shortNameForMode:(K93ServerMode)mode;

/* Full URL strings for display, e.g. "http://192.168.1.42:8080" and ".../opds". */
- (NSString *)serverURLString;
- (NSString *)opdsURLString;
- (NSString *)kosyncURLString;

/* Detects the iPad's active Wi-Fi IPv4 address (en0), or nil if unavailable. */
+ (nullable NSString *)deviceWiFiIPAddress;

/*
 * Strictly sanitizes X-K93-Relative-Path against path traversal (..), absolute paths,
 * hidden dot-folders (.fonts/.covers), and control characters.
 * Returns normalized relative directory path (@"" for root), or nil if rejected as unsafe.
 * When non-empty, populates outSeriesName with the leaf folder name.
 */
+ (nullable NSString *)sanitizeRelativeUploadPath:(nullable NSString *)rawPath
                                    derivedSeries:(NSString * _Nullable * _Nullable)outSeriesName;

/* Strictly sanitizes StarDict filenames (.ifo/.idx/.idx.gz/.dict/.dict.dz/.syn) and basenames. */
+ (nullable NSString *)sanitizeDictionaryFilename:(nullable NSString *)rawFilename;
+ (nullable NSString *)sanitizeDictionaryBasename:(nullable NSString *)rawBasename;

/* Strictly sanitizes static font filenames (.ttf/.otf) for /api/fonts/{name} against path traversal. */
+ (nullable NSString *)sanitizeFontFilename:(nullable NSString *)rawFilename;

/* Curated static OFL Google Fonts catalog (verified non-variable .ttf files for iOS 8 CoreText). */
+ (NSArray<NSDictionary<NSString *, id> *> *)curatedStaticFontCatalog;

/* Validates strict YYYY-MM-DD ISO calendar dates for /api/stats/day/:date. */
+ (BOOL)isValidISODateString:(nullable NSString *)dateStr;

@end

NS_ASSUME_NONNULL_END

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^K93WiFiServerChangeBlock)(NSString * _Nullable affectedFilePath);

@interface K93WiFiServer : NSObject

@property (nonatomic, copy, readonly) NSString *rootDirectory;
@property (nonatomic, assign, readonly) uint16_t boundPort;
@property (nonatomic, assign, readonly, getter=isRunning) BOOL running;
@property (nonatomic, copy, nullable) K93WiFiServerChangeBlock onBooksChanged;

- (instancetype)initWithRootDirectory:(NSString *)rootDirectory;

/* Start listening on the given port (pass 0 for an ephemeral port, 8080 for default).
 * If loopbackOnly is YES, binds to 127.0.0.1 instead of 0.0.0.0. */
- (BOOL)startOnPort:(uint16_t)port
       loopbackOnly:(BOOL)loopbackOnly
              error:(NSError * _Nullable * _Nullable)error;

- (BOOL)startOnPort:(uint16_t)port error:(NSError * _Nullable * _Nullable)error;
- (void)stop;

/* Full URL string for display, e.g. "http://192.168.1.42:8080". */
- (NSString *)serverURLString;

/* Detects the iPad's active Wi-Fi IPv4 address (en0), or nil if unavailable. */
+ (nullable NSString *)deviceWiFiIPAddress;

@end

NS_ASSUME_NONNULL_END

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Minimal single-threaded HTTP server on 127.0.0.1 used for the OAuth 2.0 loopback redirect.
/// It accepts one connection at a time, reads the request head (up to 8 KiB) and hands the
/// request target (path + query) to the handler, which returns the complete raw HTTP response.
@interface WOSMLoopbackServer : NSObject

/// Binds and starts listening on 127.0.0.1:<port>. Returns nil and fills `error` when the port is
/// unavailable. Connections are handled on an internal serial queue; the handler is called on
/// that queue (dispatch to the main queue if needed) and must return a complete HTTP response.
- (nullable instancetype)initWithPort:(uint16_t)port
                                error:(NSError * _Nullable * _Nullable)error;

/// The port actually bound (useful when initialised with port 0).
@property (nonatomic, readonly) uint16_t port;

@property (nonatomic, copy, nullable) NSString * _Nullable (^handler)(NSString *requestTarget);

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END

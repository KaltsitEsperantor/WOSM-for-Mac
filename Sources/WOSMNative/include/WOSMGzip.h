#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns gzip-compressed data (RFC 1952) of the input, or nil on failure.
FOUNDATION_EXPORT NSData * _Nullable WOSMGzipCompress(NSData *data);
/// Convenience: gzip-compresses a UTF-8 string (returns nil when the string cannot be encoded).
FOUNDATION_EXPORT NSData * _Nullable WOSMGzipCompressString(NSString *string);

NS_ASSUME_NONNULL_END

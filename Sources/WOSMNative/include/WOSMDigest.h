#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Lower-case hex SHA-256 digest of the given data.
FOUNDATION_EXPORT NSString *WOSMSHA256Hex(NSData *data);
/// Raw 32-byte SHA-256 digest.
FOUNDATION_EXPORT NSData *WOSMSHA256Data(NSData *data);
/// Lower-case hex MD5 digest (used for Esri "no tile" signature matching).
FOUNDATION_EXPORT NSString *WOSMMD5Hex(NSData *data);

NS_ASSUME_NONNULL_END

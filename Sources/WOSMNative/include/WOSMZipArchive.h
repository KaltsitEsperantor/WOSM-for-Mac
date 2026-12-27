#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const WOSMZipErrorDomain;

/// Reads every regular file entry from an in-memory ZIP archive (stored or deflate entries).
/// Entry names that are absolute or contain ".." components are rejected. Entries larger than
/// `maxEntrySize` or archives with more than `maxEntries` files fail the whole read.
/// Returns an array of dictionaries with keys "name" (NSString) and "data" (NSData), or nil + error.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable WOSMZipReadEntries(
    NSData *archive, NSUInteger maxEntrySize, NSUInteger maxEntries, NSError * _Nullable * _Nullable error);

/// Decompresses gzip data, refusing output larger than `maxOutputSize`.
FOUNDATION_EXPORT NSData * _Nullable WOSMGunzip(NSData *gzipped, NSUInteger maxOutputSize, NSError * _Nullable * _Nullable error);

/// Decompresses a raw zlib stream (RFC 1950, used by OSM PBF blobs), refusing output larger
/// than `maxOutputSize`.
FOUNDATION_EXPORT NSData * _Nullable WOSMZlibInflate(NSData *compressed, NSUInteger maxOutputSize, NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

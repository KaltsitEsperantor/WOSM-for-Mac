#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Decodes image data (PNG/JPEG/GIF/BMP and anything ImageIO supports) into an immutable CGImage.
/// Returns NULL when the data is not a decodable image. Caller owns the returned image (CFRelease).
FOUNDATION_EXPORT CGImageRef _Nullable WOSMCreateImageFromData(NSData *data) CF_RETURNS_RETAINED;

NS_ASSUME_NONNULL_END

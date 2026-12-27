#import "WOSMImageDecoder.h"
#import <ImageIO/ImageIO.h>

CGImageRef WOSMCreateImageFromData(NSData *data) {
    if (data.length == 0) return NULL;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (source == NULL) return NULL;
    // Do not decode giant images into memory up front; thumbnails cap the decoded surface.
    NSDictionary *options = @{
        (id)kCGImageSourceShouldCache: @YES,
        (id)kCGImageSourceShouldCacheImmediately: @YES,
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @NO
    };
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    return image;
}

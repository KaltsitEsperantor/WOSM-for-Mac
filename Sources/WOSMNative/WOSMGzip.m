#import "WOSMGzip.h"
#import <zlib.h>

NSData *WOSMGzipCompress(NSData *data) {
    if (data.length == 0) return nil;
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    // 15 window bits + 16 selects the gzip wrapper.
    if (deflateInit2(&stream, Z_BEST_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY) != Z_OK) return nil;
    stream.next_in = (Bytef *)data.bytes;
    stream.avail_in = (uInt)MIN(data.length, (NSUInteger)UINT_MAX);
    uLong bound = deflateBound(&stream, stream.avail_in) + 64;
    NSMutableData *output = [NSMutableData dataWithLength:(NSUInteger)bound];
    stream.next_out = (Bytef *)output.mutableBytes;
    stream.avail_out = (uInt)MIN((NSUInteger)bound, (NSUInteger)UINT_MAX);
    int status = deflate(&stream, Z_FINISH);
    deflateEnd(&stream);
    if (status != Z_STREAM_END) return nil;
    [output setLength:(NSUInteger)stream.total_out];
    return output;
}

NSData *WOSMGzipCompressString(NSString *string) {
    NSData *utf8 = [string dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8 == nil) return nil;
    return WOSMGzipCompress(utf8);
}

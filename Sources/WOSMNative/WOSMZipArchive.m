#import "WOSMZipArchive.h"
#import <zlib.h>

NSString *const WOSMZipErrorDomain = @"org.wosm.zip";

static NSError *WOSMZipError(NSString *message) {
    return [NSError errorWithDomain:WOSMZipErrorDomain code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
}

static uint16_t WOSMReadU16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t WOSMReadU32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static BOOL WOSMIsSafeEntryName(NSString *name) {
    if (name.length == 0) return NO;
    if ([name hasPrefix:@"/"] || [name hasPrefix:@"\\"]) return NO;
    if ([name containsString:@"\\"]) return NO;
    for (NSString *component in [name componentsSeparatedByString:@"/"]) {
        if ([component isEqualToString:@".."]) return NO;
    }
    if (name.length >= 2 && [name characterAtIndex:1] == ':') return NO;
    return YES;
}

static NSData *WOSMInflateRaw(const uint8_t *src, NSUInteger srcLength, NSUInteger expectedSize,
                              NSUInteger maxSize, BOOL gzipHeader, NSError **error) {
    if (expectedSize > maxSize) {
        if (error) *error = WOSMZipError(@"Entry exceeds the allowed size");
        return nil;
    }
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    // 15 window bits (max), plus 16 selects gzip wrapping; negative selects raw deflate.
    int windowBits = gzipHeader ? (15 + 16) : -15;
    if (inflateInit2(&stream, windowBits) != Z_OK) {
        if (error) *error = WOSMZipError(@"Could not initialize decompressor");
        return nil;
    }
    stream.next_in = (Bytef *)src;
    stream.avail_in = (uInt)MIN(srcLength, (NSUInteger)UINT_MAX);

    NSUInteger capacity = MAX(expectedSize, 1024);
    capacity = MIN(capacity, maxSize);
    NSMutableData *output = [NSMutableData dataWithLength:capacity];
    NSUInteger total = 0;
    int status = Z_OK;
    while (status != Z_STREAM_END) {
        if (total == capacity) {
            if (capacity >= maxSize) {
                inflateEnd(&stream);
                if (error) *error = WOSMZipError(@"Decompressed data exceeds the allowed size");
                return nil;
            }
            NSUInteger newCapacity = MIN(capacity * 2, maxSize);
            [output setLength:newCapacity];
            capacity = newCapacity;
        }
        if (stream.avail_in == 0 && srcLength > stream.total_in) {
            NSUInteger remaining = srcLength - (NSUInteger)stream.total_in;
            stream.next_in = (Bytef *)(src + stream.total_in);
            stream.avail_in = (uInt)MIN(remaining, (NSUInteger)UINT_MAX);
        }
        stream.next_out = (Bytef *)output.mutableBytes + total;
        stream.avail_out = (uInt)MIN(capacity - total, (NSUInteger)UINT_MAX);
        status = inflate(&stream, Z_NO_FLUSH);
        total = (NSUInteger)stream.total_out;
        if (status != Z_OK && status != Z_STREAM_END) {
            inflateEnd(&stream);
            if (error) *error = WOSMZipError(@"Invalid compressed data");
            return nil;
        }
        if (status != Z_STREAM_END && stream.avail_in == 0 && (NSUInteger)stream.total_in >= srcLength) {
            inflateEnd(&stream);
            if (error) *error = WOSMZipError(@"Truncated compressed data");
            return nil;
        }
    }
    inflateEnd(&stream);
    [output setLength:total];
    return output;
}

NSData *WOSMGunzip(NSData *gzipped, NSUInteger maxOutputSize, NSError **error) {
    if (gzipped.length < 18 || ((const uint8_t *)gzipped.bytes)[0] != 0x1F || ((const uint8_t *)gzipped.bytes)[1] != 0x8B) {
        if (error) *error = WOSMZipError(@"Not gzip data");
        return nil;
    }
    return WOSMInflateRaw(gzipped.bytes, gzipped.length, 0, maxOutputSize, YES, error);
}

static NSData *WOSMInflateZlib(const uint8_t *src, NSUInteger srcLength, NSUInteger maxSize, NSError **error) {
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    if (inflateInit(&stream) != Z_OK) {
        if (error) *error = WOSMZipError(@"Could not initialize decompressor");
        return nil;
    }
    stream.next_in = (Bytef *)src;
    stream.avail_in = (uInt)MIN(srcLength, (NSUInteger)UINT_MAX);
    NSUInteger capacity = MIN(maxSize, (NSUInteger)65536);
    NSMutableData *output = [NSMutableData dataWithLength:capacity];
    NSUInteger total = 0;
    int status = Z_OK;
    while (status != Z_STREAM_END) {
        if (total == capacity) {
            if (capacity >= maxSize) {
                inflateEnd(&stream);
                if (error) *error = WOSMZipError(@"Decompressed data exceeds the allowed size");
                return nil;
            }
            NSUInteger newCapacity = MIN(capacity * 2, maxSize);
            [output setLength:newCapacity];
            capacity = newCapacity;
        }
        if (stream.avail_in == 0 && srcLength > stream.total_in) {
            NSUInteger remaining = srcLength - (NSUInteger)stream.total_in;
            stream.next_in = (Bytef *)(src + stream.total_in);
            stream.avail_in = (uInt)MIN(remaining, (NSUInteger)UINT_MAX);
        }
        stream.next_out = (Bytef *)output.mutableBytes + total;
        stream.avail_out = (uInt)MIN(capacity - total, (NSUInteger)UINT_MAX);
        status = inflate(&stream, Z_NO_FLUSH);
        total = (NSUInteger)stream.total_out;
        if (status != Z_OK && status != Z_STREAM_END) {
            inflateEnd(&stream);
            if (error) *error = WOSMZipError(@"Invalid zlib data");
            return nil;
        }
        if (status != Z_STREAM_END && stream.avail_in == 0 && (NSUInteger)stream.total_in >= srcLength) {
            inflateEnd(&stream);
            if (error) *error = WOSMZipError(@"Truncated zlib data");
            return nil;
        }
    }
    inflateEnd(&stream);
    [output setLength:total];
    return output;
}

NSData *WOSMZlibInflate(NSData *compressed, NSUInteger maxOutputSize, NSError **error) {
    if (compressed.length == 0) {
        if (error) *error = WOSMZipError(@"Empty zlib data");
        return nil;
    }
    return WOSMInflateZlib(compressed.bytes, compressed.length, maxOutputSize, error);
}

NSArray<NSDictionary<NSString *, id> *> *WOSMZipReadEntries(NSData *archive, NSUInteger maxEntrySize, NSUInteger maxEntries, NSError **error) {
    const uint8_t *bytes = archive.bytes;
    NSUInteger length = archive.length;
    if (length < 22) {
        if (error) *error = WOSMZipError(@"Not a ZIP archive");
        return nil;
    }
    // Find the End Of Central Directory record (search from the end, max comment 64K).
    NSUInteger searchLength = MIN(length, (NSUInteger)65536 + 22);
    NSInteger eocd = -1;
    for (NSInteger i = (NSInteger)(length - 22); i >= (NSInteger)(length - searchLength); i--) {
        if (WOSMReadU32(bytes + i) == 0x06054b50) { eocd = i; break; }
    }
    if (eocd < 0) {
        if (error) *error = WOSMZipError(@"End of central directory not found");
        return nil;
    }
    uint16_t totalEntries = WOSMReadU16(bytes + eocd + 10);
    uint32_t directorySize = WOSMReadU32(bytes + eocd + 12);
    uint32_t directoryOffset = WOSMReadU32(bytes + eocd + 16);
    if (totalEntries == 0xFFFF || directoryOffset == 0xFFFFFFFF || directorySize == 0xFFFFFFFF) {
        if (error) *error = WOSMZipError(@"ZIP64 archives are not supported");
        return nil;
    }
    if (totalEntries > maxEntries) {
        if (error) *error = WOSMZipError(@"Archive contains too many files");
        return nil;
    }
    if ((NSUInteger)directoryOffset + directorySize > length) {
        if (error) *error = WOSMZipError(@"Corrupt central directory");
        return nil;
    }
    NSMutableArray<NSDictionary<NSString *, id> *> *entries = [NSMutableArray arrayWithCapacity:totalEntries];
    NSUInteger cursor = directoryOffset;
    for (uint16_t i = 0; i < totalEntries; i++) {
        if (cursor + 46 > length || WOSMReadU32(bytes + cursor) != 0x02014b50) {
            if (error) *error = WOSMZipError(@"Corrupt central directory entry");
            return nil;
        }
        const uint8_t *entry = bytes + cursor;
        uint16_t flags = WOSMReadU16(entry + 8);
        uint16_t method = WOSMReadU16(entry + 10);
        uint32_t crc = WOSMReadU32(entry + 16);
        uint32_t compressedSize = WOSMReadU32(entry + 20);
        uint32_t uncompressedSize = WOSMReadU32(entry + 24);
        uint16_t nameLength = WOSMReadU16(entry + 28);
        uint16_t extraLength = WOSMReadU16(entry + 30);
        uint16_t commentLength = WOSMReadU16(entry + 32);
        uint32_t localOffset = WOSMReadU32(entry + 42);
        if (cursor + 46 + nameLength > length) {
            if (error) *error = WOSMZipError(@"Corrupt entry name");
            return nil;
        }
        NSString *name = [[NSString alloc] initWithBytes:entry + 46 length:nameLength encoding:NSUTF8StringEncoding];
        cursor += 46 + nameLength + extraLength + commentLength;
        if (name == nil) {
            if (error) *error = WOSMZipError(@"Entry name is not valid UTF-8");
            return nil;
        }
        if ([name hasSuffix:@"/"]) continue; // directory entry
        if (!WOSMIsSafeEntryName(name)) {
            if (error) *error = WOSMZipError([NSString stringWithFormat:@"Unsafe archive entry name: %@", name]);
            return nil;
        }
        if ((flags & 0x1) != 0) {
            if (error) *error = WOSMZipError(@"Encrypted archives are not supported");
            return nil;
        }
        if (compressedSize == 0xFFFFFFFF || uncompressedSize == 0xFFFFFFFF || localOffset == 0xFFFFFFFF) {
            if (error) *error = WOSMZipError(@"ZIP64 entries are not supported");
            return nil;
        }
        if (uncompressedSize > maxEntrySize) {
            if (error) *error = WOSMZipError([NSString stringWithFormat:@"Entry is too large: %@", name]);
            return nil;
        }
        if ((NSUInteger)localOffset + 30 > length || WOSMReadU32(bytes + localOffset) != 0x04034b50) {
            if (error) *error = WOSMZipError(@"Corrupt local header");
            return nil;
        }
        uint16_t localNameLength = WOSMReadU16(bytes + localOffset + 26);
        uint16_t localExtraLength = WOSMReadU16(bytes + localOffset + 28);
        NSUInteger dataOffset = (NSUInteger)localOffset + 30 + localNameLength + localExtraLength;
        if (dataOffset + compressedSize > length) {
            if (error) *error = WOSMZipError(@"Truncated entry data");
            return nil;
        }
        NSData *content = nil;
        if (method == 0) {
            if (compressedSize != uncompressedSize) {
                if (error) *error = WOSMZipError(@"Stored entry size mismatch");
                return nil;
            }
            content = [NSData dataWithBytes:bytes + dataOffset length:compressedSize];
        } else if (method == 8) {
            NSError *inflateError = nil;
            content = WOSMInflateRaw(bytes + dataOffset, compressedSize, uncompressedSize, maxEntrySize, NO, &inflateError);
            if (content == nil) {
                if (error) *error = inflateError;
                return nil;
            }
        } else {
            if (error) *error = WOSMZipError([NSString stringWithFormat:@"Unsupported compression method %u", method]);
            return nil;
        }
        uLong actualCRC = crc32(0L, Z_NULL, 0);
        actualCRC = crc32(actualCRC, content.bytes, (uInt)content.length);
        if ((uint32_t)actualCRC != crc) {
            if (error) *error = WOSMZipError([NSString stringWithFormat:@"CRC mismatch for %@", name]);
            return nil;
        }
        [entries addObject:@{@"name": name, @"data": content}];
    }
    return entries;
}

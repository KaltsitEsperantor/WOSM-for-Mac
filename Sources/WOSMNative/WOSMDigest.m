#import "WOSMDigest.h"
#import <CommonCrypto/CommonDigest.h>

static NSString *WOSMHexString(const unsigned char *bytes, size_t length) {
    static const char digits[] = "0123456789abcdef";
    char buffer[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (size_t i = 0; i < length; i++) {
        buffer[i * 2] = digits[(bytes[i] >> 4) & 0xF];
        buffer[i * 2 + 1] = digits[bytes[i] & 0xF];
    }
    buffer[length * 2] = '\0';
    return [NSString stringWithUTF8String:buffer];
}

NSData *WOSMSHA256Data(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

NSString *WOSMSHA256Hex(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return WOSMHexString(digest, sizeof(digest));
}

NSString *WOSMMD5Hex(NSData *data) {
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
    return WOSMHexString(digest, sizeof(digest));
}

#import "WOSMKeychain.h"
#import <Security/Security.h>

static NSMutableDictionary *WOSMKeychainQuery(NSString *service, NSString *account) {
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    query[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    query[(__bridge id)kSecAttrService] = service;
    query[(__bridge id)kSecAttrAccount] = account;
    return query;
}

BOOL WOSMKeychainSet(NSString *service, NSString *account, NSString *value, NSString *label) {
    if (service.length == 0 || account.length == 0) return NO;
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (data == nil) return NO;
    NSMutableDictionary *query = WOSMKeychainQuery(service, account);
    SecItemDelete((__bridge CFDictionaryRef)query);
    NSMutableDictionary *attributes = [query mutableCopy];
    attributes[(__bridge id)kSecValueData] = data;
    attributes[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlock;
    if (label.length > 0) attributes[(__bridge id)kSecAttrLabel] = label;
    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)attributes, NULL);
    if (status == errSecDuplicateItem) {
        NSDictionary *update = @{(__bridge id)kSecValueData: data};
        status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)update);
    }
    return status == errSecSuccess;
}

NSString *WOSMKeychainGet(NSString *service, NSString *account) {
    if (service.length == 0 || account.length == 0) return nil;
    NSMutableDictionary *query = WOSMKeychainQuery(service, account);
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess || result == NULL) return nil;
    NSData *data = (__bridge_transfer NSData *)result;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

BOOL WOSMKeychainDelete(NSString *service, NSString *account) {
    if (service.length == 0 || account.length == 0) return NO;
    NSMutableDictionary *query = WOSMKeychainQuery(service, account);
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
    return status == errSecSuccess || status == errSecItemNotFound;
}

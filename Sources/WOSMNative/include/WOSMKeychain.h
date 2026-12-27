#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Stores a generic-password item in the login Keychain (service "WOSM.OSM" by default).
FOUNDATION_EXPORT BOOL WOSMKeychainSet(NSString *service, NSString *account, NSString *value, NSString * _Nullable label);
/// Returns the stored secret, or nil when the item does not exist.
FOUNDATION_EXPORT NSString * _Nullable WOSMKeychainGet(NSString *service, NSString *account);
/// Deletes the item; returns YES when it was deleted or did not exist.
FOUNDATION_EXPORT BOOL WOSMKeychainDelete(NSString *service, NSString *account);

NS_ASSUME_NONNULL_END

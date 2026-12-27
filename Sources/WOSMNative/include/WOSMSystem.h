#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Opens an http/https URL in the user's default browser. Returns NO when the URL is invalid or
/// cannot be opened.
FOUNDATION_EXPORT BOOL WOSMOpenURLInBrowser(NSURL *url);

NS_ASSUME_NONNULL_END

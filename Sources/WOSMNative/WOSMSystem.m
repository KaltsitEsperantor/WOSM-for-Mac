#import "WOSMSystem.h"
#import <AppKit/AppKit.h>

BOOL WOSMOpenURLInBrowser(NSURL *url) {
    if (url == nil) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return NO;
    return [[NSWorkspace sharedWorkspace] openURL:url];
}

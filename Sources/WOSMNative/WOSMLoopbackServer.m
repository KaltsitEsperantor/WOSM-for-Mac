#import "WOSMLoopbackServer.h"
#import <arpa/inet.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <unistd.h>
#import <errno.h>

@interface WOSMLoopbackServer () {
    int _listenFD;
    dispatch_queue_t _queue;
    dispatch_source_t _acceptSource;
    BOOL _stopped;
}
@end

@implementation WOSMLoopbackServer

- (nullable instancetype)initWithPort:(uint16_t)port error:(NSError **)error {
    self = [super init];
    if (self == nil) return nil;
    _listenFD = -1;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:@{NSLocalizedDescriptionKey: @"Could not create socket"}];
        return nil;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int code = errno;
        close(fd);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: @"Local port is in use or unavailable"}];
        return nil;
    }
    if (listen(fd, 16) != 0) {
        int code = errno;
        close(fd);
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: @"Could not listen on local port"}];
        return nil;
    }
    struct sockaddr_in bound;
    socklen_t length = sizeof(bound);
    if (getsockname(fd, (struct sockaddr *)&bound, &length) == 0) {
        _port = ntohs(bound.sin_port);
    } else {
        _port = port;
    }
    _listenFD = fd;
    _queue = dispatch_queue_create("org.wosm.loopback", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (void)dealloc {
    [self stop];
}

- (void)start {
    if (_acceptSource != nil || _listenFD < 0) return;
    _stopped = NO;
    int fd = _listenFD;
    __weak typeof(self) weakSelf = self;
    _acceptSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, _queue);
    dispatch_source_set_event_handler(_acceptSource, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil) return;
        [self acceptOne];
    });
    dispatch_source_set_cancel_handler(_acceptSource, ^{
        close(fd);
    });
    dispatch_resume(_acceptSource);
}

- (void)stop {
    if (_stopped) return;
    _stopped = YES;
    if (_acceptSource != nil) {
        dispatch_source_cancel(_acceptSource);
        _acceptSource = nil;
    }
    if (_listenFD >= 0) {
        // The cancel handler closes the descriptor; if no source existed, close it now.
        if (_stopped && _acceptSource == nil && _listenFD >= 0) {
            // close handled below via cancel; safe to shutdown to wake accept
        }
        shutdown(_listenFD, SHUT_RDWR);
        _listenFD = -1;
    }
}

- (void)acceptOne {
    if (_stopped) return;
    int client = accept(_listenFD, NULL, NULL);
    if (client < 0) return;
    int yes = 1;
    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
    // Read the request head byte-by-byte until CRLFCRLF (cap 8 KiB).
    char buffer[8193];
    size_t total = 0;
    char tail[4] = {0, 0, 0, 0};
    while (total < 8192) {
        char ch = 0;
        ssize_t n = recv(client, &ch, 1, 0);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            break;
        }
        buffer[total++] = ch;
        memmove(tail, tail + 1, 3);
        tail[3] = ch;
        if (tail[0] == '\r' && tail[1] == '\n' && tail[2] == '\r' && tail[3] == '\n') break;
    }
    buffer[total] = '\0';
    // Request target = second whitespace-delimited token of the request line.
    NSString *target = @"/";
    NSString *head = [NSString stringWithUTF8String:buffer];
    if (head != nil) {
        NSRange lineEnd = [head rangeOfString:@"\r\n"];
        NSString *line = lineEnd.location == NSNotFound ? head : [head substringToIndex:lineEnd.location];
        NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
        if (parts.count >= 2) target = parts[1];
    }
    NSString *response = nil;
    if (self.handler != nil) {
        response = self.handler(target);
    }
    if (response == nil) {
        response = @"HTTP/1.1 404 Not Found\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 9\r\nConnection: close\r\n\r\nnot found";
    }
    NSData *data = [response dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t remaining = data.length;
    size_t offset = 0;
    while (remaining > 0) {
        ssize_t sent = send(client, bytes + offset, remaining, 0);
        if (sent <= 0) {
            if (sent < 0 && errno == EINTR) continue;
            break;
        }
        offset += (size_t)sent;
        remaining -= (size_t)sent;
    }
    close(client);
}

@end

/* AWLHost.m — Objective-C wrapper around the AOKWayland core. */
#import "AWLHost.h"
#import "aokwl/aokwl.h"

#import <Foundation/Foundation.h>

static NSString *const AWLHostErrorDomain = @"AOKWayland.AWLHost";

static void AWLHostPresentCallback(void *ctx, const aokwl_frame *frame);
static void AWLHostResizedCallback(void *ctx, int width, int height);

@interface AWLHost () {
    aokwl_server *_server;
    BOOL _started;
}
- (void)handlePresent:(const aokwl_frame *)frame;
- (void)handleResize:(int)width height:(int)height;
@end

static void AWLHostPresentCallback(void *ctx, const aokwl_frame *frame) {
    AWLHost *host = (__bridge AWLHost *)ctx;
    [host handlePresent:frame];
}

static void AWLHostResizedCallback(void *ctx, int width, int height) {
    AWLHost *host = (__bridge AWLHost *)ctx;
    [host handleResize:width height:height];
}

@implementation AWLHost

- (nullable instancetype)initWithSocketPath:(NSString *)socketPath
                                       width:(NSInteger)width
                                      height:(NSInteger)height {
    self = [super init];
    if (!self) return nil;
    if (socketPath.length == 0 || width <= 0 || height <= 0) return nil;
    _socketPath = [socketPath copy];
    _server = aokwl_server_create((int)width, (int)height);
    if (!_server) return nil;
    return self;
}

- (void)dealloc {
    if (_server) {
        aokwl_server_destroy(_server);
        _server = NULL;
    }
}

- (BOOL)startWithError:(NSError * _Nullable * _Nullable)error {
    if (!_server) return NO;
    if (_started) return YES;
    aokwl_backend backend;
    backend.ctx = (__bridge void *)self;
    backend.present = AWLHostPresentCallback;
    backend.resized = AWLHostResizedCallback;
    aokwl_server_set_backend(_server, &backend);
    if (aokwl_server_listen(_server, _socketPath.fileSystemRepresentation) != 0) {
        if (error) {
            NSString *why = [NSString stringWithUTF8String:aokwl_server_error(_server)] ?: @"listen failed";
            *error = [NSError errorWithDomain:AWLHostErrorDomain code:1
                                     userInfo:@{NSLocalizedDescriptionKey: why}];
        }
        return NO;
    }
    _started = YES;
    return YES;
}

- (void)start {
    (void)[self startWithError:NULL];
}

- (void)stop {
    if (_server) {
        aokwl_server_destroy(_server);
        _server = NULL;
    }
    _started = NO;
}

- (NSInteger)stepForMilliseconds:(NSInteger)milliseconds {
    if (!_server) return -1;
    return (NSInteger)aokwl_server_step(_server, (int)milliseconds);
}

- (void)handlePresent:(const aokwl_frame *)frame {
    id<AWLHostDelegate> delegate = self.delegate;
    if ([(id)delegate respondsToSelector:@selector(awlHost:didPresentFrameWithSerial:width:height:)]) {
        [delegate awlHost:self didPresentFrameWithSerial:frame->serial
                    width:frame->width height:frame->height];
    }
}

- (void)handleResize:(int)width height:(int)height {
    id<AWLHostDelegate> delegate = self.delegate;
    if ([(id)delegate respondsToSelector:@selector(awlHost:didResizeToWidth:height:)]) {
        [delegate awlHost:self didResizeToWidth:width height:height];
    }
}

- (NSInteger)outputWidth {
    int w = 0, h = 0;
    if (_server) aokwl_server_output_size(_server, &w, &h);
    return w ? w : 0;
}

- (NSInteger)outputHeight {
    int w = 0, h = 0;
    if (_server) aokwl_server_output_size(_server, &w, &h);
    return w ? h : 0;
}

- (const uint32_t *)pixels {
    if (!_server) return NULL;
    /* step() fills the frame; before the first frame its pixels point at the
     * (zeroed) back buffer, which is safe to read. */
    const aokwl_frame *f = aokwl_server_frame(_server);
    if (f && f->pixels) return f->pixels;
    /* no frame presented yet: the core's back buffer address is stable until
     * resize; fall back to it through a zero-time step so frame is filled */
    (void)aokwl_server_step(_server, 0);
    f = aokwl_server_frame(_server);
    return f ? f->pixels : NULL;
}

- (NSInteger)pixelStride {
    const aokwl_frame *f = _server ? aokwl_server_frame(_server) : NULL;
    if (f && f->stride) return f->stride;
    return self.outputWidth;
}

- (uint32_t)frameSerial {
    const aokwl_frame *f = _server ? aokwl_server_frame(_server) : NULL;
    return f ? f->serial : 0;
}

- (BOOL)hasClients {
    return _server ? aokwl_server_client_count(_server) > 0 : NO;
}

- (NSInteger)clientCount {
    return _server ? (NSInteger)aokwl_server_client_count(_server) : 0;
}

- (NSString *)lastProtocolError {
    if (!_server) return @"";
    return [NSString stringWithUTF8String:aokwl_server_last_protocol_error(_server)] ?: @"";
}

- (unsigned)protocolErrorCount {
    return _server ? aokwl_server_protocol_error_count(_server) : 0;
}

- (NSString *)lastError {
    if (!_server) return @"";
    return [NSString stringWithUTF8String:aokwl_server_error(_server)] ?: @"";
}

/* ---- input --------------------------------------------------------------- */
- (void)pointerMoveToX:(double)x y:(double)y {
    if (_server) aokwl_server_pointer_motion(_server, x, y);
}

- (void)pointerButton:(uint32_t)button down:(BOOL)down {
    if (_server) aokwl_server_pointer_button(_server, button, down ? 1 : 0);
}

- (void)pointerAxis:(uint32_t)axis delta:(double)value {
    if (_server) aokwl_server_pointer_axis(_server, axis, value);
}

- (void)pointerLeave {
    if (_server) aokwl_server_pointer_leave(_server);
}

- (void)keyCode:(uint32_t)evdevCode down:(BOOL)down {
    if (_server) aokwl_server_keyboard_key(_server, evdevCode, down ? 1 : 0);
}

- (void)setKeyboardModifiersDepressed:(uint32_t)depressed latched:(uint32_t)latched
                               locked:(uint32_t)locked group:(uint32_t)group {
    if (_server) aokwl_server_keyboard_modifiers(_server, depressed, latched, locked, group);
}

- (BOOL)resizeToWidth:(NSInteger)width height:(NSInteger)height {
    if (!_server || width <= 0 || height <= 0) return NO;
    return aokwl_server_resize(_server, (int)width, (int)height) == 0;
}

+ (NSString *)keymapText {
    size_t len = 0;
    const char *km = aokwl_server_keymap(&len);
    if (!km || len == 0) return @"";
    return [[NSString alloc] initWithBytes:km length:len encoding:NSUTF8StringEncoding] ?: @"";
}

/* ---- clipboard & touch ---------------------------------------------------- */
- (void)setClipboardText:(NSString *)text {
    if (_server) aokwl_server_set_clipboard_text(_server, text.UTF8String ?: "");
}

- (nullable NSString *)clipboardText {
    if (!_server) return nil;
    size_t len = 0;
    const char *p = aokwl_server_get_clipboard_text(_server, &len);
    if (!p) return nil;
    return [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
}

- (BOOL)fetchClipboard {
    return _server ? aokwl_server_fetch_clipboard(_server) == 0 : NO;
}

- (unsigned)clipboardSerial {
    return _server ? aokwl_server_clipboard_serial(_server) : 0;
}

- (void)touchDownWithId:(int32_t)identifier x:(double)x y:(double)y {
    if (_server) aokwl_server_touch_down(_server, identifier, x, y);
}

- (void)touchMoveWithId:(int32_t)identifier x:(double)x y:(double)y {
    if (_server) aokwl_server_touch_motion(_server, identifier, x, y);
}

- (void)touchUpWithId:(int32_t)identifier {
    if (_server) aokwl_server_touch_up(_server, identifier);
}

- (void)touchCancel {
    if (_server) aokwl_server_touch_cancel(_server);
}

@end

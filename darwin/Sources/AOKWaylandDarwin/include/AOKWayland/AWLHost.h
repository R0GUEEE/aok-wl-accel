/*
 * AWLHost.h — AOKWayland Darwin host: a native Wayland server for iOS.
 *
 * AWLHost owns one AOKWayland core (aokwl/aokwl.h): a unix socket where
 * Wayland clients from any installed rootfs connect (wl_shm + xdg-shell),
 * one fullscreen output, pointer and keyboard input. Link this framework,
 * create a host with the socket path the guest will see, step it from the
 * main thread (CADisplayLink or a timer), and present its pixels (AWLView
 * does the Metal side).
 *
 *   AWLHost *host = [[AWLHost alloc] initWithSocketPath:@"/tmp/aokwl-darwin.sock"
 *                                                  width:1179 height:2556];
 *   host.delegate = self;
 *   [host startWithError:&error];          // binds and listens
 *   // every frame (display link):          [host stepForMilliseconds:0];
 *   // touch:                               [host pointerMoveToX:x y:y];
 *   //                                      [host pointerButton:0x110 down:YES];
 */
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class AWLHost;

@protocol AWLHostDelegate <NSObject>
@optional
/* A new frame was copied into the host's pixel buffer; the pointer passed to
 * -pixels is valid until the next step. */
- (void)awlHost:(AWLHost *)host didPresentFrameWithSerial:(uint32_t)serial
          width:(NSInteger)width height:(NSInteger)height;
/* The output size changed (from -resizeToWidth:height:). */
- (void)awlHost:(AWLHost *)host didResizeToWidth:(NSInteger)width height:(NSInteger)height;
@end

@interface AWLHost : NSObject

/* Socket path as the rootfs sees it (an absolute path inside the rootfs tree
 * on the host, e.g. <rootfs>/tmp/aokwl-darwin.sock for an emulated rootfs).
 * Creates the core; -startWithError: binds the socket. */
- (nullable instancetype)initWithSocketPath:(NSString *)socketPath
                                       width:(NSInteger)width
                                      height:(NSInteger)height NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, weak, nullable) id<AWLHostDelegate> delegate;
@property (nonatomic, readonly, copy) NSString *socketPath;
@property (nonatomic, readonly) NSInteger outputWidth;
@property (nonatomic, readonly) NSInteger outputHeight;

/* Bind the unix socket and start accepting clients. Main thread. */
- (BOOL)startWithError:(NSError * _Nullable * _Nullable)error;
/* Convenience for Swift/callers that do not want the error object: same, with
 * the failure reason left in -lastError. */
- (void)start;
/* Close the socket, drop clients, unlink the socket path. */
- (void)stop;

/* Poll client traffic, dispatch Wayland messages and present at most one
 * frame. Call on the same thread as start and input (main thread). Returns the
 * number of messages dispatched, or -1 on error. */
- (NSInteger)stepForMilliseconds:(NSInteger)milliseconds;

/* Presentation state: BGRA8888 pixels (little-endian, bytes B,G,R,A),
 * pixelStride in pixels. Valid until the next -stepForMilliseconds: or -stop. */
@property (nonatomic, readonly) const uint32_t *pixels;
@property (nonatomic, readonly) NSInteger pixelStride;
@property (nonatomic, readonly) uint32_t frameSerial;   /* frames presented so far */
@property (nonatomic, readonly) BOOL hasClients;
@property (nonatomic, readonly) NSInteger clientCount;      /* connected Wayland clients */
/* The last wl_display.error the host sent to a client ("" if none; the client
 * is disconnected after one), and the total number sent. */
@property (nonatomic, readonly, copy) NSString *lastProtocolError;
@property (nonatomic, readonly) unsigned protocolErrorCount;
@property (nonatomic, readonly, copy) NSString *lastError;

/* ---- input (output pixel coordinates) --------------------------------- */
- (void)pointerMoveToX:(double)x y:(double)y;
/* Linux input button codes: 0x110 left, 0x111 right, 0x112 middle. */
- (void)pointerButton:(uint32_t)button down:(BOOL)down;
/* axis 0 vertical, 1 horizontal; value in wheel clicks (positive down/right). */
- (void)pointerAxis:(uint32_t)axis delta:(double)value;
- (void)pointerLeave;
/* evdev key codes (KEY_A = 30, KEY_ENTER = 28, ...). Modifier keys update the
 * keyboard's modifier state; -setKeyboardModifiers... sets it explicitly. */
- (void)keyCode:(uint32_t)evdevCode down:(BOOL)down;
- (void)setKeyboardModifiersDepressed:(uint32_t)depressed latched:(uint32_t)latched
                               locked:(uint32_t)locked group:(uint32_t)group;
/* Resize the output (sends new xdg_toplevel.configure to mapped clients). */
- (BOOL)resizeToWidth:(NSInteger)width height:(NSInteger)height;

/* The xkb keymap text the host sends in wl_keyboard.keymap (US layout). */
+ (NSString *)keymapText;

/* ---- clipboard & touch ---------------------------------------------------- */
/* Make `text` the selection for every client (UTF-8; offered as
 * text/plain;charset=utf-8, text/plain and UTF8_STRING). A client selection
 * is cancelled. */
- (void)setClipboardText:(NSString *)text;
/* The clipboard text the host knows: what it set, or what a client's
 * selection returned after -fetchClipboard. nil when nothing is known. */
- (nullable NSString *)clipboardText;
/* Ask the client that owns the selection to send its text; the data arrives
 * asynchronously while stepping and clipboardSerial changes when it does.
 * Returns NO when nothing client-side is selected or a fetch is in flight. */
- (BOOL)fetchClipboard;
@property (nonatomic, readonly) unsigned clipboardSerial;
/* wl_touch events (ids are caller-chosen; coordinates in output pixels). */
- (void)touchDownWithId:(int32_t)identifier x:(double)x y:(double)y;
- (void)touchMoveWithId:(int32_t)identifier x:(double)x y:(double)y;
- (void)touchUpWithId:(int32_t)identifier;
- (void)touchCancel;

@end

NS_ASSUME_NONNULL_END

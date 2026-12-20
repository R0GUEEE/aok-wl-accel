/* AWLView.m — UIKit + Metal presentation of an AWLHost, with touch and
 * keyboard input. iOS 15+. ARC. */
#import "AWLView.h"

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <math.h>

/* Linux input event codes (linux/input-event-codes.h) */
enum {
    AWLButtonLeft = 0x110,
    AWLButtonRight = 0x111,
    AWLKeyEsc = 1, AWLKeyEnter = 28, AWLKeyBackspace = 14, AWLKeyTab = 15,
    AWLKeyLeftShift = 42, AWLKeyRightShift = 54, AWLKeySpace = 57,
};

static NSString *const kAWLShaderSource =
    @"#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct VOut { float4 pos [[position]]; float2 uv; };\n"
    "vertex VOut awl_vertex(uint vid [[vertex_id]], constant float4 &rect [[buffer(0)]]) {\n"
    "    float2 p[4] = { float2(rect.x, rect.y), float2(rect.z, rect.y),\n"
    "                    float2(rect.x, rect.w), float2(rect.z, rect.w) };\n"
    "    float2 uv[4] = { float2(0.0, 0.0), float2(1.0, 0.0),\n"
    "                     float2(0.0, 1.0), float2(1.0, 1.0) };\n"
    "    VOut o; o.pos = float4(p[vid], 0.0, 1.0); o.uv = uv[vid]; return o;\n"
    "}\n"
    "fragment float4 awl_fragment(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {\n"
    "    constexpr sampler s(coord::normalized, filter::nearest, address::clamp_to_edge);\n"
    "    return tex.sample(s, in.uv);\n"
    "}\n";

/* HID keyboard usage (UIKey.keyCode) -> Linux evdev key code, 0 if unmapped. */
static uint32_t AWLEvdevFromHID(UIKeyboardHIDUsage hid) {
    switch ((int)hid) {
    case 0x04: return 30;  case 0x05: return 48;  case 0x06: return 46;  case 0x07: return 32;
    case 0x08: return 18;  case 0x09: return 33;  case 0x0A: return 34;  case 0x0B: return 35;
    case 0x0C: return 23;  case 0x0D: return 36;  case 0x0E: return 37;  case 0x0F: return 38;
    case 0x10: return 50;  case 0x11: return 49;  case 0x12: return 24;  case 0x13: return 25;
    case 0x14: return 16;  case 0x15: return 19;  case 0x16: return 31;  case 0x17: return 20;
    case 0x18: return 22;  case 0x19: return 47;  case 0x1A: return 17;  case 0x1B: return 45;
    case 0x1C: return 21;  case 0x1D: return 44;
    case 0x1E: return 2;   case 0x1F: return 3;   case 0x20: return 4;   case 0x21: return 5;
    case 0x22: return 6;   case 0x23: return 7;   case 0x24: return 8;   case 0x25: return 9;
    case 0x26: return 10;  case 0x27: return 11;
    case 0x28: return AWLKeyEnter; case 0x29: return AWLKeyEsc; case 0x2A: return AWLKeyBackspace;
    case 0x2B: return AWLKeyTab;   case 0x2C: return AWLKeySpace;
    case 0x2D: return 12;  case 0x2E: return 13;  case 0x2F: return 26;  case 0x30: return 27;
    case 0x31: return 43;  case 0x33: return 39;  case 0x34: return 40;  case 0x35: return 41;
    case 0x36: return 51;  case 0x37: return 52;  case 0x38: return 53;  case 0x39: return 58;
    case 0x3A: return 59;  case 0x3B: return 60;  case 0x3C: return 61;  case 0x3D: return 62;
    case 0x3E: return 63;  case 0x3F: return 64;  case 0x40: return 65;  case 0x41: return 66;
    case 0x42: return 67;  case 0x43: return 68;  case 0x44: return 87;  case 0x45: return 88;
    case 0x46: return 99;  case 0x47: return 70;  case 0x48: return 119; case 0x49: return 110;
    case 0x4A: return 102; case 0x4B: return 104; case 0x4C: return 111; case 0x4D: return 107;
    case 0x4E: return 109; case 0x4F: return 106; case 0x50: return 105; case 0x51: return 108;
    case 0x52: return 103; case 0x53: return 69;
    case 0xE0: return 29;  case 0xE1: return AWLKeyLeftShift; case 0xE2: return 56;
    case 0xE3: return 125; case 0xE4: return 97;  case 0xE5: return AWLKeyRightShift;
    case 0xE6: return 100; case 0xE7: return 126;
    default: return 0;
    }
}

/* US layout: a character typed on the software keyboard -> evdev key (+shift). */
static uint32_t AWLEvdevForKeyChar(unichar c, BOOL *needsShift) {
    *needsShift = NO;
    static const uint32_t letter[26] = {30, 48, 46, 32, 18, 33, 34, 35, 23, 36, 37, 38, 50,
                                        49, 24, 25, 16, 19, 31, 20, 22, 47, 17, 45, 21, 44};
    if (c >= 'a' && c <= 'z') return letter[c - 'a'];
    if (c >= 'A' && c <= 'Z') { *needsShift = YES; return letter[c - 'A']; }
    if (c >= '1' && c <= '9') return (uint32_t)(2 + (c - '1'));
    if (c == '0') return 11;
    switch (c) {
    case '\n': case '\r': return AWLKeyEnter;
    case '\t': return AWLKeyTab;
    case ' ': return AWLKeySpace;
    case '-': return 12; case '_': *needsShift = YES; return 12;
    case '=': return 13; case '+': *needsShift = YES; return 13;
    case '[': return 26; case '{': *needsShift = YES; return 26;
    case ']': return 27; case '}': *needsShift = YES; return 27;
    case '\\': return 43; case '|': *needsShift = YES; return 43;
    case ';': return 39; case ':': *needsShift = YES; return 39;
    case '\'': return 40; case '"': *needsShift = YES; return 40;
    case '`': return 41; case '~': *needsShift = YES; return 41;
    case ',': return 51; case '<': *needsShift = YES; return 51;
    case '.': return 52; case '>': *needsShift = YES; return 52;
    case '/': return 53; case '?': *needsShift = YES; return 53;
    case '!': *needsShift = YES; return 2;
    case '@': *needsShift = YES; return 3;
    case '#': *needsShift = YES; return 4;
    case '$': *needsShift = YES; return 5;
    case '%': *needsShift = YES; return 6;
    case '^': *needsShift = YES; return 7;
    case '&': *needsShift = YES; return 8;
    case '*': *needsShift = YES; return 9;
    case '(': *needsShift = YES; return 10;
    case ')': *needsShift = YES; return 11;
    default: return 0;
    }
}

@interface AWLView () <AWLHostDelegate> {
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _pipeline;
    id<MTLTexture> _texture;
    NSInteger _texWidth, _texHeight;
    BOOL _needsRedraw;
    uint32_t _lastSerial;
}
@property (nonatomic, strong, nullable) CADisplayLink *displayLink;
@property (nonatomic, weak, nullable) UITouch *primaryTouch;
@property (nonatomic, strong) UIPanGestureRecognizer *scrollGesture;
@property (nonatomic, strong) UITapGestureRecognizer *rightClickGesture;
@property (nonatomic, strong) UIPinchGestureRecognizer *pinchGesture;
@property (nonatomic) BOOL pinchActive;
@property (nonatomic, strong) NSMutableArray<UITouch *> *touchPoints;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *touchPointIds;
@property (nonatomic) int32_t nextTouchId;
@end

@implementation AWLView
@synthesize host = _host;

+ (Class)layerClass {
    return [CAMetalLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame host:(nullable AWLHost *)host {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    [self commonInit];
    if (host) [self attachHost:host];
    return self;
}

- (nullable instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (!self) return nil;
    [self commonInit];
    return self;
}

- (void)commonInit {
    self.backgroundColor = [UIColor blackColor];
    self.multipleTouchEnabled = YES;
    self.opaque = YES;
    _pumpsHost = YES;
    _sendsHardwareKeys = YES;
    _showsSoftwareKeyboardOnTap = YES;
    _touchPoints = [NSMutableArray array];
    _touchPointIds = [NSMutableArray array];
    _nextTouchId = 10;
    _needsRedraw = YES;
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    layer.opaque = YES;
    layer.backgroundColor = [UIColor blackColor].CGColor;
    _scrollGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleScroll:)];
    _scrollGesture.minimumNumberOfTouches = 2;
    _scrollGesture.maximumNumberOfTouches = 2;
    [self addGestureRecognizer:_scrollGesture];
    _rightClickGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleRightClick:)];
    _rightClickGesture.numberOfTouchesRequired = 2;
    [_rightClickGesture requireGestureRecognizerToFail:_scrollGesture];
    [self addGestureRecognizer:_rightClickGesture];
    _pinchGesture = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(handlePinch:)];
    _pinchGesture.cancelsTouchesInView = YES;
    _pinchGesture.enabled = NO;
    [self addGestureRecognizer:_pinchGesture];
}

- (void)dealloc {
    [_displayLink invalidate];
    _displayLink = nil;
}

/* ---- host attachment ----------------------------------------------------- */
- (void)attachHost:(AWLHost *)host {
    if (_host) {
        if (_host.delegate == (id)self) _host.delegate = nil;
    }
    _host = host;
    _lastSerial = 0;
    if (host) {
        host.delegate = self;
        [self startDisplayLink];
    } else {
        [self stopDisplayLink];
    }
    [self setNeedsLayout];
    [self requestRedraw];
}

- (void)detachHost {
    if (_host.delegate == (id)self) _host.delegate = nil;
    [self stopDisplayLink];
    _host = nil;
    _primaryTouch = nil;
}

- (void)setHost:(nullable AWLHost *)host {
    if (host != _host) [self attachHost:host];
    else [self requestRedraw];
}

- (void)startDisplayLink {
    if (_displayLink || !self.window) return;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(onDisplayLink:)];
    [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    _displayLink = link;
}

- (void)stopDisplayLink {
    [_displayLink invalidate];
    _displayLink = nil;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        if (_host) [self startDisplayLink];
    } else {
        [self stopDisplayLink];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat scale = self.window.screen.scale > 0 ? self.window.screen.scale : UIScreen.mainScreen.scale;
    if (scale <= 0) scale = 1.0;
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    layer.contentsScale = scale;
    CGSize ds = CGSizeMake(self.bounds.size.width * scale, self.bounds.size.height * scale);
    if (ds.width >= 1 && ds.height >= 1) layer.drawableSize = ds;
    [self requestRedraw];
}

/* ---- Metal setup (lazy) --------------------------------------------------- */
- (BOOL)ensureMetal {
    if (_pipeline) return YES;
    _device = MTLCreateSystemDefaultDevice();
    if (!_device) return NO;
    _queue = [_device newCommandQueue];
    NSError *err = nil;
    id<MTLLibrary> lib = [_device newLibraryWithSource:kAWLShaderSource options:nil error:&err];
    if (!lib) return NO;
    id<MTLFunction> vs = [lib newFunctionWithName:@"awl_vertex"];
    id<MTLFunction> fs = [lib newFunctionWithName:@"awl_fragment"];
    if (!vs || !fs) return NO;
    MTLRenderPipelineDescriptor *pd = [[MTLRenderPipelineDescriptor alloc] init];
    pd.vertexFunction = vs;
    pd.fragmentFunction = fs;
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    _pipeline = [_device newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!_pipeline) return NO;
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    layer.device = _device;
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    layer.framebufferOnly = YES;
    return YES;
}

/* ---- geometry ------------------------------------------------------------- */
- (CGRect)contentRect {
    CGRect b = self.bounds;
    AWLHost *host = self.host;
    if (!host || host.outputWidth <= 0 || host.outputHeight <= 0 || b.size.width <= 0 || b.size.height <= 0)
        return b;
    CGFloat s = fmin(b.size.width / (CGFloat)host.outputWidth, b.size.height / (CGFloat)host.outputHeight);
    CGFloat w = (CGFloat)host.outputWidth * s;
    CGFloat h = (CGFloat)host.outputHeight * s;
    return CGRectMake(b.origin.x + (b.size.width - w) * 0.5,
                      b.origin.y + (b.size.height - h) * 0.5, w, h);
}

- (CGPoint)outputPointForViewPoint:(CGPoint)p {
    CGRect cr = self.contentRect;
    AWLHost *host = self.host;
    if (!host || cr.size.width <= 0 || cr.size.height <= 0) return CGPointZero;
    double x = (p.x - cr.origin.x) / cr.size.width * (double)host.outputWidth;
    double y = (p.y - cr.origin.y) / cr.size.height * (double)host.outputHeight;
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    if (x > (double)host.outputWidth) x = (double)host.outputWidth;
    if (y > (double)host.outputHeight) y = (double)host.outputHeight;
    return CGPointMake(x, y);
}

/* ---- host delegate -------------------------------------------------------- */
- (void)awlHost:(AWLHost *)host didPresentFrameWithSerial:(uint32_t)serial
          width:(NSInteger)width height:(NSInteger)height {
    if (![self ensureMetal]) return;
    const uint32_t *pixels = host.pixels;
    NSInteger stride = host.pixelStride;
    if (!pixels || width <= 0 || height <= 0 || stride < width) return;
    if (!_texture || _texWidth != width || _texHeight != height) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                      width:(NSUInteger)width
                                                                                     height:(NSUInteger)height
                                                                                  mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeShared;
        _texture = [_device newTextureWithDescriptor:td];
        _texWidth = width;
        _texHeight = height;
        if (!_texture) return;
    }
    [_texture replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)width, (NSUInteger)height)
                mipmapLevel:0
                  withBytes:pixels
                bytesPerRow:(NSUInteger)stride * 4];
    _lastSerial = serial;
    [self requestRedraw];
}

- (void)awlHost:(AWLHost *)host didResizeToWidth:(NSInteger)width height:(NSInteger)height {
    [self setNeedsLayout];
    [self requestRedraw];
}

- (void)requestRedraw {
    _needsRedraw = YES;
    if (!_displayLink && self.window) [self renderNow];
}

- (void)onDisplayLink:(CADisplayLink *)link {
    (void)link;
    AWLHost *host = self.host;
    if (host && _pumpsHost) {
        [host stepForMilliseconds:0];
    }
    if (_needsRedraw) [self renderNow];
}

- (void)renderNow {
    if (![self ensureMetal] || !_texture) return;
    CAMetalLayer *layer = (CAMetalLayer *)self.layer;
    if (layer.drawableSize.width < 1 || layer.drawableSize.height < 1) {
        [self layoutSubviews]; /* first layout may not have reached the window yet */
        if (layer.drawableSize.width < 1 || layer.drawableSize.height < 1) return;
    }
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    if (!drawable) return;
    CGRect b = self.bounds;
    CGRect cr = self.contentRect;
    if (b.size.width <= 0 || b.size.height <= 0) return;
    float rect[4];
    rect[0] = (float)((cr.origin.x / b.size.width) * 2.0 - 1.0);
    rect[1] = (float)(1.0 - (cr.origin.y / b.size.height) * 2.0);
    rect[2] = (float)(((cr.origin.x + cr.size.width) / b.size.width) * 2.0 - 1.0);
    rect[3] = (float)(1.0 - ((cr.origin.y + cr.size.height) / b.size.height) * 2.0);

    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = drawable.texture;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
    id<MTLCommandBuffer> cb = [_queue commandBuffer];
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
    [enc setRenderPipelineState:_pipeline];
    [enc setVertexBytes:rect length:sizeof(rect) atIndex:0];
    [enc setFragmentTexture:_texture atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc endEncoding];
    [cb presentDrawable:drawable];
    [cb commit];
    _needsRedraw = NO;
}

- (void)setSendsTouches:(BOOL)sendsTouches {
    if (_sendsTouches == sendsTouches) return;
    _sendsTouches = sendsTouches;
    BOOL pointerMode = !sendsTouches;
    _scrollGesture.enabled = pointerMode;
    _rightClickGesture.enabled = pointerMode;
    _pinchGesture.enabled = sendsTouches && _pinchSendsTwoPointTouch;
    if (_pinchActive) {
        _pinchActive = NO;
        [self.host touchCancel];
    }
    if (!pointerMode) {
        /* leaving pointer mode: no half-finished click, no stale touch ids */
        if (self.primaryTouch) {
            self.primaryTouch = nil;
            [self.host pointerButton:AWLButtonLeft down:NO];
        }
        [_touchPoints removeAllObjects];
        [_touchPointIds removeAllObjects];
    } else {
        if (_touchPoints.count > 0) [self.host touchCancel];
        [_touchPoints removeAllObjects];
        [_touchPointIds removeAllObjects];
    }
}

- (void)setPinchSendsTwoPointTouch:(BOOL)pinchSendsTwoPointTouch {
    if (_pinchSendsTwoPointTouch == pinchSendsTwoPointTouch) return;
    _pinchSendsTwoPointTouch = pinchSendsTwoPointTouch;
    _pinchGesture.enabled = _sendsTouches && pinchSendsTwoPointTouch;
    if (!pinchSendsTwoPointTouch && _pinchActive) {
        _pinchActive = NO;
        [self.host touchCancel];
    }
}

/* Two-finger pinch -> a two-point wl_touch sequence (ids 2 and 3). Any raw
 * single-finger point is lifted when the pinch begins. */
- (void)handlePinch:(UIPinchGestureRecognizer *)g {
    AWLHost *host = self.host;
    if (!host || !_sendsTouches || !_pinchSendsTwoPointTouch) return;
    if (g.state == UIGestureRecognizerStateBegan) {
        for (NSUInteger i = 0; i < self.touchPoints.count; i++) {
            [host touchUpWithId:self.touchPointIds[i].intValue];
        }
        [self.touchPoints removeAllObjects];
        [self.touchPointIds removeAllObjects];
        if (g.numberOfTouches < 2) return;
        CGPoint a = [self outputPointForViewPoint:[g locationOfTouch:0 inView:self]];
        CGPoint b = [self outputPointForViewPoint:[g locationOfTouch:1 inView:self]];
        _pinchActive = YES;
        [host touchDownWithId:2 x:a.x y:a.y];
        [host touchDownWithId:3 x:b.x y:b.y];
    } else if (g.state == UIGestureRecognizerStateChanged) {
        if (!_pinchActive || g.numberOfTouches < 2) return;
        CGPoint a = [self outputPointForViewPoint:[g locationOfTouch:0 inView:self]];
        CGPoint b = [self outputPointForViewPoint:[g locationOfTouch:1 inView:self]];
        [host touchMoveWithId:2 x:a.x y:a.y];
        [host touchMoveWithId:3 x:b.x y:b.y];
    } else if (g.state == UIGestureRecognizerStateEnded) {
        if (!_pinchActive) return;
        _pinchActive = NO;
        [host touchUpWithId:2];
        [host touchUpWithId:3];
    } else if (g.state == UIGestureRecognizerStateCancelled || g.state == UIGestureRecognizerStateFailed) {
        if (!_pinchActive) return;
        _pinchActive = NO;
        [host touchCancel];
    }
}

/* ---- touch -> pointer ----------------------------------------------------- */
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    AWLHost *host = self.host;
    if (!host) {
        [super touchesBegan:touches withEvent:event];
        return;
    }
    if (_sendsTouches) {
        for (UITouch *t in touches) {
            if ([self.touchPoints containsObject:t]) continue;
            /* pinch mode: one raw point for a single finger; the second finger
             * belongs to the pinch recognizer */
            if (_pinchSendsTwoPointTouch && (self.touchPoints.count > 0 || touches.count > 1)) continue;
            int32_t tid = self.nextTouchId++;
            [self.touchPoints addObject:t];
            [self.touchPointIds addObject:@(tid)];
            CGPoint p = [self outputPointForViewPoint:[t locationInView:self]];
            [host touchDownWithId:tid x:p.x y:p.y];
        }
        return;
    }
    UITouch *t = touches.anyObject;
    if (!t || self.primaryTouch) return;
    self.primaryTouch = t;
    CGPoint p = [self outputPointForViewPoint:[t locationInView:self]];
    [host pointerMoveToX:p.x y:p.y];
    [host pointerButton:AWLButtonLeft down:YES];
    if (_showsSoftwareKeyboardOnTap && !self.isFirstResponder) {
        [self becomeFirstResponder];
    }
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    AWLHost *host = self.host;
    if (host && _sendsTouches) {
        for (UITouch *t in touches) {
            NSUInteger i = [self.touchPoints indexOfObjectIdenticalTo:t];
            if (i == NSNotFound) continue;
            int32_t tid = self.touchPointIds[i].intValue;
            CGPoint p = [self outputPointForViewPoint:[t locationInView:self]];
            [host touchMoveWithId:tid x:p.x y:p.y];
        }
        return;
    }
    UITouch *t = self.primaryTouch;
    if (!host || !t || ![touches containsObject:t]) {
        [super touchesMoved:touches withEvent:event];
        return;
    }
    CGPoint p = [self outputPointForViewPoint:[t locationInView:self]];
    [host pointerMoveToX:p.x y:p.y];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    AWLHost *host = self.host;
    if (host && _sendsTouches) {
        for (UITouch *t in touches) {
            NSUInteger i = [self.touchPoints indexOfObjectIdenticalTo:t];
            if (i == NSNotFound) continue;
            int32_t tid = self.touchPointIds[i].intValue;
            [host touchUpWithId:tid];
            [self.touchPoints removeObjectAtIndex:i];
            [self.touchPointIds removeObjectAtIndex:i];
        }
        return;
    }
    UITouch *t = self.primaryTouch;
    if (!host || !t || ![touches containsObject:t]) {
        [super touchesEnded:touches withEvent:event];
        return;
    }
    self.primaryTouch = nil;
    [host pointerButton:AWLButtonLeft down:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    AWLHost *host = self.host;
    if (host && _sendsTouches) {
        if (_pinchSendsTwoPointTouch) {
            /* the pinch recognizer took the touches: lift any raw point */
            for (NSUInteger i = 0; i < self.touchPoints.count; i++) {
                [host touchUpWithId:self.touchPointIds[i].intValue];
            }
        } else {
            [host touchCancel];
        }
        [self.touchPoints removeAllObjects];
        [self.touchPointIds removeAllObjects];
        return;
    }
    UITouch *t = self.primaryTouch;
    if (host && t && [touches containsObject:t]) {
        self.primaryTouch = nil;
        [host pointerButton:AWLButtonLeft down:NO];
    } else {
        [super touchesCancelled:touches withEvent:event];
    }
}

- (void)handleScroll:(UIPanGestureRecognizer *)pan {
    AWLHost *host = self.host;
    if (!host) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        /* two fingers down: the first finger's primary press is not a click */
        if (self.primaryTouch) {
            self.primaryTouch = nil;
            [host pointerButton:AWLButtonLeft down:NO];
        }
    }
    CGPoint t = [pan translationInView:self];
    [pan setTranslation:CGPointZero inView:self];
    /* points -> wheel clicks (the convention wl_pointer.axis uses: 10 per notch) */
    double dy = (double)t.y * 0.05;
    double dx = (double)t.x * 0.05;
    if (fabs(dy) > 0.001) [host pointerAxis:0 delta:dy];
    if (fabs(dx) > 0.001) [host pointerAxis:1 delta:dx];
}

- (void)handleRightClick:(UITapGestureRecognizer *)tap {
    AWLHost *host = self.host;
    if (!host) return;
    CGPoint p = [self outputPointForViewPoint:[tap locationInView:self]];
    [host pointerMoveToX:p.x y:p.y];
    [host pointerButton:AWLButtonRight down:YES];
    [host pointerButton:AWLButtonRight down:NO];
}

/* ---- keyboard ------------------------------------------------------------- */
- (BOOL)canBecomeFirstResponder {
    return self.host != nil;
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    AWLHost *host = self.host;
    if (!host || !_sendsHardwareKeys) {
        [super pressesBegan:presses withEvent:event];
        return;
    }
    BOOL handledAll = YES;
    for (UIPress *press in presses) {
        uint32_t ev = AWLEvdevFromHID(press.key.keyCode);
        if (ev != 0) [host keyCode:ev down:YES];
        else handledAll = NO;
    }
    if (!handledAll) [super pressesBegan:presses withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    AWLHost *host = self.host;
    if (!host || !_sendsHardwareKeys) {
        [super pressesEnded:presses withEvent:event];
        return;
    }
    BOOL handledAll = YES;
    for (UIPress *press in presses) {
        uint32_t ev = AWLEvdevFromHID(press.key.keyCode);
        if (ev != 0) [host keyCode:ev down:NO];
        else handledAll = NO;
    }
    if (!handledAll) [super pressesEnded:presses withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    AWLHost *host = self.host;
    if (!host || !_sendsHardwareKeys) {
        [super pressesCancelled:presses withEvent:event];
        return;
    }
    for (UIPress *press in presses) {
        uint32_t ev = AWLEvdevFromHID(press.key.keyCode);
        if (ev != 0) [host keyCode:ev down:NO];
    }
}

/* UIKeyInput: software keyboard */
- (BOOL)hasText {
    return YES;
}

- (void)typeCharacter:(unichar)c {
    AWLHost *host = self.host;
    if (!host) return;
    BOOL shift = NO;
    uint32_t ev = AWLEvdevForKeyChar(c, &shift);
    if (ev == 0) return;
    if (shift) [host keyCode:AWLKeyLeftShift down:YES];
    [host keyCode:ev down:YES];
    [host keyCode:ev down:NO];
    if (shift) [host keyCode:AWLKeyLeftShift down:NO];
}

- (void)insertText:(NSString *)text {
    if (!self.host) return;
    for (NSUInteger i = 0; i < text.length; i++) {
        [self typeCharacter:[text characterAtIndex:i]];
    }
}

- (void)deleteBackward {
    AWLHost *host = self.host;
    if (!host) return;
    [host keyCode:AWLKeyBackspace down:YES];
    [host keyCode:AWLKeyBackspace down:NO];
}

@end

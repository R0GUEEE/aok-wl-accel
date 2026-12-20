/*
 * AWLView.h — UIKit view that presents an AWLHost with Metal and feeds it
 * touch and keyboard input.
 *
 *   AWLView *view = [[AWLView alloc] initWithFrame:self.view.bounds host:nil];
 *   view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
 *   [self.view addSubview:view];
 *   [view attachHost:host];     // host delegate + CADisplayLink pump
 *
 * Touches become the Wayland pointer (left button), a two-finger pan is the
 * scroll axis, a two-finger tap is the right button. Hardware keys are sent
 * as evdev key codes; the on-screen keyboard (UIKeyInput) types US-layout
 * characters as key presses.
 */
#import <UIKit/UIKit.h>
#import "AWLHost.h"

NS_ASSUME_NONNULL_BEGIN

@interface AWLView : UIView <UIKeyInput>

- (instancetype)initWithFrame:(CGRect)frame host:(nullable AWLHost *)host;
- (nullable instancetype)initWithCoder:(NSCoder *)coder;

/* The host to present and feed. Setting it makes this view its delegate. */
@property (nonatomic, strong, nullable) AWLHost *host;

/* Start/stop the CADisplayLink that calls -stepForMilliseconds:0 and renders.
 * -attachHost: sets the host and starts the link; -detachHost stops it. */
- (void)attachHost:(AWLHost *)host;
- (void)detachHost;

/* Aspect-fit rectangle of the output inside bounds (points). */
@property (nonatomic, readonly) CGRect contentRect;

/* Default YES: the display link steps the host on every tick. Set NO to drive
 * -stepForMilliseconds: yourself (the view still renders on delegate events). */
@property (nonatomic, assign) BOOL pumpsHost;
/* Default YES: hardware keyboard events are sent as evdev key codes. */
@property (nonatomic, assign) BOOL sendsHardwareKeys;
/* Default YES: a tap makes the view first responder, raising the on-screen
 * keyboard (when a hardware keyboard is not attached). */
@property (nonatomic, assign) BOOL showsSoftwareKeyboardOnTap;
/* Default NO: one finger is the pointer (left button), a two-finger pan is
 * the scroll axis and a two-finger tap the right button. YES: every finger is
 * a wl_touch point instead (touchDown/Move/Up with ids that stay with a finger
 * until it lifts) and the pointer gestures are disabled. */
@property (nonatomic, assign) BOOL sendsTouches;
/* With sendsTouches = YES: a two-finger pinch becomes a two-point wl_touch
 * sequence (down on both points when the pinch begins, moves with the pinch
 * changing, up on both when it ends, ids 2 and 3) and a single finger stays
 * one touch point. Default NO: every finger is its own touch point. */
@property (nonatomic, assign) BOOL pinchSendsTwoPointTouch;

- (void)requestRedraw;

@end

NS_ASSUME_NONNULL_END

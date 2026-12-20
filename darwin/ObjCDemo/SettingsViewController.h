#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/* Settings panel: socket path and output size of the native Wayland host,
 * clipboard exchange with clients (wl_data_device) and the touch input mode.
 * "Done" validates the socket/size and calls onApply(socketPath, width, height). */
@interface SettingsViewController : UIViewController

@property (nonatomic, copy, nullable) void (^onApply)(NSString *socketPath, NSInteger width, NSInteger height);
/* "Copy to clients": make the text the Wayland selection. */
@property (nonatomic, copy, nullable) void (^onSetClipboard)(NSString *text);
/* "Paste from client": ask the selection owner for its text. */
@property (nonatomic, copy, nullable) void (^onFetchClipboard)(void);
/* The clipboard text the host currently knows (nil when none). */
@property (nonatomic, copy, nullable) NSString * _Nullable (^clipboardTextProvider)(void);
/* The wl_touch input switch. */
@property (nonatomic, copy, nullable) void (^onTouchModeChanged)(BOOL enabled);
/* "Pinch = two-point touch" switch (only meaningful with the touch mode on). */
@property (nonatomic, copy, nullable) void (^onPinchTouchChanged)(BOOL enabled);

- (instancetype)initWithSocketPath:(NSString *)socketPath
                             width:(NSInteger)width
                            height:(NSInteger)height;
- (void)setClipboardText:(nullable NSString *)text;
- (void)setTouchMode:(BOOL)enabled;
- (void)setPinchTouchMode:(BOOL)enabled;
/* Recent clipboard texts (newest first), shown as tappable chips that put the
 * text into the field. */
- (void)setClipboardHistory:(NSArray<NSString *> *)items;

@end

NS_ASSUME_NONNULL_END

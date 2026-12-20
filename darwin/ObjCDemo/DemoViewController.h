#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/* Root screen of the demo host app: an AWLView presenting the native Wayland
 * host full screen, an on-screen status bar (clients, frames presented,
 * output size, socket path, last wl_display.error) and a Settings button that
 * edits the socket path and output size. */
@interface DemoViewController : UIViewController

@end

NS_ASSUME_NONNULL_END

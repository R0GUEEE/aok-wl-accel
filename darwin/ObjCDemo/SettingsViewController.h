#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/* Settings panel: socket path and output size of the native Wayland host.
 * "Done" validates and calls onApply(socketPath, width, height). */
@interface SettingsViewController : UIViewController

@property (nonatomic, copy, nullable) void (^onApply)(NSString *socketPath, NSInteger width, NSInteger height);

- (instancetype)initWithSocketPath:(NSString *)socketPath
                             width:(NSInteger)width
                            height:(NSInteger)height;

@end

NS_ASSUME_NONNULL_END

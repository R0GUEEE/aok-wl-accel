#import "AppDelegate.h"
#import "AWLView.h"

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor blackColor];
    self.window.rootViewController = vc;
    [self.window makeKeyAndVisible];

    CGFloat scale = UIScreen.mainScreen.scale > 0 ? UIScreen.mainScreen.scale : 1.0;
    NSInteger w = (NSInteger)(UIScreen.mainScreen.bounds.size.width * scale);
    NSInteger h = (NSInteger)(UIScreen.mainScreen.bounds.size.height * scale);
    /* The socket lives in the app's tmp directory: whatever rootfs shares
     * this directory (or maps it at /tmp) sets WAYLAND_DISPLAY to it. */
    NSString *sock = [NSTemporaryDirectory() stringByAppendingPathComponent:@"aokwl-darwin.sock"];
    self.host = [[AWLHost alloc] initWithSocketPath:sock width:w height:h];
    NSError *err = nil;
    if (self.host && [self.host startWithError:&err]) {
        AWLView *view = [[AWLView alloc] initWithFrame:vc.view.bounds host:self.host];
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [vc.view addSubview:view];
        NSLog(@"AOKWayland: Wayland host listening on %@ (%ldx%ld) — WAYLAND_DISPLAY=%@",
              sock, (long)w, (long)h, sock);
    } else {
        NSLog(@"AOKWayland: host start failed: %@", err ? err.localizedDescription : self.host.lastError);
    }
    return YES;
}

@end

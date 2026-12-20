#import "DemoViewController.h"
#import "AWLHost.h"
#import "AWLView.h"
#import "SettingsViewController.h"
#import "AWLSelfTest.h"

static NSString *const kDefaultSocketName = @"aokwl-darwin.sock";
static NSString *const kKeySocket = @"awl.socketPath";
static NSString *const kKeyWidth = @"awl.width";
static NSString *const kKeyHeight = @"awl.height";

@interface DemoViewController ()
@property (nonatomic, strong, nullable) AWLHost *host;
@property (nonatomic, strong) AWLView *displayView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *errorLabel;
@property (nonatomic, strong) UIButton *settingsButton;
@property (nonatomic, strong) UIButton *selftestButton;
@property (nonatomic, strong) UIButton *reportCopyButton;
@property (nonatomic, strong) UITextView *reportView;
@property (nonatomic) BOOL selfTestRunning;
@property (nonatomic, strong, nullable) NSTimer *statusTimer;
@property (nonatomic, copy) NSString *socketPath;
@property (nonatomic) NSInteger outW;
@property (nonatomic) NSInteger outH;
@property (nonatomic) BOOL touchMode;
@property (nonatomic) BOOL pinchTouch;
@property (nonatomic, strong) NSMutableArray<NSString *> *clipboardHistory;
@property (nonatomic) unsigned lastClipboardSerial;
@end

/* Called on the self-test thread just after the test frame was committed:
 * hand pointer/keyboard input to the host on the main thread (the thread the
 * host is stepped on). */
static void AWLSelfTestInject(void *ctx) {
    AWLHost *host = (__bridge AWLHost *)ctx;
    dispatch_async(dispatch_get_main_queue(), ^{
        AWLHost *h = host;
        [h pointerMoveToX:24.0 y:18.0];
        [h pointerMoveToX:25.5 y:19.5];
        [h pointerButton:0x110 down:YES];
        [h pointerButton:0x110 down:NO];
        [h pointerAxis:0 delta:1.0];
        [h keyCode:30 down:YES];
        [h keyCode:30 down:NO];
        [h touchDownWithId:1 x:32.0 y:42.0];
        [h touchMoveWithId:1 x:33.5 y:43.5];
        [h touchUpWithId:1];
    });
}

/* Called on the self-test thread once the client made its own selection the
 * host should fetch. After the text arrives, echo it back as the host's
 * clipboard so the client can receive it from the other direction. */
static void AWLSelfTestFetch(void *ctx) {
    AWLHost *host = (__bridge AWLHost *)ctx;
    dispatch_async(dispatch_get_main_queue(), ^{
        AWLHost *h = host;
        [h fetchClipboard];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            NSString *t = h.clipboardText;
            if ([t isEqualToString:@"aokwl-selftest-clip"]) {
                [h setClipboardText:t];
            }
        });
    });
}

@implementation DemoViewController

- (void)loadSettings {
    NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
    NSString *s = [ud stringForKey:kKeySocket];
    if (s.length == 0) {
        s = [NSTemporaryDirectory() stringByAppendingPathComponent:kDefaultSocketName];
    }
    CGFloat scale = UIScreen.mainScreen.scale > 0 ? UIScreen.mainScreen.scale : 1.0;
    NSInteger dw = (NSInteger)(UIScreen.mainScreen.bounds.size.width * scale);
    NSInteger dh = (NSInteger)(UIScreen.mainScreen.bounds.size.height * scale);
    if (dw < 16) dw = 1179;
    if (dh < 16) dh = 2556;
    NSInteger w = [ud integerForKey:kKeyWidth];
    NSInteger h = [ud integerForKey:kKeyHeight];
    if (w < 16 || w > 8192) w = dw;
    if (h < 16 || h > 8192) h = dh;
    self.socketPath = s;
    self.outW = w;
    self.outH = h;
    self.touchMode = [ud boolForKey:@"awl.touchMode"];
    self.pinchTouch = [ud boolForKey:@"awl.pinchTouch"];
    NSArray<NSString *> *saved = [ud arrayForKey:@"awl.clipboardHistory"];
    self.clipboardHistory = [NSMutableArray array];
    for (id o in saved) {
        if ([o isKindOfClass:[NSString class]]) [self.clipboardHistory addObject:o];
    }
    while (self.clipboardHistory.count > 8) [self.clipboardHistory removeLastObject];
    self.lastClipboardSerial = 0;
}

- (UILabel *)makeOverlayLabel {
    UILabel *l = [[UILabel alloc] init];
    l.translatesAutoresizingMaskIntoConstraints = NO;
    l.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightMedium];
    l.numberOfLines = 0;
    l.textColor = [UIColor whiteColor];
    l.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.6];
    l.layer.cornerRadius = 8;
    l.clipsToBounds = YES;
    return l;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    [self loadSettings];

    self.displayView = [[AWLView alloc] initWithFrame:self.view.bounds host:nil];
    self.displayView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.displayView.sendsTouches = self.touchMode;
    self.displayView.pinchSendsTwoPointTouch = self.pinchTouch;
    [self.view addSubview:self.displayView];

    self.statusLabel = [self makeOverlayLabel];
    self.statusLabel.text = @"  starting…";
    [self.view addSubview:self.statusLabel];

    self.errorLabel = [self makeOverlayLabel];
    self.errorLabel.textColor = [UIColor systemRedColor];
    self.errorLabel.hidden = YES;
    [self.view addSubview:self.errorLabel];

    self.settingsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.settingsButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.settingsButton setTitle:@"⚙ Settings" forState:UIControlStateNormal];
    [self.settingsButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.settingsButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.settingsButton.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.85];
    self.settingsButton.layer.cornerRadius = 8;
    self.settingsButton.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.25].CGColor;
    self.settingsButton.layer.borderWidth = 0.5;
    [self.settingsButton addTarget:self action:@selector(openSettings) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.settingsButton];

    self.selftestButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.selftestButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.selftestButton setTitle:@"Self-test" forState:UIControlStateNormal];
    [self.selftestButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [self.selftestButton setTitleColor:[UIColor colorWithWhite:1 alpha:0.4] forState:UIControlStateDisabled];
    self.selftestButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.selftestButton.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.85];
    self.selftestButton.layer.cornerRadius = 8;
    self.selftestButton.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.25].CGColor;
    self.selftestButton.layer.borderWidth = 0.5;
    [self.selftestButton addTarget:self action:@selector(runSelfTest) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.selftestButton];

    self.reportView = [[UITextView alloc] init];
    self.reportView.translatesAutoresizingMaskIntoConstraints = NO;
    self.reportView.editable = NO;
    self.reportView.selectable = YES;
    self.reportView.scrollEnabled = YES;
    self.reportView.font = [UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];
    self.reportView.textColor = [UIColor whiteColor];
    self.reportView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.78];
    self.reportView.layer.cornerRadius = 8;
    self.reportView.clipsToBounds = YES;
    self.reportView.textContainerInset = UIEdgeInsetsMake(36, 8, 8, 8);
    self.reportView.hidden = YES;
    [self.view addSubview:self.reportView];

    self.reportCopyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.reportCopyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.reportCopyButton setTitle:@"Copy report" forState:UIControlStateNormal];
    self.reportCopyButton.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    [self.reportCopyButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.reportCopyButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.18];
    self.reportCopyButton.layer.cornerRadius = 6;
    [self.reportCopyButton addTarget:self action:@selector(copyReportToPasteboard) forControlEvents:UIControlEventTouchUpInside];
    self.reportCopyButton.hidden = YES;
    [self.view addSubview:self.reportCopyButton];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.statusLabel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [self.errorLabel.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:4],
        [self.errorLabel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [self.errorLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [self.settingsButton.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [self.settingsButton.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],
        [self.settingsButton.widthAnchor constraintEqualToConstant:104],
        [self.settingsButton.heightAnchor constraintEqualToConstant:36],
        [self.selftestButton.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [self.selftestButton.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],
        [self.selftestButton.widthAnchor constraintEqualToConstant:104],
        [self.selftestButton.heightAnchor constraintEqualToConstant:36],
        [self.reportView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [self.reportView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [self.reportView.bottomAnchor constraintEqualToAnchor:self.selftestButton.topAnchor constant:-8],
        [self.reportView.heightAnchor constraintEqualToConstant:210],
        [self.reportCopyButton.trailingAnchor constraintEqualToAnchor:self.reportView.trailingAnchor constant:-6],
        [self.reportCopyButton.topAnchor constraintEqualToAnchor:self.reportView.topAnchor constant:6],
        [self.reportCopyButton.widthAnchor constraintEqualToConstant:96],
        [self.reportCopyButton.heightAnchor constraintEqualToConstant:26],
    ]];

    [self restartHost];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.statusTimer) return;
    self.statusTimer = [NSTimer timerWithTimeInterval:0.25
                                               target:self
                                             selector:@selector(refreshStatus)
                                             userInfo:nil
                                              repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.statusTimer forMode:NSRunLoopCommonModes];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.statusTimer invalidate];
    self.statusTimer = nil;
}

/* (Re)create the host with the current socket path and output size and hand
 * it to the view. */
- (void)restartHost {
    self.reportView.hidden = YES;
    self.reportCopyButton.hidden = YES;
    self.lastClipboardSerial = 0;
    if (self.host) {
        [self.displayView detachHost];
        [self.host stop];
        self.host = nil;
    }
    AWLHost *host = [[AWLHost alloc] initWithSocketPath:self.socketPath width:self.outW height:self.outH];
    if (!host) {
        self.statusLabel.text = [NSString stringWithFormat:@"  host: invalid settings (%ldx%ld)", (long)self.outW, (long)self.outH];
        return;
    }
    NSError *err = nil;
    if ([host startWithError:&err]) {
        self.host = host;
        [self.displayView attachHost:host];
        self.errorLabel.hidden = YES;
        NSLog(@"AOKWayland: Wayland host listening on %@ (%ldx%ld)", self.socketPath, (long)self.outW, (long)self.outH);
    } else {
        self.statusLabel.text = [NSString stringWithFormat:@"  host start failed: %@\n  %@",
                                 err ? err.localizedDescription : @"?", self.socketPath];
        NSLog(@"AOKWayland: host start failed: %@", err ? err.localizedDescription : host.lastError);
    }
    [self refreshStatus];
}

- (void)refreshStatus {
    AWLHost *h = self.host;
    if (!h) {
        return;
    }
    self.statusLabel.text = [NSString stringWithFormat:
        @"  clients %ld   frames %u   clip %u   %ldx%ld\n  %@",
        (long)h.clientCount, h.frameSerial, h.clipboardSerial, (long)h.outputWidth, (long)h.outputHeight,
        self.socketPath];
    /* remember new clipboard content (what the host set, and what a client
     * selection returned after a fetch) — the serial changes on every update */
    unsigned cs = h.clipboardSerial;
    if (cs != self.lastClipboardSerial) {
        self.lastClipboardSerial = cs;
        NSString *t = h.clipboardText;
        if (t.length > 0 && !(self.clipboardHistory.count > 0 && [self.clipboardHistory[0] isEqualToString:t])) {
            [self.clipboardHistory insertObject:t atIndex:0];
            while (self.clipboardHistory.count > 8) [self.clipboardHistory removeLastObject];
            [NSUserDefaults.standardUserDefaults setObject:self.clipboardHistory forKey:@"awl.clipboardHistory"];
        }
    }
    NSString *err = h.lastProtocolError;
    if (err.length > 0) {
        self.errorLabel.hidden = NO;
        self.errorLabel.text = [NSString stringWithFormat:@"  DISPLAY-ERROR ×%u: %@",
                                h.protocolErrorCount, err];
    } else {
        self.errorLabel.hidden = YES;
    }
}

- (void)openSettings {
    SettingsViewController *vc = [[SettingsViewController alloc] initWithSocketPath:self.socketPath
                                                                              width:self.outW
                                                                             height:self.outH];
    __weak DemoViewController *weakSelf = self;
    vc.onApply = ^(NSString *socketPath, NSInteger width, NSInteger height) {
        DemoViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.socketPath = socketPath;
        strongSelf.outW = width;
        strongSelf.outH = height;
        NSUserDefaults *ud = NSUserDefaults.standardUserDefaults;
        [ud setObject:socketPath forKey:kKeySocket];
        [ud setInteger:width forKey:kKeyWidth];
        [ud setInteger:height forKey:kKeyHeight];
        [strongSelf restartHost];
    };
    vc.onSetClipboard = ^(NSString *text) {
        [weakSelf.host setClipboardText:text];
    };
    vc.onFetchClipboard = ^{
        [weakSelf.host fetchClipboard];
    };
    vc.clipboardTextProvider = ^NSString * _Nullable {
        return weakSelf.host.clipboardText;
    };
    vc.onTouchModeChanged = ^(BOOL enabled) {
        DemoViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.touchMode = enabled;
        strongSelf.displayView.sendsTouches = enabled;
        [NSUserDefaults.standardUserDefaults setBool:enabled forKey:@"awl.touchMode"];
    };
    vc.onPinchTouchChanged = ^(BOOL enabled) {
        DemoViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.pinchTouch = enabled;
        strongSelf.displayView.pinchSendsTwoPointTouch = enabled;
        [NSUserDefaults.standardUserDefaults setBool:enabled forKey:@"awl.pinchTouch"];
    };
    [vc setClipboardText:self.host.clipboardText ?: @""];
    [vc setTouchMode:self.touchMode];
    [vc setPinchTouchMode:self.pinchTouch];
    [vc setClipboardHistory:self.clipboardHistory];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark - Self-test

- (void)runSelfTest {
    if (self.selfTestRunning) return;
    AWLHost *host = self.host;
    if (!host) {
        self.reportView.hidden = NO;
        self.reportCopyButton.hidden = YES;
        self.reportView.text = @"self-test: no host is running (check the settings)";
        return;
    }
    self.selfTestRunning = YES;
    self.selftestButton.enabled = NO;
    [self.selftestButton setTitle:@"Running…" forState:UIControlStateNormal];
    self.reportView.hidden = NO;
    self.reportCopyButton.hidden = NO;
    self.reportView.text = @"self-test running: loopback Wayland client against this host…";
    NSString *sockPath = self.socketPath;
    __weak DemoViewController *weakSelf = self;
    /* the self-test checks the host clipboard source: set a known text first */
    NSString *oldClip = host.clipboardText;
    [host setClipboardText:@"aokwl-self-test"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char report[4096];
        int fails = awl_selftest_run(sockPath.UTF8String, AWLSelfTestInject, AWLSelfTestFetch,
                                     (__bridge void *)host, report, sizeof(report));
        NSString *text = [NSString stringWithUTF8String:report] ?: @"(no report)";
        dispatch_async(dispatch_get_main_queue(), ^{
            DemoViewController *strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.selfTestRunning = NO;
            strongSelf.selftestButton.enabled = YES;
            [strongSelf.selftestButton setTitle:@"Self-test" forState:UIControlStateNormal];
            strongSelf.reportView.text = [NSString stringWithFormat:@"self-test %@ (%d failed)\n\n%@",
                                          fails == 0 ? @"PASSED" : @"FAILED", fails, text];
            NSLog(@"AOKWayland self-test: %@ (%d failed)\n%@", fails == 0 ? @"PASSED" : @"FAILED", fails, text);
            if (oldClip) [strongSelf.host setClipboardText:oldClip];
        });
    });
}


#pragma mark - Report

- (void)copyReportToPasteboard {
    UIPasteboard.generalPasteboard.string = self.reportView.text ?: @"";
    [self.reportCopyButton setTitle:@"Copied" forState:UIControlStateNormal];
    __weak DemoViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf.reportCopyButton setTitle:@"Copy report" forState:UIControlStateNormal];
    });
}

@end

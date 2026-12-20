#import "DemoViewController.h"
#import "AWLHost.h"
#import "AWLView.h"
#import "SettingsViewController.h"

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
@property (nonatomic, strong, nullable) NSTimer *statusTimer;
@property (nonatomic, copy) NSString *socketPath;
@property (nonatomic) NSInteger outW;
@property (nonatomic) NSInteger outH;
@end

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
        @"  clients %ld   frames %u   %ldx%ld\n  %@",
        (long)h.clientCount, h.frameSerial, (long)h.outputWidth, (long)h.outputHeight, self.socketPath];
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
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

@end

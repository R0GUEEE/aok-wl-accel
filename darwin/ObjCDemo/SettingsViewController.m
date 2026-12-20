#import "SettingsViewController.h"

@interface SettingsViewController ()
@property (nonatomic, copy) NSString *initialSocket;
@property (nonatomic) NSInteger initialWidth;
@property (nonatomic) NSInteger initialHeight;
@property (nonatomic, strong) UITextField *socketField;
@property (nonatomic, strong) UITextField *widthField;
@property (nonatomic, strong) UITextField *heightField;
@property (nonatomic, strong) UITextField *clipboardField;
@property (nonatomic, strong) UILabel *clipboardStatus;
@property (nonatomic, strong) UIScrollView *historyScroll;
@property (nonatomic, strong) UIStackView *historyStack;
@property (nonatomic, strong) UISwitch *touchSwitch;
@property (nonatomic, strong) UISwitch *pinchSwitch;
@end

@implementation SettingsViewController

- (instancetype)initWithSocketPath:(NSString *)socketPath
                             width:(NSInteger)width
                            height:(NSInteger)height {
    self = [super initWithNibName:nil bundle:nil];
    if (!self) return nil;
    _initialSocket = [socketPath copy];
    _initialWidth = width;
    _initialHeight = height;
    return self;
}

- (UILabel *)captionLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    l.textColor = [UIColor secondaryLabelColor];
    return l;
}

- (UILabel *)noteLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.numberOfLines = 0;
    l.font = [UIFont systemFontOfSize:12];
    l.textColor = [UIColor secondaryLabelColor];
    l.text = text;
    return l;
}

- (UITextField *)makeFieldWithText:(NSString *)text numeric:(BOOL)numeric {
    UITextField *f = [[UITextField alloc] init];
    f.text = text;
    f.borderStyle = UITextBorderStyleRoundedRect;
    f.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular];
    f.clearButtonMode = UITextFieldViewModeWhileEditing;
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.spellCheckingType = UITextSpellCheckingTypeNo;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;
    f.returnKeyType = UIReturnKeyDone;
    f.translatesAutoresizingMaskIntoConstraints = NO;
    [f.heightAnchor constraintEqualToConstant:38].active = YES;
    if (numeric) {
        f.keyboardType = UIKeyboardTypeNumberPad;
        f.textAlignment = NSTextAlignmentRight;
    } else {
        f.keyboardType = UIKeyboardTypeURL;
    }
    return f;
}

- (UIButton *)smallButton:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    b.backgroundColor = [UIColor secondarySystemFillColor];
    b.layer.cornerRadius = 8;
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b.heightAnchor constraintEqualToConstant:36].active = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Wayland Host";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
                                                      target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self action:@selector(apply)];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:scroll];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
    ]];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],
    ]];

    /* ---- socket path ---- */
    self.socketField = [self makeFieldWithText:self.initialSocket numeric:NO];
    [stack addArrangedSubview:[self captionLabel:@"SOCKET PATH"]];
    [stack addArrangedSubview:self.socketField];
    [stack setCustomSpacing:16 afterView:self.socketField];

    /* ---- output size ---- */
    self.widthField = [self makeFieldWithText:[NSString stringWithFormat:@"%ld", (long)self.initialWidth] numeric:YES];
    self.heightField = [self makeFieldWithText:[NSString stringWithFormat:@"%ld", (long)self.initialHeight] numeric:YES];
    [stack addArrangedSubview:[self captionLabel:@"OUTPUT SIZE"]];
    UIStackView *sizeRow = [[UIStackView alloc] init];
    sizeRow.axis = UILayoutConstraintAxisHorizontal;
    sizeRow.spacing = 8;
    [sizeRow addArrangedSubview:self.widthField];
    UILabel *x = [[UILabel alloc] init];
    x.text = @"×";
    x.textColor = [UIColor secondaryLabelColor];
    [x setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [sizeRow addArrangedSubview:x];
    [sizeRow addArrangedSubview:self.heightField];
    [self.widthField.widthAnchor constraintEqualToAnchor:self.heightField.widthAnchor].active = YES;
    [stack addArrangedSubview:sizeRow];
    [stack addArrangedSubview:[self noteLabel:
        @"The app binds this unix socket (removed and bound again on Done). In the rootfs point "
        @"Wayland clients at it: export WAYLAND_DISPLAY=/tmp/aokwl-darwin.sock (or the host path of "
        @"the rootfs's /tmp)."]];
    [stack setCustomSpacing:20 afterView:stack.arrangedSubviews.lastObject];

    /* ---- clipboard (wl_data_device) ---- */
    self.clipboardField = [self makeFieldWithText:@"" numeric:NO];
    self.clipboardField.placeholder = @"text to copy to Wayland clients";
    [stack addArrangedSubview:[self captionLabel:@"CLIPBOARD"]];
    [stack addArrangedSubview:self.clipboardField];
    UIStackView *clipRow = [[UIStackView alloc] init];
    clipRow.axis = UILayoutConstraintAxisHorizontal;
    clipRow.spacing = 8;
    clipRow.distribution = UIStackViewDistributionFillEqually;
    [clipRow addArrangedSubview:[self smallButton:@"Copy to clients" action:@selector(copyToClients)]];
    [clipRow addArrangedSubview:[self smallButton:@"Paste from client" action:@selector(pasteFromClient)]];
    [stack addArrangedSubview:clipRow];
    self.historyScroll = [[UIScrollView alloc] init];
    self.historyScroll.showsHorizontalScrollIndicator = NO;
    self.historyScroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.historyScroll.heightAnchor constraintEqualToConstant:34].active = YES;
    self.historyStack = [[UIStackView alloc] init];
    self.historyStack.axis = UILayoutConstraintAxisHorizontal;
    self.historyStack.spacing = 6;
    self.historyStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.historyScroll addSubview:self.historyStack];
    [NSLayoutConstraint activateConstraints:@[
        [self.historyStack.topAnchor constraintEqualToAnchor:self.historyScroll.contentLayoutGuide.topAnchor],
        [self.historyStack.bottomAnchor constraintEqualToAnchor:self.historyScroll.contentLayoutGuide.bottomAnchor],
        [self.historyStack.leadingAnchor constraintEqualToAnchor:self.historyScroll.contentLayoutGuide.leadingAnchor],
        [self.historyStack.trailingAnchor constraintEqualToAnchor:self.historyScroll.contentLayoutGuide.trailingAnchor],
        [self.historyStack.heightAnchor constraintEqualToAnchor:self.historyScroll.frameLayoutGuide.heightAnchor],
    ]];
    [stack addArrangedSubview:self.historyScroll];
    self.clipboardStatus = [self noteLabel:@"Copy to clients sets the Wayland selection; Paste from client asks the "
                                            @"client that owns the selection for its text. Recent texts appear above "
                                            @"as chips: tap one to put it in the field."];
    [stack addArrangedSubview:self.clipboardStatus];
    [stack setCustomSpacing:20 afterView:self.clipboardStatus];

    /* ---- touch input ---- */
    [stack addArrangedSubview:[self captionLabel:@"TOUCH INPUT"]];
    UIStackView *touchRow = [[UIStackView alloc] init];
    touchRow.axis = UILayoutConstraintAxisHorizontal;
    touchRow.alignment = UIStackViewAlignmentCenter;
    touchRow.spacing = 8;
    UILabel *touchLabel = [[UILabel alloc] init];
    touchLabel.text = @"Send touches as wl_touch";
    touchLabel.font = [UIFont systemFontOfSize:14];
    touchLabel.numberOfLines = 0;
    [touchRow addArrangedSubview:touchLabel];
    self.touchSwitch = [[UISwitch alloc] init];
    [self.touchSwitch addTarget:self action:@selector(touchSwitchChanged) forControlEvents:UIControlEventValueChanged];
    [touchRow addArrangedSubview:self.touchSwitch];
    [stack addArrangedSubview:touchRow];
    UIStackView *pinchRow = [[UIStackView alloc] init];
    pinchRow.axis = UILayoutConstraintAxisHorizontal;
    pinchRow.alignment = UIStackViewAlignmentCenter;
    pinchRow.spacing = 8;
    UILabel *pinchLabel = [[UILabel alloc] init];
    pinchLabel.text = @"Pinch = two-point touch (ids 2, 3)";
    pinchLabel.font = [UIFont systemFontOfSize:14];
    pinchLabel.numberOfLines = 0;
    [pinchRow addArrangedSubview:pinchLabel];
    self.pinchSwitch = [[UISwitch alloc] init];
    [self.pinchSwitch addTarget:self action:@selector(pinchSwitchChanged)
               forControlEvents:UIControlEventValueChanged];
    [pinchRow addArrangedSubview:self.pinchSwitch];
    [stack addArrangedSubview:pinchRow];
    [stack addArrangedSubview:[self noteLabel:
        @"Off: one finger is the pointer, a two-finger pan scrolls, a two-finger tap is the right button. "
        @"On: every finger is a wl_touch point (wl_touch down/move/up with frame events) and the pointer "
        @"gestures are off."]];
}

- (void)setClipboardText:(nullable NSString *)text {
    if (self.clipboardField) self.clipboardField.text = text ?: @"";
}

- (void)setTouchMode:(BOOL)enabled {
    if (self.touchSwitch) self.touchSwitch.on = enabled;
}

- (void)touchSwitchChanged {
    void (^cb)(BOOL) = self.onTouchModeChanged;
    if (cb) cb(self.touchSwitch.isOn);
}

- (void)pinchSwitchChanged {
    void (^cb)(BOOL) = self.onPinchTouchChanged;
    if (cb) cb(self.pinchSwitch.isOn);
}

- (void)setPinchTouchMode:(BOOL)enabled {
    if (self.pinchSwitch) self.pinchSwitch.on = enabled;
}

- (void)setClipboardHistory:(NSArray<NSString *> *)items {
    if (!self.historyStack) return;
    for (UIView *v in [self.historyStack.arrangedSubviews copy]) {
        [self.historyStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    __weak SettingsViewController *weakSelf = self;
    NSUInteger shown = 0;
    for (NSString *item in items) {
        if (shown >= 5) break;
        if (item.length == 0) continue;
        NSString *label = item.length > 18
            ? [[item substringToIndex:18] stringByAppendingString:@"…"] : item;
        UIButton *chip = [UIButton buttonWithType:UIButtonTypeSystem];
        [chip setTitle:[NSString stringWithFormat:@"  %@  ", label] forState:UIControlStateNormal];
        chip.titleLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
        [chip setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
        chip.backgroundColor = [UIColor tertiarySystemFillColor];
        chip.layer.cornerRadius = 7;
        [chip.heightAnchor constraintEqualToConstant:30].active = YES;
        [chip addAction:[UIAction actionWithHandler:^(__kindof UIAction *a) {
            (void)a;
            weakSelf.clipboardField.text = item;
            weakSelf.clipboardStatus.text = @"history item put in the field — Copy to clients makes it the selection";
        }] forControlEvents:UIControlEventTouchUpInside];
        [self.historyStack addArrangedSubview:chip];
        shown++;
    }
    self.historyScroll.hidden = (shown == 0);
}

- (void)copyToClients {
    NSString *text = self.clipboardField.text ?: @"";
    void (^cb)(NSString *) = self.onSetClipboard;
    if (cb) cb(text);
    self.clipboardStatus.text = [NSString stringWithFormat:@"set as the Wayland selection (%lu characters); "
                                                           @"every connected client got a data_offer for it",
                                 (unsigned long)text.length];
}

- (void)pasteFromClient {
    void (^fetch)(void) = self.onFetchClipboard;
    if (fetch) fetch();
    self.clipboardStatus.text = @"asking the selection owner for its text…";
    __weak SettingsViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SettingsViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSString * (^provider)(void) = strongSelf.clipboardTextProvider;
        NSString *t = provider ? provider() : nil;
        if (t.length > 0) {
            strongSelf.clipboardField.text = t;
            strongSelf.clipboardStatus.text = [NSString stringWithFormat:@"pasted %lu characters from the client selection",
                                               (unsigned long)t.length];
        } else {
            strongSelf.clipboardStatus.text = @"no text: no client owns the selection, or it offers no text type";
        }
    });
}

- (void)apply {
    NSString *sock = [self.socketField.text
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSInteger w = [self.widthField.text integerValue];
    NSInteger h = [self.heightField.text integerValue];
    if (sock.length == 0) {
        [self showError:@"Socket path is empty."];
        return;
    }
    if (w < 16 || h < 16 || w > 8192 || h > 8192) {
        [self showError:@"Width and height must be between 16 and 8192 pixels."];
        return;
    }
    void (^cb)(NSString *, NSInteger, NSInteger) = self.onApply;
    [self dismissViewControllerAnimated:YES completion:^{
        if (cb) cb(sock, w, h);
    }];
}

- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)showError:(NSString *)message {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Invalid setting"
                                                              message:message
                                                       preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

@end

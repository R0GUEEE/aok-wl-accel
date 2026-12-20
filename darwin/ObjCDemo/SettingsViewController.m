#import "SettingsViewController.h"

@interface SettingsViewController ()
@property (nonatomic, copy) NSString *initialSocket;
@property (nonatomic) NSInteger initialWidth;
@property (nonatomic) NSInteger initialHeight;
@property (nonatomic, strong) UITextField *socketField;
@property (nonatomic, strong) UITextField *widthField;
@property (nonatomic, strong) UITextField *heightField;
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

    self.socketField = [self makeFieldWithText:self.initialSocket numeric:NO];
    self.widthField = [self makeFieldWithText:[NSString stringWithFormat:@"%ld", (long)self.initialWidth] numeric:YES];
    self.heightField = [self makeFieldWithText:[NSString stringWithFormat:@"%ld", (long)self.initialHeight] numeric:YES];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [stack addArrangedSubview:[self captionLabel:@"SOCKET PATH"]];
    [stack addArrangedSubview:self.socketField];
    [stack setCustomSpacing:16 afterView:self.socketField];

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

    UILabel *hint = [[UILabel alloc] init];
    hint.numberOfLines = 0;
    hint.font = [UIFont systemFontOfSize:12];
    hint.textColor = [UIColor secondaryLabelColor];
    hint.text = @"The app binds this unix socket (removed and bound again on Done). In the rootfs point "
                @"Wayland clients at it, e.g.\n\nexport WAYLAND_DISPLAY=/tmp/aokwl-darwin.sock\n\n"
                @"A socket path inside the rootfs's filesystem can also be typed as the host path of that "
                @"rootfs, e.g. /var/.../Documents/rootfs/tmp/aokwl-darwin.sock.";
    [stack setCustomSpacing:16 afterView:sizeRow];
    [stack addArrangedSubview:hint];

    [self.view addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
    ]];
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

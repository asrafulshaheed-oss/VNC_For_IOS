#import "VGSetupViewController.h"
#import "VGBackground.h"
#import "VGAgent.h"
#import "VGConfig.h"
#import "VGKeepAlive.h"
#import "VGSelfTest.h"
#import "VGLog.h"

#import <AVFoundation/AVFoundation.h>
#import <Photos/Photos.h>
#import <Contacts/Contacts.h>
#import <CoreLocation/CoreLocation.h>
#import <UserNotifications/UserNotifications.h>

@interface VGSetupViewController () <UITextFieldDelegate>
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIStackView *stack;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIStackView *serversStack;
@property (nonatomic, strong) UITextField *passwordField;
@property (nonatomic, strong) UITextField *confirmField;
@property (nonatomic, strong) UITextField *hostField;
@property (nonatomic, strong) UITextField *portField;
@property (nonatomic, strong) UITextField *pinField;
@property (nonatomic, strong) UISwitch *insecureSwitch;
@property (nonatomic, strong) UIButton *agentButton;
@property (nonatomic, strong) UIButton *selfTestButton;
@property (nonatomic, strong) NSTimer *refreshTimer;
@property (nonatomic, copy) NSString *serversSignature;
@end

@implementation VGSetupViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"VNC Guard";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    self.scroll = [[UIScrollView alloc] init];
    self.scroll.translatesAutoresizingMaskIntoConstraints = NO;
    self.scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:self.scroll];

    self.stack = [[UIStackView alloc] init];
    self.stack.axis = UILayoutConstraintAxisVertical;
    self.stack.spacing = 12;
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scroll addSubview:self.stack];

    [NSLayoutConstraint activateConstraints:@[
        [self.scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.stack.topAnchor constraintEqualToAnchor:self.scroll.contentLayoutGuide.topAnchor constant:16],
        [self.stack.leadingAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintEqualToAnchor:self.scroll.frameLayoutGuide.trailingAnchor constant:-16],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scroll.contentLayoutGuide.bottomAnchor constant:-24],
    ]];

    [self buildUI];
    [self refreshStatus];

    __weak typeof(self) weakSelf = self;
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) {
        [weakSelf refreshStatus];
    }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (self.refreshTimer == nil) {
        __weak typeof(self) weakSelf = self;
        self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) {
            [weakSelf refreshStatus];
        }];
    }
    [self refreshStatus];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
}

#pragma mark - UI

- (UILabel *)sectionLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    l.textColor = UIColor.labelColor;
    return l;
}

- (UILabel *)hintLabel:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.numberOfLines = 0;
    l.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    l.textColor = UIColor.secondaryLabelColor;
    return l;
}

- (UITextField *)field:(NSString *)placeholder secure:(BOOL)secure {
    UITextField *f = [[UITextField alloc] init];
    f.placeholder = placeholder;
    f.borderStyle = UITextBorderStyleRoundedRect;
    f.secureTextEntry = secure;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.delegate = self;
    f.translatesAutoresizingMaskIntoConstraints = NO;
    [f.heightAnchor constraintEqualToConstant:38].active = YES;
    return f;
}

- (UIButton *)button:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b.heightAnchor constraintEqualToConstant:38].active = YES;
    return b;
}

- (void)buildUI {
    [self.stack addArrangedSubview:[self sectionLabel:@"Status"]];
    self.statusLabel = [self hintLabel:@"starting..."];
    self.statusLabel.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    [self.stack addArrangedSubview:self.statusLabel];

    self.agentButton = [self button:@"Start agent" action:@selector(toggleAgent)];
    [self.stack addArrangedSubview:self.agentButton];

    [self.stack addArrangedSubview:[self sectionLabel:@"Password"]];
    [self.stack addArrangedSubview:[self hintLabel:
        @"The controller uses the same password. Changing it reconnects every link."]];
    self.passwordField = [self field:@"Password (min 4 characters)" secure:YES];
    self.confirmField = [self field:@"Confirm password" secure:YES];
    [self.stack addArrangedSubview:self.passwordField];
    [self.stack addArrangedSubview:self.confirmField];
    [self.stack addArrangedSubview:[self button:@"Set password" action:@selector(setPassword)]];

    [self.stack addArrangedSubview:[self sectionLabel:@"Servers"]];
    [self.stack addArrangedSubview:[self hintLabel:
        @"https = wss://host:8443/agent (falls back to 443, http:8080, tcp:9443). "
        @"Add up to 5; every enabled server is connected at once."]];
    self.serversStack = [[UIStackView alloc] init];
    self.serversStack.axis = UILayoutConstraintAxisVertical;
    self.serversStack.spacing = 8;
    [self.stack addArrangedSubview:self.serversStack];

    self.hostField = [self field:@"host or IP" secure:NO];
    self.hostField.keyboardType = UIKeyboardTypeURL;
    self.portField = [self field:@"port (optional)" secure:NO];
    self.portField.keyboardType = UIKeyboardTypeNumberPad;
    self.pinField = [self field:@"cert SHA-256 pin (optional)" secure:NO];
    [self.stack addArrangedSubview:self.hostField];
    [self.stack addArrangedSubview:self.portField];
    [self.stack addArrangedSubview:self.pinField];

    UIStackView *insecureRow = [[UIStackView alloc] init];
    insecureRow.axis = UILayoutConstraintAxisHorizontal;
    insecureRow.spacing = 8;
    [insecureRow addArrangedSubview:[self hintLabel:@"Accept any TLS certificate"]];
    self.insecureSwitch = [[UISwitch alloc] init];
    [insecureRow addArrangedSubview:self.insecureSwitch];
    [self.stack addArrangedSubview:insecureRow];

    [self.stack addArrangedSubview:[self button:@"Add server" action:@selector(addServer)]];

    [self.stack addArrangedSubview:[self sectionLabel:@"Permissions"]];
    [self.stack addArrangedSubview:[self hintLabel:
        @"Camera, microphone, photos, contacts and location are requested the first time "
        @"a command needs them. Screen capture is approved through the system picker."]];
    UIStackView *permRow = [[UIStackView alloc] init];
    permRow.axis = UILayoutConstraintAxisHorizontal;
    permRow.distribution = UIStackViewDistributionFillEqually;
    [permRow addArrangedSubview:[self button:@"Camera" action:@selector(askCamera)]];
    [permRow addArrangedSubview:[self button:@"Mic" action:@selector(askMic)]];
    [permRow addArrangedSubview:[self button:@"Photos" action:@selector(askPhotos)]];
    [self.stack addArrangedSubview:permRow];
    UIStackView *permRow2 = [[UIStackView alloc] init];
    permRow2.axis = UILayoutConstraintAxisHorizontal;
    permRow2.distribution = UIStackViewDistributionFillEqually;
    [permRow2 addArrangedSubview:[self button:@"Contacts" action:@selector(askContacts)]];
    [permRow2 addArrangedSubview:[self button:@"Location" action:@selector(askLocation)]];
    [permRow2 addArrangedSubview:[self button:@"Notifications" action:@selector(askNotifications)]];
    [self.stack addArrangedSubview:permRow2];

    [self.stack addArrangedSubview:[self sectionLabel:@"Diagnostics"]];
    [self.stack addArrangedSubview:[self hintLabel:
        @"Runs known-answer tests for the wire crypto (AES-GCM, HKDF, PBKDF2) and the "
        @"file/zip/JSON/image code on this device. Nothing is uploaded and no permission "
        @"is requested. A controller can run the same checks with the selftest command."]];
    self.selfTestButton = [self button:@"Run self-test" action:@selector(runSelfTest)];
    [self.stack addArrangedSubview:self.selfTestButton];

    [self.stack addArrangedSubview:[self sectionLabel:@"How it behaves"]];
    [self.stack addArrangedSubview:[self hintLabel:
        @"The agent reconnects every second, survives being backgrounded (audio mode), "
        @"and keeps all state on the device. iOS cannot auto-start an app at boot, hide "
        @"the icon, inject touches, read SMS/call logs or uninstall-protect itself."]];
}

#pragma mark - actions

- (void)toggleAgent {
    VGAgent *agent = [VGAgent shared];
    BOOL running = [agent links].count > 0;
    if (running) {
        [agent stop];
        [[VGKeepAlive shared] stop];
    } else {
        if (![[VGConfig shared] hasPassword]) {
            [self alert:@"Set a password first"];
            return;
        }
        // reload() also covers the case where the agent is "running" but has
        // no links because every server was disabled.
        [agent reload];
        [[VGKeepAlive shared] start];
    }
    [self refreshStatus];
}

- (void)setPassword {
    NSString *pw = self.passwordField.text ?: @"";
    if (pw.length < 4) { [self alert:@"Password must be at least 4 characters"]; return; }
    if (![pw isEqualToString:self.confirmField.text ?: @""]) { [self alert:@"Passwords do not match"]; return; }
    NSError *err = nil;
    if (![[VGConfig shared] setPassword:pw error:&err]) {
        [self alert:err.localizedDescription ?: @"Cannot save password"];
        return;
    }
    self.passwordField.text = @"";
    self.confirmField.text = @"";
    // Reconnect with the new key right away, so a mismatch with the
    // controller shows up now instead of at the next random reconnect.
    if ([VGAgent shared].links.count > 0) [[VGAgent shared] reload];
    // Setup is done: arm background relaunch/push now (the Always prompt is
    // deliberately deferred until this point).
    [[VGBackground shared] refresh];
    [self alert:@"Password saved. Use the same password on the controller."];
    [self refreshStatus];
}

- (void)addServer {
    NSString *host = [self.hostField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (host.length == 0) { [self alert:@"Enter a host"]; return; }
    NSString *portText = [self.portField.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
    NSString *type = @"https";
    if ([portText isEqualToString:@"80"] || [portText isEqualToString:@"8080"]) type = @"http";
    else if ([portText isEqualToString:@"9443"]) type = @"tcp";
    VGServer *server = [VGServer parseType:type host:host port:portText
                                      pin:self.pinField.text ?: @""
                                 insecure:self.insecureSwitch.isOn];
    if (server == nil) { [self alert:@"Invalid host or port"]; return; }
    NSString *error = [[VGConfig shared] addServer:server];
    if (error.length) { [self alert:error]; return; }
    self.hostField.text = @"";
    self.portField.text = @"";
    self.pinField.text = @"";
    self.insecureSwitch.on = NO;
    [[VGAgent shared] reload];
    [self refreshStatus];
}

- (void)askCamera {
    [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo completionHandler:^(BOOL granted) {}];
}
- (void)askMic {
    if (@available(iOS 17.0, *)) {
        [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL granted) {}];
    }
}
- (void)askPhotos {
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelReadWrite handler:^(PHAuthorizationStatus s) {}];
}
- (void)askContacts {
    [[CNContactStore new] requestAccessForEntityType:CNEntityTypeContacts completionHandler:^(BOOL granted, NSError *e) {}];
}
- (void)askLocation {
    CLLocationManager *m = [CLLocationManager new];
    [m requestWhenInUseAuthorization];
}
- (void)askNotifications {
    [UNUserNotificationCenter.currentNotificationCenter
        requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                      completionHandler:^(BOOL granted, NSError *e) {}];
}

#pragma mark - status

- (void)refreshStatus {
    NSMutableString *text = [NSMutableString string];
    [text appendFormat:@"password: %@\n", [[VGConfig shared] hasPassword] ? @"set" : @"not set"];
    NSArray<VGLink *> *links = [VGAgent shared].links;
    if (links.count == 0) {
        [text appendString:@"agent: stopped"];
    } else {
        [text appendFormat:@"agent: running (%lu link%@)\n", (unsigned long)links.count,
                            links.count == 1 ? @"" : @"s"];
        for (VGLink *link in links) {
            [text appendFormat:@"• %@ — %@", link.server.display, [link stateName]];
            if (link.lastError.length) [text appendFormat:@" (%@)", link.lastError];
            [text appendString:@"\n"];
        }
    }
    self.statusLabel.text = text;
    [self.agentButton setTitle:(links.count ? @"Stop agent" : @"Start agent") forState:UIControlStateNormal];

    // Rebuild the rows only when the server list really changed: replacing
    // them every two seconds would swallow taps and flicker the switches.
    NSMutableString *sig = [NSMutableString string];
    for (VGServer *s in [[VGConfig shared] servers]) {
        [sig appendFormat:@"%@|%@|%@|%ld|%d;", s.sid, s.name, s.host, (long)s.port, s.enabled];
    }
    if (![sig isEqualToString:self.serversSignature ?: @""]) {
        self.serversSignature = sig;
        [self rebuildServerRows];
    }
}

- (void)rebuildServerRows {
    for (UIView *v in self.serversStack.arrangedSubviews) {
        [self.serversStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    NSArray<VGServer *> *servers = [[VGConfig shared] servers];
    if (servers.count == 0) {
        [self.serversStack addArrangedSubview:[self hintLabel:@"No servers yet."]];
        return;
    }
    for (VGServer *s in servers) {
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 8;
        UILabel *label = [self hintLabel:[NSString stringWithFormat:@"%@ — %@",
                                          s.name.length ? s.name : s.host, s.endpoint ?: @""]];
        label.textColor = UIColor.labelColor;
        [row addArrangedSubview:label];
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = s.enabled;
        toggle.tag = [servers indexOfObject:s];
        [toggle addTarget:self action:@selector(toggleServer:) forControlEvents:UIControlEventValueChanged];
        [row addArrangedSubview:toggle];
        UIButton *remove = [UIButton buttonWithType:UIButtonTypeSystem];
        [remove setTitle:@"✕" forState:UIControlStateNormal];
        remove.tag = [servers indexOfObject:s];
        [remove addTarget:self action:@selector(removeServer:) forControlEvents:UIControlEventTouchUpInside];
        [row addArrangedSubview:remove];
        [self.serversStack addArrangedSubview:row];
    }
}

- (void)toggleServer:(UISwitch *)sender {
    NSArray<VGServer *> *servers = [[VGConfig shared] servers];
    if (sender.tag < 0 || sender.tag >= (NSInteger)servers.count) return;
    VGServer *s = servers[(NSUInteger)sender.tag];
    s.enabled = sender.isOn;
    [[VGConfig shared] updateServer:s];
    [[VGAgent shared] reload];
    [self refreshStatus];
}

- (void)removeServer:(UIButton *)sender {
    NSArray<VGServer *> *servers = [[VGConfig shared] servers];
    if (sender.tag < 0 || sender.tag >= (NSInteger)servers.count) return;
    VGServer *s = servers[(NSUInteger)sender.tag];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Remove server?"
                                                              message:s.display
                                                       preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [a addAction:[UIAlertAction actionWithTitle:@"Remove" style:UIAlertActionStyleDestructive
                                        handler:^(UIAlertAction *act) {
        [[VGConfig shared] removeServer:s.sid];
        [[VGAgent shared] reload];
        [weakSelf refreshStatus];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - diagnostics

- (void)runSelfTest {
    self.selfTestButton.enabled = NO;
    [self.selfTestButton setTitle:@"Running..." forState:UIControlStateNormal];
    VGLOG(@"selftest requested on the device");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *result = [VGSelfTest run];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.selfTestButton.enabled = YES;
            [self.selfTestButton setTitle:@"Run self-test" forState:UIControlStateNormal];
            [self showReport:[self reportTextFor:result]];
        });
    });
}

- (NSString *)reportTextFor:(NSDictionary *)result {
    NSMutableString *text = [NSMutableString string];
    NSDictionary *device = [result[@"device"] isKindOfClass:[NSDictionary class]] ? result[@"device"] : @{};
    [text appendFormat:@"%@ · iOS %@\n%ld passed, %ld failed in %@ ms\n\n",
        device[@"model"] ?: @"device", device[@"ios"] ?: @"?",
        (long)[result[@"passed"] integerValue], (long)[result[@"failed"] integerValue],
        result[@"ms"] ?: @"?"];
    for (NSDictionary *t in result[@"tests"]) {
        if (![t isKindOfClass:[NSDictionary class]]) continue;
        [text appendFormat:@"%@ %@ (%@ ms)%@\n",
            [t[@"ok"] boolValue] ? @"PASS" : @"FAIL",
            t[@"name"] ?: @"?",
            t[@"ms"] ?: @"?",
            t[@"detail"] ? [NSString stringWithFormat:@"\n    %@", t[@"detail"]] : @""];
    }
    [text appendFormat:@"\nPassword stored: %@\nServers: %lu",
        [result[@"password_set"] boolValue] ? @"yes" : @"no",
        (unsigned long)[[VGConfig shared] servers].count];
    return text;
}

- (void)showReport:(NSString *)text {
    UIViewController *vc = [UIViewController new];
    vc.title = @"Diagnostics";
    UITextView *tv = [[UITextView alloc] initWithFrame:vc.view.bounds];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.editable = NO;
    tv.alwaysBounceVertical = YES;
    tv.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    tv.text = text;
    tv.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    [vc.view addSubview:tv];
    vc.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                     target:self action:@selector(dismissReport)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)dismissReport {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)alert:(NSString *)message {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"VNC Guard"
                                                              message:message
                                                       preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

@end

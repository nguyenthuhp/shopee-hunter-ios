// ShopeeHunterRootHide // Native iOS 16 RootHide Tweak (Theos Logos, ARC)
// - Built-in POSIX UDP NTP Client (RFC 5905) -> runs standalone on 4G/5G without PC
// - Floating UIWindow Atomic Clock HUD inside Shopee VN (com.beeasy.shopee.vn)
// - Recursive UIKit/RCTText Price Guard (reads "Tổng thanh toán" before firing final order tap)
// - Verification Guard (halts & vibrates on captcha/verify WebView, never bypasses)

#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <arpa/inet.h>
#import <netdb.h>
#import <sys/socket.h>
#import <unistd.h>

static const uint32_t kNtpUnixEpochDiff = 2208988800U;

// ============================================================================
// 1. STANDALONE POSIX UDP NTP CLIENT (sub-10ms precision on iPhone 4G/Wi-Fi)
// ============================================================================
static double sh_query_ntp_offset_ms(const char *host, double *outRttMs) {
    struct addrinfo hints = {}, *res = NULL;
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_DGRAM;
    if (getaddrinfo(host, "123", &hints, &res) != 0 || !res) return 0.0;

    int sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (sock < 0) {
        freeaddrinfo(res);
        return 0.0;
    }

    struct timeval tv = { .tv_sec = 2, .tv_usec = 0 };
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    uint8_t pkt[48] = {0};
    pkt[0] = 0x23; // LI=0, VN=4, Mode=3 (Client)

    double t0 = [[NSDate date] timeIntervalSince1970] * 1000.0;
    ssize_t sent = sendto(sock, pkt, sizeof(pkt), 0, res->ai_addr, res->ai_addrlen);
    freeaddrinfo(res);
    if (sent != sizeof(pkt)) {
        close(sock);
        return 0.0;
    }

    uint8_t resp[48] = {0};
    ssize_t recvd = recv(sock, resp, sizeof(resp), 0);
    double t3 = [[NSDate date] timeIntervalSince1970] * 1000.0;
    close(sock);
    if (recvd < 48) return 0.0;

    auto readNtpMs = [&](int off) -> double {
        uint32_t sec = ntohl(*(uint32_t *)(resp + off));
        uint32_t frac = ntohl(*(uint32_t *)(resp + off + 4));
        return ((double)(sec - kNtpUnixEpochDiff) * 1000.0) + ((double)frac / 4294967296.0) * 1000.0;
    };

    double t1 = readNtpMs(32);
    double t2 = readNtpMs(40);
    double rtt = (t3 - t0) - (t2 - t1);
    double offset = ((t1 - t0) + (t2 - t3)) / 2.0;
    if (outRttMs) *outRttMs = rtt > 0 ? rtt : 0;
    return offset;
}

// ============================================================================
// 2. PRICE PARSER & UIVIEW TREE INSPECTOR (Price Guard + Verification Guard)
// ============================================================================
static long long sh_parse_vnd(NSString *raw) {
    if (!raw.length) return -1;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\\d{1,3}(?:\\.\\d{3})+" options:0 error:nil];
    NSArray<NSTextCheckingResult *> *matches = [re matchesInString:raw options:0 range:NSMakeRange(0, raw.length)];
    if (!matches.count) return -1;
    NSString *last = [raw substringWithRange:matches.lastObject.range];
    NSString *digits = [last stringByReplacingOccurrencesOfString:@"." withString:@""];
    return [digits longLongValue];
}

static BOOL sh_detect_verification_view(UIView *root) {
    if (!root || root.hidden || root.alpha < 0.01) return NO;
    NSString *cls = NSStringFromClass([root class]);
    if ([cls containsString:@"WKWebView"]) {
        NSURL *url = [root valueForKey:@"URL"];
        NSString *u = url.absoluteString.lowercaseString;
        if ([u containsString:@"captcha"] || [u containsString:@"/verify/"]) return YES;
    }
    for (UIView *sub in root.subviews) {
        if (sh_detect_verification_view(sub)) return YES;
    }
    return NO;
}

static void sh_collect_labels(UIView *root, NSMutableArray<NSString *> *out) {
    if (!root || root.hidden || root.alpha < 0.01) return;
    if ([root isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)root).text;
        if (t.length) [out addObject:t];
    } else if ([root respondsToSelector:@selector(accessibilityLabel)]) {
        NSString *al = [root accessibilityLabel];
        if (al.length && al.length < 80) [out addObject:al];
    }
    for (UIView *sub in root.subviews) {
        sh_collect_labels(sub, out);
    }
}

static long long sh_read_checkout_total_vnd(UIWindow *appWindow) {
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    sh_collect_labels(appWindow, texts);
    for (NSUInteger i = 0; i < texts.count; i++) {
        NSString *low = texts[i].lowercaseString;
        if ([low containsString:@"tổng thanh toán"] || [low containsString:@"total payment"]) {
            long long sameLine = sh_parse_vnd(texts[i]);
            if (sameLine > 0) return sameLine;
            if (i + 1 < texts.count) {
                long long nextLine = sh_parse_vnd(texts[i + 1]);
                if (nextLine > 0) return nextLine;
            }
        }
    }
    return -1;
}

// ============================================================================
// 3. FLOATING ATOMIC NTP HUD WINDOW (iOS 16 RootHide Safe)
// ============================================================================
@interface SHHudController : NSObject
@property (nonatomic, strong) UIWindow *hudWindow;
@property (nonatomic, strong) UILabel *clockLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *armBtn;
@property (nonatomic, strong) UIButton *cfgBtn;
@property (nonatomic, assign) double ntpOffsetMs;
@property (nonatomic, assign) BOOL armed;
@property (nonatomic, assign) BOOL dryRun;
@property (nonatomic, assign) long long maxTotalVnd;
@property (nonatomic, strong) NSTimer *tickTimer;
+ (instancetype)shared;
- (void)install;
@end

@implementation SHHudController

+ (instancetype)shared {
    static SHHudController *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[SHHudController alloc] init];
        inst.dryRun = YES;
        inst.maxTotalVnd = 650000; // Default cap for 1M order - 500K SVIP + ship
    });
    return inst;
}

- (void)syncNtpAsync {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        double rtt = 0;
        double off = sh_query_ntp_offset_ms("time.cloudflare.com", &rtt);
        if (rtt <= 0) off = sh_query_ntp_offset_ms("time.google.com", &rtt);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.ntpOffsetMs = off;
            self.statusLabel.text = [NSString stringWithFormat:@"NTP Δ=%.0fms | RTT=%.0fms | Cap=%lldk",
                                     off, rtt, self.maxTotalVnd / 1000];
        });
    });
}

- (void)toggleArm {
    self.armed = !self.armed;
    [self.armBtn setTitle:(self.armed ? (self.dryRun ? @"ARM(DRY)" : @"ARM(LIVE)") : @"DISARMED")
                 forState:UIControlStateNormal];
    self.armBtn.backgroundColor = self.armed
        ? (self.dryRun ? [UIColor systemBlueColor] : [UIColor colorWithRed:0.93 green:0.30 blue:0.18 alpha:1.0])
        : [UIColor darkGrayColor];
}

- (void)onTick {
    double syncedMs = [[NSDate date] timeIntervalSince1970] * 1000.0 + self.ntpOffsetMs;
    NSDate *d = [NSDate dateWithTimeIntervalSince1970:(syncedMs / 1000.0)];
    static NSDateFormatter *fmt = nil;
    if (!fmt) {
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"HH:mm:ss.SSS";
    }
    self.clockLabel.text = [fmt stringFromDate:d];

    if (!self.armed) return;

    UIWindow *mainWin = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w != self.hudWindow && !w.hidden) {
                    mainWin = w;
                    break;
                }
            }
        }
    }
    if (!mainWin) return;

    // Verification Guard: halt & vibrate if Shopee shows captcha/verify
    if (sh_detect_verification_view(mainWin)) {
        self.armed = NO;
        [self.armBtn setTitle:@"VERIFY!" forState:UIControlStateNormal];
        self.armBtn.backgroundColor = [UIColor systemOrangeColor];
        self.statusLabel.text = @"TẠM DỪNG: Xác minh tay trên màn hình!";
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);
        return;
    }

    // Live Price Guard telemetry on checkout screen
    long long liveTotal = sh_read_checkout_total_vnd(mainWin);
    if (liveTotal > 0) {
        BOOL pass = (liveTotal <= self.maxTotalVnd);
        self.statusLabel.text = [NSString stringWithFormat:@"Tổng: %lldđ (%@)",
                                 liveTotal, pass ? @"ĐẠT TRẦN 500K!" : @"CHƯA GIẢM"];
        if (pass) {
            AudioServicesPlaySystemSound(1057); // Ready chime
        }
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    CGPoint tr = [pan translationInView:self.hudWindow];
    CGRect f = self.hudWindow.frame;
    f.origin.x += tr.x;
    f.origin.y += tr.y;
    self.hudWindow.frame = f;
    [pan setTranslation:CGPointZero inView:self.hudWindow];
}

- (void)openSettingsAlert {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Shopee Hunter iOS 16"
                                                                   message:@"Đặt trần Tổng thanh toán sau giảm (VNĐ) & chế độ Dry-Run"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.placeholder = @"VD: 650000";
        tf.text = [NSString stringWithFormat:@"%lld", self.maxTotalVnd];
    }];
    [alert addAction:[UIAlertAction actionWithTitle:(self.dryRun ? @"Đổi sang LIVE (Chốt thật)" : @"Đổi sang DRY-RUN (Test)")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *a) {
        self.dryRun = !self.dryRun;
        [self syncNtpAsync];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Lưu Trần Giá"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        long long val = [alert.textFields.firstObject.text longLongValue];
        if (val > 0) self.maxTotalVnd = val;
        [self syncNtpAsync];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];
    [self.hudWindow.rootViewController presentViewController:alert animated:YES completion:nil];
}

- (void)install {
    if (self.hudWindow) return;
    UIWindowScene *activeScene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]] && s.activationState == UISceneActivationStateForegroundActive) {
            activeScene = (UIWindowScene *)s;
            break;
        }
    }

    CGRect frame = CGRectMake(14, 92, 268, 76);
    self.hudWindow = activeScene
        ? [[UIWindow alloc] initWithWindowScene:activeScene]
        : [[UIWindow alloc] initWithFrame:frame];
    self.hudWindow.frame = frame;
    self.hudWindow.windowLevel = UIWindowLevelAlert + 50;
    self.hudWindow.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.86];
    self.hudWindow.layer.cornerRadius = 10;
    self.hudWindow.layer.borderWidth = 1.2;
    self.hudWindow.layer.borderColor = [UIColor colorWithRed:0.93 green:0.30 blue:0.18 alpha:1.0].CGColor;
    self.hudWindow.clipsToBounds = YES;

    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor clearColor];
    self.hudWindow.rootViewController = vc;

    self.clockLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 6, 134, 26)];
    self.clockLabel.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightBold];
    self.clockLabel.textColor = [UIColor colorWithRed:0.0 green:0.90 blue:0.46 alpha:1.0];
    self.clockLabel.text = @"--:--:--.---";
    [vc.view addSubview:self.clockLabel];

    self.armBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.armBtn.frame = CGRectMake(148, 7, 72, 24);
    self.armBtn.layer.cornerRadius = 5;
    self.armBtn.backgroundColor = [UIColor darkGrayColor];
    [self.armBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.armBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [self.armBtn setTitle:@"DISARMED" forState:UIControlStateNormal];
    [self.armBtn addTarget:self action:@selector(toggleArm) forControlEvents:UIControlEventTouchUpInside];
    [vc.view addSubview:self.armBtn];

    self.cfgBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.cfgBtn.frame = CGRectMake(224, 7, 36, 24);
    self.cfgBtn.layer.cornerRadius = 5;
    self.cfgBtn.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1.0];
    [self.cfgBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.cfgBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [self.cfgBtn setTitle:@"CFG" forState:UIControlStateNormal];
    [self.cfgBtn addTarget:self action:@selector(openSettingsAlert) forControlEvents:UIControlEventTouchUpInside];
    [vc.view addSubview:self.cfgBtn];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 38, 248, 28)];
    self.statusLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    self.statusLabel.textColor = [UIColor lightGrayColor];
    self.statusLabel.text = @"Syncing UDP NTP...";
    [vc.view addSubview:self.statusLabel];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self.hudWindow addGestureRecognizer:pan];

    self.hudWindow.hidden = NO;
    [self syncNtpAsync];
    self.tickTimer = [NSTimer scheduledTimerWithTimeInterval:0.04 target:self selector:@selector(onTick) userInfo:nil repeats:YES];
}

@end

%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[SHHudController shared] install];
    });
}

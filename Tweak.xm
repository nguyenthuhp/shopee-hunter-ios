// ShopeeHunterRootHide // SpringBoard Floating Atomic NTP HUD (iOS 16 RootHide)
// Runs strictly in SpringBoard (com.apple.springboard) — ZERO injection into Shopee process!
// Shopee stays 100% untouched (no "Trang không khả dụng" / no F02 risk).
// Features:
// - Standalone POSIX UDP NTP Client (RFC 5905) on 4G/5G/Wi-Fi
// - Next-slot countdown (00h/09h/12h/15h/18h/21h) + Lead-ms Haptic & Audio Fire Cue
// - Draggable & collapsible pill UI floating over every app

#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <arpa/inet.h>
#import <netdb.h>
#import <sys/socket.h>
#import <unistd.h>

static const uint32_t kNtpUnixEpochDiff = 2208988800U;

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
    pkt[0] = 0x23;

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

@interface SHPassThroughWindow : UIWindow
@end
@implementation SHPassThroughWindow
- (BOOL)_ignoresHitTest { return NO; }
@end

@interface SHSpringBoardHud : NSObject
@property (nonatomic, strong) SHPassThroughWindow *hudWindow;
@property (nonatomic, strong) UILabel *clockLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIButton *cueBtn;
@property (nonatomic, strong) UIButton *minBtn;
@property (nonatomic, assign) double ntpOffsetMs;
@property (nonatomic, assign) double ntpRttMs;
@property (nonatomic, assign) BOOL cueArmed;
@property (nonatomic, assign) BOOL collapsed;
@property (nonatomic, assign) int leadMs;
@property (nonatomic, assign) int lastCueSec;
@property (nonatomic, assign) BOOL firedThisSlot;
@property (nonatomic, strong) NSTimer *tickTimer;
+ (instancetype)shared;
- (void)install;
@end

@implementation SHSpringBoardHud

+ (instancetype)shared {
    static SHSpringBoardHud *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[SHSpringBoardHud alloc] init];
        inst.leadMs = 120;
        inst.lastCueSec = -1;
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
            self.ntpRttMs = rtt;
            self.statusLabel.text = [NSString stringWithFormat:@"NTP Δ=%.0fms | RTT=%.0fms | Lead %dms",
                                     off, rtt, self.leadMs];
        });
    });
}

- (void)toggleCue {
    self.cueArmed = !self.cueArmed;
    self.firedThisSlot = NO;
    self.lastCueSec = -1;
    [self.cueBtn setTitle:(self.cueArmed ? @"CUE ON" : @"CUE OFF") forState:UIControlStateNormal];
    self.cueBtn.backgroundColor = self.cueArmed
        ? [UIColor colorWithRed:0.93 green:0.30 blue:0.18 alpha:1.0]
        : [UIColor darkGrayColor];
    if (self.cueArmed) [self syncNtpAsync];
}

- (void)toggleCollapse {
    self.collapsed = !self.collapsed;
    CGRect f = self.hudWindow.frame;
    if (self.collapsed) {
        f.size = CGSizeMake(154, 34);
        self.statusLabel.hidden = YES;
        self.cueBtn.hidden = YES;
        self.minBtn.frame = CGRectMake(124, 5, 24, 24);
        [self.minBtn setTitle:@"+" forState:UIControlStateNormal];
    } else {
        f.size = CGSizeMake(258, 66);
        self.statusLabel.hidden = NO;
        self.cueBtn.hidden = NO;
        self.minBtn.frame = CGRectMake(226, 6, 24, 24);
        [self.minBtn setTitle:@"-" forState:UIControlStateNormal];
    }
    self.hudWindow.frame = f;
}

- (double)nextSlotRemainMs:(double)syncedMs outSlotHour:(int *)outHour {
    static const int slots[] = {0, 9, 12, 15, 18, 21};
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:(syncedMs / 1000.0)];
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDateComponents *comps = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:now];

    double bestRemain = 1e15;
    int bestH = 0;

    for (int day = 0; day <= 1; day++) {
        for (int i = 0; i < 6; i++) {
            NSDateComponents *c = [comps copy];
            c.day += day;
            c.hour = slots[i];
            c.minute = 0;
            c.second = 0;
            NSDate *target = [cal dateFromComponents:c];
            double rem = ([target timeIntervalSince1970] * 1000.0) - syncedMs;
            if (rem >= -1500.0 && rem < bestRemain) {
                bestRemain = rem;
                bestH = slots[i];
            }
        }
    }
    if (outHour) *outHour = bestH;
    return bestRemain;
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

    int slotH = 0;
    double remMs = [self nextSlotRemainMs:syncedMs outSlotHour:&slotH];

    if (!self.collapsed) {
        if (remMs <= 10000.0 && remMs >= -1500.0) {
            self.statusLabel.text = [NSString stringWithFormat:@"Khung %02d:00 | T%+.2fs | Δ=%.0fms",
                                     slotH, -remMs / 1000.0, self.ntpOffsetMs];
        } else {
            self.statusLabel.text = [NSString stringWithFormat:@"Slot %02d:00 | Δ=%.0fms | RTT=%.0fms",
                                     slotH, self.ntpOffsetMs, self.ntpRttMs];
        }
    }

    if (!self.cueArmed) return;

    // 3-2-1 countdown ticks + FIRE flash & haptic right at T - leadMs
    if (remMs > (double)self.leadMs && remMs <= 3200.0) {
        int sec = (int)ceil(remMs / 1000.0);
        if (sec != self.lastCueSec && sec >= 1 && sec <= 3) {
            self.lastCueSec = sec;
            AudioServicesPlaySystemSound(1104); // Crisp tick
        }
    } else if (remMs <= (double)self.leadMs && remMs >= -800.0 && !self.firedThisSlot) {
        self.firedThisSlot = YES;
        self.hudWindow.layer.borderColor = [UIColor colorWithRed:0.0 green:0.95 blue:0.45 alpha:1.0].CGColor;
        self.clockLabel.textColor = [UIColor yellowColor];
        AudioServicesPlaySystemSound(1057); // Sharp fire tone
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            self.hudWindow.layer.borderColor = [UIColor colorWithRed:0.93 green:0.30 blue:0.18 alpha:1.0].CGColor;
            self.clockLabel.textColor = [UIColor colorWithRed:0.0 green:0.90 blue:0.46 alpha:1.0];
            self.firedThisSlot = NO;
            self.lastCueSec = -1;
        });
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

- (void)install {
    if (self.hudWindow) return;
    UIWindowScene *activeScene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) {
            activeScene = (UIWindowScene *)s;
            break;
        }
    }

    CGRect frame = CGRectMake(14, 56, 258, 66);
    self.hudWindow = activeScene
        ? [[SHPassThroughWindow alloc] initWithWindowScene:activeScene]
        : [[SHPassThroughWindow alloc] initWithFrame:frame];
    self.hudWindow.frame = frame;
    self.hudWindow.windowLevel = 2050; // Floats above all foreground apps including Shopee
    self.hudWindow.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.86];
    self.hudWindow.layer.cornerRadius = 10;
    self.hudWindow.layer.borderWidth = 1.4;
    self.hudWindow.layer.borderColor = [UIColor colorWithRed:0.93 green:0.30 blue:0.18 alpha:1.0].CGColor;
    self.hudWindow.clipsToBounds = YES;

    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor clearColor];
    self.hudWindow.rootViewController = vc;

    self.clockLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 5, 134, 26)];
    self.clockLabel.font = [UIFont monospacedDigitSystemFontOfSize:16 weight:UIFontWeightBold];
    self.clockLabel.textColor = [UIColor colorWithRed:0.0 green:0.90 blue:0.46 alpha:1.0];
    self.clockLabel.text = @"--:--:--.---";
    [vc.view addSubview:self.clockLabel];

    self.cueBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.cueBtn.frame = CGRectMake(148, 6, 72, 24);
    self.cueBtn.layer.cornerRadius = 5;
    self.cueBtn.backgroundColor = [UIColor darkGrayColor];
    [self.cueBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.cueBtn.titleLabel.font = [UIFont boldSystemFontOfSize:11];
    [self.cueBtn setTitle:@"CUE OFF" forState:UIControlStateNormal];
    [self.cueBtn addTarget:self action:@selector(toggleCue) forControlEvents:UIControlEventTouchUpInside];
    [vc.view addSubview:self.cueBtn];

    self.minBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.minBtn.frame = CGRectMake(226, 6, 24, 24);
    self.minBtn.layer.cornerRadius = 5;
    self.minBtn.backgroundColor = [UIColor colorWithWhite:0.25 alpha:1.0];
    [self.minBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.minBtn.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    [self.minBtn setTitle:@"-" forState:UIControlStateNormal];
    [self.minBtn addTarget:self action:@selector(toggleCollapse) forControlEvents:UIControlEventTouchUpInside];
    [vc.view addSubview:self.minBtn];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(10, 34, 240, 24)];
    self.statusLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    self.statusLabel.textColor = [UIColor lightGrayColor];
    self.statusLabel.text = @"Syncing UDP NTP...";
    [vc.view addSubview:self.statusLabel];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [self.hudWindow addGestureRecognizer:pan];

    self.hudWindow.hidden = NO;
    [self syncNtpAsync];
    self.tickTimer = [NSTimer scheduledTimerWithTimeInterval:0.03 target:self selector:@selector(onTick) userInfo:nil repeats:YES];
}

@end

%hook SpringBoard
- (void)applicationDidFinishLaunching:(id)application {
    %orig;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[SHSpringBoardHud shared] install];
    });
}
%end

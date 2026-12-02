#import "TSHeroHeaderView.h"
#import "TSAPIServer.h"
#import <QuartzCore/QuartzCore.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>
#import <string.h>

NSString *const TSAPIStatusDidChangeNotification = @"TSAPIStatusDidChangeNotification";

extern NSUserDefaults *trollStoreUserDefaults(void);

static NSString *TSGetCurrentIPAddress(void)
{
    struct ifaddrs *ifaList = NULL;
    if (getifaddrs(&ifaList) != 0 || !ifaList) {
        return nil;
    }

    NSString *wifiIPv4 = nil;
    NSString *fallbackIPv4 = nil;

    for (struct ifaddrs *ifa = ifaList; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || !ifa->ifa_name) continue;
        if (!(ifa->ifa_flags & IFF_UP) || (ifa->ifa_flags & IFF_LOOPBACK)) continue;
        if (ifa->ifa_addr->sa_family != AF_INET) continue;

        char buf[INET_ADDRSTRLEN] = {0};
        const struct sockaddr_in *sin = (const struct sockaddr_in *)ifa->ifa_addr;
        if (!inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) continue;

        NSString *addr = [NSString stringWithUTF8String:buf];
        if (!addr.length || [addr hasPrefix:@"169.254."] || [addr hasPrefix:@"192.0.2."]) continue;

        if (strcmp(ifa->ifa_name, "en0") == 0) {
            wifiIPv4 = addr;
            break;
        } else if (!fallbackIPv4 && (strncmp(ifa->ifa_name, "en", 2) == 0 || strncmp(ifa->ifa_name, "pdp_ip", 6) == 0)) {
            fallbackIPv4 = addr;
        }
    }

    freeifaddrs(ifaList);
    return wifiIPv4 ?: fallbackIPv4;
}

@interface TSHeroHeaderView ()
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) CAGradientLayer *gradientLayer;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *eyebrowLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *ipLabel;
@property (nonatomic, strong) UIView *statusPill;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, copy) NSString *currentIP;
@end

@implementation TSHeroHeaderView

- (instancetype)initWithWidth:(CGFloat)width
{
    self = [super initWithFrame:CGRectMake(0.0, 0.0, width, 204.0)];
    if (self) {
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        self.backgroundColor = UIColor.clearColor;
        [self setupUI];
        [self refreshStatus];

        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(refreshStatus)
                                                     name:UIApplicationWillEnterForegroundNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(refreshStatus)
                                                     name:TSAPIStatusDidChangeNotification
                                                   object:nil];
    }
    return self;
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)setupUI
{
    UIView *card = [[UIView alloc] initWithFrame:CGRectZero];
    card.layer.cornerRadius = 26.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    [self addSubview:card];

    CAGradientLayer *gradient = [CAGradientLayer layer];
    gradient.colors = @[
        (id)[UIColor colorWithRed:0.92 green:0.34 blue:0.39 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.74 green:0.17 blue:0.25 alpha:1.0].CGColor
    ];
    gradient.startPoint = CGPointMake(0.0, 0.0);
    gradient.endPoint = CGPointMake(1.0, 1.0);
    [card.layer insertSublayer:gradient atIndex:0];

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"rectangle.connected.to.line.below"]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeCenter;
    icon.backgroundColor = [UIColor.whiteColor colorWithAlphaComponent:0.16];
    icon.layer.cornerRadius = 17.0;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    [card addSubview:icon];

    UILabel *eyebrow = [[UILabel alloc] initWithFrame:CGRectZero];
    eyebrow.text = @"MEWIT  •  REMOTE API";
    eyebrow.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.78];
    eyebrow.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
    [card addSubview:eyebrow];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectZero];
    title.text = @"TrollStore";
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont systemFontOfSize:30.0 weight:UIFontWeightBold];
    [card addSubview:title];

    UILabel *ipLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    ipLabel.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.86];
    ipLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightMedium];
    [card addSubview:ipLabel];

    UIView *pill = [[UIView alloc] initWithFrame:CGRectZero];
    pill.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.18];
    pill.layer.cornerRadius = 18.0;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    [card addSubview:pill];

    UIView *dot = [[UIView alloc] initWithFrame:CGRectZero];
    dot.layer.cornerRadius = 4.0;
    [pill addSubview:dot];

    UILabel *status = [[UILabel alloc] initWithFrame:CGRectZero];
    status.textColor = UIColor.whiteColor;
    status.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    [pill addSubview:status];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleCardTap)];
    [card addGestureRecognizer:tap];
    card.userInteractionEnabled = YES;

    self.cardView = card;
    self.gradientLayer = gradient;
    self.iconView = icon;
    self.eyebrowLabel = eyebrow;
    self.titleLabel = title;
    self.ipLabel = ipLabel;
    self.statusPill = pill;
    self.statusDot = dot;
    self.statusLabel = status;
}

- (void)layoutSubviews
{
    [super layoutSubviews];

    CGFloat width = CGRectGetWidth(self.bounds);
    self.cardView.frame = CGRectMake(16.0, 10.0, MAX(width - 32.0, 0.0), 184.0);

    CGFloat cardWidth = CGRectGetWidth(self.cardView.bounds);
    self.gradientLayer.frame = self.cardView.bounds;
    self.iconView.frame = CGRectMake(MAX(cardWidth - 76.0, 24.0), 22.0, 52.0, 52.0);

    CGFloat textWidth = MAX(cardWidth - 116.0, 120.0);
    self.eyebrowLabel.frame = CGRectMake(24.0, 24.0, textWidth, 16.0);
    self.titleLabel.frame = CGRectMake(24.0, 44.0, textWidth, 40.0);
    self.ipLabel.frame = CGRectMake(24.0, 88.0, MAX(cardWidth - 48.0, 0.0), 20.0);

    self.statusPill.frame = CGRectMake(24.0, 124.0, MAX(cardWidth - 48.0, 0.0), 36.0);
    self.statusDot.frame = CGRectMake(14.0, 14.0, 8.0, 8.0);
    self.statusLabel.frame = CGRectMake(31.0, 0.0, MAX(CGRectGetWidth(self.statusPill.bounds) - 44.0, 0.0), 36.0);
}

- (void)refreshStatus
{
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *ip = TSGetCurrentIPAddress();
        self.currentIP = ip;

        uint16_t port = [TSAPIServer sharedInstance].port ?: 8080;
        if (ip.length > 0) {
            self.ipLabel.text = [NSString stringWithFormat:@"IP hiện tại  %@:%u", ip, port];
        } else {
            self.ipLabel.text = @"IP hiện tại  Không khả dụng";
        }

        NSUserDefaults *defaults = trollStoreUserDefaults();
        NSNumber *enabledVal = [defaults objectForKey:@"enableAPIServer"];
        BOOL apiEnabled = (enabledVal == nil) ? YES : [enabledVal boolValue];

        if (apiEnabled) {
            self.statusLabel.text = @"Remote API enabled";
            self.statusDot.backgroundColor = [UIColor colorWithRed:0.52 green:1.0 blue:0.72 alpha:1.0];
        } else {
            self.statusLabel.text = @"Remote API off";
            self.statusDot.backgroundColor = UIColor.systemGrayColor;
        }
    });
}

- (void)handleCardTap
{
    if (self.currentIP.length == 0) {
        [self refreshStatus];
        return;
    }

    uint16_t port = [TSAPIServer sharedInstance].port ?: 8080;
    NSString *urlString = [NSString stringWithFormat:@"http://%@:%u", self.currentIP, port];
    [UIPasteboard generalPasteboard].string = urlString;

    self.statusLabel.text = [NSString stringWithFormat:@"Đã copy %@", urlString];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self refreshStatus];
    });
}

@end

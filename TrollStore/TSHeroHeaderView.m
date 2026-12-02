#import "TSHeroHeaderView.h"
#import <QuartzCore/QuartzCore.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>
#import <string.h>

NSString *const TSAPIStatusDidChangeNotification = @"TSAPIStatusDidChangeNotification";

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
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *ipLabel;
@property (nonatomic, copy) NSString *currentIP;
@end

@implementation TSHeroHeaderView

- (instancetype)initWithWidth:(CGFloat)width
{
    self = [super initWithFrame:CGRectMake(0.0, 0.0, width, 108.0)];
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
    card.layer.cornerRadius = 22.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    [self addSubview:card];

    // Soothing tea-green gradient
    CAGradientLayer *gradient = [CAGradientLayer layer];
    gradient.colors = @[
        (id)[UIColor colorWithRed:0.31 green:0.60 blue:0.48 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.18 green:0.43 blue:0.35 alpha:1.0].CGColor
    ];
    gradient.startPoint = CGPointMake(0.0, 0.0);
    gradient.endPoint = CGPointMake(1.0, 1.0);
    [card.layer insertSublayer:gradient atIndex:0];

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"rectangle.connected.to.line.below"]];
    icon.tintColor = UIColor.whiteColor;
    icon.contentMode = UIViewContentModeCenter;
    icon.backgroundColor = [UIColor.whiteColor colorWithAlphaComponent:0.16];
    icon.layer.cornerRadius = 14.0;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    [card addSubview:icon];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectZero];
    title.text = @"TrollStore";
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont systemFontOfSize:24.0 weight:UIFontWeightBold];
    [card addSubview:title];

    UILabel *ipLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    ipLabel.textColor = [UIColor.whiteColor colorWithAlphaComponent:0.88];
    ipLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightMedium];
    [card addSubview:ipLabel];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleCardTap)];
    [card addGestureRecognizer:tap];
    card.userInteractionEnabled = YES;

    self.cardView = card;
    self.gradientLayer = gradient;
    self.iconView = icon;
    self.titleLabel = title;
    self.ipLabel = ipLabel;
}

- (void)layoutSubviews
{
    [super layoutSubviews];

    CGFloat width = CGRectGetWidth(self.bounds);
    self.cardView.frame = CGRectMake(16.0, 10.0, MAX(width - 32.0, 0.0), 88.0);

    CGFloat cardWidth = CGRectGetWidth(self.cardView.bounds);
    self.gradientLayer.frame = self.cardView.bounds;
    self.iconView.frame = CGRectMake(MAX(cardWidth - 64.0, 20.0), 22.0, 44.0, 44.0);

    CGFloat textWidth = MAX(cardWidth - 96.0, 120.0);
    self.titleLabel.frame = CGRectMake(20.0, 18.0, textWidth, 30.0);
    self.ipLabel.frame = CGRectMake(20.0, 50.0, textWidth, 20.0);
}

- (void)refreshStatus
{
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *ip = TSGetCurrentIPAddress();
        self.currentIP = ip;

        if (ip.length > 0) {
            self.ipLabel.text = [NSString stringWithFormat:@"IP hiện tại  %@", ip];
        } else {
            self.ipLabel.text = @"IP hiện tại  Không khả dụng";
        }
    });
}

- (void)handleCardTap
{
    if (self.currentIP.length == 0) {
        [self refreshStatus];
        return;
    }

    [UIPasteboard generalPasteboard].string = self.currentIP;
    self.ipLabel.text = [NSString stringWithFormat:@"Đã copy  %@", self.currentIP];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self refreshStatus];
    });
}

@end

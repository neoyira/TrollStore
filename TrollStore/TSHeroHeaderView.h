#import <UIKit/UIKit.h>

extern NSString *const TSAPIStatusDidChangeNotification;

@interface TSHeroHeaderView : UIView

- (instancetype)initWithWidth:(CGFloat)width;
- (void)refreshStatus;

@end

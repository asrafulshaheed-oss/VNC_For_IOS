#import <UIKit/UIKit.h>
#import "VGSetupViewController.h"

@interface VGSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation VGSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
      options:(UISceneConnectionOptions *)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) return;
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    VGSetupViewController *root = [VGSetupViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:root];
    window.rootViewController = nav;
    [window makeKeyAndVisible];
    self.window = window;
}

@end

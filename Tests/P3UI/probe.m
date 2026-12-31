// Original, inert fixture. Compiled separately for the simulator shelf and the
// iPhoneOS input. No account, network, document handling, signing or shared group.
#import <UIKit/UIKit.h>
@interface DirectoryProbe : UIResponder <UIApplicationDelegate>
@property(strong, nonatomic) UIWindow *window;
@end
@implementation DirectoryProbe
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(DirectoryProbe.class)); }
}

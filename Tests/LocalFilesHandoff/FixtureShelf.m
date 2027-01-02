// Test-only second app exposes its own Documents in the iOS Files provider.
// Never linked into Feather; this app receives no callback and sends no URL.
#import <UIKit/UIKit.h>
@interface ShelfDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation ShelfDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [UIViewController new];
    [self.window makeKeyAndVisible];
    // Test fixture only: attest this particular launch (not a previous boot).
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    NSUInteger k = [args indexOfObject:@"--p13-ready"];
    if (k != NSNotFound && k + 1 < args.count) {
        NSString *nonce = args[k + 1];
        if (nonce.length == 36 && [[NSUUID alloc] initWithUUIDString:nonce] != nil) {
            NSURL *dir = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                               inDomains:NSUserDomainMask].firstObject;
            NSURL *marker = [dir URLByAppendingPathComponent:@"P13-launch-id"];
            [nonce writeToURL:marker atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        }
    }
    return YES;
}
@end
int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(ShelfDelegate.class)); }
}

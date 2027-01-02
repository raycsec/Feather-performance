// Independent synthetic Files source, never linked into Feather.
#import <UIKit/UIKit.h>
#import <unistd.h>
static NSString *nonce(void) {
    NSArray<NSString *> *args=NSProcessInfo.processInfo.arguments;
    NSUInteger i=[args indexOfObject:@"--p13-ready"];
    if (i==NSNotFound || i+1>=args.count) return nil;
    NSString *n=args[i+1];
    return n.length==36 && [[NSUUID alloc] initWithUUIDString:n] ? n : nil;
}
// This independent signal may explain a failure, never prove a launch.
static void phase(NSString *name,NSError *e) {
    NSString *domain=!e ? @"none" : [e.domain isEqualToString:NSCocoaErrorDomain] ? @"cocoa" :
        [e.domain isEqualToString:NSPOSIXErrorDomain] ? @"posix" : @"other";
    NSString *s=[NSString stringWithFormat:@"%d|%@|%@|%@|%ld",(int)getpid(),nonce() ?: @"-",name,domain,(long)e.code];
    NSString *p=[NSHomeDirectory() stringByAppendingPathComponent:@"Library/P14-shelf-startup"];
    [s writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
@interface ShelfDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation ShelfDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    phase(@"app-launched",nil);
    return YES;
}
@end
@interface ShelfScene : UIResponder <UIWindowSceneDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation ShelfScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    if (![scene isKindOfClass:UIWindowScene.class]) { phase(@"wrong-scene",nil); return; }
    self.window=[[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController=[UIViewController new];
    [self.window makeKeyAndVisible];
    phase(@"scene-connected",nil);
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
    NSString *n=nonce();
    if (!n) { phase(@"invalid-arguments",nil); return; }
    if (!self.window || self.window.windowScene!=scene) { phase(@"missing-window",nil); return; }
    phase(@"scene-active",nil);
    NSError *e=nil;
    NSURL *cache=[NSFileManager.defaultManager URLForDirectory:NSCachesDirectory inDomain:NSUserDomainMask
        appropriateForURL:nil create:YES error:&e];
    if (!cache) { phase(@"cache-directory-failed",e); return; }
    NSURL *marker=[cache URLByAppendingPathComponent:@"P13-launch-id" isDirectory:NO];
    if (![n writeToURL:marker atomically:YES encoding:NSUTF8StringEncoding error:&e]) {
        phase(@"marker-write-failed",e); return;
    }
    phase(@"marker-written",nil);
}
@end
int main(int argc,char **argv) {
    @autoreleasepool {
        phase(@"main-entered",nil);
        return UIApplicationMain(argc,argv,nil,NSStringFromClass(ShelfDelegate.class));
    }
}

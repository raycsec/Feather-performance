// Independent synthetic Files source, never linked into Feather.
#import <UIKit/UIKit.h>
#import <unistd.h>
#import <dispatch/dispatch.h>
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
// Publish through the source app's own coordinated writer, not host-side
// simulator-container edits. A second scene activation verifies and reuses
// existing bytes; it must not silently replace files changed by the receiver.
static BOOL matches(NSURL *url, NSData *data) {
    NSDictionary *a=[NSFileManager.defaultManager attributesOfItemAtPath:url.path error:NULL];
    return [a[NSFileType] isEqual:NSFileTypeRegular] && [a[NSFilePosixPermissions] unsignedIntegerValue]==0444 &&
        [a[NSFileSize] unsignedIntegerValue]==data.length && [[NSData dataWithContentsOfURL:url] isEqualToData:data];
}
static BOOL publishFolder(NSURL *dest, NSDictionary<NSString *,NSData *> *files, BOOL mayCreate, NSError **error) {
    NSFileManager *fm=NSFileManager.defaultManager;
    NSFileCoordinator *coord=[[NSFileCoordinator alloc] initWithFilePresenter:nil];
    __block BOOL ok=NO; __block NSError *inside=nil;
    NSError *coordError=nil;
    [coord coordinateWritingItemAtURL:dest options:0 error:&coordError byAccessor:^(NSURL *url) {
        BOOL isDir=NO;
        if (![fm fileExistsAtPath:url.path isDirectory:&isDir]) {
            if (!mayCreate) return;
            // Construct out of view, then install the completed directory as
            // a single coordinated move on the same container volume.
            NSURL *stage=[fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
            if (![fm createDirectoryAtURL:stage withIntermediateDirectories:NO attributes:nil error:&inside]) return;
            BOOL built=YES;
            for (NSString *name in files) {
                NSURL *p=[stage URLByAppendingPathComponent:name];
                if (![files[name] writeToURL:p options:NSDataWritingWithoutOverwriting error:&inside] ||
                    ![fm setAttributes:@{NSFilePosixPermissions:@0444} ofItemAtPath:p.path error:&inside]) { built=NO; break; }
            }
            BOOL moved=built && [fm moveItemAtURL:stage toURL:url error:&inside];
            if (!moved) { [fm removeItemAtURL:stage error:NULL]; return; }
        } else if (!isDir) { return; }
        for (NSString *name in files) if (!matches([url URLByAppendingPathComponent:name],files[name])) return;
        ok=YES;
    }];
    if (error) *error=coordError ?: inside;
    return ok && !coordError;
}
static BOOL publishSource(BOOL mayCreate, NSError **error) {
    NSURL *doc=[NSFileManager.defaultManager URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask
        appropriateForURL:nil create:YES error:error];
    if (!doc) return NO;
    NSURL *goodURL=[NSBundle.mainBundle URLForResource:@"P14Good" withExtension:@"bin"];
    NSURL *badURL=[NSBundle.mainBundle URLForResource:@"P14Bad" withExtension:@"bin"];
    if (!goodURL || !badURL) return NO;
    NSData *good=[NSData dataWithContentsOfURL:goodURL options:0 error:error];
    NSData *bad=[NSData dataWithContentsOfURL:badURL options:0 error:error];
    if (!good || !bad) return NO;
    return publishFolder([doc URLByAppendingPathComponent:@"Downloads" isDirectory:YES],
                         @{@"Feather-QA-Local-Tide.ipa":good,@"Feather-QA-Broken.ipa":bad},mayCreate,error) &&
           publishFolder([doc URLByAppendingPathComponent:@"Feather QA Source" isDirectory:YES],
                         @{@"Origin.txt":[@"Feather QA independent provider\n" dataUsingEncoding:NSUTF8StringEncoding]},mayCreate,error);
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
    BOOL ordinary=[NSBundle.mainBundle.bundleIdentifier isEqualToString:@"org.example.feather.qa.ordinary-export"];
    self.window.rootViewController=ordinary ? [NSClassFromString(@"OrdinaryExport") new] : [UIViewController new];
    [self.window makeKeyAndVisible];
    phase(@"scene-connected",nil);
}
- (void)sceneDidBecomeActive:(UIScene *)scene {
    if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"org.example.feather.qa.ordinary-export"]) return;
    NSString *n=nonce();
    if (!n) { phase(@"invalid-arguments",nil); return; }
    if (!self.window || self.window.windowScene!=scene) { phase(@"missing-window",nil); return; }
    phase(@"scene-active",nil);
    static dispatch_queue_t publisher;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ publisher=dispatch_queue_create("org.example.feather.test.publisher",DISPATCH_QUEUE_SERIAL); });
    dispatch_async(publisher,^{
        NSError *e=nil;
        NSURL *cache=[NSFileManager.defaultManager URLForDirectory:NSCachesDirectory inDomain:NSUserDomainMask
            appropriateForURL:nil create:YES error:&e];
        if (!cache) { phase(@"cache-directory-failed",e); return; }
        NSURL *marker=[cache URLByAppendingPathComponent:@"P13-launch-id" isDirectory:NO];
        BOOL first=![NSFileManager.defaultManager fileExistsAtPath:marker.path];
        if (!publishSource(first,&e)) { phase(@"source-publication-failed",e); return; }
        if (![n writeToURL:marker atomically:YES encoding:NSUTF8StringEncoding error:&e]) {
            phase(@"marker-write-failed",e); return;
        }
        phase(@"marker-written",nil);
    });
}
@end
int main(int argc,char **argv) {
    @autoreleasepool {
        phase(@"main-entered",nil);
        return UIApplicationMain(argc,argv,nil,NSStringFromClass(ShelfDelegate.class));
    }
}

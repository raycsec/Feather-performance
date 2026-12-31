// Original, disposable test app. No account, network, background mode or user data.
// The optional on-device check reads only the synthetic resources in this bundle.
#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>
@interface ProbeDelegate : UIResponder <UIApplicationDelegate>
@property(strong, nonatomic) UIWindow *window;
@property(strong, nonatomic) UIButton *check;
@property(strong, nonatomic) UILabel *result;
@end
@implementation ProbeDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController *vc = [UIViewController new]; vc.view.backgroundColor=UIColor.systemBackgroundColor;
    self.result=[UILabel new]; self.result.text=@"Local test fixture. Resource bytes have not been checked."; self.result.numberOfLines=0;
    self.check=[UIButton buttonWithType:UIButtonTypeSystem];[self.check setTitle:@"Verify fixture resources" forState:UIControlStateNormal];
    [self.check addTarget:self action:@selector(verify) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[self.result,self.check]];
    stack.axis=UILayoutConstraintAxisVertical; stack.spacing=20;stack.translatesAutoresizingMaskIntoConstraints=NO;[vc.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:vc.view.layoutMarginsGuide.leadingAnchor],
       [stack.trailingAnchor constraintEqualToAnchor:vc.view.layoutMarginsGuide.trailingAnchor],[stack.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor]]];
    self.window.rootViewController=vc;[self.window makeKeyAndVisible];return YES;
}
- (void)verify {
    self.check.enabled=NO;
    NSURL *bundle=NSBundle.mainBundle.bundleURL;
    self.result.text=@"Verifying local fixture…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        NSURL *m=[bundle URLByAppendingPathComponent:@"FixtureManifest.json"];
        NSData *json=[NSData dataWithContentsOfURL:m];NSDictionary *dict=json?[NSJSONSerialization JSONObjectWithData:json options:0 error:nil]:nil;
        id listed=[dict isKindOfClass:NSDictionary.class]?dict[@"resources"]:nil;
        NSArray *files=[listed isKindOfClass:NSArray.class]?listed:@[];
        BOOL ok=files.count>0 && files.count<=512;
        uint64_t total=0;NSUInteger index=0;
        for(id raw in files) { @autoreleasepool {
            if(!ok||![raw isKindOfClass:NSDictionary.class]){ok=NO;break;}
            NSString *name=raw[@"name"], *expected=raw[@"sha256"];NSNumber *size=raw[@"bytes"];
            NSString *canonical=[NSString stringWithFormat:@"asset-%04lu.bin",(unsigned long)index++];
            if(![name isEqualToString:canonical]||![expected isKindOfClass:NSString.class]||expected.length!=64||![size isKindOfClass:NSNumber.class]){ok=NO;break;}
            NSURL *u=[[bundle URLByAppendingPathComponent:@"FixtureAssets" isDirectory:YES] URLByAppendingPathComponent:canonical];
            NSInputStream *stream=[NSInputStream inputStreamWithURL:u];[stream open];
            CC_SHA256_CTX h;CC_SHA256_Init(&h);uint8_t buffer[32768];NSInteger n;uint64_t count=0;
            while((n=[stream read:buffer maxLength:sizeof(buffer)])>0){CC_SHA256_Update(&h,buffer,(CC_LONG)n);count+=(uint64_t)n;}
            [stream close];if(n<0||count!=size.unsignedLongLongValue){ok=NO;break;}
            unsigned char hash[CC_SHA256_DIGEST_LENGTH];CC_SHA256_Final(hash,&h);NSMutableString *hex=[NSMutableString stringWithCapacity:64];
            for(unsigned j=0;j<sizeof(hash);j++)[hex appendFormat:@"%02x",hash[j]];
            if(![hex isEqualToString:expected]){ok=NO;break;} total+=count;
            NSString *state=[NSString stringWithFormat:@"%lu / %lu files checked",(unsigned long)index,(unsigned long)files.count];
            dispatch_async(dispatch_get_main_queue(),^{self.result.text=state;});
        }}
        NSString *msg=ok?[NSString stringWithFormat:@"Verified: %llu resource bytes.",(unsigned long long)total]:@"Verification failed. Keep the original fixture.";
        dispatch_async(dispatch_get_main_queue(),^{self.result.text=msg;self.check.enabled=YES;});
    });
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(ProbeDelegate.class));}}

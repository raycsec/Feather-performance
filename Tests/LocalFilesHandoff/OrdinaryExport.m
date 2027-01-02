// Simulator-only, independent disposable publisher. The system picker alone
// copies the test directory to a user-selected provider; no URL goes to Feather.
#import <TargetConditionals.h>
#import <UIKit/UIKit.h>
#if !TARGET_OS_SIMULATOR
#error Only build this fixture for the iOS Simulator.
#endif
@interface OrdinaryExport : UIViewController <UIDocumentPickerDelegate>
@property(nonatomic,strong) UILabel *status;
@property(nonatomic,strong) UIButton *save;
@end
@implementation OrdinaryExport
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor=UIColor.systemBackgroundColor;
    self.save=[UIButton buttonWithType:UIButtonTypeSystem];
    [self.save setTitle:@"Save test folder to Files" forState:UIControlStateNormal];
    self.save.accessibilityIdentifier=@"qa.publish";
    [self.save addTarget:self action:@selector(exportFolder) forControlEvents:UIControlEventTouchUpInside];
    self.status=[UILabel new]; self.status.accessibilityIdentifier=@"qa.status";
    self.status.text=@"Ready"; self.status.isAccessibilityElement=YES;
    UIStackView *stack=[[UIStackView alloc] initWithArrangedSubviews:@[self.save,self.status]];
    stack.axis=UILayoutConstraintAxisVertical; stack.spacing=16; stack.translatesAutoresizingMaskIntoConstraints=NO;
    [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [stack.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor]]];
    // Register this test source's visible container, but don't put payloads there.
    NSURL *doc=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    NSData *m=[@"Disposable synthetic test source" dataUsingEncoding:NSUTF8StringEncoding];
    if (doc) [m writeToURL:[doc URLByAppendingPathComponent:@"Publisher.txt"] options:NSDataWritingWithoutOverwriting error:nil];
}
- (void)exportFolder {
    self.save.enabled=NO;
    NSFileManager *fm=NSFileManager.defaultManager;
    NSURL *tmp=[fm.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    NSURL *folder=[tmp URLByAppendingPathComponent:@"Feather QA Published" isDirectory:YES];
    if (![fm createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil]) {self.status.text=@"Prepare failed";return;}
    NSDictionary *files=@{@"P14Good":@"Feather-QA-Local-Tide.ipa", @"P14Bad":@"Feather-QA-Broken.ipa"};
    for (NSString *key in files) {
        NSURL *source=[NSBundle.mainBundle URLForResource:key withExtension:@"bin"];
        NSURL *out=[folder URLByAppendingPathComponent:files[key]];
        if (!source || ![fm copyItemAtURL:source toURL:out error:nil] ||
            ![fm setAttributes:@{NSFilePosixPermissions:@0444} ofItemAtPath:out.path error:nil]) {self.status.text=@"Prepare failed";return;}
    }
    UIDocumentPickerViewController *vc=[[UIDocumentPickerViewController alloc] initForExportingURLs:@[folder] asCopy:YES];
    vc.delegate=self; self.status.text=@"Awaiting Save";
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller { self.status.text=@"Cancelled"; }
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *u=urls.firstObject;
    if (urls.count!=1 || !u.isFileURL || ![u.lastPathComponent isEqualToString:@"Feather QA Published"]) {self.status.text=@"Wrong destination";return;}
    BOOL scope=[u startAccessingSecurityScopedResource];
    @try {
        NSString *home=[NSHomeDirectory().stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
        if ([u.path.stringByResolvingSymlinksInPath hasPrefix:home]) {self.status.text=@"Not external";return;}
        NSURL *support=[NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
        NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"destination":u.path,@"folder":u.lastPathComponent} options:0 error:nil];
        if (!support || ![data writeToURL:[support URLByAppendingPathComponent:@"P14-export.json"]
             options:NSDataWritingWithoutOverwriting error:nil]) {self.status.text=@"Receipt failed";return;}
        self.status.text=@"Published";
    } @finally { if(scope)[u stopAccessingSecurityScopedResource]; }
}
@end

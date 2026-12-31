#import <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR || !TARGET_OS_IOS || TARGET_OS_MACCATALYST
#error This isolated observation may only run inside a newly created iOS simulator.
#endif
#import <UIKit/UIKit.h>
#import <Security/Security.h>

static NSDictionary *observe(NSString *filename, NSString *password, NSData *expected) {
    NSURL *resource = [NSBundle.mainBundle URLForResource:filename withExtension:@"p12"];
    NSData *input = resource ? [NSData dataWithContentsOfURL:resource] : nil;
    if (!input.length || input.length > 65536) return @{};
    CFArrayRef result = NULL;
    OSStatus status = SecPKCS12Import((__bridge CFDataRef)input,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kSecImportExportPassphrase:password}, &result);
    NSArray *rows = CFBridgingRelease(result);
    NSUInteger count = 0, matching = 0;
    for (NSDictionary *row in rows) {
        id obj = row[(__bridge NSString *)kSecImportItemIdentity];
        if (!obj || CFGetTypeID((__bridge CFTypeRef)obj) != SecIdentityGetTypeID()) continue;
        ++count;
        SecCertificateRef cert = NULL;
        if (SecIdentityCopyCertificate((__bridge SecIdentityRef)obj,&cert) == errSecSuccess && cert) {
            NSData *publicDER = CFBridgingRelease(SecCertificateCopyData(cert));
            if (expected && [publicDER isEqualToData:expected]) ++matching;
            CFRelease(cert);
        }
    }
    return @{@"osStatus":@(status), @"identityCount":@(count), @"matchingPublicLeafCount":@(matching)};
}

@interface Observer : UIResponder <UIApplicationDelegate> @end
@implementation Observer
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    NSURL *url = [NSBundle.mainBundle URLForResource:@"known-leaf" withExtension:@"der"];
    NSData *cert = [NSData dataWithContentsOfURL:url];
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSString *secret = info[@"SyntheticCredential"];
    if (!cert.length || !secret.length) return NO;
    // Only the fixed locally generated inputs. No external URL, pasteboard, credentials or imports.
    NSMutableDictionary *rows = [@{
        @"wrongCredential":observe(@"generated", @"intentionally-incorrect-for-this-fixture", cert),
        @"damagedMac":observe(@"damaged-mac", secret, cert),
        @"publicCertificateOnly":observe(@"public-certificate-only", secret, nil),
        @"knownIdentity":observe(@"generated", secret, cert)
    } mutableCopy];
    // Optional immutable public certificate-only OpenSSL specimens use the
    // one published test password. No identity migration or key import/export.
    if ([info[@"ExpectHistoricalCertificateOnly"] boolValue]) {
        rows[@"historicalRC2CertOnly"] = observe(@"v3-certs-RC2", @"published-v3-certs-test", nil);
        rows[@"historicalTDESCertOnly"] = observe(@"v3-certs-TDES", @"published-v3-certs-test", nil);
    }
    NSDictionary *result = @{@"schema":@1, @"run":info[@"RunNonce"],
      @"os":UIDevice.currentDevice.systemVersion, @"observations":rows};
    NSData *json = [NSJSONSerialization dataWithJSONObject:result options:0 error:NULL];
    NSURL *doc = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    [json writeToURL:[doc URLByAppendingPathComponent:@"observation.json"] options:NSDataWritingAtomic error:NULL];
    return YES;
}
@end
int main(int argc,char **argv) {
    @autoreleasepool { return UIApplicationMain(argc,argv,nil,NSStringFromClass([Observer class])); }
}

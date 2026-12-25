#import <XCTest/XCTest.h>
#import "RecoveredNative.h"

@interface SRNativeSession (DeveloperFrameworkLoadingTests)
- (BOOL)loadDeveloperFrameworksFromRoot:(NSString *)developerRoot
                             fileExists:(BOOL (^)(NSString *path))fileExists
                                 loader:(BOOL (^)(NSString *path))loader
                                  error:(NSError **)error;
@end

@interface RecoveredNativeFrameworkTests : XCTestCase
@end

@implementation RecoveredNativeFrameworkTests

- (void)testMissingTestingInteropDylibDoesNotBlockDeviceFrameworkLoading {
    SRNativeSession *session = [SRNativeSession new];
    NSMutableArray<NSString *> *loaded = [NSMutableArray array];
    NSError *error = nil;

    BOOL ok = [session loadDeveloperFrameworksFromRoot:@"/System/Developer"
                                            fileExists:^BOOL(NSString *path) {
        return ![path hasSuffix:@"/usr/lib/lib_TestingInterop.dylib"];
    }
                                                loader:^BOOL(NSString *path) {
        [loaded addObject:path];
        return YES;
    }
                                                 error:&error];

    XCTAssertTrue(ok, @"missing lib_TestingInterop.dylib must not fail DDI loading: %@", error);
    XCTAssertNil(error);
    NSArray<NSString *> *expected = @[
        @"/System/Developer/Library/PrivateFrameworks/XCTestSupport.framework/XCTestSupport",
        @"/System/Developer/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore",
        @"/System/Developer/Library/Frameworks/XCUIAutomation.framework/XCUIAutomation",
    ];
    XCTAssertEqualObjects(loaded, expected);
}

- (void)testPresentTestingInteropDylibIsLoadedInOriginalOrder {
    SRNativeSession *session = [SRNativeSession new];
    NSMutableArray<NSString *> *loaded = [NSMutableArray array];
    NSError *error = nil;

    BOOL ok = [session loadDeveloperFrameworksFromRoot:@"/System/Developer"
                                            fileExists:^BOOL(NSString *path) { return YES; }
                                                loader:^BOOL(NSString *path) {
        [loaded addObject:path];
        return YES;
    }
                                                 error:&error];

    XCTAssertTrue(ok, @"%@", error);
    XCTAssertNil(error);
    NSArray<NSString *> *expected = @[
        @"/System/Developer/Library/PrivateFrameworks/XCTestSupport.framework/XCTestSupport",
        @"/System/Developer/usr/lib/lib_TestingInterop.dylib",
        @"/System/Developer/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore",
        @"/System/Developer/Library/Frameworks/XCUIAutomation.framework/XCUIAutomation",
    ];
    XCTAssertEqualObjects(loaded, expected);
}

- (void)testMissingOrFailedCoreFrameworkFailsClosedWithUnavailableCode {
    NSArray<NSString *> *required = @[
        @"/System/Developer/Library/PrivateFrameworks/XCTestSupport.framework/XCTestSupport",
        @"/System/Developer/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore",
        @"/System/Developer/Library/Frameworks/XCUIAutomation.framework/XCUIAutomation",
    ];

    for (NSString *failingPath in required) {
        SRNativeSession *session = [SRNativeSession new];
        NSError *error = nil;
        BOOL ok = [session loadDeveloperFrameworksFromRoot:@"/System/Developer"
                                                fileExists:^BOOL(NSString *path) {
            return ![path isEqualToString:failingPath] &&
                   ![path hasSuffix:@"/usr/lib/lib_TestingInterop.dylib"];
        }
                                                    loader:^BOOL(NSString *path) {
            return ![path isEqualToString:failingPath];
        }
                                                     error:&error];

        XCTAssertFalse(ok, @"failing to load required framework %@ must fail closed", failingPath);
        XCTAssertEqualObjects(error.domain, @"RecoveredNative");
        XCTAssertEqualObjects(error.localizedDescription, @"developer_framework_unavailable");
    }
}

@end

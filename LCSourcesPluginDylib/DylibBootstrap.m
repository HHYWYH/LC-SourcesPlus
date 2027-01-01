// 源+ (Sources+) entry point.
//
// LiveContainer Add-on only: place LCSourcesPlus.dylib in
// Documents/Tweaks/UIAddOns of a LiveContainer build with the
// Add-on system. The constructor registers the dedicated tab
// through the host's runtime LCUITweakHelper class. Any other
// placement does nothing (the pre-2.0 overlay mode is gone).

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>

// Version markers (LC-Dylib-Catalog convention): used C strings so
// the literals survive dead-strip/optimization and stay scannable.
__attribute__((used, section("__TEXT,__cstring")))
static const char kLCSourcesPlusVersionMarker[] = "LCPluginVersion=2.1.0";
__attribute__((used, section("__TEXT,__cstring")))
static const char kLCSourcesPlusBuildMarker[] = "LCPluginBuild=1";

extern UIViewController *LCSourcesPlusAddOnTabViewController(void);
extern void LCSourcesPlusStart(void);

@interface LCUITweakHelper : NSObject
+ (void)registerTabBarItem:(UIViewController * (^)(void))vcBuilder
                       tag:(NSString *)tag
                tabBarText:(NSString *)tabBarText
         tabBarSystemImage:(NSString *)tabBarSystemImage;
@end

static BOOL LCSourcesPlusIsPrimaryLiveContainer(void) {
    NSArray *urlTypes = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"];
    for (NSDictionary *urlType in urlTypes) {
        for (NSString *scheme in urlType[@"CFBundleURLSchemes"]) {
            if ([scheme isEqualToString:@"livecontainer"]) return YES;
        }
    }
    return NO;
}

__attribute__((constructor))
static void LCSourcesPlusConstructor(void) {
    Dl_info info;
    if (!dladdr((const void *)&LCSourcesPlusConstructor, &info) || !info.dli_fname) return;
    NSString *parent = [@(info.dli_fname).stringByDeletingLastPathComponent lastPathComponent];
    if (![parent isEqualToString:@"UIAddOns"]) return;
    Class helper = NSClassFromString(@"LCUITweakHelper");
    if (!helper || !LCSourcesPlusIsPrimaryLiveContainer()) return;
    NSString *language = NSLocale.preferredLanguages.firstObject ?: @"";
    [helper registerTabBarItem:^UIViewController *{
        return LCSourcesPlusAddOnTabViewController();
    } tag:@"sourcesplus"
     tabBarText:[language hasPrefix:@"zh"] ? @"源+" : @"Sources+"
     tabBarSystemImage:@"square.grid.2x2"];
    // Start the data layer now so the update badge is set even
    // before the tab is first opened (or while it is hidden).
    dispatch_async(dispatch_get_main_queue(), ^{
        LCSourcesPlusStart();
    });
}

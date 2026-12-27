// Entry point for the dylib edition.
//
// Two placements, decided by this file's own path at load time:
//
// - Tweaks/UIAddOns (LiveContainer nightly Add-on): register a
//   dedicated "源+ / Sources+" tab through the host's runtime
//   LCUITweakHelper class. No developer-mode toggle needed.
//
// - Anywhere else (global tweak, stable LiveContainer): the
//   existing overlay on the native Sources tab, via the Swift
//   coordinator. If an enabled copy of this same dylib also sits
//   in UIAddOns, this copy exits so the two never run together
//   (TweakLoader loads global tweaks before UIAddOns, so the
//   check is by file presence, not by registration state).
//
// In guest apps the Swift side returns immediately unless the
// host process is LiveContainer itself.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>

extern void LCSourcesPluginDylibStart(void);
extern UIViewController *LCSourcesPluginAddOnTabViewController(void);

// Declared locally; resolved at runtime so stable LiveContainer
// (which has no such class) simply takes the overlay path.
@interface LCUITweakHelper : NSObject
+ (void)registerTabBarItem:(UIViewController * (^)(void))vcBuilder
                       tag:(NSString *)tag
                tabBarText:(NSString *)tabBarText
         tabBarSystemImage:(NSString *)tabBarSystemImage;
@end

static BOOL LCSourcesPlusIsPrimaryLiveContainer(void) {
    // The primary instance owns the "livecontainer" URL scheme;
    // LC2/LC3 use livecontainer2/3. Source data lives in the
    // primary, so the tab registers there only (same rule the
    // built-in source add-on uses).
    NSArray *urlTypes = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"];
    for (NSDictionary *urlType in urlTypes) {
        for (NSString *scheme in urlType[@"CFBundleURLSchemes"]) {
            if ([scheme isEqualToString:@"livecontainer"]) {
                return YES;
            }
        }
    }
    return NO;
}

__attribute__((constructor))
static void LCSourcesPluginDylibConstructor(void) {
    Dl_info info;
    NSString *ownPath = nil;
    if (dladdr((const void *)&LCSourcesPluginDylibConstructor, &info) && info.dli_fname) {
        ownPath = @(info.dli_fname);
    }
    NSString *parentFolder = ownPath.stringByDeletingLastPathComponent.lastPathComponent;
    BOOL isAddOnPlacement = [parentFolder isEqualToString:@"UIAddOns"];

    if (isAddOnPlacement) {
        Class helper = NSClassFromString(@"LCUITweakHelper");
        if (helper && LCSourcesPlusIsPrimaryLiveContainer()) {
            NSString *language = NSLocale.preferredLanguages.firstObject ?: @"";
            BOOL chinese = [language hasPrefix:@"zh"];
            [helper registerTabBarItem:^UIViewController *{
                return LCSourcesPluginAddOnTabViewController();
            } tag:@"sourcesplus"
             tabBarText:chinese ? @"源+" : @"Sources+"
      tabBarSystemImage:@"square.grid.2x2"];
        }
        return;
    }

    // Overlay placement: stand down if an enabled add-on copy of
    // this same file exists, so tab + overlay never run together.
    // A ".disabled" copy does not count; disabling the add-on
    // hands control back to the overlay automatically.
    if (ownPath.length > 0) {
        NSString *documents = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *addOnCopy = [[documents
            stringByAppendingPathComponent:@"Tweaks/UIAddOns"]
            stringByAppendingPathComponent:ownPath.lastPathComponent];
        if ([NSFileManager.defaultManager fileExistsAtPath:addOnCopy]) {
            return;
        }
    }

    LCSourcesPluginDylibStart();
}

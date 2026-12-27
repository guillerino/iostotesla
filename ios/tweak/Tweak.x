// TeslaCastHelper — Optional lightweight SpringBoard tweak for Dopamine RootHide
// Keeps the screen awake ONLY while /var/tmp/teslacast_keepawake.on exists.
// 100% reversible: remove the flag file or uninstall the package to restore default auto-lock.

#import <Foundation/Foundation.h>
#import <unistd.h>
#import <roothide.h>

static BOOL isKeepAwakeFlagSet(void) {
    return access(jbroot("/var/tmp/teslacast_keepawake.on"), F_OK) == 0;
}

%hook SBIdleTimerGlobalCoordinator
- (BOOL)isIdleTimerDisabled {
    if (isKeepAwakeFlagSet()) return YES;
    return %orig;
}
%end

%hook SBBacklightController
- (void)_startFadeOutAnimationFromLockSource:(int)source {
    if (isKeepAwakeFlagSet()) return;
    %orig;
}
%end

%ctor {
    NSLog(@"[TeslaCastHelper] Loaded into SpringBoard (keepAwake=%d)", isKeepAwakeFlagSet());
}

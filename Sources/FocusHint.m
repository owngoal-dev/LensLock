// LensLock: the yellow AE/AF lock badge doubles as the "closest focus" hint.
//
// The camera exposes no subject distance, only the lensPosition of the virtual
// camera device (0.0 at the active lens's closest focusing distance, 1.0 at
// infinity) and each lens's minimumFocusDistance. The active lens has reached
// its limit (20 mm ultra wide, 200 mm wide, 600 mm telephoto on this device)
// when autofocus has settled and lensPosition sits at 0.
//
// CameraUI creates and shows CAMFocusLockBadge inside CAMBadgeTray only when
// -[CAMViewfinderViewController _shouldHideFocusAndExposureLockBadgeForGraphConfiguration:]
// returns NO. While the active lens rests at its near stop and the user has not
// locked AE/AF, that predicate returns NO so CameraUI creates, embeds, lays out
// and animates its own badge, and -[CAMFocusLockBadge _updateText] supplies our
// warning text; recording or a real AE/AF lock takes precedence.
#import "LensLock.h"

static const float LLLensLimitPosition = 0.03f;          // lensPosition at or below this is the near stop
static const CFTimeInterval LLLimitHold = 0.5;           // seconds the lens must rest at the stop
static const CFTimeInterval LLFocusPollInterval = 0.15;
static const CFTimeInterval LLStartupGrace = 1.2;        // lets initial AF settle on launch/foreground

static BOOL LLNearLimit;            // the active lens rests at its near stop
static BOOL LLNearLimitShown;       // the badge currently carries our text
static BOOL LLPreparingNearHint;    // inside a badge update that may create the badge for us
static NSInteger LLNearLimitOverride = -1;   // -1 automatic, 0 forced off, 1 forced on (debug)
static __weak UIView *LLNearBadge;
static CFTimeInterval LLLimitSince;
static CFTimeInterval LLFocusGraceUntil;
static NSTimer *LLFocusTimer;

static BOOL (*OriginalShouldHideFocusBadge)(id, SEL, id);
static void (*OriginalUpdateFocusBadge)(id, SEL, BOOL);
static void (*OriginalUpdateBadgeVisibility)(id, SEL, BOOL);
static void (*OriginalBadgeUpdateText)(id, SEL);

#pragma mark - Badge queries

static id LLBadgeTray(UIViewController *viewfinder) {
    return LLObj(LLObj(viewfinder, @selector(_fullscreenViewfinder)), @selector(badgeTray));
}

UIView *LLCurrentFocusLockBadge(UIViewController *viewfinder) {
    UIView *badge = LLObj(LLBadgeTray(viewfinder), @selector(focusLockBadge));
    if (badge == nil) {
        badge = LLObj(viewfinder, @selector(_focusAndExposureLockBadge));
    }
    return badge;
}

static BOOL LLSystemFocusBadgeActive(UIViewController *viewfinder) {
    id preview = LLObj(viewfinder, @selector(_previewViewController));
    return LLBool(preview, @selector(isFocusLockedByUser))
        || LLBool(preview, @selector(isExposureLockedByUser))
        || LLBool(preview, @selector(isFocusLockedOnCinematicSubject))
        || LLBool(preview, @selector(isFocusAndExposureExternallyLocked));
}

static BOOL LLWantNearHint(UIViewController *viewfinder, id graphConfiguration) {
    if (!LLNearLimit || viewfinder == nil) {
        return NO;
    }
    if (LLSystemFocusBadgeActive(viewfinder) || LLBool(viewfinder, @selector(isRecording))) {
        return NO;
    }
    if (LLBool(viewfinder, @selector(_isTransitioningToCreativeCamera))) {
        return NO;
    }
    if (graphConfiguration != nil && LLBoolObj(viewfinder, @selector(_shouldHideBadgesForGraphConfiguration:), graphConfiguration)) {
        return NO;
    }
    return YES;
}

static NSString *LLNearBadgeText(void) {
    return LLLocalized(@"过近，可能失焦", @"May be out of focus");
}

static void LLSyncNearBadge(UIViewController *viewfinder) {
    id graphConfig = LLObj(viewfinder, @selector(_currentGraphConfiguration));
    BOOL want = LLWantNearHint(viewfinder, graphConfig);
    UIView *badge = LLCurrentFocusLockBadge(viewfinder);
    BOOL wasShown = LLNearLimitShown;
    BOOL changed = (want != wasShown) || (want && badge != nil && LLNearBadge != badge);
    LLNearLimitShown = want && (badge != nil);
    LLNearBadge = LLNearLimitShown ? badge : nil;
    if (badge != nil && (LLNearLimitShown || changed)) {
        ((void (*)(id, SEL))objc_msgSend)(badge, @selector(_updateText));
        LLCall(badge, @selector(invalidateIntrinsicContentSize));
        id tray = LLBadgeTray(viewfinder);
        if (tray != nil) {
            LLCallObj(tray, @selector(badgeViewDidChangeIntrinsicContentSize:), badge);
        }
    }
    if (LLNearLimitShown && !wasShown) {
        os_log(LLLog(), "focus hint shown");
    } else if (!LLNearLimitShown && wasShown) {
        os_log(LLLog(), "focus hint hidden");
    }
#if APELIN_CONFIGURATION_DEBUG
    if (changed) {
        id tray = LLBadgeTray(viewfinder);
        LLDebugTrace(@"focus badge sync: near %d want %d shown %d badge %@ alpha %.2f visible %lu text %@",
                     LLNearLimit, want, LLNearLimitShown, badge ? @"yes" : @"nil",
                     badge ? badge.alpha : -1.0, (unsigned long)LLLong(tray, @selector(visibleBadges)),
                     LLObj(badge, @selector(_text)) ?: @"-");
    }
#endif
}

#pragma mark - Hooks

static BOOL HookedShouldHideFocusBadge(UIViewController *self, SEL _cmd, id graphConfiguration) {
    BOOL hide = OriginalShouldHideFocusBadge(self, _cmd, graphConfiguration);
    if (!hide) {
        return NO;
    }
    if (LLWantNearHint(self, graphConfiguration)) {
        return NO;
    }
    return YES;
}

static void HookedUpdateFocusBadge(UIViewController *self, SEL _cmd, BOOL animated) {
    id graphConfig = LLObj(self, @selector(_currentGraphConfiguration));
    BOOL want = LLWantNearHint(self, graphConfig);
    if (!want) {
        LLNearLimitShown = NO;
        LLNearBadge = nil;
    } else if (LLBadgeTray(self) == nil && LLCurrentFocusLockBadge(self) == nil) {
        LLCall(self, @selector(_createFocusAndExposureLockBadgeIfNecessary));
    }
    LLPreparingNearHint = want;
    OriginalUpdateFocusBadge(self, _cmd, animated);
    LLPreparingNearHint = NO;
    LLSyncNearBadge(self);
}

static void HookedUpdateBadgeVisibility(UIViewController *self, SEL _cmd, BOOL animated) {
    id graphConfig = LLObj(self, @selector(_currentGraphConfiguration));
    BOOL want = LLWantNearHint(self, graphConfig);
    if (!want) {
        LLNearLimitShown = NO;
        LLNearBadge = nil;
    }
    LLPreparingNearHint = want;
    OriginalUpdateBadgeVisibility(self, _cmd, animated);
    LLPreparingNearHint = NO;
    LLSyncNearBadge(self);
}

static void HookedBadgeUpdateText(UIView *self, SEL _cmd) {
    UIView *viewfinderBadge = LLCurrentFocusLockBadge(LLViewfinder);
    BOOL isViewfinderBadge = (self == LLNearBadge)
        || (LLNearLimitShown && self == viewfinderBadge)
        || (LLPreparingNearHint && (viewfinderBadge == nil || self == viewfinderBadge));
    if (isViewfinderBadge && (LLNearLimitShown || LLPreparingNearHint)) {
        LLCallObj(self, @selector(_setText:), LLNearBadgeText());
        return;
    }
    OriginalBadgeUpdateText(self, _cmd);
}

#pragma mark - Polling the lens

static void LLSetNearLimit(BOOL near, AVCaptureDevice *device, float position) {
    if (near == LLNearLimit) {
        return;
    }
    LLNearLimit = near;
#if APELIN_CONFIGURATION_DEBUG
    LLDebugTrace(@"near-limit %@ device %@ pos %.3f", near ? @"on" : @"off", device.deviceType ?: @"-", position);
#endif
    os_log(LLLog(), "focus near-limit %{public}s lens %{public}@ position %.3f minDistance %ld",
           near ? "on" : "off", device.deviceType ?: @"-", position,
           device ? LLLong(device, @selector(minimumFocusDistance)) : 0L);
    LLCallBool(LLViewfinder, @selector(_updateFocusAndExposureLockBadgeAnimated:), YES);
}

static void LLFocusTick(void) {
    UIViewController *viewfinder = LLViewfinder;
    if (viewfinder == nil) {
        return;
    }
    if (LLNearLimitOverride >= 0) {
        LLSetNearLimit(LLNearLimitOverride == 1, nil, -1);
        return;
    }
    id engine = LLCaptureEngine ?: LLObj(LLObj(viewfinder, @selector(_captureController)), @selector(_captureEngine));
    if (engine != nil) {
        LLCaptureEngine = engine;
    }
    AVCaptureDevice *virtualDevice = LLObj(engine, @selector(currentCameraDevice));
    AVCaptureDevice *device = virtualDevice;
    if (@available(iOS 15.0, *)) {
        device = device.activePrimaryConstituentDevice ?: device;
    }
    // lensPosition and isAdjustingFocus are live only on the virtual device;
    // the constituent device object keeps reporting its values from the day it
    // was made (position 1.0, not adjusting).
    BOOL limited = NO;
    float position = -1;
    BOOL adjusting = NO;
    BOOL recording = LLBool(viewfinder, @selector(isRecording));
    if (virtualDevice != nil && !recording) {
        position = virtualDevice.lensPosition;
        adjusting = virtualDevice.isAdjustingFocus;
        limited = position <= LLLensLimitPosition && !adjusting;
    }
#if APELIN_CONFIGURATION_DEBUG
    static float lastPosition = -2;
    static BOOL lastAdjusting = NO;
    static BOOL lastValid = NO;
    BOOL valid = device != nil;
    if (valid != lastValid || fabsf(position - lastPosition) > 0.01f || adjusting != lastAdjusting) {
        lastPosition = position;
        lastAdjusting = adjusting;
        lastValid = valid;
        os_log(LLLog(), "focus tick %{public}@ position %.3f adjusting %d minDistance %ld",
               device.deviceType ?: @"-", position, adjusting, device ? LLLong(device, @selector(minimumFocusDistance)) : 0L);
        LLDebugTrace(@"tick %@ pos %.3f adj %d zoom %.2f recording %d", device.deviceType ?: @"-", position, adjusting,
                     virtualDevice.videoZoomFactor, recording);
    }
#endif
    CFTimeInterval now = CACurrentMediaTime();
    if (recording || now < LLFocusGraceUntil) {
        LLLimitSince = 0;
        LLSetNearLimit(NO, device, position);
        return;
    }
    if (limited) {
        if (LLLimitSince == 0) {
            LLLimitSince = now;
        }
    } else {
        LLLimitSince = 0;
    }
    LLSetNearLimit(limited && (now - LLLimitSince) >= LLLimitHold, device, position);
}

void LLResetFocusGracePeriod(void) {
    LLFocusGraceUntil = CACurrentMediaTime() + LLStartupGrace;
    LLLimitSince = 0;
}

void LLStartFocusPolling(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LLStartFocusPolling(); });
        return;
    }
    if (LLFocusTimer != nil) {
        return;
    }
    LLResetFocusGracePeriod();
    LLFocusTimer = [NSTimer timerWithTimeInterval:LLFocusPollInterval repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        LLFocusTick();
    }];
    [[NSRunLoop mainRunLoop] addTimer:LLFocusTimer forMode:NSRunLoopCommonModes];
    os_log(LLLog(), "focus polling started");
}

void LLDebugSetNearLimit(NSInteger state) {
    LLNearLimitOverride = state;
    if (state >= 0) {
        LLSetNearLimit(state == 1, nil, -1);
    }
}

BOOL LLNearLimitState(void) {
    return LLNearLimit;
}

BOOL LLNearLimitShownState(void) {
    return LLNearLimitShown;
}

#pragma mark - Installation

void LLInstallFocusHooks(void) {
    Class viewfinder = objc_getClass("CAMViewfinderViewController");
    LLHook(viewfinder, @selector(_shouldHideFocusAndExposureLockBadgeForGraphConfiguration:), (IMP)HookedShouldHideFocusBadge, (IMP *)&OriginalShouldHideFocusBadge);
    LLHook(viewfinder, @selector(_updateFocusAndExposureLockBadgeAnimated:), (IMP)HookedUpdateFocusBadge, (IMP *)&OriginalUpdateFocusBadge);
    LLHook(viewfinder, @selector(_updateBadgeVisibilityAnimated:), (IMP)HookedUpdateBadgeVisibility, (IMP *)&OriginalUpdateBadgeVisibility);

    Class badge = objc_getClass("CAMFocusLockBadge");
    LLHook(badge, @selector(_updateText), (IMP)HookedBadgeUpdateText, (IMP *)&OriginalBadgeUpdateText);
}

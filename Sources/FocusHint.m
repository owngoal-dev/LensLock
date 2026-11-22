// LensLock: the yellow AE/AF lock badge doubles as the "closest focus" hint.
//
// The camera exposes no subject distance, only the lensPosition of the virtual
// camera device (0.0 at the active lens's closest focusing distance, 1.0 at
// infinity) and each lens's minimumFocusDistance. The active lens has reached
// its limit (20 mm ultra wide, 200 mm wide, 600 mm telephoto on this device)
// when autofocus has settled and lensPosition sits at 0. While that holds, the
// focus lock badge shows our text instead of the system's, through the badge
// tray's own visibility mask, so it is laid out like any other badge; recording
// suspends the hint.
#import "LensLock.h"

static const float LLLensLimitPosition = 0.03;           // lensPosition at or below this is the near stop
static const CFTimeInterval LLLimitHold = 0.6;           // seconds the lens must rest at the stop
static const CFTimeInterval LLFocusPollInterval = 0.25;

static BOOL LLNearLimit;            // the active lens rests at its near stop
static BOOL LLNearLimitShown;       // the badge carries our text
static NSInteger LLNearLimitOverride = -1;   // -1 automatic, 0 forced off, 1 forced on (debug)
static __weak UIView *LLNearBadge;  // the badge we took over
static unsigned long LLNearBadgeBit;
static CFTimeInterval LLLimitSince;
static NSTimer *LLFocusTimer;

static long (*OriginalBadgeType)(id, SEL);

#pragma mark - Badge tray

static id LLBadgeTray(UIViewController *viewfinder) {
    return LLObj(LLObj(viewfinder, @selector(_fullscreenViewfinder)), @selector(badgeTray));
}

UIView *LLCurrentFocusLockBadge(UIViewController *viewfinder) {
    UIView *badge = LLObj(viewfinder, @selector(_focusAndExposureLockBadge));
    if (badge == nil) {
        badge = LLObj(LLObj(LLObj(viewfinder, @selector(_fullscreenViewfinder)), @selector(badgeTray)), @selector(focusLockBadge));
    }
    return badge;
}

// The tray shows badges through a bitmask of badge types; a badge's bit is the
// key it is stored under in the tray's badge map.
static unsigned long LLBitForBadge(id tray, UIView *badge) {
    NSDictionary *map = LLObj(tray, @selector(_badgeMap));
    for (id key in map) {
        if (map[key] == badge) {
            return [key unsignedLongValue];
        }
    }
    return 0;
}

static void LLTrayShowBit(id tray, unsigned long bit, BOOL on, BOOL animated) {
    unsigned long visible = (unsigned long)LLLong(tray, @selector(visibleBadges));
    unsigned long wanted = on ? (visible | bit) : (visible & ~bit);
    if (wanted != visible) {
        ((void (*)(id, SEL, unsigned long, BOOL))objc_msgSend)(tray, @selector(setVisibleBadges:animated:), wanted, animated);
    }
}

static void HookedBadgeUpdateText(UIView *self, SEL _cmd);

static NSString *LLNearBadgeText(void) {
    return LLLocalized(@"过近，可能失焦", @"May be out of focus");
}

// Runs after the camera has rendered the badge for its own state.
static void LLApplyNearBadge(UIViewController *viewfinder, BOOL animated) {
    UIView *badge = LLCurrentFocusLockBadge(viewfinder);
    id tray = LLBadgeTray(viewfinder);
    BOOL systemShowing = OriginalBadgeType != NULL && OriginalBadgeType(viewfinder, @selector(_focusAndExposureLockBadgeTypeForCurrentState)) != 0;
    BOOL want = LLNearLimit && !systemShowing && badge != nil && !LLBool(viewfinder, @selector(isRecording));
    if (want) {
        if (!LLNearLimitShown) {
            LLNearLimitShown = YES;
            LLNearBadge = badge;
            if (tray != nil && LLNearBadgeBit == 0) {
                LLNearBadgeBit = LLBitForBadge(tray, badge);
            }
            os_log(LLLog(), "focus hint shown (badge bit %lu)", LLNearBadgeBit);
        }
        if (tray != nil && LLNearBadgeBit != 0) {
            LLTrayShowBit(tray, LLNearBadgeBit, YES, animated);
        } else {
            // No tray bit known: show it where it is.
            badge.hidden = NO;
            [UIView animateWithDuration:(animated ? 0.2 : 0) animations:^{ badge.alpha = 1; }];
        }
        HookedBadgeUpdateText(badge, @selector(_updateText));
        LLCall(badge, @selector(invalidateIntrinsicContentSize));
        if (tray != nil) {
            LLCallObj(tray, @selector(badgeViewDidChangeIntrinsicContentSize:), badge);
        }
        return;
    }
    if (LLNearLimitShown) {
        LLNearLimitShown = NO;
        os_log(LLLog(), "focus hint hidden (system badge %d)", systemShowing);
        if (!systemShowing) {
            if (tray != nil && LLNearBadgeBit != 0) {
                LLTrayShowBit(tray, LLNearBadgeBit, NO, animated);
            } else {
                [UIView animateWithDuration:(animated ? 0.2 : 0) animations:^{ badge.alpha = 0; }];
            }
        }
        // Back to the system's text for whatever it shows next.
        ((void (*)(id, SEL))objc_msgSend)(badge, @selector(_updateText));
    }
}

static void (*OriginalUpdateFocusBadge)(id, SEL, BOOL);

static void HookedUpdateFocusBadge(UIViewController *self, SEL _cmd, BOOL animated) {
    // Let the system render its own state first; ours is applied on top.
    LLNearLimitShown = NO;
    OriginalUpdateFocusBadge(self, _cmd, animated);
    LLApplyNearBadge(self, animated);
}

// The camera makes the badge only the first time it has something to say, so
// while the lens rests at its near stop the state reads as a full AE/AF lock:
// the camera then creates, lays out and shows its own badge, whose text ours
// replaces (HookedBadgeUpdateText). The type is only a key for that text; it
// is replaced before the badge is seen.
static const long LLNearBadgeType = 3;
static long (*OriginalBadgeType)(id, SEL);

static long HookedBadgeType(id self, SEL _cmd) {
    long type = OriginalBadgeType(self, _cmd);
    if (type == 0 && LLNearLimit) {
        return LLNearBadgeType;
    }
    return type;
}

static void (*OriginalBadgeUpdateText)(id, SEL);

static void HookedBadgeUpdateText(UIView *self, SEL _cmd) {
    if (LLNearLimitShown && self == LLNearBadge) {
        LLCallObj(self, @selector(_setText:), LLNearBadgeText());
        return;
    }
    OriginalBadgeUpdateText(self, _cmd);
}

// Other badges coming and going must not drop our bit.
static void (*OriginalTraySetVisible)(id, SEL, unsigned long);
static void (*OriginalTraySetVisibleAnimated)(id, SEL, unsigned long, BOOL);

static void HookedTraySetVisible(id self, SEL _cmd, unsigned long visible) {
    if (LLNearLimitShown && LLNearBadgeBit != 0) {
        visible |= LLNearBadgeBit;
    }
    OriginalTraySetVisible(self, _cmd, visible);
}

static void HookedTraySetVisibleAnimated(id self, SEL _cmd, unsigned long visible, BOOL animated) {
    if (LLNearLimitShown && LLNearBadgeBit != 0) {
        visible |= LLNearBadgeBit;
    }
    OriginalTraySetVisibleAnimated(self, _cmd, visible, animated);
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
    if (virtualDevice != nil && !LLBool(viewfinder, @selector(isRecording))) {
        position = virtualDevice.lensPosition;
        adjusting = virtualDevice.isAdjustingFocus;
        limited = position <= LLLensLimitPosition && !adjusting;
    }
#if APELIN_CONFIGURATION_DEBUG
// Debug builds: every change of the lens position or AF state is traced, so a
// hunt can be read back after the fact.
static float lastPosition = -2;
static BOOL lastAdjusting = NO;
static BOOL lastValid = NO;
BOOL valid = device != nil;
if (valid != lastValid || fabsf(position - lastPosition) > 0.01 || adjusting != lastAdjusting) {
    lastPosition = position;
    lastAdjusting = adjusting;
    lastValid = valid;
    os_log(LLLog(), "focus tick %{public}@ position %.3f adjusting %d minDistance %ld",
           device.deviceType ?: @"-", position, adjusting, device ? LLLong(device, @selector(minimumFocusDistance)) : 0L);
    LLDebugTrace(@"tick %@ pos %.3f adj %d zoom %.2f recording %d", device.deviceType ?: @"-", position, adjusting,
                 virtualDevice.videoZoomFactor, LLBool(viewfinder, @selector(isRecording)));
}
#endif
    CFTimeInterval now = CACurrentMediaTime();
    if (limited) {
        if (LLLimitSince == 0) {
            LLLimitSince = now;
        }
    } else {
        LLLimitSince = 0;
    }
    LLSetNearLimit(limited && (now - LLLimitSince) >= LLLimitHold, device, position);
}

void LLStartFocusPolling(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LLStartFocusPolling(); });
        return;
    }
    if (LLFocusTimer != nil) {
        return;
    }
    LLFocusTimer = [NSTimer timerWithTimeInterval:LLFocusPollInterval repeats:YES block:^(NSTimer *timer) {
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
    LLHook(viewfinder, @selector(_updateFocusAndExposureLockBadgeAnimated:), (IMP)HookedUpdateFocusBadge, (IMP *)&OriginalUpdateFocusBadge);
    LLHook(viewfinder, @selector(_focusAndExposureLockBadgeTypeForCurrentState), (IMP)HookedBadgeType, (IMP *)&OriginalBadgeType);

    Class badge = objc_getClass("CAMFocusLockBadge");
    LLHook(badge, @selector(_updateText), (IMP)HookedBadgeUpdateText, (IMP *)&OriginalBadgeUpdateText);

    Class tray = objc_getClass("CAMBadgeTray");
    LLHook(tray, @selector(setVisibleBadges:), (IMP)HookedTraySetVisible, (IMP *)&OriginalTraySetVisible);
    LLHook(tray, @selector(setVisibleBadges:animated:), (IMP)HookedTraySetVisibleAnimated, (IMP *)&OriginalTraySetVisibleAnimated);
}

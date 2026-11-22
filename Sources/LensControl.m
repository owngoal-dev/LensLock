// LensLock: keeps the back camera on the lens the selected zoom factor names.
//
// The camera never chooses a lens itself: AVCaptureFigVideoDevice does, from
// its fallback list and switching behaviour. Locked, the fallback list is empty
// and switching is Restricted with no conditions, so only the zoom factor picks
// the lens (<1x ultra wide, 1x-3x wide, >=3x telephoto). Unlocked, whatever the
// camera asked for is restored, minus the ultra wide fallback that auto macro
// uses, so macro stays off either way.
#import "LensLock.h"

BOOL LLLensLocked = YES;
BOOL LLDeviceSwitchable = NO;
__weak UIViewController *LLViewfinder;
__weak id LLCaptureEngine;

static char kRequestedFallbackKey;
static char kRequestedBehaviorKey;
static char kRequestedRecordingBehaviorKey;

static void (*OriginalSetFallback)(id self, SEL _cmd, NSArray *devices);
static int (*OriginalPrivateSetFallback)(id self, SEL _cmd, NSArray *devices);
static void (*OriginalSetSwitching)(id self, SEL _cmd, long behavior, unsigned long conditions);
static void (*OriginalSetRecordingSwitching)(id self, SEL _cmd, long behavior, unsigned long conditions);
static void (*OriginalStartRecording)(id self, SEL _cmd, NSURL *url, id delegate);
static BOOL (*OriginalShouldShowMacroButton)(id self, SEL _cmd, id graphConfiguration);
static void (*OriginalMacroSetHidden)(id self, SEL _cmd, BOOL hidden);
static void (*OriginalMacroSetAlpha)(id self, SEL _cmd, CGFloat alpha);
static void (*OriginalMacroLayout)(id self, SEL _cmd);
static void (*OriginalWillEnterForeground)(id self, SEL _cmd, id notification);
static void (*OriginalDidChangeGraph)(id self, SEL _cmd, id controller, id graph, id desired, int requestID);
static void (*OriginalDidStartRunning)(id self, SEL _cmd, id controller);
static void (*OriginalViewDidAppear)(id self, SEL _cmd, BOOL animated);

static BOOL LLDeviceSupportsSwitching(AVCaptureDevice *device) {
    if (device == nil || ![device respondsToSelector:@selector(primaryConstituentDeviceSwitchingBehavior)]) {
        return NO;
    }
    if (@available(iOS 15.0, *)) {
        return device.primaryConstituentDeviceSwitchingBehavior != AVCapturePrimaryConstituentDeviceSwitchingBehaviorUnsupported;
    }
    return NO;
}

static NSArray *LLWithoutUltraWide(NSArray *devices) API_AVAILABLE(ios(15.0)) {
    NSMutableArray *kept = [NSMutableArray array];
    for (AVCaptureDevice *device in devices) {
        if (![device.deviceType isEqualToString:AVCaptureDeviceTypeBuiltInUltraWideCamera]) {
            [kept addObject:device];
        }
    }
    return kept;
}

// The public setter records what the camera asked for, so unlocking can give
// it back; every path (the public setter, depth delivery) ends in the private
// setter, which drops what the lock forbids.
static void HookedSetFallback(AVCaptureDevice *self, SEL _cmd, NSArray *devices) {
    objc_setAssociatedObject(self, &kRequestedFallbackKey, devices, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (@available(iOS 15.0, *)) {
        OriginalSetFallback(self, _cmd, LLLensLocked ? @[] : LLWithoutUltraWide(devices ?: @[]));
        return;
    }
    OriginalSetFallback(self, _cmd, devices);
}

static int HookedPrivateSetFallback(AVCaptureDevice *self, SEL _cmd, NSArray *devices) {
    if (@available(iOS 15.0, *)) {
        NSArray *applied = LLLensLocked ? @[] : LLWithoutUltraWide(devices ?: @[]);
        os_log(LLLog(), "fallback asked %lu applied %lu locked %d", (unsigned long)devices.count, (unsigned long)applied.count, LLLensLocked);
        return OriginalPrivateSetFallback(self, _cmd, applied);
    }
    return OriginalPrivateSetFallback(self, _cmd, devices);
}

static void HookedSetSwitching(AVCaptureDevice *self, SEL _cmd, long behavior, unsigned long conditions) {
    NSArray *requested = @[@(behavior), @(conditions)];
    objc_setAssociatedObject(self, &kRequestedBehaviorKey, requested, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (LLLensLocked && behavior != 0) {
        os_log(LLLog(), "switching requested %ld/%lu applied restricted/none", behavior, conditions);
        OriginalSetSwitching(self, _cmd, 2, 0);
        return;
    }
    OriginalSetSwitching(self, _cmd, behavior, conditions);
}

static void HookedSetRecordingSwitching(AVCaptureMovieFileOutput *self, SEL _cmd, long behavior, unsigned long conditions) {
    objc_setAssociatedObject(self, &kRequestedRecordingBehaviorKey, @[@(behavior), @(conditions)], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (LLLensLocked && behavior != 0) {
        OriginalSetRecordingSwitching(self, _cmd, 2, 0);
        return;
    }
    OriginalSetRecordingSwitching(self, _cmd, behavior, conditions);
}

static void HookedStartRecording(AVCaptureMovieFileOutput *self, SEL _cmd, NSURL *url, id delegate) {
    if (@available(iOS 15.0, *)) {
        @try {
            if (self.primaryConstituentDeviceSwitchingBehaviorForRecording != AVCapturePrimaryConstituentDeviceSwitchingBehaviorUnsupported) {
                if (LLLensLocked) {
                    [self setPrimaryConstituentDeviceSwitchingBehaviorForRecording:AVCapturePrimaryConstituentDeviceSwitchingBehaviorRestricted
                                            restrictedSwitchingBehaviorConditions:AVCapturePrimaryConstituentDeviceRestrictedSwitchingBehaviorConditionNone];
                } else {
                    NSArray *requested = objc_getAssociatedObject(self, &kRequestedRecordingBehaviorKey);
                    if (requested.count == 2) {
                        [self setPrimaryConstituentDeviceSwitchingBehaviorForRecording:[requested[0] integerValue]
                                                restrictedSwitchingBehaviorConditions:[requested[1] unsignedIntegerValue]];
                    }
                }
            }
        } @catch (NSException *exception) {
            os_log_error(LLLog(), "recording switching setup threw %{public}@", exception.name);
        }
    }
    OriginalStartRecording(self, _cmd, url, delegate);
}

// Must run on the capture session queue.
static void LLApplyToDevice(AVCaptureDevice *device, NSString *reason) {
    if (@available(iOS 15.0, *)) {
        BOOL switchable = LLDeviceSupportsSwitching(device) && device.supportedFallbackPrimaryConstituentDevices.count > 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (LLDeviceSwitchable != switchable) {
                LLDeviceSwitchable = switchable;
                LLRefreshZoomLockIndicators(NO);
            }
        });
        if (!switchable) {
            return;
        }
        NSError *error = nil;
        if (![device lockForConfiguration:&error]) {
            os_log_error(LLLog(), "lockForConfiguration failed: %{public}@", error.localizedDescription);
            return;
        }
        @try {
            NSArray *requestedFallback = objc_getAssociatedObject(device, &kRequestedFallbackKey);
            [device setFallbackPrimaryConstituentDevices:requestedFallback ?: device.supportedFallbackPrimaryConstituentDevices];
            NSArray *requested = objc_getAssociatedObject(device, &kRequestedBehaviorKey);
            long behavior = requested ? [requested[0] longValue] : 1;
            unsigned long conditions = requested ? [requested[1] unsignedLongValue] : 0;
            // Through the hooked setter, which turns this into Restricted
            // with no conditions while locked.
            [device setPrimaryConstituentDeviceSwitchingBehavior:behavior restrictedSwitchingBehaviorConditions:conditions];
            if (LLLensLocked && !device.isRampingVideoZoom) {
                // Nudge the zoom past any equality guard so a 3x crop of the
                // wide camera re-selects the real telephoto lens immediately.
                CGFloat zoom = device.videoZoomFactor;
                CGFloat minZoom = device.minAvailableVideoZoomFactor;
                CGFloat maxZoom = device.maxAvailableVideoZoomFactor;
                CGFloat nudged = (zoom + 0.0002 <= maxZoom) ? (zoom + 0.0002) : MAX(minZoom, zoom - 0.0002);
                if (fabs(nudged - zoom) > 0.00001) {
                    device.videoZoomFactor = nudged;
                }
                device.videoZoomFactor = zoom;
            }
            os_log(LLLog(), "applied (%{public}@) locked %d type %{public}@ behavior %ld fallback %lu active %{public}@",
                   reason, LLLensLocked, device.deviceType, (long)device.primaryConstituentDeviceSwitchingBehavior,
                   (unsigned long)device.fallbackPrimaryConstituentDevices.count,
                   device.activePrimaryConstituentDevice.deviceType ?: @"-");
        } @catch (NSException *exception) {
            os_log_error(LLLog(), "apply threw %{public}@: %{public}@", exception.name, exception.reason);
        }
        [device unlockForConfiguration];
    }
}

static id LLEngine(void) {
    id engine = LLCaptureEngine;
    if (engine == nil) {
        engine = LLObj(LLObj(LLViewfinder, @selector(_captureController)), @selector(_captureEngine));
        LLCaptureEngine = engine;
    }
    return engine;
}

void LLApplyLensLockToCurrentDevice(NSString *reason) {
    id engine = LLEngine();
    dispatch_queue_t queue = LLObj(engine, @selector(_captureSessionQueue));
    if (engine == nil || queue == nil) {
        return;
    }
    dispatch_async(queue, ^{
        AVCaptureDevice *device = LLObj(engine, @selector(currentCameraDevice));
        LLApplyToDevice(device, reason);
    });
}

void LLSetLensLocked(BOOL locked, BOOL fromUser) {
    BOOL changed = (LLLensLocked != locked);
    LLLensLocked = locked;
    os_log(LLLog(), "lens %{public}s (%{public}s)", locked ? "locked" : "unlocked", fromUser ? "user" : "reset");
    LLApplyLensLockToCurrentDevice(fromUser ? @"user" : @"reset");
    if (changed || !fromUser) {
        LLRefreshZoomLockIndicators(fromUser);
    }
}

#pragma mark - Macro button

static BOOL HookedShouldShowMacroButton(id self, SEL _cmd, id graphConfiguration) {
    (void)self;
    (void)_cmd;
    (void)graphConfiguration;
    return NO;
}

static void HookedMacroSetHidden(UIView *self, SEL _cmd, BOOL hidden) {
    (void)hidden;
    OriginalMacroSetHidden(self, _cmd, YES);
}

static void HookedMacroSetAlpha(UIView *self, SEL _cmd, CGFloat alpha) {
    (void)alpha;
    OriginalMacroSetAlpha(self, _cmd, 0);
}

static void HookedMacroLayout(UIView *self, SEL _cmd) {
    OriginalMacroLayout(self, _cmd);
    if (!self.hidden) {
        OriginalMacroSetHidden(self, @selector(setHidden:), YES);
    }
    self.userInteractionEnabled = NO;
}

#pragma mark - Viewfinder lifecycle

static void HookedWillEnterForeground(id self, SEL _cmd, id notification) {
    OriginalWillEnterForeground(self, _cmd, notification);
    LLResetFocusGracePeriod();
    LLSetLensLocked(YES, NO);
}

static void HookedDidChangeGraph(id self, SEL _cmd, id controller, id graph, id desired, int requestID) {
    OriginalDidChangeGraph(self, _cmd, controller, graph, desired, requestID);
    LLViewfinder = self;
    LLApplyLensLockToCurrentDevice(@"graph");
    LLRefreshZoomLockIndicators(NO);
}

static void HookedDidStartRunning(id self, SEL _cmd, id controller) {
    OriginalDidStartRunning(self, _cmd, controller);
    LLViewfinder = self;
    LLResetFocusGracePeriod();
    LLApplyLensLockToCurrentDevice(@"running");
    LLEnsureSwipeVeto();
}

static void HookedViewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    OriginalViewDidAppear(self, _cmd, animated);
    LLViewfinder = self;
    LLRefreshZoomLockIndicators(NO);
    LLEnsureSwipeVeto();
    LLStartFocusPolling();
}

void LLInstallLensHooks(void) {
    Class figDevice = objc_getClass("AVCaptureFigVideoDevice");
    LLHook(figDevice, @selector(setFallbackPrimaryConstituentDevices:), (IMP)HookedSetFallback, (IMP *)&OriginalSetFallback);
    LLHook(figDevice, @selector(_setFallbackPrimaryConstituentDevices:), (IMP)HookedPrivateSetFallback, (IMP *)&OriginalPrivateSetFallback);
    LLHook(figDevice, @selector(setPrimaryConstituentDeviceSwitchingBehavior:restrictedSwitchingBehaviorConditions:),
           (IMP)HookedSetSwitching, (IMP *)&OriginalSetSwitching);

    Class movieOutput = objc_getClass("AVCaptureMovieFileOutput");
    LLHook(movieOutput, @selector(setPrimaryConstituentDeviceSwitchingBehaviorForRecording:restrictedSwitchingBehaviorConditions:),
           (IMP)HookedSetRecordingSwitching, (IMP *)&OriginalSetRecordingSwitching);
    LLHook(movieOutput, @selector(startRecordingToOutputFileURL:recordingDelegate:),
           (IMP)HookedStartRecording, (IMP *)&OriginalStartRecording);

    Class viewfinder = objc_getClass("CAMViewfinderViewController");
    LLHook(viewfinder, @selector(_shouldShowAutoMacroButtonForGraphConfiguration:), (IMP)HookedShouldShowMacroButton, (IMP *)&OriginalShouldShowMacroButton);
    LLHook(viewfinder, @selector(_handleApplicationWillEnterForeground:), (IMP)HookedWillEnterForeground, (IMP *)&OriginalWillEnterForeground);
    LLHook(viewfinder, @selector(captureController:didChangeToGraphConfiguration:forDesiredConfiguration:requestID:),
           (IMP)HookedDidChangeGraph, (IMP *)&OriginalDidChangeGraph);
    LLHook(viewfinder, @selector(captureControllerDidStartRunning:), (IMP)HookedDidStartRunning, (IMP *)&OriginalDidStartRunning);
    LLHook(viewfinder, @selector(viewDidAppear:), (IMP)HookedViewDidAppear, (IMP *)&OriginalViewDidAppear);

    Class macroButton = objc_getClass("CAMAutoMacroButton");
    LLHook(macroButton, @selector(setHidden:), (IMP)HookedMacroSetHidden, (IMP *)&OriginalMacroSetHidden);
    LLHook(macroButton, @selector(setAlpha:), (IMP)HookedMacroSetAlpha, (IMP *)&OriginalMacroSetAlpha);
    LLHook(macroButton, @selector(layoutSubviews), (IMP)HookedMacroLayout, (IMP *)&OriginalMacroLayout);
}

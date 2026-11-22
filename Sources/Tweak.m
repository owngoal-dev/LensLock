// SPDX-License-Identifier: MIT
// LensLock for the system Camera (com.apple.camera), including the camera
// opened from the Lock Screen, which iOS 17 runs as the same app.
//
// The build defines APELIN_PACKAGE_ID, APELIN_VERSION and APELIN_BUILD_ID as
// string literals on every compile.
#import "LensLock.h"
#import <dlfcn.h>
#import <notify.h>

os_log_t LLLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(APELIN_PACKAGE_ID, "tweak");
    });
    return log;
}

BOOL LLHook(Class cls, SEL sel, IMP replacement, IMP *original) {
    if (cls == Nil || class_getInstanceMethod(cls, sel) == NULL) {
        os_log_error(LLLog(), "missing hook target %{public}s %{public}s",
                     cls ? class_getName(cls) : "(nil class)", sel_getName(sel));
        return NO;
    }
    MSHookMessageEx(cls, sel, replacement, original);
    return YES;
}

#if APELIN_CONFIGURATION_DEBUG
// Appends a timestamped line to lenslock-trace.log in the app's tmp directory,
// so a focus hunt can be read back after the fact instead of only while the
// log is listened to. The file starts over once it passes 512 KB.
void LLDebugTrace(NSString *format, ...) {
    static NSString *path;
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"lenslock-trace.log"];
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"HH:mm:ss.SSS";
        NSFileManager *fm = NSFileManager.defaultManager;
        if ([fm attributesOfItemAtPath:path error:nil].fileSize > 512 * 1024) {
            [fm removeItemAtPath:path error:nil];
        }
        os_log(LLLog(), "trace file %{public}@ (tmp %{public}@)", path, NSTemporaryDirectory());
    });
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
        [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
    }
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (handle == nil) {
        static BOOL reported = NO;
        if (!reported) {
            reported = YES;
            os_log_error(LLLog(), "trace file not writable at %{public}@", path);
        }
        return;
    }
    [handle seekToEndOfFile];
    NSString *out = [NSString stringWithFormat:@"%@ %@\n", [formatter stringFromDate:NSDate.date], line];
    [handle writeData:[out dataUsingEncoding:NSUTF8StringEncoding]];
    [handle closeFile];
}

// Debug builds only: Darwin notifications to drive and inspect the tweak
// without touching the screen.
static void LLTraceLens(AVCaptureDevice *virtualDevice, AVCaptureDevice *lensDevice) {
    LLDebugTrace(@"lens %@ vpos %.3f vadj %d pos %.3f adj %d zoom %.2f focus %ld near %d shown %d locked %d recording %d",
                 lensDevice.deviceType ?: @"-", virtualDevice.lensPosition, virtualDevice.isAdjustingFocus,
                 lensDevice.lensPosition, lensDevice.isAdjustingFocus, virtualDevice.videoZoomFactor, (long)virtualDevice.focusMode,
                 LLNearLimitState(), LLNearLimitShownState(), LLLensLocked, LLBool(LLViewfinder, @selector(isRecording)));
}

static void LLLogState(void) {
    id engine = LLObj(LLObj(LLViewfinder, @selector(_captureController)), @selector(_captureEngine));
    AVCaptureDevice *device = LLObj(engine, @selector(currentCameraDevice));
    UIView *zoom = LLObj(LLViewfinder, @selector(_zoomControl));
    UIView *badge = LLCurrentFocusLockBadge(LLViewfinder);
    UIView *fullscreen = LLObj(LLViewfinder, @selector(_fullscreenViewfinder));
    id macro = LLObj(fullscreen ?: LLObj(LLViewfinder, @selector(viewfinderView)), @selector(autoMacroButton));
    if (@available(iOS 15.0, *)) {
        os_log(LLLog(), "state locked %d switchable %d device %{public}@ active %{public}@ behavior %ld conditions %lu fallback %lu zoom %.2f lens %.3f adj %d macroButton %{public}s badge %{public}@ alpha %.2f zoomFrame %{public}@ clips %d",
               LLLensLocked, LLDeviceSwitchable, device.deviceType, device.activePrimaryConstituentDevice.deviceType ?: @"-",
               (long)device.primaryConstituentDeviceSwitchingBehavior,
               (unsigned long)device.primaryConstituentDeviceRestrictedSwitchingBehaviorConditions,
               (unsigned long)device.fallbackPrimaryConstituentDevices.count, device.videoZoomFactor,
               (device.activePrimaryConstituentDevice ?: device).lensPosition, (device.activePrimaryConstituentDevice ?: device).isAdjustingFocus,
               macro == nil ? "none" : (((UIView *)macro).hidden || ((UIView *)macro).alpha < 0.01 || ((UIView *)macro).window == nil ? "hidden" : "VISIBLE"),
               LLObj(badge, @selector(_text)) ?: @"-", badge ? badge.alpha : -1.0,
               zoom ? NSStringFromCGRect(zoom.frame) : @"-", zoom.clipsToBounds);
    }
    AVCaptureDevice *virtualDevice = LLObj(LLObj(LLObj(LLViewfinder, @selector(_captureController)), @selector(_captureEngine)), @selector(currentCameraDevice));
    AVCaptureDevice *traceDevice = virtualDevice;
    if (@available(iOS 15.0, *)) {
        traceDevice = traceDevice.activePrimaryConstituentDevice ?: traceDevice;
    }
    LLTraceLens(virtualDevice, traceDevice);
    id fullscreenViewfinder = LLObj(LLViewfinder, @selector(_fullscreenViewfinder));
    id tray = LLObj(fullscreenViewfinder, @selector(badgeTray));
    UIView *zoomControl = LLObj(LLViewfinder, @selector(_zoomControl));
    os_log(LLLog(), "ui trayVisible %lu badgeMap %{public}@ badgeType %ld zoomOrientation %ld dial %d drawerExpanded %d drawerModal %d recording %d zoomControl %{public}@ frame %{public}@ inParent %{public}@ trayFrame %{public}@ icon %{public}@ swipes %{public}@",
           (unsigned long)LLLong(tray, @selector(visibleBadges)), ((NSDictionary *)LLObj(tray, @selector(_badgeMap))).allKeys ?: @"-",
           LLLong(LLViewfinder, @selector(_focusAndExposureLockBadgeTypeForCurrentState)),
           LLLong(zoomControl, @selector(orientation)), LLBool(zoomControl, @selector(isShowingZoomDial)),
           LLBool(fullscreenViewfinder, @selector(isControlDrawerExpanded)), LLBool(fullscreenViewfinder, @selector(_isControlDrawerPresentedModally)),
           LLBool(LLViewfinder, @selector(isRecording)),
           zoomControl.class, zoomControl ? NSStringFromCGRect(zoomControl.frame) : @"-",
           zoomControl ? NSStringFromCGRect([zoomControl convertRect:zoomControl.bounds toView:zoomControl.superview]) : @"-",
           tray ? NSStringFromCGRect([(UIView *)tray convertRect:[(UIView *)tray bounds] toView:(UIView *)fullscreenViewfinder]) : @"-",
           LLDescribeLockIcon(zoomControl), LLDescribeSwipeVeto());
}

static void LLDebugSetPhysicalLensPosition(float position) {
    id engine = LLObj(LLObj(LLViewfinder, @selector(_captureController)), @selector(_captureEngine));
    dispatch_queue_t queue = LLObj(engine, @selector(_captureSessionQueue));
    if (engine == nil || queue == nil) {
        return;
    }
    dispatch_async(queue, ^{
        if (@available(iOS 15.0, *)) {
            AVCaptureDevice *device = LLObj(engine, @selector(currentCameraDevice));
            AVCaptureDevice *target = device.activePrimaryConstituentDevice ?: device;
            if (target == nil || !target.isLockingFocusWithCustomLensPositionSupported) {
                os_log_error(LLLog(), "custom lensPosition unsupported on %{public}@", target.deviceType);
                return;
            }
            NSError *error = nil;
            if ([target lockForConfiguration:&error]) {
                @try {
                    [target setFocusModeLockedWithLensPosition:position completionHandler:nil];
                } @catch (NSException *exception) {
                    os_log_error(LLLog(), "debug lensPosition threw %{public}@", exception.name);
                }
                [target unlockForConfiguration];
            }
        }
    });
}

static void LLRegisterDebugNotifications(void) {
    int token;
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.toggle", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLSetLensLocked(!LLLensLocked, YES);
        LLShowToast(nil);
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.state", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLLogState();
        os_log(LLLog(), "focus near %d shown %d", LLNearLimitState(), LLNearLimitShownState());
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.near", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLDebugSetPhysicalLensPosition(0.0f);
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.far", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLDebugSetPhysicalLensPosition(0.8f);
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.reset", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLCall(LLObj(LLViewfinder, @selector(_captureController)), @selector(resetFocusAndExposure));
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.toast", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLShowToast(nil);
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.hint.on", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLDebugSetNearLimit(1);
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.hint.off", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLDebugSetNearLimit(0);
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.hint.auto", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLDebugSetNearLimit(-1);
    });
    notify_register_dispatch(APELIN_PACKAGE_ID "/debug.icons", &token, dispatch_get_main_queue(), ^(int t) {
        (void)t;
        LLRefreshZoomLockIndicators(YES);
    });
    // Darwin notifications posted from a shell do not reach the app's
    // namespace on this device, so the state is also logged periodically
    // while the camera is in front.
    [NSTimer scheduledTimerWithTimeInterval:5.0 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        if (LLViewfinder != nil && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            LLLogState();
            os_log(LLLog(), "focus near %d shown %d", LLNearLimitState(), LLNearLimitShownState());
        }
    }];
    // Every second, to the trace file only: enough to follow a focus hunt.
    [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        if (LLViewfinder != nil && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            AVCaptureDevice *virtualDevice = LLObj(LLObj(LLObj(LLViewfinder, @selector(_captureController)), @selector(_captureEngine)), @selector(currentCameraDevice));
            AVCaptureDevice *lensDevice = virtualDevice;
            if (@available(iOS 15.0, *)) {
                lensDevice = lensDevice.activePrimaryConstituentDevice ?: lensDevice;
            }
            if (virtualDevice != nil) {
                LLTraceLens(virtualDevice, lensDevice);
            }
        }
    }];
}
#endif

__attribute__((constructor)) static void TweakInitialize(void) {
    // Apelin's confirm_loaded looks for this exact marker and build id under
    // the package id's subsystem. Keep the line, and keep it public.
    os_log(LLLog(), "ApelinLoaded %{public}s in %{public}s", APELIN_BUILD_ID, getprogname());

    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    if (![bundleID isEqualToString:@"com.apple.camera"]) {
        return;
    }
    dlopen("/System/Library/PrivateFrameworks/CameraUI.framework/CameraUI", RTLD_LAZY);
    if (objc_getClass("CAMViewfinderViewController") == Nil) {
        os_log_error(LLLog(), "CameraUI classes not found; LensLock stays off");
        return;
    }

    LLInstallLensHooks();
    LLInstallZoomHooks();
    LLInstallFocusHooks();

    // Locked again every time the camera leaves or comes back to the foreground.
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserverForName:UIApplicationWillEnterForegroundNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
        (void)note;
        LLSetLensLocked(YES, NO);
    }];
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
        (void)note;
        LLSetLensLocked(YES, NO);
    }];
#if APELIN_CONFIGURATION_DEBUG
    LLRegisterDebugNotifications();
#endif
    os_log(LLLog(), "ApelinHooked %{public}s camera hooks installed", APELIN_BUILD_ID);
}

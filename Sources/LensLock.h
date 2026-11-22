// LensLock: shared state and helpers for the camera hooks.
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <Symbols/NSSymbolEffect.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/log.h>
#import <substrate.h>

os_log_t LLLog(void);

// YES while the lens is locked to the selected zoom factor. Reset to YES on
// every cold launch and every return to the foreground.
extern BOOL LLLensLocked;
// YES when the current camera is a virtual device that can switch lenses.
extern BOOL LLDeviceSwitchable;

// The camera's viewfinder controller (CAMViewfinderViewController), weak.
extern __weak UIViewController *LLViewfinder;
// The capture engine (CAMCaptureEngine), weak.
extern __weak id LLCaptureEngine;

// Lens lock (LensControl.m).
void LLInstallLensHooks(void);
void LLSetLensLocked(BOOL locked, BOOL fromUser);
void LLApplyLensLockToCurrentDevice(NSString *reason);

// Zoom bar gesture and lock icons (ZoomGesture.m).
void LLInstallZoomHooks(void);
void LLRefreshZoomLockIndicators(BOOL animated);
// nil text shows the message for the current lock state.
void LLShowToast(NSString *text);
NSString *LLLocalized(NSString *chinese, NSString *english);
// Makes sure the camera's swipe-up recognizers do not see touches on the zoom bar.
void LLEnsureSwipeVeto(void);
// Debug: the swipe recognizers and their delegates.
NSString *LLDescribeSwipeVeto(void);

// Nearest focus hint (FocusHint.m).
void LLInstallFocusHooks(void);
void LLStartFocusPolling(void);
void LLResetFocusGracePeriod(void);
UIView *LLCurrentFocusLockBadge(UIViewController *viewfinder);
// Debug: -1 automatic, 0 force off, 1 force on.
void LLDebugSetNearLimit(NSInteger state);
// Debug: the hint's state.
BOOL LLNearLimitState(void);
BOOL LLNearLimitShownState(void);
// Debug: where the lock icon stands for a zoom control.
NSString *LLDescribeLockIcon(UIView *control);
// Debug builds: appends a timestamped line to lenslock-trace.log in the app's tmp directory.
#if APELIN_CONFIGURATION_DEBUG
void LLDebugTrace(NSString *format, ...);
#endif

// Hook installation that logs a missing class or selector instead of failing.
BOOL LLHook(Class cls, SEL sel, IMP replacement, IMP *original);

// Small, safe Objective-C calls on private classes.
static inline id LLObj(id obj, SEL sel) {
    return (obj != nil && [obj respondsToSelector:sel]) ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}

static inline BOOL LLBool(id obj, SEL sel) {
    return (obj != nil && [obj respondsToSelector:sel]) ? ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel) : NO;
}

static inline BOOL LLBoolObj(id obj, SEL sel, id value) {
    return (obj != nil && [obj respondsToSelector:sel]) ? ((BOOL (*)(id, SEL, id))objc_msgSend)(obj, sel, value) : NO;
}

static inline long LLLong(id obj, SEL sel) {
    return (obj != nil && [obj respondsToSelector:sel]) ? ((long (*)(id, SEL))objc_msgSend)(obj, sel) : 0;
}

static inline void LLCall(id obj, SEL sel) {
    if (obj != nil && [obj respondsToSelector:sel]) {
        ((void (*)(id, SEL))objc_msgSend)(obj, sel);
    }
}

static inline void LLCallBool(id obj, SEL sel, BOOL value) {
    if (obj != nil && [obj respondsToSelector:sel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, sel, value);
    }
}

static inline void LLCallObj(id obj, SEL sel, id value) {
    if (obj != nil && [obj respondsToSelector:sel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(obj, sel, value);
    }
}

// Rotation the camera gives its zoom factor labels for an orientation
// (1 portrait, 2 upside down, 3 landscape left, 4 landscape right).
static inline CGAffineTransform LLRotationForOrientation(long orientation) {
    switch (orientation) {
        case 2: return CGAffineTransformMakeRotation(M_PI);
        case 3: return CGAffineTransformMakeRotation(M_PI_2);
        case 4: return CGAffineTransformMakeRotation(-M_PI_2);
        default: return CGAffineTransformIdentity;
    }
}

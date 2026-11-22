// LensLock: the zoom bar's push gesture, the lock icon above it and the toast.
//
// CAMZoomControl is a UIControl that tracks its own touches, so the push rides
// on its tracking methods: a touch that moves up (portrait coordinates, within
// 30 degrees of vertical) drives the bar; anything else is left to the camera
// (tap to switch zoom, press and hold or drag sideways for the zoom dial). The
// camera's own swipe-up recognizers (control drawer, camera roll) are told not
// to see a touch that starts on the bar while the push is available.
#import "LensLock.h"

// Distances in points, in the portrait coordinate system of the bar's parent.
static const CGFloat LLPushDamping = 0.4;            // bar travel per point of finger travel
static const CGFloat LLPushRecordingDamping = 0.08;   // while recording: felt, but it cannot flip
static const CGFloat LLPushMaxOffset = 16.0;
static const CGFloat LLPushThreshold = 28.0;          // finger travel that flips the lock
static const CGFloat LLPushDecideDistance = 6.0;      // upward travel before the push takes over
static const CGFloat LLSidewaysDecideDistance = 8.0;  // sideways/downward travel before handing back
static const CGFloat LLPushMaxTangent = 1.0;          // tan(45 degrees): allows natural thumb arc
static const CGFloat LLDialHorizontalDistance = 12.0; // sideways travel required to open the zoom dial
static const CGFloat LLLongPressSlop = 8.0;           // max drift during a press-and-hold for the dial
static const CGFloat LLIconGap = 9.0;                 // resting icon above the bar
static const CGFloat LLIconSize = 14.0;
static const CGFloat LLIconRestingAlpha = 0.6;

typedef NS_ENUM(NSInteger, LLPushMode) {
    LLPushModeNone,
    LLPushModePending,     // touch down, direction not decided yet
    LLPushModeActive,      // the push owns the touch
    LLPushModePassthrough, // the camera owns the touch
};

static __weak UIView *LLPushControl;
static __weak UIView *LLTrackingControl;
static LLPushMode LLPushState = LLPushModeNone;
static CGPoint LLPushStart;
static CGPoint LLPushCurrent;
static BOOL LLPushCrossed;
static BOOL LLPushStartedLocked;
static CGAffineTransform LLPushIdleTransform;
static BOOL LLPushAnimatingBack;
static __weak UIView *LLIconOwner;
static BOOL LLIconShowsLocked = YES;
static char kLockIconKey;
static char kToastKey;
static char kVetoKey;
static UIImpactFeedbackGenerator *LLHaptics;

static void LLInstallSwipeVeto(id viewfinder);

#pragma mark - Views

static id LLFullscreenViewfinder(void) {
    return LLObj(LLViewfinder, @selector(_fullscreenViewfinder));
}

static UIView *LLZoomControl(void) {
    return LLObj(LLViewfinder, @selector(_zoomControl));
}

// The drawer counts as open while it is sliding out, presented modally, or
// any of its expandable controls (flash, timer, ...) is expanded.
static BOOL LLDrawerOpen(void) {
    id fullscreen = LLFullscreenViewfinder();
    if (fullscreen == nil) {
        return NO;
    }
    if (LLBool(fullscreen, @selector(isControlDrawerExpanded))) {
        return YES;
    }
    if (LLBool(fullscreen, @selector(_isControlDrawerPresentedModally))) {
        return YES;
    }
    return LLObj(LLObj(fullscreen, @selector(controlDrawer)), @selector(expandedControl)) != nil;
}

static BOOL LLZoomDialShowing(UIView *control) {
    return LLBool(control, @selector(isShowingZoomDial));
}

// The push is offered only where flipping the lens lock means something: a
// switchable camera, the bar on screen, no zoom dial and no control drawer.
static BOOL LLPushAvailable(UIView *control) {
    return control != nil && control.window != nil && !control.hidden && control.alpha > 0.01
        && LLDeviceSwitchable && !LLDrawerOpen() && !LLZoomDialShowing(control);
}

// The bar the user sees: the platter, else the single button, else the control,
// in the parent's coordinates (transforms included).
static CGRect LLBarRect(UIView *control) {
    UIView *bar = LLObj(control, @selector(_buttonPlatter));
    if (bar == nil || bar.hidden || bar.alpha < 0.01) {
        bar = LLObj(control, @selector(_zoomButton));
    }
    if (bar == nil || bar.hidden || bar.alpha < 0.01) {
        bar = control;
    }
    return [bar convertRect:bar.bounds toView:control.superview];
}

static CGAffineTransform LLControlRotation(UIView *control) {
    return LLRotationForOrientation(LLLong(control, @selector(orientation)));
}

static CGRect LLIconRestingRect(UIView *control) {
    CGRect bar = LLBarRect(control);
    return CGRectMake(CGRectGetMidX(bar) - LLIconSize / 2, CGRectGetMinY(bar) - LLIconGap - LLIconSize, LLIconSize, LLIconSize);
}

static void LLPlaceView(UIView *view, CGRect rect, CGAffineTransform transform) {
    view.bounds = CGRectMake(0, 0, CGRectGetWidth(rect), CGRectGetHeight(rect));
    view.center = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    view.transform = transform;
}

static UIImage *LLLockSymbol(BOOL locked) {
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold];
    return [UIImage systemImageNamed:locked ? @"lock.fill" : @"lock.open.fill" withConfiguration:config];
}

// One icon per zoom control, kept behind it in its parent's hierarchy so it can
// rise out from behind the bar.
static UIImageView *LLLockIcon(UIView *control, BOOL create) {
    UIImageView *icon = objc_getAssociatedObject(control, &kLockIconKey);
    if (icon == nil && create) {
        icon = [[UIImageView alloc] initWithImage:LLLockSymbol(YES)];
        icon.tintColor = UIColor.whiteColor;
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.userInteractionEnabled = NO;
        icon.alpha = 0;
        LLIconShowsLocked = YES;
        objc_setAssociatedObject(control, &kLockIconKey, icon, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (icon != nil && control.superview != nil && icon.superview != control.superview) {
        [icon removeFromSuperview];
        [control.superview insertSubview:icon belowSubview:control];
    }
    return icon;
}

static void LLSetIconLocked(UIImageView *icon, BOOL locked, BOOL animated) {
    if (icon == nil || (LLIconShowsLocked == locked && icon.image != nil)) {
        return;
    }
    UIImage *image = LLLockSymbol(locked);
    if (animated && icon.window != nil) {
        if (@available(iOS 17.0, *)) {
            [icon setSymbolImage:image withContentTransition:[NSSymbolReplaceContentTransition replaceDownUpTransition]];
            LLIconShowsLocked = locked;
            return;
        }
    }
    icon.image = image;
    LLIconShowsLocked = locked;
}

// Where the icon stands when nothing is being pushed: visible at 60% while
// locked; after an unlock it shows the open lock for a moment, then fades.
static void LLApplyIdleIcon(BOOL animated) {
    LLEnsureSwipeVeto();
    UIView *control = LLZoomControl();
    if (control == nil || control.superview == nil) {
        return;
    }
    if (LLIconOwner != control) {
        // The camera replaced its zoom control; the old icon must not linger.
        UIImageView *old = LLLockIcon(LLIconOwner, NO);
        [old removeFromSuperview];
        LLIconOwner = control;
    }
    BOOL visible = LLDeviceSwitchable && control.window != nil && !control.hidden && control.alpha > 0.01 && !LLZoomDialShowing(control);
    UIImageView *icon = LLLockIcon(control, visible);
    if (icon == nil) {
        return;
    }
    if (!visible) {
        void (^hide)(void) = ^{ icon.alpha = 0; };
        if (animated) {
            [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:hide completion:nil];
        } else {
            hide();
        }
        return;
    }
    CGRect resting = LLIconRestingRect(control);
    CGAffineTransform rotation = LLControlRotation(control);
    if (LLLensLocked) {
        LLSetIconLocked(icon, YES, animated);
        void (^apply)(void) = ^{ LLPlaceView(icon, resting, rotation); icon.alpha = LLIconRestingAlpha; };
        if (animated) {
            [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:apply completion:nil];
        } else {
            apply();
        }
        return;
    }
    if (icon.alpha > 0.01 && LLIconShowsLocked) {
        LLSetIconLocked(icon, NO, animated);
    }
    void (^fade)(void) = ^{ LLPlaceView(icon, resting, rotation); icon.alpha = 0; };
    if (animated && icon.alpha > 0.01) {
        [UIView animateWithDuration:0.35 delay:0.2 options:UIViewAnimationOptionBeginFromCurrentState animations:fade completion:nil];
    } else {
        fade();
    }
}

void LLRefreshZoomLockIndicators(BOOL animated) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LLRefreshZoomLockIndicators(animated); });
        return;
    }
    // A push in progress, or its spring back, owns the icon until it is done.
    if (LLPushAnimatingBack || (LLPushControl != nil && LLPushState == LLPushModeActive)) {
        return;
    }
    LLApplyIdleIcon(animated);
}

#pragma mark - Push

static void LLUpdatePush(UIView *control, CGFloat travel) {
    BOOL recording = LLBool(LLViewfinder, @selector(isRecording));
    CGFloat offset = MIN(LLPushMaxOffset, travel * (recording ? LLPushRecordingDamping : LLPushDamping));
    // Translated in the parent's space, so "up" is up however the bar is rotated.
    control.transform = CGAffineTransformConcat(CGAffineTransformMakeTranslation(0, -offset), LLPushIdleTransform);

    CGFloat progress = MIN(1, travel / LLPushThreshold);
    BOOL crossed = !recording && progress >= 1;
    if (crossed != LLPushCrossed) {
        LLPushCrossed = crossed;
        if (LLHaptics == nil) {
            LLHaptics = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        }
        [LLHaptics impactOccurred];
        os_log(LLLog(), "push crossed %d", crossed);
    }

    UIImageView *icon = LLLockIcon(control, YES);
    if (icon == nil) {
        return;
    }
    LLSetIconLocked(icon, LLPushStartedLocked != crossed, YES);
    CGRect resting = LLIconRestingRect(control);
    CGFloat scale = 1;
    CGFloat alpha = LLIconRestingAlpha + (1 - LLIconRestingAlpha) * progress;
    if (!LLPushStartedLocked) {
        // Rises from behind the bar: transparent and 0.6x until the threshold.
        scale = 0.6 + 0.4 * progress;
        alpha = progress;
        resting.origin.y += (1 - progress) * (CGRectGetHeight(LLBarRect(control)) / 2 + LLIconSize / 2);
    }
    LLPlaceView(icon, resting, CGAffineTransformConcat(LLControlRotation(control), CGAffineTransformMakeScale(scale, scale)));
    icon.alpha = alpha;
}

// Ends a push: springs the bar back and settles the icon into the state the
// lock has afterwards, which is the flipped one when the threshold was passed.
static void LLPushEnded(UIView *control, BOOL cancelled) {
    BOOL toggle = !cancelled && LLPushCrossed && !LLBool(LLViewfinder, @selector(isRecording));
    LLPushState = LLPushModeNone;
    LLPushControl = nil;
    if (control == nil) {
        return;
    }
    LLPushAnimatingBack = YES;
    if (toggle) {
        LLSetLensLocked(!LLPushStartedLocked, YES);
    }
    UIImageView *icon = LLLockIcon(control, NO);
    [UIView animateWithDuration:0.35
                          delay:0
         usingSpringWithDamping:0.72
          initialSpringVelocity:0.4
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionCurveEaseOut
                     animations:^{
                         control.transform = LLPushIdleTransform;
                         if (icon != nil) {
                             LLSetIconLocked(icon, LLLensLocked, YES);
                             LLPlaceView(icon, LLIconRestingRect(control), LLControlRotation(control));
                             icon.alpha = LLLensLocked ? LLIconRestingAlpha : 0;
                         }
                     }
                     completion:^(BOOL finished) {
                         (void)finished;
                         LLPushAnimatingBack = NO;
                         LLApplyIdleIcon(NO);
                     }];
    if (toggle) {
        LLShowToast(nil);
    }
}

#pragma mark - CAMZoomControl tracking hooks

static BOOL (*OriginalBeginTracking)(id, SEL, id, id);
static BOOL (*OriginalContinueTracking)(id, SEL, id, id);
static void (*OriginalEndTracking)(id, SEL, id, id);
static void (*OriginalCancelTracking)(id, SEL, id);
static void (*OriginalZoomLayout)(id, SEL);
static void (*OriginalZoomSetOrientation)(id, SEL, long, BOOL);

static BOOL HookedBeginTracking(UIView *self, SEL _cmd, UITouch *touch, UIEvent *event) {
    LLInstallSwipeVeto(LLViewfinder);
    BOOL dialShowing = LLZoomDialShowing(self);
    BOOL available = !dialShowing && LLPushAvailable(self);
    LLPushStart = [touch locationInView:self.superview ?: self];
    LLPushCurrent = LLPushStart;
    LLPushState = LLPushModeNone;
    LLPushControl = nil;
    LLTrackingControl = nil;
    BOOL tracking = OriginalBeginTracking(self, _cmd, touch, event);
    os_log_debug(LLLog(), "push begin tracking %d available %d dial %d switchable %d drawer %d",
                 tracking, available, dialShowing, LLDeviceSwitchable, LLDrawerOpen());
#if APELIN_CONFIGURATION_DEBUG
    LLDebugTrace(@"push begin tracking %d available %d dial %d expanded %d",
                 tracking, available, dialShowing, LLBool(self, @selector(isPlatterExpanded)));
#endif
    if (tracking && available) {
        LLPushControl = self;
        LLTrackingControl = self;
        LLPushState = LLPushModePending;
        LLPushCrossed = NO;
        LLPushStartedLocked = LLLensLocked;
        LLPushIdleTransform = self.transform;
    }
    return tracking;
}

static BOOL HookedContinueTracking(UIView *self, SEL _cmd, UITouch *touch, UIEvent *event) {
    if (self == LLTrackingControl) {
        LLPushCurrent = [touch locationInView:self.superview ?: self];
    }
    if (self == LLPushControl && (LLPushState == LLPushModePending || LLPushState == LLPushModeActive)) {
        CGPoint point = [touch locationInView:self.superview ?: self];
        LLPushCurrent = point;
        CGFloat up = LLPushStart.y - point.y;
        CGFloat sideways = point.x - LLPushStart.x;
        if (LLPushState == LLPushModePending) {
            if (up >= LLPushDecideDistance && fabs(sideways) <= up * LLPushMaxTangent) {
                LLPushState = LLPushAvailable(self) ? LLPushModeActive : LLPushModeNone;
                if (LLPushState == LLPushModeActive) {
                    LLCall(self, @selector(_cancelDelayedZoomDialVisibilityChange));
                    LLCallObj(self, @selector(_setHighlightedZoomButton:), nil);
                }
                os_log(LLLog(), "push decided %ld dial %d", (long)LLPushState, LLZoomDialShowing(self));
#if APELIN_CONFIGURATION_DEBUG
                LLDebugTrace(@"push decided %ld dial %d up %.1f sideways %.1f", (long)LLPushState, LLZoomDialShowing(self), up, sideways);
#endif
            } else if (up < -LLSidewaysDecideDistance || (fabs(sideways) >= LLSidewaysDecideDistance && fabs(sideways) > up * LLPushMaxTangent)) {
                LLPushState = LLPushModePassthrough;
#if APELIN_CONFIGURATION_DEBUG
                LLDebugTrace(@"push passthrough up %.1f sideways %.1f dial %d", up, sideways, LLZoomDialShowing(self));
#endif
            } else {
                // Undecided: keep the touch out of CameraUI's tracking so its
                // upward-drag reveal cannot fire while direction is still forming.
                return YES;
            }
        }
        if (LLPushState == LLPushModeActive) {
            LLUpdatePush(self, MAX(0, up));
            return YES;
        }
    }
    if (self == LLTrackingControl && LLPushState == LLPushModePassthrough && !LLZoomDialShowing(self)) {
        CGFloat up = LLPushStart.y - LLPushCurrent.y;
        CGFloat sideways = LLPushCurrent.x - LLPushStart.x;
        // CameraUI's continueTracking opens and scrubs the dial on dy < -13 pt
        // as well as |dx| > 15 pt; feed it only genuine horizontal movement.
        if (fabs(sideways) <= fabs(up)) {
            return YES;
        }
    }
    return OriginalContinueTracking(self, _cmd, touch, event);
}

static void HookedEndTracking(UIView *self, SEL _cmd, UITouch *touch, UIEvent *event) {
    LLTrackingControl = nil;
    if (self == LLPushControl && LLPushState == LLPushModeActive) {
        // Not the camera's end-of-touch: that would count as a tap on the button.
        LLPushEnded(self, NO);
        OriginalCancelTracking(self, @selector(cancelTrackingWithEvent:), event);
        return;
    }
    LLPushState = LLPushModeNone;
    LLPushControl = nil;
    OriginalEndTracking(self, _cmd, touch, event);
}

static void HookedCancelTracking(UIView *self, SEL _cmd, UIEvent *event) {
    LLTrackingControl = nil;
    if (self == LLPushControl && LLPushState == LLPushModeActive) {
        LLPushEnded(self, YES);
    }
    LLPushState = LLPushModeNone;
    LLPushControl = nil;
    OriginalCancelTracking(self, _cmd, event);
}

// Only a sideways drag or a press-and-hold may open the zoom dial while a touch
// is being tracked from the closed zoom bar; any upward push is reserved for
// flipping the lens lock.
static BOOL LLVetoDialReveal(UIView *control, BOOL show) {
    if (!show || control == nil || control != LLTrackingControl) {
        return NO;
    }
    if (LLPushState == LLPushModeActive) {
        return YES;
    }
    CGFloat up = LLPushStart.y - LLPushCurrent.y;
    CGFloat sideways = LLPushCurrent.x - LLPushStart.x;
    CGFloat distance = hypot(sideways, up);
    BOOL longPress = (LLPushState == LLPushModePending && distance <= LLLongPressSlop);
    BOOL horizontalDrag = (fabs(sideways) >= LLDialHorizontalDistance && fabs(sideways) > fabs(up));
    if (longPress || horizontalDrag) {
        LLPushState = LLPushModePassthrough;
        LLTrackingControl = nil;
        return NO;
    }
    return YES;
}

static void (*OriginalZoomShowDial)(id, SEL, BOOL, long);
static void (*OriginalZoomShowDialDelayed)(id, SEL, BOOL, long, double);
static void (*OriginalZoomShowDialPlain)(id, SEL, BOOL);
static void (*OriginalZoomShowDialPublic)(id, SEL, BOOL, long);

static void HookedZoomShowDial(UIView *self, SEL _cmd, BOOL show, long duration) {
#if APELIN_CONFIGURATION_DEBUG
    LLDebugTrace(@"zoom dial _setShouldShowZoomDial %d duration %ld state %ld", show, duration, (long)LLPushState);
#endif
    if (LLVetoDialReveal(self, show)) {
        os_log(LLLog(), "zoom dial reveal refused (state %ld)", (long)LLPushState);
        return;
    }
    OriginalZoomShowDial(self, _cmd, show, duration);
    LLRefreshZoomLockIndicators(duration > 0);
}

static void HookedZoomShowDialDelayed(UIView *self, SEL _cmd, BOOL show, long duration, double delay) {
#if APELIN_CONFIGURATION_DEBUG
    LLDebugTrace(@"zoom dial _setShouldShowZoomDial %d duration %ld delay %.2f state %ld", show, duration, delay, (long)LLPushState);
#endif
    if (show && self == LLPushControl && LLPushState == LLPushModeActive) {
        return;
    }
    OriginalZoomShowDialDelayed(self, _cmd, show, duration, delay);
}

static void HookedZoomShowDialPlain(UIView *self, SEL _cmd, BOOL show) {
#if APELIN_CONFIGURATION_DEBUG
    LLDebugTrace(@"zoom dial _setShouldShowZoomDial %d state %ld", show, (long)LLPushState);
#endif
    if (LLVetoDialReveal(self, show)) {
        return;
    }
    OriginalZoomShowDialPlain(self, _cmd, show);
    LLRefreshZoomLockIndicators(NO);
}

static void HookedZoomShowDialPublic(UIView *self, SEL _cmd, BOOL show, long duration) {
#if APELIN_CONFIGURATION_DEBUG
    LLDebugTrace(@"zoom dial setShouldShowZoomDial %d duration %ld state %ld", show, duration, (long)LLPushState);
#endif
    if (LLVetoDialReveal(self, show)) {
        return;
    }
    OriginalZoomShowDialPublic(self, _cmd, show, duration);
    LLRefreshZoomLockIndicators(duration > 0);
}

static void HookedZoomLayout(UIView *self, SEL _cmd) {
    OriginalZoomLayout(self, _cmd);
    if (!(self == LLPushControl && LLPushState == LLPushModeActive) && !LLPushAnimatingBack) {
        UIImageView *icon = LLLockIcon(self, NO);
        if (icon != nil && icon.alpha > 0.01) {
            LLPlaceView(icon, LLIconRestingRect(self), LLControlRotation(self));
        }
    }
}

static void HookedZoomSetOrientation(UIView *self, SEL _cmd, long orientation, BOOL animated) {
    OriginalZoomSetOrientation(self, _cmd, orientation, animated);
    LLRefreshZoomLockIndicators(animated);
}

static void (*OriginalSetZoomControlVisible)(id, SEL, BOOL, BOOL);

static void HookedSetZoomControlVisible(id self, SEL _cmd, BOOL visible, BOOL animated) {
    OriginalSetZoomControlVisible(self, _cmd, visible, animated);
    LLRefreshZoomLockIndicators(animated);
}

#pragma mark - Swipes that would otherwise open the drawer or the camera roll

// Stands in as a gesture recognizer's delegate to veto touches on the zoom
// bar; everything else goes to the recognizer's own delegate, if it had one.
@interface LLSwipeVeto : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) id<UIGestureRecognizerDelegate> original;
@end

@implementation LLSwipeVeto

- (id)forwardingTargetForSelector:(SEL)selector {
    return [self.original respondsToSelector:selector] ? self.original : nil;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if ([self.original respondsToSelector:_cmd] && ![self.original gestureRecognizer:gesture shouldReceiveTouch:touch]) {
        return NO;
    }
    BOOL upward;
    if ([gesture isKindOfClass:UISwipeGestureRecognizer.class]) {
        upward = ((((UISwipeGestureRecognizer *)gesture).direction) & UISwipeGestureRecognizerDirectionUp) != 0;
    } else {
        upward = [gesture isKindOfClass:UIPanGestureRecognizer.class];
    }
    if (!upward) {
        return YES;
    }
    UIView *control = LLZoomControl();
    if (!LLPushAvailable(control) || control.superview == nil) {
        return YES;
    }
    CGPoint point = [touch locationInView:control.superview];
    // Only the pill itself, not the control's full-width strip underneath.
    CGRect rect = CGRectInset(LLBarRect(control), -8, -8);
    if (CGRectContainsPoint(rect, point)) {
        os_log(LLLog(), "swipe up on zoom bar vetoed (%{public}@)", gesture.class);
        return NO;
    }
    return YES;
}

@end

static void LLInstallSwipeVeto(id viewfinder) {
    for (NSString *name in @[@"_swipeUpGestureRecognizer", @"_swipeDownGestureRecognizer", @"_cameraRollSwipeUpGestureRecognizer"]) {
        UIGestureRecognizer *gesture = LLObj(viewfinder, NSSelectorFromString(name));
        if (gesture == nil) {
            os_log_debug(LLLog(), "swipe veto: %{public}@ not created yet", name);
            continue;
        }
        if ([gesture.delegate isKindOfClass:LLSwipeVeto.class]) {
            continue;
        }
        LLSwipeVeto *veto = [LLSwipeVeto new];
        veto.original = gesture.delegate;
        gesture.delegate = veto;
        // The recognizer keeps its delegate weakly; the proxy must outlive this call.
        objc_setAssociatedObject(gesture, &kVetoKey, veto, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        os_log(LLLog(), "swipe veto installed on %{public}@ %{public}@ in %{public}@",
               name, gesture.class, gesture.view.class);
    }
}

void LLEnsureSwipeVeto(void) {
    if (NSThread.isMainThread && LLViewfinder != nil) {
        LLInstallSwipeVeto(LLViewfinder);
    }
}

NSString *LLDescribeSwipeVeto(void) {
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *name in @[@"_swipeUpGestureRecognizer", @"_swipeDownGestureRecognizer", @"_cameraRollSwipeUpGestureRecognizer"]) {
        UIGestureRecognizer *gesture = LLObj(LLViewfinder, NSSelectorFromString(name));
        NSString *shortName = [name stringByReplacingOccurrencesOfString:@"GestureRecognizer" withString:@""];
        if (gesture == nil) {
            [parts addObject:[NSString stringWithFormat:@"%@=nil", shortName]];
        } else {
            [parts addObject:[NSString stringWithFormat:@"%@=%@/%@", shortName, gesture.class,
                              gesture.delegate ? NSStringFromClass(gesture.delegate.class) : @"nodelegate"]];
        }
    }
    return [parts componentsJoinedByString:@" "];
}

static void (*OriginalCreateVerticalSwipes)(id, SEL);
static void (*OriginalCreateCommonGestures)(id, SEL);

static void HookedCreateVerticalSwipes(id self, SEL _cmd) {
    OriginalCreateVerticalSwipes(self, _cmd);
    LLViewfinder = self;
    LLInstallSwipeVeto(self);
    os_log(LLLog(), "vertical swipe recognizers created");
}

static void HookedCreateCommonGestures(id self, SEL _cmd) {
    OriginalCreateCommonGestures(self, _cmd);
    LLViewfinder = self;
    LLInstallSwipeVeto(self);
}

#pragma mark - Toast

NSString *LLLocalized(NSString *chinese, NSString *english) {
    NSString *language = NSLocale.preferredLanguages.firstObject;
    return [language hasPrefix:@"zh"] ? chinese : english;
}

// Matches the font and appearance of the camera's own badge tray.
static void LLStyleBadge(id badge, id model, id trayOrFullscreen) {
    unsigned long fontStyle = model != nil
        ? (unsigned long)LLLong(model, @selector(fontStyle))
        : (unsigned long)LLLong(trayOrFullscreen, @selector(_badgeFontStyle));
    id category = LLObj(model, @selector(contentSizeCategory)) ?: UITraitCollection.currentTraitCollection.preferredContentSizeCategory;
    ((void (*)(id, SEL, unsigned long))objc_msgSend)(badge, @selector(setFontStyle:), fontStyle);
    LLCallObj(badge, @selector(setContentSizeCategory:), category);
    if (model != nil) {
        LLCallObj(badge, @selector(_setFillColor:), LLObj(model, @selector(_fillColor)));
        LLCallObj(badge, @selector(_setContentColor:), LLObj(model, @selector(_contentColor)));
        double radius = ((double (*)(id, SEL))objc_msgSend)(model, @selector(_fillCornerRadius));
        ((void (*)(id, SEL, double))objc_msgSend)(badge, @selector(_setFillCornerRadius:), radius);
        UIEdgeInsets insets = ((UIEdgeInsets (*)(id, SEL))objc_msgSend)(model, @selector(_textInsets));
        ((void (*)(id, SEL, UIEdgeInsets))objc_msgSend)(badge, @selector(_setTextInsets:), insets);
    }
    id attributes = LLObj(model, @selector(_textAttributes));
    if (attributes == nil) {
        Class textClass = objc_getClass("CEKBadgeTextView");
        attributes = ((id (*)(Class, SEL, id, unsigned long))objc_msgSend)(textClass, @selector(_textAttributesForContentSize:fontStyle:), category, fontStyle);
    }
    if (attributes != nil) {
        LLCallObj(badge, @selector(_setTextAttributes:), attributes);
    }
}

// A capsule like the camera's own badges, centred at the top of the
// viewfinder, below the badge tray when that is showing something.
void LLShowToast(NSString *text) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ LLShowToast(text); });
        return;
    }
    id fullscreen = LLFullscreenViewfinder();
    UIView *parent = fullscreen ?: LLViewfinder.view;
    if (parent == nil) {
        return;
    }
    if (text == nil) {
        text = LLLensLocked ? LLLocalized(@"镜头已锁定", @"Lens Locked") : LLLocalized(@"自动切换镜头", @"Auto Lens Switching");
    }
    UIView *previous = objc_getAssociatedObject(parent, &kToastKey);
    [previous.layer removeAllAnimations];
    [previous removeFromSuperview];

    id tray = LLObj(fullscreen, @selector(badgeTray));
    id badge = [[objc_getClass("CAMFocusLockBadge") alloc] initWithFrame:CGRectZero];
    LLStyleBadge(badge, LLCurrentFocusLockBadge(LLViewfinder), tray ?: fullscreen);
    LLCallObj(badge, @selector(_setText:), text);
    LLCall(badge, @selector(invalidateIntrinsicContentSize));
    CGSize size = ((CGSize (*)(id, SEL, CGSize))objc_msgSend)(badge, @selector(sizeThatFits:), CGSizeMake(400, 200));
    if (size.width <= 0 || size.height <= 0) {
        size = ((CGSize (*)(id, SEL))objc_msgSend)(badge, @selector(intrinsicContentSize));
    }
    if (size.width <= 0 || size.height <= 0) {
        size = CGSizeMake(140, 28);
    }

    long orientation = LLLong(LLZoomControl(), @selector(orientation));
    CGPoint center = CGPointMake(CGRectGetMidX(parent.bounds), 70 + size.height / 2);
    if (tray != nil) {
        CGRect trayRect = [(UIView *)tray convertRect:[(UIView *)tray bounds] toView:parent];
        CGFloat step = LLLong(tray, @selector(visibleBadges)) ? (size.height + 8) : 0;
        switch (orientation) {
            case 2:
                center = CGPointMake(CGRectGetMidX(parent.bounds), CGRectGetMaxY(trayRect) - size.height / 2 - step);
                break;
            case 3:
                center = CGPointMake(CGRectGetMidX(trayRect) - step, CGRectGetMidY(trayRect));
                break;
            case 4:
                center = CGPointMake(CGRectGetMidX(trayRect) + step, CGRectGetMidY(trayRect));
                break;
            default:
                center = CGPointMake(CGRectGetMidX(parent.bounds), CGRectGetMinY(trayRect) + size.height / 2 + step);
                break;
        }
    }
    UIView *view = badge;
    view.bounds = CGRectMake(0, 0, size.width, size.height);
    view.center = center;
    view.transform = LLRotationForOrientation(orientation);
    view.userInteractionEnabled = NO;
    view.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
    [parent addSubview:view];
    objc_setAssociatedObject(parent, &kToastKey, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    view.alpha = 0;
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        view.alpha = 1;
    } completion:^(BOOL finished) {
        (void)finished;
        [UIView animateWithDuration:0.3 delay:1.0 options:0 animations:^{
            view.alpha = 0;
        } completion:^(BOOL done) {
            (void)done;
            [view removeFromSuperview];
        }];
    }];
    os_log(LLLog(), "toast %{public}@", text);
}

#pragma mark - Installation

NSString *LLDescribeLockIcon(UIView *control) {
    UIImageView *icon = LLLockIcon(control, NO);
    if (control == nil || icon == nil) {
        return @"none";
    }
    return [NSString stringWithFormat:@"%@ frame %@ alpha %.2f inWindow %d bar %@",
            LLIconShowsLocked ? @"lock" : @"open", NSStringFromCGRect(icon.frame), icon.alpha,
            icon.window != nil, NSStringFromCGRect(LLBarRect(control))];
}

void LLInstallZoomHooks(void) {
    Class zoom = objc_getClass("CAMZoomControl");
    LLHook(zoom, @selector(beginTrackingWithTouch:withEvent:), (IMP)HookedBeginTracking, (IMP *)&OriginalBeginTracking);
    LLHook(zoom, @selector(continueTrackingWithTouch:withEvent:), (IMP)HookedContinueTracking, (IMP *)&OriginalContinueTracking);
    LLHook(zoom, @selector(endTrackingWithTouch:withEvent:), (IMP)HookedEndTracking, (IMP *)&OriginalEndTracking);
    LLHook(zoom, @selector(cancelTrackingWithEvent:), (IMP)HookedCancelTracking, (IMP *)&OriginalCancelTracking);
    LLHook(zoom, @selector(_setShouldShowZoomDial:animationDuration:), (IMP)HookedZoomShowDial, (IMP *)&OriginalZoomShowDial);
    LLHook(zoom, @selector(_setShouldShowZoomDial:animationDuration:afterDelay:), (IMP)HookedZoomShowDialDelayed, (IMP *)&OriginalZoomShowDialDelayed);
    LLHook(zoom, @selector(_setShouldShowZoomDial:), (IMP)HookedZoomShowDialPlain, (IMP *)&OriginalZoomShowDialPlain);
    LLHook(zoom, @selector(setShouldShowZoomDial:animationDuration:), (IMP)HookedZoomShowDialPublic, (IMP *)&OriginalZoomShowDialPublic);
    LLHook(zoom, @selector(layoutSubviews), (IMP)HookedZoomLayout, (IMP *)&OriginalZoomLayout);
    LLHook(zoom, @selector(setOrientation:animated:), (IMP)HookedZoomSetOrientation, (IMP *)&OriginalZoomSetOrientation);

    Class fullscreen = objc_getClass("CAMFullscreenViewfinder");
    LLHook(fullscreen, @selector(setZoomControlVisible:animated:), (IMP)HookedSetZoomControlVisible, (IMP *)&OriginalSetZoomControlVisible);

    Class viewfinder = objc_getClass("CAMViewfinderViewController");
    LLHook(viewfinder, @selector(_createVerticalSwipeGestureRecognizersIfNecessary), (IMP)HookedCreateVerticalSwipes, (IMP *)&OriginalCreateVerticalSwipes);
    LLHook(viewfinder, @selector(_createCommonGestureRecognizersIfNecessary), (IMP)HookedCreateCommonGestures, (IMP *)&OriginalCreateCommonGestures);
}

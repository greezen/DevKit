#import "mouse.h"

// A wheel notch contributes a distance, not a fixed number of frames. Keep fractional
// output separately so small deltas neither get lost nor keep the timer running.
typedef struct {
    double pending;
    double fraction;
} ScrollAxis;

static ScrollAxis horizontal, vertical;
static NSTimer *scrollTimer;
static NSString *scrollApp;
static CGPoint scrollPoint;
static CGEventFlags scrollFlags;
static const CGEventFlags scrollModifiers = kCGEventFlagMaskShift | kCGEventFlagMaskControl |
    kCGEventFlagMaskAlternate | kCGEventFlagMaskCommand | kCGEventFlagMaskSecondaryFn;

void DKMouseStopScroll(void) {
    [scrollTimer invalidate];
    scrollTimer = nil;
    scrollApp = nil;
    horizontal = vertical = (ScrollAxis){0};
}

static void addDistance(ScrollAxis *axis, double distance) {
    if (axis->pending * distance < 0) *axis = (ScrollAxis){0};
    axis->pending += distance;
}

static int32_t advanceAxis(ScrollAxis *axis, double ratio) {
    double remaining = axis->pending * ratio;
    if (fabs(remaining) < 0.5) remaining = 0;
    double movement = axis->pending - remaining + axis->fraction;
    int32_t pixels = (int32_t)nearbyint(movement);
    axis->pending = remaining;
    axis->fraction = movement - pixels;
    return pixels;
}

static void advanceScroll(double elapsed) {
    // Exponential decay independent of the actual timer frequency.
    double ratio = exp(-elapsed / 0.045);
    int32_t x = advanceAxis(&horizontal, ratio);
    int32_t y = advanceAxis(&vertical, ratio);
    if (x || y) {
        CGEventRef frame = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitPixel, 2, y, x, 0);
        if (frame) {
            CGEventSetLocation(frame, scrollPoint);
            CGEventSetFlags(frame, scrollFlags);
            CGEventSetIntegerValueField(frame, kCGEventSourceUserData, DKMouseTag);
            CGEventPost(kCGSessionEventTap, frame);
            CFRelease(frame);
        }
    }
    if (!horizontal.pending && !vertical.pending) {
        [scrollTimer invalidate];
        scrollTimer = nil;
    }
}

static void startScroll(void) {
    if (scrollTimer) return;
    __block NSTimeInterval last = NSProcessInfo.processInfo.systemUptime;
    scrollTimer = [NSTimer timerWithTimeInterval:1.0 / 120 repeats:YES block:^(__unused NSTimer *timer) {
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - last > 0.25 || (CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState) & scrollModifiers)) {
            DKMouseStopScroll();
            return;
        }
        advanceScroll(now - last);
        last = now;
    }];
    [NSRunLoop.mainRunLoop addTimer:scrollTimer forMode:NSRunLoopCommonModes];
}

static double wheelAxis(CGEventRef event, CGEventField lineField, CGEventField fixedField,
                        CGEventField pointField, BOOL reverse, BOOL smooth) {
    // Rewriting a line delta makes Quartz recalculate both related fields.
    int64_t lines = CGEventGetIntegerValueField(event, lineField);
    double fixed = CGEventGetDoubleValueField(event, fixedField);
    int64_t pixels = CGEventGetIntegerValueField(event, pointField);
    if (reverse && !smooth) {
        CGEventSetIntegerValueField(event, lineField, -lines);
        CGEventSetDoubleValueField(event, fixedField, -fixed);
        CGEventSetIntegerValueField(event, pointField, -pixels);
    }
    double distance = pixels ? pixels : (fixed ? fixed : lines) * 10;
    return reverse ? -distance : distance;
}

BOOL DKMouseScroll(CGEventRef event, NSDictionary *wheel, NSString *app) {
    if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == DKMouseTag) return NO;
    CGEventFlags flags = CGEventGetFlags(event);
    if ((flags & scrollModifiers) || CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous) ||
        CGEventGetIntegerValueField(event, kCGScrollWheelEventScrollPhase) ||
        CGEventGetIntegerValueField(event, kCGScrollWheelEventMomentumPhase)) {
        DKMouseStopScroll();
        return NO;
    }

    NSDictionary *settings = wheel;
    for (NSDictionary *item in wheel[@"apps"]) {
        if ([item[@"app"] isEqualToString:app]) {
            settings = item;
            break;
        }
    }
    BOOL smooth = [settings[@"smooth"] boolValue];
    if (!smooth || ![scrollApp isEqualToString:app]) DKMouseStopScroll();
    double x = wheelAxis(event, kCGScrollWheelEventDeltaAxis2, kCGScrollWheelEventFixedPtDeltaAxis2,
                         kCGScrollWheelEventPointDeltaAxis2, [wheel[@"reverseX"] boolValue], smooth);
    double y = wheelAxis(event, kCGScrollWheelEventDeltaAxis1, kCGScrollWheelEventFixedPtDeltaAxis1,
                         kCGScrollWheelEventPointDeltaAxis1, [wheel[@"reverseY"] boolValue], smooth);
    if (!smooth || (!x && !y)) return NO;

    // Level 5 preserves the system's total distance, spread over several frames.
    double speed = [settings[@"speed"] doubleValue] / 5.0;
    addDistance(&horizontal, x * speed);
    addDistance(&vertical, y * speed);
    scrollPoint = CGEventGetLocation(event);
    scrollFlags = flags;
    scrollApp = app;
    startScroll();
    return YES;
}

static CGPoint trackingFraction;

void DKMouseResetTracking(void) {
    trackingFraction = CGPointZero;
}

void DKMouseTrack(CGEventRef event, NSDictionary *tracking) {
    if (![tracking[@"enabled"] boolValue] || CGEventGetIntegerValueField(event, kCGMouseEventSubtype) ||
        CGEventGetIntegerValueField(event, kCGEventSourceUserData) == DKMouseTag) return;
    double speed = [tracking[@"speed"] doubleValue];
    BOOL linear = [tracking[@"linear"] boolValue];
    if (speed == 1 && !linear) return;

    double dx = CGEventGetIntegerValueField(event, kCGMouseEventDeltaX);
    double dy = CGEventGetIntegerValueField(event, kCGMouseEventDeltaY);
    double rawX = linear ? CGEventGetDoubleValueField(event, kCGEventUnacceleratedPointerMovementX) : 0;
    double rawY = linear ? CGEventGetDoubleValueField(event, kCGEventUnacceleratedPointerMovementY) : 0;
    // Some drivers expose only accelerated deltas. Keep the mouse usable in that case.
    BOOL hasRaw = rawX || rawY;
    double x = (hasRaw ? rawX : dx) * speed + trackingFraction.x;
    double y = (hasRaw ? rawY : dy) * speed + trackingFraction.y;
    double newX = nearbyint(x), newY = nearbyint(y);
    trackingFraction = CGPointMake(x - newX, y - newY);

    CGPoint point = CGEventGetLocation(event);
    CGEventSetLocation(event, CGPointMake(point.x + newX - dx, point.y + newY - dy));
    CGEventSetIntegerValueField(event, kCGMouseEventDeltaX, newX);
    CGEventSetIntegerValueField(event, kCGMouseEventDeltaY, newY);
}

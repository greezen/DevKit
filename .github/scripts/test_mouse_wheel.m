// This test never posts input. Capture the same CGEvents the smoothing timer would send.
#import <AppKit/AppKit.h>
#import <assert.h>

static int frames, pixelsX, pixelsY;
static void captureWheel(CGEventTapLocation location, CGEventRef event);
#define CGEventPost captureWheel
#import "../../src-tauri/src/mouse/wheel.m"
#undef CGEventPost

static void captureWheel(CGEventTapLocation location, CGEventRef event) {
    assert(location == kCGSessionEventTap);
    assert(CGEventGetIntegerValueField(event, kCGEventSourceUserData) == DKMouseTag);
    assert(CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous));
    ++frames;
    pixelsX += CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2);
    pixelsY += CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1);
}

static CGEventRef wheelEvent(CGScrollEventUnit unit, int y, int x) {
    CGEventRef event = CGEventCreateScrollWheelEvent2(NULL, unit, 2, y, x, 0);
    assert(event);
    CGEventSetFlags(event, 0);
    return event;
}

static void finishScroll(void) {
    for (int i = 0; i < 100 && scrollTimer; i++) advanceScroll(1.0 / 120);
    assert(!scrollTimer);
}

static void testScroll(void) {
    NSDictionary *config = @{
        @"smooth": @YES, @"speed": @5, @"reverseX": @YES, @"reverseY": @NO,
        @"apps": @[@{@"app": @"test", @"smooth": @NO, @"speed": @3},
                   @{@"app": @"fast", @"smooth": @YES, @"speed": @9},
                   @{@"app": @"slow", @"smooth": @YES, @"speed": @2}]
    };

    CGEventRef event = wheelEvent(kCGScrollEventUnitLine, 3, -2);
    int x = CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2);
    int y = CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1);
    assert(!DKMouseScroll(event, config, @"test"));
    assert(CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2) == 2);
    assert(CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2) == -x);
    assert(CGEventGetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis2) == 2);
    assert(CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1) == y);
    assert(!scrollTimer);
    CFRelease(event);

    event = wheelEvent(kCGScrollEventUnitLine, 3, -2);
    assert(DKMouseScroll(event, config, @"fast"));
    finishScroll();
    assert(pixelsX == lround(-1.8*x) && pixelsY == lround(1.8*y) && frames > 2);
    pixelsX = pixelsY = frames = 0;

    assert(DKMouseScroll(event, config, @"slow"));
    finishScroll();
    assert(pixelsX == lround(-0.4*x) && pixelsY == lround(0.4*y));
    pixelsX = pixelsY = frames = 0;

    assert(DKMouseScroll(event, config, @"fast"));
    assert(DKMouseScroll(event, config, @"other"));
    finishScroll();
    assert(pixelsX == -x && pixelsY == y);
    pixelsX = pixelsY = frames = 0;

    assert(DKMouseScroll(event, config, @"other"));
    CGEventRef reverse = wheelEvent(kCGScrollEventUnitLine, -3, -2);
    assert(DKMouseScroll(reverse, config, @"other"));
    finishScroll();
    assert(pixelsX == -2*x && pixelsY == -y);
    CFRelease(reverse);

    assert(DKMouseScroll(event, config, @"other"));
    CGEventSetFlags(event, kCGEventFlagMaskControl);
    assert(!DKMouseScroll(event, config, @"other"));
    assert(!scrollTimer && CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2) == -2);
    CGEventSetFlags(event, 0);
    CGEventSetIntegerValueField(event, kCGScrollWheelEventMomentumPhase, 1);
    assert(!DKMouseScroll(event, config, @"other"));
    CFRelease(event);

    event = wheelEvent(kCGScrollEventUnitPixel, 10, 8);
    assert(!DKMouseScroll(event, config, @"other"));
    assert(CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2) == 8);
    CFRelease(event);

    NSDictionary *optIn = @{@"smooth": @NO, @"reverseY": @YES, @"apps": config[@"apps"]};
    event = wheelEvent(kCGScrollEventUnitLine, 3, -2);
    assert(DKMouseScroll(event, optIn, @"fast"));
    pixelsX = pixelsY = frames = 0;
    finishScroll();
    assert(pixelsX == lround(1.8*x) && pixelsY == lround(-1.8*y));
    assert(!DKMouseScroll(event, optIn, @"other"));
    assert(CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1) == -y);
    assert(CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2) == x);
    CFRelease(event);
    DKMouseStopScroll();
}

static void testTracking(void) {
    CGEventRef event = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, CGPointMake(150, 50), 0);
    CGEventSetIntegerValueField(event, kCGMouseEventDeltaX, 10);
    CGEventSetIntegerValueField(event, kCGMouseEventDeltaY, -20);
    CGEventSetIntegerValueField(event, kCGEventUnacceleratedPointerMovementX, 2);
    CGEventSetIntegerValueField(event, kCGEventUnacceleratedPointerMovementY, -4);
    DKMouseTrack(event, @{@"enabled": @NO});
    assert(CGPointEqualToPoint(CGEventGetLocation(event), CGPointMake(150, 50)));
    DKMouseTrack(event, @{@"enabled": @YES, @"linear": @YES, @"speed": @2});
    assert(CGPointEqualToPoint(CGEventGetLocation(event), CGPointMake(144, 62)));
    assert(CGEventGetIntegerValueField(event, kCGMouseEventDeltaX) == 4);
    assert(CGEventGetIntegerValueField(event, kCGMouseEventDeltaY) == -8);
    DKMouseResetTracking();
    int total = 0;
    for (int i = 0; i < 10; i++) {
        CGEventSetIntegerValueField(event, kCGMouseEventDeltaX, 1);
        DKMouseTrack(event, @{@"enabled": @YES, @"linear": @NO, @"speed": @0.3});
        total += CGEventGetIntegerValueField(event, kCGMouseEventDeltaX);
    }
    assert(total == 3);
    DKMouseResetTracking();
    CGEventSetIntegerValueField(event, kCGMouseEventDeltaX, 5);
    CGEventSetIntegerValueField(event, kCGEventUnacceleratedPointerMovementX, 0);
    CGEventSetIntegerValueField(event, kCGEventUnacceleratedPointerMovementY, 0);
    DKMouseTrack(event, @{@"enabled": @YES, @"linear": @YES, @"speed": @2});
    assert(CGEventGetIntegerValueField(event, kCGMouseEventDeltaX) == 10);
    CFRelease(event);
}

int main(void) {
    @autoreleasepool {
        testScroll();
        testTracking();
    }
    return 0;
}

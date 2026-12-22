#import "../../src-tauri/src/mouse/mouse.h"
#include <assert.h>

// Intercept events before posting. Running this test must not affect other apps or need AX permission.
static NSMutableArray<NSEvent *> *events;
static void capture(CGEventRef event) {
    assert(CGEventGetIntegerValueField(event, kCGEventSourceUserData) == DKMouseTag);
    [events addObject:[NSEvent eventWithCGEvent:event]];
}

#define CGEventPost(tap, event) capture(event)
static CGEventFlags heldFlags;
#define CGEventSourceFlagsState(state) heldFlags
#import "../../src-tauri/src/mouse/actions.m"

void DKMouseReport(NSString *message, BOOL error) {
    NSLog(@"%@ %d", message, error);
    assert(false);
}

static NSDictionary *rule(NSString *name) {
    [events removeAllObjects];
    return @{@"action": @{@"kind": @"simulate", @"value": name}, @"cursor": @NO};
}

static void keyPair(CGKeyCode key, CGEventFlags flags) {
    assert(events.count == 2);
    assert(events.firstObject.type == NSEventTypeKeyDown && events.lastObject.type == NSEventTypeKeyUp);
    for (NSEvent *event in events) {
        assert(event.keyCode == key);
        assert(CGEventGetFlags(event.CGEvent) == flags);
    }
    [events removeAllObjects];
}

static void controlArrow(CGKeyCode key) {
    // Inspect both modifier edges and the two navigation-key flags. A
    // Control flag alone still reaches editors, but misses the Spaces hotkey.
    assert(events.count == 4);
    assert(events[0].type == NSEventTypeFlagsChanged && events[0].keyCode == kVK_Control);
    assert(CGEventGetFlags(events[0].CGEvent) == kCGEventFlagMaskControl);
    assert(events[3].type == NSEventTypeFlagsChanged && events[3].keyCode == kVK_Control);
    assert(CGEventGetFlags(events[3].CGEvent) == 0);
    [events removeLastObject];
    [events removeObjectAtIndex:0];
    keyPair(key, kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad);
}

int main(void) {
    @autoreleasepool {
        events = [NSMutableArray new];
        CGPoint origin = CGPointMake(104, 32);
        assert(sendKey(123, 8, nil));
        keyPair(kVK_LeftArrow, kCGEventFlagMaskCommand);
        assert(sendKey(kVK_LeftArrow, Ctrl, nil));
        controlArrow(kVK_LeftArrow);
        assert(sendKey(kVK_RightArrow, Ctrl, nil));
        controlArrow(kVK_RightArrow);
        assert(preset(@"previousSpace", nil, origin));
        controlArrow(kVK_LeftArrow);
        assert(preset(@"nextSpace", nil, origin));
        controlArrow(kVK_RightArrow);
        heldFlags = kCGEventFlagMaskControl;
        assert(sendKey(kVK_RightArrow, Ctrl, nil));
        keyPair(kVK_RightArrow, kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad);
        heldFlags = 0;
        assert(preset(@"pageBottom", nil, origin));
        keyPair(kVK_DownArrow, kCGEventFlagMaskCommand);
        // Use our own process so the test never presses a real Finder menu item.
        assert(closeTab(NSRunningApplication.currentApplication));
        keyPair(kVK_ANSI_W, kCGEventFlagMaskCommand);
        assert(preset(@"previousApp", nil, origin));
        keyPair(kVK_Tab, kCGEventFlagMaskCommand);
        assert(preset(@"fineBrightnessDown", nil, origin));
        assert(events.count == 2 && events.firstObject.type == NSEventTypeSystemDefined);
        assert(events.firstObject.data1 >> 16 == NX_KEYTYPE_BRIGHTNESS_DOWN);
        assert((events.firstObject.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) ==
               (NSEventModifierFlagOption | NSEventModifierFlagShift));
        [events removeAllObjects];
        assert(preset(@"rightClick", nil, origin));
        assert(events.firstObject.type == NSEventTypeRightMouseDown && events.lastObject.type == NSEventTypeRightMouseUp);
        assert(CGPointEqualToPoint(CGEventGetLocation(events.firstObject.CGEvent), origin));

        NSDictionary *desktop = rule(@"desktop");
        simulate(desktop, origin, CGPointMake(4, -12), NO);
        assert(events.count == 0);
        simulate(desktop, origin, CGPointMake(5, -40), NO);
        simulate(desktop, origin, CGPointMake(1, -60), NO);
        simulate(desktop, origin, CGPointZero, YES);
        controlArrow(kVK_UpArrow);
        simulate(desktop, origin, CGPointMake(44, -1), NO);
        simulate(desktop, origin, CGPointMake(51, 1), NO);
        simulate(desktop, origin, CGPointZero, YES);
        controlArrow(kVK_RightArrow);

        NSDictionary *zoom = rule(@"zoomRotate");
        simulate(zoom, origin, CGPointMake(0, -40), NO);
        simulate(zoom, origin, CGPointZero, YES);
        assert(events.count == 3);
        assert(events.firstObject.type == NSEventTypeMagnify && events.firstObject.phase == NSEventPhaseBegan);
        assert(events[1].phase == NSEventPhaseChanged && fabs(events[1].magnification - 0.2) < 0.001);
        assert(events.lastObject.phase == NSEventPhaseEnded);

        [events removeAllObjects];
        simulate(zoom, origin, CGPointMake(30, -1), NO);
        simulate(nil, CGPointZero, CGPointZero, YES);
        assert(events[1].type == NSEventTypeRotate && events[1].rotation == -15);
        assert(events.lastObject.phase == NSEventPhaseCancelled);
        simulate(rule(@"smartZoom"), origin, CGPointZero, YES);
        assert(events.count == 1 && events.firstObject.type == NSEventTypeSmartMagnify);

        NSDictionary *scroll = rule(@"scroll");
        simulate(scroll, origin, CGPointMake(8, -12), NO);
        simulate(scroll, origin, CGPointZero, YES);
        assert(events.count == 1 && events.firstObject.type == NSEventTypeScrollWheel);
        assert(events.firstObject.scrollingDeltaX == 8 && events.firstObject.scrollingDeltaY == -12);

        assert(openTarget(@"https://example.net/") && openTarget(@"~/Documents").fileURL);
        assert(!openTarget(@"not a path") && !openTarget(@"javascript:alert()") && !openTarget(@"ftp://example.net"));

        // A new configuration invalidates both the running script and pending actions.
        // Interrupt stdin mid-write to catch accidental SIGPIPE on shutdown.
        unsigned revision = atomic_load(&generation);
        NSString *source = [@"delay 10\n--" stringByPaddingToLength:65000 withString:@"A" startingAtIndex:0];
        assert(runScript(source, revision));
        NSTask *task = scriptTask;
        assert(task.running);
        DKMouseStopActions();
        [task waitUntilExit];
        assert(task.terminationStatus != 0);
        assert(runScript(source, revision));
        assert(!scriptTask);
    }
}

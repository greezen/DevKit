#import "../../src-tauri/src/mouse/devices.m"
#include <assert.h>

// Keep this test independent of permissions and connected hardware.
void DKMouseCancel(void) {}

void DKMouseInput(NSString *device, NSInteger raw, BOOL pressed) {
    (void)device; (void)raw; (void)pressed;
    assert(false);
}

int main(void) {
    @autoreleasepool {
        assert(isTouchDevice(NO, 0, 0, @"Magic Trackpad"));
        assert(isTouchDevice(YES, 0x05ac, 0, @""));
        assert(isTouchDevice(NO, 0x05ac, 0x0269, @""));
        assert(!isTouchDevice(NO, 0x046d, 0xc53f, @"Wireless Mouse"));
        assert(sideButton(kHIDPage_KeyboardOrKeypad, 4) == -1);
        assert(sideButton(kHIDPage_Button, 4) == 3);
        assert(sideButton(kHIDPage_Button, 9) == 8);
        assert(sideButton(kHIDPage_Button, 32) == 31);
        assert(sideButton(kHIDPage_Button, 0) == -1);
        assert(sideButton(kHIDPage_Consumer, kHIDUsage_Csmr_ACBack) == 65534);
        assert(sideButton(kHIDPage_Consumer, kHIDUsage_Csmr_ACForward) == 65535);
        assert(sideButton(kHIDPage_Consumer, kHIDUsage_Csmr_ACPan) == -1);
        NSString *first = deviceID(1, 2, @"port-a");
        NSString *second = deviceID(1, 2, @"port-b");
        assert(![first isEqual:second] && [first isEqual:deviceID(1, 2, @"port-a")]);
        assert(![first containsString:@"port-a"]);
        sources = [NSMapTable strongToStrongObjectsMapTable];
        [sources setObject:@{@"id":touchDevice} forKey:@0];
        [sources setObject:@{@"id":first, @"name":@"A"} forKey:@1];
        [sources setObject:@{@"id":first, @"name":@"A"} forKey:@2];
        assert(DKMouseDevices().count == 1);

        CGEventRef e = CGEventCreateMouseEvent(NULL, kCGEventOtherMouseDown, CGPointZero, 3);
        const uint64_t t = 1000000000;
        CGEventSetTimestamp(e, t);
        assert([DKMouseDevice(e) isEqual:first]);
        [sources setObject:@{@"id":second, @"name":@"B"} forKey:@3];
        assert([DKMouseDevice(e) isEqual:@""]);
        presses[3] = (DKMouseSample){t - 1000000, second};
        assert([DKMouseDevice(e) isEqual:second] && quartzPress[3] == t);
        motion = (DKMouseSample){t, touchDevice};
        CGEventSetType(e, kCGEventOtherMouseUp);
        CGEventSetIntegerValueField(e, kCGMouseEventButtonNumber, 3);
        assert([DKMouseDevice(e) isEqual:second]);
        assert(!pressSource[3]);
        CGEventSetType(e, kCGEventMouseMoved);
        assert([DKMouseDevice(e) isEqual:touchDevice]);
        CGEventSetType(e, kCGEventScrollWheel);
        wheel = (DKMouseSample){t, first};
        assert([DKMouseDevice(e) isEqual:first]);
        CGEventSetTimestamp(e, t + 100000000);
        assert([DKMouseDevice(e) isEqual:@""]);
        CFRelease(e);

        // Movement on the trackpad immediately precedes a mouse event.
        // Quartz may deliver that event before the corresponding HID report.
        [sources removeObjectForKey:@3];
        assert(DKMouseDevices().count == 1);
        motion = (DKMouseSample){t - 10000000, touchDevice};
        wheel = (DKMouseSample){0};
        e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, 1);
        CGEventSetTimestamp(e, t);
        assert([DKMouseDevice(e) isEqual:first]);
        CGEventSetIntegerValueField(e, kCGScrollWheelEventIsContinuous, 1);
        assert([DKMouseDevice(e) isEqual:touchDevice]);
        CFRelease(e);
        e = CGEventCreateMouseEvent(NULL, kCGEventOtherMouseDown, CGPointZero, 2);
        CGEventSetTimestamp(e, t);
        assert([DKMouseDevice(e) isEqual:first]);
        CGEventSetType(e, kCGEventOtherMouseDragged);
        assert([DKMouseDevice(e) isEqual:first]);
        CGEventSetType(e, kCGEventOtherMouseUp);
        assert([DKMouseDevice(e) isEqual:first]);
        CFRelease(e);
    }
}

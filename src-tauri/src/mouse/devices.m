#import "mouse.h"
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/hid/IOHIDUsageTables.h>
#import <mach/mach_time.h>

// The manager and Quartz tap share the main run loop. Never seize a device or
// read a keyboard report. Composite mice expose more than just pointing data.
static IOHIDManagerRef manager;
static NSMapTable<id, NSDictionary *> *sources;
static mach_timebase_info_data_t timebase;

// Quartz has no public mouse device ID. Keep a time-limited association for
// each kind of input instead of assuming that the first USB mouse sent it.
typedef struct {
    uint64_t time;
    NSString *device;
} DKMouseSample;
static DKMouseSample motion, wheel, presses[32], releases[32];
static uint64_t quartzPress[32], quartzRelease[32];
static NSString *pressSource[32];
static NSString *const touchDevice = @"trackpad";

static BOOL nearby(uint64_t a, uint64_t b, unsigned milliseconds) {
    return a && b && (a > b ? a - b : b - a) <= milliseconds * 1000000ULL;
}

static id property(IOHIDDeviceRef device, NSString *key) {
    return (__bridge id)IOHIDDeviceGetProperty(device, (__bridge CFStringRef)key);
}

static NSString *label(IOHIDDeviceRef device, NSString *key) {
    id value = property(device, key);
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static BOOL isTouchDevice(BOOL builtIn, unsigned vendor, unsigned product, NSString *name) {
    return [name localizedCaseInsensitiveContainsString:@"trackpad"] ||
           [name localizedCaseInsensitiveContainsString:@"magic mouse"] ||
           (vendor == 0x05ac && (builtIn || product == 0x030d || product == 0x0269));
}

// Keep raw serial numbers and Bluetooth addresses out of the saved profile.
static NSString *deviceID(unsigned vendor, unsigned product, NSString *identity) {
    uint64_t fingerprint = 14695981039346656037ULL;
    for (NSUInteger i = 0; i < identity.length; i++) {
        fingerprint = (fingerprint ^ [identity characterAtIndex:i]) * 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%04x:%04x:%016llx", vendor, product, fingerprint];
}

static NSDictionary *describeDevice(IOHIDDeviceRef device) {
    NSString *name = label(device, @kIOHIDProductKey);
    unsigned vendor = [property(device, @kIOHIDVendorIDKey) unsignedIntValue];
    unsigned product = [property(device, @kIOHIDProductIDKey) unsignedIntValue];
    BOOL builtIn = [property(device, @kIOHIDBuiltInKey) boolValue];
    if (isTouchDevice(builtIn, vendor, product, name) ||
        IOHIDDeviceConformsTo(device, kHIDPage_Digitizer, kHIDUsage_Dig_TouchPad)) {
        return @{@"id":touchDevice};
    }
    NSString *identity = label(device, @kIOHIDPhysicalDeviceUniqueIDKey);
    if (!identity.length) identity = label(device, @kIOHIDSerialNumberKey);
    if (!identity.length) identity = [property(device, @kIOHIDLocationIDKey) description];
    return @{
        @"id":deviceID(vendor, product, identity), @"name":name.length ? name : @"HID 鼠标",
        @"vendor":@(vendor), @"product":@(product),
        @"manufacturer":label(device, @kIOHIDManufacturerKey),
        @"transport":label(device, @kIOHIDTransportKey)
    };
}

static void connected(void *context, IOReturn result, void *sender, IOHIDDeviceRef device) {
    (void)context; (void)sender;
    if (result == kIOReturnSuccess)
        [sources setObject:describeDevice(device) forKey:(__bridge id)device];
}

static void disconnected(void *context, IOReturn result, void *sender, IOHIDDeviceRef device) {
    (void)context; (void)result; (void)sender;
    NSString *identity = [sources objectForKey:(__bridge id)device][@"id"];
    if (identity && ![identity isEqual:touchDevice]) DKMouseCancel();
    [sources removeObjectForKey:(__bridge id)device];
}

NSArray *DKMouseDevices(void) {
    NSMutableDictionary *unique = [NSMutableDictionary dictionary];
    if (sources) {
        for (NSDictionary *info in sources.objectEnumerator) unique[info[@"id"]] = info;
    } else {
        // Listing hardware doesn't require opening or listening to the device.
        IOHIDManagerRef snapshot = IOHIDManagerCreate(NULL, 0);
        if (!snapshot) return @[];
        IOHIDManagerSetDeviceMatching(snapshot, (__bridge CFDictionaryRef)@{
            @kIOHIDDeviceUsagePageKey:@(kHIDPage_GenericDesktop), @kIOHIDDeviceUsageKey:@(kHIDUsage_GD_Mouse)
        });
        NSSet *devices = CFBridgingRelease(IOHIDManagerCopyDevices(snapshot));
        for (id item in devices) {
            NSDictionary *info = describeDevice((__bridge IOHIDDeviceRef)item);
            unique[info[@"id"]] = info;
        }
        CFRelease(snapshot);
    }
    [unique removeObjectForKey:touchDevice];
    return [unique.allValues sortedArrayUsingDescriptors:@[
        [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES],
        [NSSortDescriptor sortDescriptorWithKey:@"id" ascending:YES]
    ]];
}

static NSString *onlyMouse(void) {
    NSString *identity = nil;
    for (NSDictionary *info in sources.objectEnumerator) {
        if ([info[@"id"] isEqual:touchDevice]) continue;
        if (identity && ![identity isEqual:info[@"id"]]) return nil;
        identity = info[@"id"];
    }
    return identity;
}

NSString *DKMouseDevice(CGEventRef event) {
    uint64_t time = CGEventGetTimestamp(event);
    CGEventType type = CGEventGetType(event);
    NSString *recent = nearby(time, motion.time, 60) ? motion.device : @"";
    BOOL down = type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown ||
                type == kCGEventOtherMouseDown;
    if (down || type == kCGEventLeftMouseUp || type == kCGEventRightMouseUp ||
        type == kCGEventOtherMouseUp) {
        int64_t index = CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
        if (index >= 0 && index < 32) {
            (down ? quartzPress : quartzRelease)[index] = time;
            DKMouseSample sample = (down ? presses : releases)[index];
            NSString *origin = nearby(time, sample.time, 20) ? sample.device : nil;
            // Quartz can precede HID. A trackpad motion does not identify the
            // source of a middle/side click. Prefer the sole connected mouse.
            if (!origin && index >= 2) origin = onlyMouse();
            origin = origin ?: recent;
            // Retain even the unknown source through a release. A trackpad
            // movement during a drag must not leave the mouse button stuck.
            if (down) pressSource[index] = origin;
            else {
                origin = pressSource[index] ?: origin;
                pressSource[index] = nil;
            }
            return origin;
        }
    }
    if (type == kCGEventLeftMouseDragged || type == kCGEventRightMouseDragged ||
        type == kCGEventOtherMouseDragged) {
        int64_t index = CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
        if (index >= 0 && index < 32 && pressSource[index]) return pressSource[index];
    }
    if (type == kCGEventScrollWheel) {
        if (nearby(time, wheel.time, 32)) return wheel.device;
        if (!CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous))
            return onlyMouse() ?: @"";
    }
    return recent;
}

static NSInteger sideButton(unsigned page, unsigned usage) {
    if (page == kHIDPage_Button && usage > 0 && usage <= 65534) return usage - 1;
    if (page == kHIDPage_Consumer && usage == kHIDUsage_Csmr_ACBack) return 65534;
    if (page == kHIDPage_Consumer && usage == kHIDUsage_Csmr_ACForward) return 65535;
    return -1;
}

static void inputValue(void *context, IOReturn result, void *sender, IOHIDValueRef value) {
    (void)context; (void)sender;
    if (result != kIOReturnSuccess || IOHIDValueGetLength(value) > (CFIndex)sizeof(CFIndex)) return;
    IOHIDElementRef element = IOHIDValueGetElement(value);
    id device = (__bridge id)IOHIDElementGetDevice(element);
    NSDictionary *info = [sources objectForKey:device];
    if (!info) return;
    unsigned page = IOHIDElementGetUsagePage(element), usage = IOHIDElementGetUsage(element);
    BOOL pressed = IOHIDValueGetIntegerValue(value) != 0;
    uint64_t ticks = IOHIDValueGetTimeStamp(value);
    uint64_t time = (uint64_t)((double)ticks * timebase.numer / timebase.denom);
    DKMouseSample sample = {time, info[@"id"]};
    if (page == kHIDPage_GenericDesktop && (usage == kHIDUsage_GD_X || usage == kHIDUsage_GD_Y)) {
        if (pressed) motion = sample;
        return;
    }
    if ((page == kHIDPage_GenericDesktop && usage == kHIDUsage_GD_Wheel) ||
        (page == kHIDPage_Consumer && usage == kHIDUsage_Csmr_ACPan)) {
        if (pressed) wheel = sample;
        return;
    }
    NSInteger raw = sideButton(page, usage);
    if (raw < 0) return;
    if (raw < 32) (pressed ? presses : releases)[raw] = sample;
    if (raw < 3 || [sample.device isEqual:touchDevice]) return;

    // Either callback may arrive first. Only synthesize the extra HID button
    // if macOS did not already deliver a matching Quartz event.
    uint64_t *seen = pressed ? quartzPress : quartzRelease;
    if (raw < 32 && nearby(time, seen[raw], 20)) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 45 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if ([sources objectForKey:device] != info) return;
        if (raw < 32 && nearby(time, seen[raw], 20)) return;
        DKMouseInput(info[@"id"], raw, pressed);
    });
}

static NSDictionary *elementFilter(unsigned page, unsigned usage) {
    return @{@kIOHIDElementUsagePageKey:@(page), @kIOHIDElementUsageKey:@(usage)};
}

void DKMouseStartDevices(void) {
    if (manager || !CGPreflightListenEventAccess()) return;
    manager = IOHIDManagerCreate(NULL, kIOHIDManagerOptionNone);
    if (!manager) return;
    sources = [NSMapTable strongToStrongObjectsMapTable];
    mach_timebase_info(&timebase);
    IOHIDManagerSetDeviceMatchingMultiple(manager, (__bridge CFArrayRef)@[
        @{@kIOHIDDeviceUsagePageKey:@(kHIDPage_GenericDesktop), @kIOHIDDeviceUsageKey:@(kHIDUsage_GD_Mouse)},
        @{@kIOHIDDeviceUsagePageKey:@(kHIDPage_Digitizer), @kIOHIDDeviceUsageKey:@(kHIDUsage_Dig_TouchPad)}
    ]);
    IOHIDManagerSetInputValueMatchingMultiple(manager, (__bridge CFArrayRef)@[
        @{@kIOHIDElementUsagePageKey:@(kHIDPage_Button)},
        elementFilter(kHIDPage_GenericDesktop, kHIDUsage_GD_X),
        elementFilter(kHIDPage_GenericDesktop, kHIDUsage_GD_Y),
        elementFilter(kHIDPage_GenericDesktop, kHIDUsage_GD_Wheel),
        elementFilter(kHIDPage_Consumer, kHIDUsage_Csmr_ACPan),
        elementFilter(kHIDPage_Consumer, kHIDUsage_Csmr_ACBack),
        elementFilter(kHIDPage_Consumer, kHIDUsage_Csmr_ACForward)
    ]);
    IOHIDManagerRegisterDeviceMatchingCallback(manager, connected, NULL);
    IOHIDManagerRegisterDeviceRemovalCallback(manager, disconnected, NULL);
    IOHIDManagerRegisterInputValueCallback(manager, inputValue, NULL);
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone);
}

void DKMouseStopDevices(void) {
    if (!manager) return;
    IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    IOHIDManagerClose(manager, kIOHIDOptionsTypeNone);
    CFRelease(manager);
    manager = NULL;
    sources = nil;
    motion = wheel = (DKMouseSample){0};
    for (int i = 0; i < 32; i++) {
        presses[i] = releases[i] = (DKMouseSample){0};
        pressSource[i] = nil;
        quartzPress[i] = quartzRelease[i] = 0;
    }
}

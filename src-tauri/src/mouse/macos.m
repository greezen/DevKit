#import "mouse.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static CFMachPortRef tap;
static CFRunLoopSourceRef source;
static NSDictionary *settings;
static NSString *message;
static BOOL failed;
static NSUInteger sequence;
static NSMutableSet *pressed;
static NSMutableArray *samples;
static NSTimeInterval diagnosticUntil;
static id appObserver;

void DKMouseReport(NSString *text, BOOL error) {
    message = [text copy];
    failed = error;
}

static NSString *frontApp(void) {
    return NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier ?: @"";
}

static BOOL diagnostics(void) {
    return diagnosticUntil > NSProcessInfo.processInfo.systemUptime && NSApp.active;
}

static void sample(NSString *device, NSInteger raw, NSInteger button, BOOL down, NSString *wheel) {
    if (!diagnostics()) return;
    if (!wheel.length) {
        if (down) [pressed addObject:@(button)];
        else [pressed removeObject:@(button)];
    }
    if (samples.count >= 64) [samples removeObjectAtIndex:0];
    [samples addObject:@{@"seq":@(++sequence), @"device":device, @"raw":@(raw), @"button":@(button),
                         @"down":@(down), @"pressed":pressed.allObjects, @"wheel":wheel}];
}

static NSInteger logicalButton(NSString *device, NSInteger raw) {
    if (raw < 3) return raw;
    NSInteger button = raw;
    for (NSDictionary *map in settings[@"mappings"]) {
        if ([map[@"raw"] integerValue] != raw) continue;
        if ([map[@"device"] isEqual:device]) return [map[@"button"] integerValue];
        if (![map[@"device"] length]) button = [map[@"button"] integerValue];
    }
    return button;
}

static BOOL handleButton(CGEventTapProxy proxy, CGEventRef event, NSString *device, NSInteger raw, BOOL down) {
    NSInteger button = logicalButton(device, raw);
    sample(device, raw, button, down, @"");
    if (down) DKMouseStopScroll();
    if (diagnostics()) {
        // The recognizer must be usable even when a button is assigned to quit or navigate.
        DKMouseCancel();
        return raw >= 3;
    }
    return DKMouseButton(proxy, event, raw, button, down, frontApp(), settings);
}

void DKMouseInput(NSString *device, NSInteger raw, BOOL down) {
    if (tap) handleButton(NULL, NULL, device, raw, down);
}

static NSInteger wheelDirection(CGEventRef event) {
    double x = CGEventGetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis2);
    double y = CGEventGetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis1);
    if (!x && !y) {
        x = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2);
        y = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1);
    }
    if (fabs(x) > fabs(y)) return x > 0 ? 2 : 3;
    return y > 0 ? 0 : y < 0 ? 1 : -1;
}

static CGEventRef filter(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *ctx) {
    (void)ctx;
    @autoreleasepool {
        if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
            DKMouseCancel();
            DKMouseStopScroll();
            if (tap) CGEventTapEnable(tap, true);
            return event;
        }
        if (!tap || CGEventGetIntegerValueField(event, kCGEventSourceUserData) == DKMouseTag) return event;
        NSString *device = DKMouseDevice(event);
        if ([device isEqual:@"trackpad"]) {
            if (type == kCGEventScrollWheel) DKMouseStopScroll();
            return event;
        }
        switch (type) {
            case kCGEventMouseMoved: case kCGEventLeftMouseDragged:
            case kCGEventRightMouseDragged: case kCGEventOtherMouseDragged:
                if (device.length) DKMouseTrack(event, settings[@"tracking"]);
                return DKMouseMove(proxy, event) ? NULL : event;
            case kCGEventScrollWheel: {
                if (CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous)) {
                    DKMouseStopScroll();
                    return event;
                }
                NSInteger direction = wheelDirection(event);
                if (direction >= 0 && diagnostics())
                    sample(device, -1, -1, NO, @[@"up",@"down",@"left",@"right"][direction]);
                NSString *app = frontApp();
                if (!diagnostics() && DKMouseWheelGesture(event, direction, app, settings)) {
                    DKMouseStopScroll();
                    return NULL;
                }
                return DKMouseScroll(event, settings[@"wheel"], app) ? NULL : event;
            }
            default: {
                BOOL down = type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown || type == kCGEventOtherMouseDown;
                NSInteger raw = CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber);
                return handleButton(proxy, event, device, raw, down) ? NULL : event;
            }
        }
    }
}

static void stop(void) {
    if (source) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        CFRelease(source);
        source = NULL;
    }
    if (tap) {
        CFMachPortInvalidate(tap);
        CFRelease(tap);
        tap = NULL;
    }
    if (appObserver) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:appObserver];
    appObserver = nil;
    DKMouseStopDevices();
    DKMouseCancel();
    DKMouseStopActions();
    DKMouseStopScroll();
    DKMouseResetTracking();
    DKMouseClearOverlay();
    diagnosticUntil = 0;
    samples = nil;
    pressed = nil;
    settings = nil;
    DKMouseReport(@"", NO);
}

static void apply(NSDictionary *config, BOOL prompt) {
    stop();
    if (![config[@"enabled"] boolValue]) return;
    if (!CGPreflightListenEventAccess() && !(prompt && CGRequestListenEventAccess())) {
        DKMouseReport(@"请在「系统设置 → 隐私与安全性 → 输入监控」中允许 DevKit，重启后重试。", YES);
        return;
    }
    NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt:@(prompt)};
    if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options)) {
        DKMouseReport(@"请在「系统设置 → 隐私与安全性 → 辅助功能」中允许 DevKit，然后重试。", YES);
        return;
    }
    CGEventMask mask = CGEventMaskBit(kCGEventLeftMouseDown) | CGEventMaskBit(kCGEventLeftMouseUp) |
        CGEventMaskBit(kCGEventRightMouseDown) | CGEventMaskBit(kCGEventRightMouseUp) |
        CGEventMaskBit(kCGEventOtherMouseDown) | CGEventMaskBit(kCGEventOtherMouseUp) |
        CGEventMaskBit(kCGEventMouseMoved) | CGEventMaskBit(kCGEventLeftMouseDragged) |
        CGEventMaskBit(kCGEventRightMouseDragged) | CGEventMaskBit(kCGEventOtherMouseDragged) |
        CGEventMaskBit(kCGEventScrollWheel);
    tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, mask, filter, NULL);
    if (tap) source = CFMachPortCreateRunLoopSource(NULL, tap, 0);
    if (!source) {
        stop();
        DKMouseReport(@"无法启动鼠标手势。请检查辅助功能和输入监控权限后重试。", YES);
        return;
    }
    settings = config;
    pressed = [NSMutableSet set];
    samples = [NSMutableArray array];
    DKMouseStartDevices();
    appObserver = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(__unused NSNotification *notification) { DKMouseStopScroll(); }];
    CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);
}

static NSDictionary *status(BOOL diagnose) {
    BOOL running = tap && CGEventTapIsEnabled(tap);
    if (diagnose && running && NSApp.active) diagnosticUntil = NSProcessInfo.processInfo.systemUptime + 0.6;
    else {
        diagnosticUntil = 0;
        [pressed removeAllObjects];
        [samples removeAllObjects];
    }
    NSArray *events = [samples copy];
    [samples removeAllObjects];
    return @{@"running":@(running), @"supported":@YES, @"message":message ?: @"", @"error":@(failed),
             @"devices":diagnose ? DKMouseDevices() : @[], @"events":events ?: @[]};
}

@interface DKAppChoice : NSObject
@property(nonatomic, strong) NSDictionary *selection;
@end

@implementation DKAppChoice
- (void)selectApp:(NSMenuItem *)item { self.selection = item.representedObject; }
@end

static NSDictionary *pickApp(void) {
    DKAppChoice *choice = [DKAppChoice new];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"选择应用"];
    NSMenuItem *browse = [menu addItemWithTitle:@"从文件中选择…" action:@selector(selectApp:) keyEquivalent:@""];
    browse.representedObject = @{};
    browse.target = choice;
    [menu addItem:NSMenuItem.separatorItem];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if (app.activationPolicy != NSApplicationActivationPolicyRegular || !app.bundleIdentifier.length ||
            [seen containsObject:app.bundleIdentifier]) continue;
        [seen addObject:app.bundleIdentifier];
        NSString *name = app.localizedName ?: app.bundleIdentifier;
        NSMenuItem *item = [menu addItemWithTitle:name action:@selector(selectApp:) keyEquivalent:@""];
        item.target = choice;
        item.representedObject = @{@"id":app.bundleIdentifier, @"name":name};
        NSImage *icon = [app.icon copy];
        icon.size = NSMakeSize(18, 18);
        item.image = icon;
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
    if (!choice.selection) return @{};
    if (choice.selection.count) return choice.selection;

    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowedContentTypes = @[UTTypeApplicationBundle];
    panel.directoryURL = [NSURL fileURLWithPath:@"/Applications"];
    panel.prompt = @"添加";
    if ([panel runModal] != NSModalResponseOK) return @{};
    NSString *identifier = [NSBundle bundleWithURL:panel.URL].bundleIdentifier;
    if (!identifier.length) return @{@"error":@"无法识别应用的 Bundle ID。"};
    NSString *name = [NSFileManager.defaultManager displayNameAtPath:panel.URL.path].stringByDeletingPathExtension;
    return @{@"id":identifier, @"name":name};
}

static NSDictionary *appIcons(NSArray *identifiers) {
    NSMutableDictionary *icons = [NSMutableDictionary dictionary];
    for (NSString *identifier in identifiers) {
        NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:identifier];
        if (!url) continue;
        NSImage *image = [NSWorkspace.sharedWorkspace iconForFile:url.path];
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:40
            pixelsHigh:40 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
        [image drawInRect:NSMakeRect(0,0,40,40)];
        [NSGraphicsContext restoreGraphicsState];
        NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (png) icons[identifier] = [@"data:image/png;base64," stringByAppendingString:[png base64EncodedStringWithOptions:0]];
    }
    return icons;
}

// Only the typed Rust command adapters construct requests. The result is owned by Rust.
char *dk_mouse_request(const uint8_t *bytes, size_t size) {
    @autoreleasepool {
        NSDictionary *request = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:size] options:0 error:nil];
        __block NSDictionary *result;
        void (^run)(void) = ^{
            if (request[@"pick"]) result = pickApp();
            else if (request[@"export"]) result = DKMouseExport(request[@"export"], [request[@"drag"] boolValue]);
            else if (request[@"icons"]) result = appIcons(request[@"icons"]);
            else {
                if (request[@"config"]) apply(request[@"config"], [request[@"prompt"] boolValue]);
                result = status([request[@"diagnose"] boolValue]);
            }
        };
        if (NSThread.isMainThread) run();
        else dispatch_sync(dispatch_get_main_queue(), run);
        NSData *json = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
        return json ? strndup(json.bytes, json.length) : NULL;
    }
}

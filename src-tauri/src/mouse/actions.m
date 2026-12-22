#import "mouse.h"
#import <Carbon/Carbon.h>
#import <IOKit/hidsystem/ev_keymap.h>
#import <fcntl.h>
#import <stdatomic.h>

#include "windows.inc"

// AX calls can wait on another process. Never make them from the tap or from the main run loop.
static dispatch_queue_t actionQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("devkit.mouse.actions", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static atomic_uint generation;
static NSTask *scriptTask;

static void reportFailure(NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{ DKMouseReport(message, YES); });
}

static void postEvent(CGEventRef event) {
    CGEventSetIntegerValueField(event, kCGEventSourceUserData, DKMouseTag);
    CGEventPost(kCGHIDEventTap, event);
}

enum { Ctrl = 1, Opt = 2, Shift = 4, Cmd = 8, Fn = 16 };
static CGEventFlags eventFlags(int mask) {
    return ((mask & Ctrl) ? kCGEventFlagMaskControl : 0) |
           ((mask & Opt) ? kCGEventFlagMaskAlternate : 0) |
           ((mask & Shift) ? kCGEventFlagMaskShift : 0) |
           ((mask & Cmd) ? kCGEventFlagMaskCommand : 0) |
           ((mask & Fn) ? kCGEventFlagMaskSecondaryFn : 0);
}

// Mission Control matches the modifier transition and the arrow's navigation
// flags. Sending just a Control-flagged arrow can reach the foreground app
// instead. Never release a Control key that the user is holding.
static bool sendControlArrow(CGKeyCode key) {
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    if (!source) return false;
    bool held = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState) & kCGEventFlagMaskControl;
    CGEventFlags arrowFlags = kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad;
    CGEventRef press = held ? NULL : CGEventCreateKeyboardEvent(source, kVK_Control, true);
    CGEventRef down = CGEventCreateKeyboardEvent(source, key, true);
    CGEventRef up = CGEventCreateKeyboardEvent(source, key, false);
    CGEventRef release = held ? NULL : CGEventCreateKeyboardEvent(source, kVK_Control, false);
    // Allocate the whole sequence before posting anything to avoid a stuck key.
    bool ready = down && up && (held || (press && release));
    if (ready) {
        CGEventSetFlags(down, arrowFlags);
        CGEventSetFlags(up, arrowFlags);
        if (press) {
            CGEventSetFlags(press, kCGEventFlagMaskControl);
            postEvent(press);
        }
        postEvent(down);
        postEvent(up);
        if (release) {
            CGEventSetFlags(release, 0);
            postEvent(release);
        }
    }
    if (press) CFRelease(press);
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    if (release) CFRelease(release);
    CFRelease(source);
    return ready;
}

enum { DKMouseTextChunk = 20 };
static bool sendKey(CGKeyCode key, int mask, NSString *text) {
    if (!text && mask == Ctrl && key >= kVK_LeftArrow && key <= kVK_UpArrow)
        return sendControlArrow(key);
    if (text.length > DKMouseTextChunk) return false;
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, key, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, key, false);
    if (down && up) {
        CGEventSetFlags(down, eventFlags(mask));
        CGEventSetFlags(up, eventFlags(mask));
        if (text) {
            unichar characters[DKMouseTextChunk];
            [text getCharacters:characters range:NSMakeRange(0, text.length)];
            CGEventKeyboardSetUnicodeString(down, text.length, characters);
            CGEventKeyboardSetUnicodeString(up, text.length, characters);
        }
        postEvent(down);
        postEvent(up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return down && up;
}

static bool typeMouseText(NSString *text) {
    if (!text.length || IsSecureEventInputEnabled()) return false;
    NSRunningApplication *target = NSWorkspace.sharedWorkspace.frontmostApplication;
    for (NSUInteger start = 0; start < text.length;) {
        NSUInteger end = MIN(start + DKMouseTextChunk, text.length);
        if (end < text.length && CFStringIsSurrogateHighCharacter([text characterAtIndex:end - 1])) --end;
        if (!target.active || IsSecureEventInputEnabled() ||
            !sendKey(0, 0, [text substringWithRange:NSMakeRange(start, end - start)]))
            return false;
        start = end;
    }
    return true;
}

static bool mediaKey(int key, int mask) {
    // macOS represents consumer keys using subtype 8 with a down/up byte in data1.
    for (NSInteger state = NX_KEYDOWN; state <= NX_KEYUP; ++state) {
        NSEvent *event = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint
            modifierFlags:(state << 8) | eventFlags(mask) timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:0
            context:nil subtype:8 data1:(key << 16) | (state << 8) data2:-1];
        if (!event.CGEvent) return false;
        postEvent(event.CGEvent);
    }
    return true;
}

static bool click(CGPoint point, CGMouseButton button, int mask) {
    CGEventType downs[] = {kCGEventLeftMouseDown, kCGEventRightMouseDown, kCGEventOtherMouseDown};
    CGEventType ups[] = {kCGEventLeftMouseUp, kCGEventRightMouseUp, kCGEventOtherMouseUp};
    for (int i = 0; i < 2; ++i) {
        CGEventRef event = CGEventCreateMouseEvent(NULL, i ? ups[button] : downs[button], point, button);
        if (!event) return false;
        CGEventSetFlags(event, eventFlags(mask));
        CGEventSetIntegerValueField(event, kCGMouseEventClickState, 1);
        postEvent(event);
        CFRelease(event);
    }
    return true;
}

static NSURL *openTarget(NSString *argument) {
    if ([argument hasPrefix:@"/"] || [argument hasPrefix:@"~/"])
        return [NSURL fileURLWithPath:argument.stringByExpandingTildeInPath];
    NSURL *url = [NSURL URLWithString:argument];
    if (!url.host.length || ![@[@"https", @"http"] containsObject:url.scheme.lowercaseString]) return nil;
    return url;
}

static bool runScript(NSString *source, unsigned revision);

// Don't deliver Finder shortcuts to the current app if Finder failed to activate.
static bool finderKey(CGKeyCode key, int mask, unsigned revision) {
    NSRunningApplication *finder = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.finder"].firstObject;
    if (!finder) return false;
    if (!finder.active) {
        id app = CFBridgingRelease(AXUIElementCreateApplication(finder.processIdentifier));
        if (!axSet(app, kAXFrontmostAttribute, kCFBooleanTrue)) [finder activateWithOptions:0];
        NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 0.4;
        while (!finder.active && NSProcessInfo.processInfo.systemUptime < deadline)
            [NSThread sleepForTimeInterval:0.01];
    }
    return finder.active && revision == atomic_load(&generation) && sendKey(key, mask, nil);
}

static bool closeTab(NSRunningApplication *front) {
    if ([front.bundleIdentifier isEqual:@"com.apple.finder"]) return closeFinderTab(front);
    return front && sendKey(kVK_ANSI_W, Cmd, nil);
}

static bool preset(NSString *name, NSString *argument, CGPoint origin) {
    if ([name isEqual:@"closeTab"]) return closeTab(NSWorkspace.sharedWorkspace.frontmostApplication);
    unsigned revision = atomic_load(&generation);
    static NSDictionary *shortcuts, *finder, *media, *clicks, *paths, *appearance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shortcuts = @{
            @"pageBottom": @[@(kVK_DownArrow), @(Cmd)], @"pageTop": @[@(kVK_UpArrow), @(Cmd)],
            @"pageUp": @[@(kVK_PageUp), @0], @"pageDown": @[@(kVK_PageDown), @0],
            @"back": @[@(kVK_ANSI_LeftBracket), @(Cmd)], @"forward": @[@(kVK_ANSI_RightBracket), @(Cmd)],
            @"reload": @[@(kVK_ANSI_R), @(Cmd)], @"newTab": @[@(kVK_ANSI_T), @(Cmd)],
            @"reopenTab": @[@(kVK_ANSI_T), @(Cmd | Shift)],
            @"previousTab": @[@(kVK_Tab), @(Ctrl | Shift)], @"nextTab": @[@(kVK_Tab), @(Ctrl)],
            @"zoomIn": @[@(kVK_ANSI_Equal), @(Cmd)], @"zoomOut": @[@(kVK_ANSI_Minus), @(Cmd)],
            @"actualSize": @[@(kVK_ANSI_0), @(Cmd)], @"desktop": @[@(kVK_F11), @(Fn)],
            @"nextWindow": @[@(kVK_ANSI_Grave), @(Cmd)], @"previousWindow": @[@(kVK_ANSI_Grave), @(Cmd | Shift)],
            @"missionControl": @[@(kVK_UpArrow), @(Ctrl)], @"appWindows": @[@(kVK_DownArrow), @(Ctrl)],
            @"previousSpace": @[@(kVK_LeftArrow), @(Ctrl)], @"nextSpace": @[@(kVK_RightArrow), @(Ctrl)],
            @"switchApp": @[@(kVK_Tab), @(Cmd | Shift)], @"previousApp": @[@(kVK_Tab), @(Cmd)],
            @"controlCenter": @[@(kVK_ANSI_C), @(Fn)], @"notificationCenter": @[@(kVK_ANSI_N), @(Fn)],
            @"hideApp": @[@(kVK_ANSI_H), @(Cmd)],
            @"hideOthers": @[@(kVK_ANSI_H), @(Cmd | Opt)], @"quitApp": @[@(kVK_ANSI_Q), @(Cmd)],
            @"settings": @[@(kVK_ANSI_Comma), @(Cmd)], @"spotlight": @[@(kVK_Space), @(Cmd)],
            @"dock": @[@(kVK_ANSI_D), @(Cmd | Opt)], @"emoji": @[@(kVK_Space), @(Ctrl | Cmd)],
            @"inputSource": @[@(kVK_Space), @(Ctrl)], @"screenshot": @[@(kVK_ANSI_4), @(Cmd | Shift)],
            @"captureTools": @[@(kVK_ANSI_5), @(Cmd | Shift)], @"lockScreen": @[@(kVK_ANSI_Q), @(Ctrl | Cmd)],
            @"forceQuit": @[@(kVK_Escape), @(Cmd | Opt)], @"delete": @[@(kVK_Delete), @0],
            @"copy": @[@(kVK_ANSI_C), @(Cmd)], @"cut": @[@(kVK_ANSI_X), @(Cmd)],
            @"paste": @[@(kVK_ANSI_V), @(Cmd)], @"selectAll": @[@(kVK_ANSI_A), @(Cmd)],
            @"undo": @[@(kVK_ANSI_Z), @(Cmd)], @"redo": @[@(kVK_ANSI_Z), @(Cmd | Shift)],
            @"find": @[@(kVK_ANSI_F), @(Cmd)], @"save": @[@(kVK_ANSI_S), @(Cmd)]
        };
        finder = @{
            @"finderWindow": @[@(kVK_ANSI_N), @(Cmd)], @"computer": @[@(kVK_ANSI_C), @(Cmd | Shift)],
            @"airDrop": @[@(kVK_ANSI_R), @(Cmd | Shift)], @"recents": @[@(kVK_ANSI_F), @(Cmd | Shift)],
            @"iCloud": @[@(kVK_ANSI_I), @(Cmd | Shift)], @"network": @[@(kVK_ANSI_K), @(Cmd | Shift)],
            @"getInfo": @[@(kVK_ANSI_I), @(Cmd)], @"newFolder": @[@(kVK_ANSI_N), @(Cmd | Shift)],
            @"enclosingFolder": @[@(kVK_UpArrow), @(Cmd)], @"openSelection": @[@(kVK_DownArrow), @(Cmd)],
            @"showHidden": @[@(kVK_ANSI_Period), @(Cmd | Shift)], @"goToFolder": @[@(kVK_ANSI_G), @(Cmd | Shift)],
            @"quickLook": @[@(kVK_Space), @0]
        };
        appearance = @{@"darkMode": @"true", @"lightMode": @"false", @"toggleMode": @"not dark mode"};
        media = @{
            @"play": @(NX_KEYTYPE_PLAY), @"nextTrack": @(NX_KEYTYPE_NEXT), @"previousTrack": @(NX_KEYTYPE_PREVIOUS),
            @"volumeUp": @(NX_KEYTYPE_SOUND_UP), @"volumeDown": @(NX_KEYTYPE_SOUND_DOWN), @"mute": @(NX_KEYTYPE_MUTE),
            @"brightnessUp": @(NX_KEYTYPE_BRIGHTNESS_UP), @"brightnessDown": @(NX_KEYTYPE_BRIGHTNESS_DOWN),
            @"fineBrightnessUp": @(NX_KEYTYPE_BRIGHTNESS_UP), @"fineBrightnessDown": @(NX_KEYTYPE_BRIGHTNESS_DOWN),
            @"externalBrightnessUp": @(NX_KEYTYPE_BRIGHTNESS_UP), @"externalBrightnessDown": @(NX_KEYTYPE_BRIGHTNESS_DOWN),
            @"keyboardUp": @(NX_KEYTYPE_ILLUMINATION_UP), @"keyboardDown": @(NX_KEYTYPE_ILLUMINATION_DOWN),
            @"fineVolumeUp": @(NX_KEYTYPE_SOUND_UP), @"fineVolumeDown": @(NX_KEYTYPE_SOUND_DOWN)
        };
        clicks = @{
            @"leftClick": @0, @"rightClick": @0, @"middleClick": @0, @"cmdClick": @(Cmd),
            @"shiftClick": @(Shift), @"cmdShiftClick": @(Shift | Cmd), @"cmdOptionClick": @(Opt | Cmd)
        };
        paths = @{
            @"home": NSHomeDirectory(), @"documents": @"~/Documents", @"downloads": @"~/Downloads",
            @"rootFolder": @"/", @"desktopFolder": @"~/Desktop", @"utilities": @"/System/Applications/Utilities",
            @"screenSaver": @"/System/Library/CoreServices/ScreenSaverEngine.app",
            @"applications": @"/Applications", @"finder": @"/System/Library/CoreServices/Finder.app",
            @"launchpad": [NSFileManager.defaultManager fileExistsAtPath:@"/System/Applications/Apps.app"]
                ? @"/System/Applications/Apps.app" : @"/System/Applications/Launchpad.app"
        };
    });
    NSArray *shortcut = shortcuts[name];
    if (shortcut) return sendKey([shortcut[0] intValue], [shortcut[1] intValue], nil);
    NSArray *finderShortcut = finder[name];
    if (finderShortcut) return finderKey([finderShortcut[0] intValue], [finderShortcut[1] intValue], revision);
    if (media[name]) {
        int mask = [name hasPrefix:@"fine"] ? (Opt | Shift) : [name hasPrefix:@"external"] ? Ctrl : 0;
        return mediaKey([media[name] intValue], mask);
    }
    if (appearance[name]) {
        NSString *script = [@"tell application \"System Events\" to tell appearance preferences to set dark mode to "
                            stringByAppendingString:appearance[name]];
        return runScript(script, revision);
    }
    if ([name isEqual:@"privacy"]) {
        NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy"];
        return [NSWorkspace.sharedWorkspace openURL:url];
    }
    if ([name isEqual:@"windowLeftSpace"] || [name isEqual:@"windowRightSpace"]) {
        // The user owns the title bar drag. Synthesizing a click at a guessed
        // coordinate can close a tab or interact with a control in another app.
        if (!CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, kCGMouseButtonLeft)) {
            reportFailure(@"请先用左键拖动窗口标题栏，再触发跨桌面移窗。");
            return true;
        }
        return sendKey([name isEqual:@"windowLeftSpace"] ? kVK_LeftArrow : kVK_RightArrow, Ctrl, nil);
    }
    if (clicks[name]) {
        CGMouseButton button = [name isEqual:@"rightClick"] ? kCGMouseButtonRight :
                               [name isEqual:@"middleClick"] ? kCGMouseButtonCenter : kCGMouseButtonLeft;
        return click(origin, button, [clicks[name] intValue]);
    }
    if ([name isEqual:@"text"]) return typeMouseText(argument);
    if ([name isEqual:@"systemSettings"]) {
        NSURL *url = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.systempreferences"];
        return url && [NSWorkspace.sharedWorkspace openURL:url];
    }
    if ([name isEqual:@"open"] || paths[name]) {
        NSURL *url = openTarget(paths[name] ?: argument);
        return url && [NSWorkspace.sharedWorkspace openURL:url];
    }
    return windowAction(name, argument);
}

// The stop callback also runs on process exit. Synchronize only access to the
// task slot, never wait for the whole action queue (AX calls can need the UI thread).
static void stopScript(NSTask *timedOut) {
    @synchronized(actionQueue()) {
        if ((timedOut && scriptTask != timedOut) || !scriptTask.running) return;
        NSTask *task = scriptTask;
        scriptTask = nil;
        [task terminate];
        if (timedOut) reportFailure(@"AppleScript 执行超时，已请求终止。");
    }
}

// Supply the source on stdin so it never appears in process arguments. Run at most one
// script at once; the action queue must stay available while osascript waits for other apps.
static bool runScript(NSString *source, unsigned revision) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
    task.arguments = @[@"-l", @"AppleScript", @"-"];
    NSPipe *pipe = [NSPipe pipe];
    // Disabling the module can terminate the child while its source is still being sent.
    if (fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == -1) return false;
    task.standardInput = pipe;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    task.terminationHandler = ^(NSTask *finished) {
        @synchronized(actionQueue()) {
            if (scriptTask != finished) return;
            scriptTask = nil;
            if (finished.terminationStatus) reportFailure(@"AppleScript 执行失败，请检查脚本和「自动化」权限。");
        }
    };
    @synchronized(actionQueue()) {
        if (revision != atomic_load(&generation)) return true;
        if (scriptTask.running) {
            reportFailure(@"上一条鼠标脚本仍在运行。");
            return true;
        }
        if (![task launchAndReturnError:nil]) return false;
        scriptTask = task;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [pipe.fileHandleForWriting writeData:[source dataUsingEncoding:NSUTF8StringEncoding] error:nil];
        [pipe.fileHandleForWriting closeAndReturnError:nil];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        stopScript(task);
    });
    return true;
}

static bool activate(NSDictionary *rule, CGPoint origin) {
    if (![rule[@"cursor"] boolValue] || focusWindowAt(origin)) return true;
    reportFailure(@"无法激活手势起点处的窗口，已取消动作。");
    return false;
}

void DKMousePerform(NSDictionary *rule, CGPoint origin) {
    unsigned revision = atomic_load(&generation);
    pid_t pid = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    dispatch_async(actionQueue(), ^{
        if (revision != atomic_load(&generation)) return;
        if (pid != NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier) {
            reportFailure(@"前台应用已切换，已取消动作。");
            return;
        }
        if (!activate(rule, origin) || revision != atomic_load(&generation)) return;
        NSDictionary *action = rule[@"action"];
        NSString *kind = action[@"kind"], *value = action[@"value"];
        bool ok = false;
        if ([kind isEqual:@"shortcut"]) ok = sendKey([action[@"key"] intValue], [action[@"modifiers"] intValue], nil);
        else if ([kind isEqual:@"preset"]) ok = preset(value, action[@"argument"], origin);
        else if ([kind isEqual:@"script"]) ok = runScript(value, revision);
        if (!ok) reportFailure(@"无法执行鼠标动作，请检查应用支持和权限。");
    });
}

// Quartz does not publish its gesture fields. Keep these WebKit test SPI values local
// and check the OS decoding in test_mouse_actions.m before relying on a new SDK.
// https://github.com/WebKit/WebKit/blob/main/Tools/TestRunnerShared/spi/CoreGraphicsTestSPI.h
enum { GestureRotate = 5, GestureMagnify = 8, GestureSmartZoom = 22 };
static void gesture(CGPoint origin, int type, CGGesturePhase phase, double amount) {
    CGEventRef event = CGEventCreate(NULL);
    if (!event) return;
    CGEventSetType(event, (CGEventType)29);
    CGEventSetFlags(event, 0);
    CGEventSetLocation(event, origin);
    CGEventSetIntegerValueField(event, (CGEventField)110, type);
    if (type != GestureSmartZoom) {
        CGEventSetIntegerValueField(event, (CGEventField)132, phase);
        CGEventSetDoubleValueField(event, (CGEventField)(type == GestureMagnify ? 113 : 114), amount);
    }
    postEvent(event);
    CFRelease(event);
}

typedef struct {
    CGPoint origin;
    CGPoint travel;
    bool started, blocked;
    int gesture;
} Drag;

static Drag drag;

static void endDrag(bool cancelled) {
    if (drag.gesture) {
        gesture(drag.origin, drag.gesture, cancelled ? kCGGesturePhaseCancelled : kCGGesturePhaseEnded, 0);
    }
    drag = (Drag){0};
}

static void simulate(NSDictionary *rule, CGPoint origin, CGPoint delta, BOOL ended) {
    if (!rule) {
        endDrag(true);
        return;
    }
    if (!drag.started) {
        drag.started = true;
        drag.origin = origin;
        drag.blocked = !activate(rule, origin);
    }
    NSString *name = rule[@"action"][@"value"];
    if (ended) {
        if (!drag.blocked && [name isEqual:@"smartZoom"])
            gesture(origin, GestureSmartZoom, kCGGesturePhaseNone, 0);
        endDrag(false);
        return;
    }
    if (drag.blocked) return;
    drag.travel.x += delta.x;
    drag.travel.y += delta.y;
    CGFloat dx = drag.travel.x, dy = drag.travel.y;
    if ([name isEqual:@"scroll"]) {
        int32_t x = (int32_t)round(dx), y = (int32_t)round(dy);
        if (!x && !y) return;
        drag.travel = CGPointMake(dx - x, dy - y);
        CGEventRef event = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitPixel, 2, y, x, 0);
        if (!event) return;
        CGEventSetLocation(event, origin);
        CGEventSetFlags(event, 0);
        postEvent(event);
        CFRelease(event);
    } else if ([name isEqual:@"zoomRotate"]) {
        if (!drag.gesture) {
            if (hypot(dx, dy) < 3) return;
            drag.gesture = fabs(dx) > fabs(dy) ? GestureRotate : GestureMagnify;
            gesture(origin, drag.gesture, kCGGesturePhaseBegan, 0);
        }
        double amount = drag.gesture == GestureMagnify ? MAX(-0.9, -dy / 200.0) : -dx / 2.0;
        if (amount) gesture(origin, drag.gesture, kCGGesturePhaseChanged, amount);
        drag.travel = CGPointZero;
    } else if ([name isEqual:@"desktop"] || [name isEqual:@"navigate"]) {
        // Space and browser transitions are discrete. A single stroke commits only once.
        if (MAX(fabs(dx), fabs(dy)) < 36) return;
        if ([name isEqual:@"navigate"]) {
            if (fabs(dx) < fabs(dy)) return;
            preset(dx < 0 ? @"back" : @"forward", nil, origin);
        } else if (fabs(dx) > fabs(dy)) {
            preset(dx < 0 ? @"previousSpace" : @"nextSpace", nil, origin);
        } else {
            preset(dy < 0 ? @"missionControl" : @"appWindows", nil, origin);
        }
        drag.blocked = true;
    }
}

void DKMouseSimulate(NSDictionary *rule, CGPoint origin, CGPoint delta, BOOL ended) {
    unsigned revision = atomic_load(&generation);
    dispatch_async(actionQueue(), ^{
        if (revision == atomic_load(&generation)) simulate(rule, origin, delta, ended);
    });
}

void DKMouseStopActions(void) {
    atomic_fetch_add(&generation, 1);
    stopScript(nil);
    dispatch_async(actionQueue(), ^{ endDrag(true); });
}

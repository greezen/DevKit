#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#import <unistd.h>

// Only trigger candidates cross this boundary. No callback receives a string.
typedef struct {
    void *rust;
    bool (*tracking)(void *);
    bool (*running)(void *);
    void (*ready)(void *, int);
    void (*key)(void *, int, pid_t, AXUIElementRef);
    CFMachPortRef tap;
} Observer;

static const int64_t ownEvent = 0x444b545850;
static int candidateKey(CGEventRef event, bool tracking) {
    if (CGEventGetFlags(event) & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate)) return -1;
    if (tracking && CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == kVK_Delete) return -2;
    // AppKit applies the keyboard layout and current modifiers even for a keycode-only event.
    NSString *characters = [NSEvent eventWithCGEvent:event].characters;
    if (characters.length != 1) return -1;
    unichar c = [characters characterAtIndex:0];
    if (c == ':' || (tracking && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                                  (c >= '0' && c <= '9') || c == '_' || c == '-'))) return c;
    return -1;
}

static AXUIElementRef copyTarget(pid_t *pid) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (!front || front.processIdentifier == getpid() || IsSecureEventInputEnabled()) return NULL;
    *pid = front.processIdentifier;
    AXUIElementRef app = AXUIElementCreateApplication(*pid);
    if (!app) return NULL;
    AXUIElementSetMessagingTimeout(app, 0.12);
    CFTypeRef element = NULL;
    AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute, &element);
    CFRelease(app);
    if (!element || CFGetTypeID(element) != AXUIElementGetTypeID()) {
        if (element) CFRelease(element);
        return NULL;
    }
    AXUIElementRef target = (AXUIElementRef)element;
    AXUIElementSetMessagingTimeout(target, 0.12);
    CFTypeRef subrole = NULL;
    AXUIElementCopyAttributeValue(target, kAXSubroleAttribute, &subrole);
    bool secure = subrole && CFEqual(subrole, kAXSecureTextFieldSubrole);
    if (subrole) CFRelease(subrole);
    if (secure) { CFRelease(target); return NULL; }
    return target;
}

static CGEventRef observe(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *data) {
    (void)proxy;
    @autoreleasepool {
        Observer *observer = data;
        if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
            observer->key(observer->rust, -1, 0, NULL);
            CGEventTapEnable(observer->tap, true);
            return event;
        }
        if (CGEventGetIntegerValueField(event, kCGEventSourceUserData) == ownEvent) return event;
        CGKeyCode code = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        if (type == kCGEventFlagsChanged && (code == kVK_Shift || code == kVK_RightShift)) return event;
        int key = type == kCGEventKeyDown ? candidateKey(event, observer->tracking(observer->rust)) : -1;
        pid_t pid = 0;
        AXUIElementRef target = key == -1 ? NULL : copyTarget(&pid);
        observer->key(observer->rust, target ? key : -1, pid, target);
        if (target) CFRelease(target);
    }
    return event;
}

int dk_mac_watch(void *rust, bool prompt, bool (*tracking)(void *), bool (*running)(void *),
                 void (*ready)(void *, int), void (*key)(void *, int, pid_t, AXUIElementRef)) {
    @autoreleasepool {
        if (!CGPreflightListenEventAccess() && !(prompt && CGRequestListenEventAccess())) {
            ready(rust, 1); return 1;
        }
        NSDictionary *options = prompt ? @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES} : nil;
        if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options) ||
                (!CGPreflightPostEventAccess() && !(prompt && CGRequestPostEventAccess()))) {
            ready(rust, 2); return 2;
        }
        Observer observer = {rust, tracking, running, ready, key, NULL};
        CGEventMask mask = CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventFlagsChanged) |
            CGEventMaskBit(kCGEventLeftMouseDown) | CGEventMaskBit(kCGEventRightMouseDown) |
            CGEventMaskBit(kCGEventOtherMouseDown);
        observer.tap = CGEventTapCreate(kCGSessionEventTap, kCGTailAppendEventTap,
            kCGEventTapOptionListenOnly, mask, observe, &observer);
        if (!observer.tap) { ready(rust, 3); return 3; }
        CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(NULL, observer.tap, 0);
        if (!source) { CFRelease(observer.tap); ready(rust, 3); return 3; }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
        CGEventTapEnable(observer.tap, true);
        ready(rust, 0);
        while (running(rust) && CFMachPortIsValid(observer.tap)) {
            @autoreleasepool { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.12, false); }
        }
        CGEventTapEnable(observer.tap, false);
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, kCFRunLoopDefaultMode);
        CFRelease(source);
        CFRelease(observer.tap);
        return running(rust) ? 3 : 0;
    }
}

void dk_ax_retain(AXUIElementRef ref) { CFRetain(ref); }
void dk_ax_release(AXUIElementRef ref) { CFRelease(ref); }
bool dk_ax_equal(AXUIElementRef a, AXUIElementRef b) { return CFEqual(a, b); }

// Check only the configured trigger immediately before the caret where the app exposes range APIs.
static int checkRange(AXUIElementRef focus, NSString *trigger, CFRange *selection) {
    CFTypeRef value = NULL;
    AXError query = AXUIElementCopyAttributeValue(focus, kAXSelectedTextRangeAttribute, &value);
    if (query != kAXErrorSuccess) return (query == kAXErrorAttributeUnsupported || query == kAXErrorNoValue || query == kAXErrorNotImplemented) ? 0 : -1;
    bool hasRange = value && CFGetTypeID(value) == AXValueGetTypeID() &&
                    AXValueGetValue((AXValueRef)value, kAXValueCFRangeType, selection);
    if (value) CFRelease(value);
    if (!hasRange) return 0;
    if (selection->length || selection->location < (CFIndex)trigger.length) return -1;
    CFRange before = CFRangeMake(selection->location - trigger.length, trigger.length);
    AXValueRef range = AXValueCreate(kAXValueCFRangeType, &before);
    CFTypeRef typed = NULL;
    AXError error = AXUIElementCopyParameterizedAttributeValue(focus, kAXStringForRangeParameterizedAttribute, range, &typed);
    CFRelease(range);
    if (error != kAXErrorSuccess || !typed) {
        if (typed) CFRelease(typed);
        return (error == kAXErrorParameterizedAttributeUnsupported || error == kAXErrorNoValue || error == kAXErrorNotImplemented) ? 0 : -1;
    }
    bool matches = CFEqual(typed, (__bridge CFStringRef)trigger);
    CFRelease(typed);
    return matches ? 1 : -1;
}

bool dk_mac_current(pid_t pid, AXUIElementRef expected, const uint8_t *prefix, size_t size, int64_t *caret) {
    @autoreleasepool {
        pid_t current = 0;
        AXUIElementRef focus = copyTarget(&current);
        bool same = focus && current == pid && CFEqual(focus, expected);
        if (same) {
            CFRange range = {-1, 0};
            NSString *trigger = [[NSString alloc] initWithBytes:prefix length:size encoding:NSUTF8StringEncoding];
            same = checkRange(focus, trigger, &range) >= 0;
            *caret = range.location;
        }
        if (focus) CFRelease(focus);
        return same;
    }
}

static bool postKey(pid_t pid, CGEventSourceRef source, CGKeyCode code, const UniChar *chars, size_t size) {
    CGEventRef down = CGEventCreateKeyboardEvent(source, code, true);
    CGEventRef up = CGEventCreateKeyboardEvent(source, code, false);
    if (down && up) {
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, ownEvent);
        CGEventSetIntegerValueField(up, kCGEventSourceUserData, ownEvent);
        CGEventSetFlags(down, 0); CGEventSetFlags(up, 0);
        if (chars) { CGEventKeyboardSetUnicodeString(down, size, chars); CGEventKeyboardSetUnicodeString(up, size, chars); }
        CGEventPostToPid(pid, down); CGEventPostToPid(pid, up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return down && up;
}

int dk_mac_replace(pid_t pid, AXUIElementRef expected, int64_t originalCaret, const uint8_t *prefix, size_t prefixSize,
                   const uint8_t *bytes, size_t size, void *ctx, bool (*valid)(void *)) {
    @autoreleasepool {
        pid_t currentPid = 0;
        AXUIElementRef focus = copyTarget(&currentPid);
        if (!focus) return 1;
        bool same = pid == currentPid && CFEqual(focus, expected);
        if (!same || !valid(ctx)) { CFRelease(focus); return 1; }
        NSString *trigger = [[NSString alloc] initWithBytes:prefix length:prefixSize encoding:NSUTF8StringEncoding];
        NSString *text = [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding];
        CFRange selection = {-1, 0};
        int checked = checkRange(focus, trigger, &selection);
        if (checked < 0 || selection.location != originalCaret || !valid(ctx)) { CFRelease(focus); return 1; }
        // Standard accessible text controls can perform the replacement without posting keystrokes.
        Boolean rangeSettable = false, textSettable = false;
        if (checked == 1 &&
            AXUIElementIsAttributeSettable(focus, kAXSelectedTextRangeAttribute, &rangeSettable) == kAXErrorSuccess && rangeSettable &&
            AXUIElementIsAttributeSettable(focus, kAXSelectedTextAttribute, &textSettable) == kAXErrorSuccess && textSettable) {
            CFRange range = CFRangeMake(selection.location - trigger.length, trigger.length);
            AXValueRef value = AXValueCreate(kAXValueCFRangeType, &range);
            AXError select = valid(ctx) ? AXUIElementSetAttributeValue(focus, kAXSelectedTextRangeAttribute, value) : kAXErrorFailure;
            CFRelease(value);
            if (select == kAXErrorSuccess) {
                AXError applied = valid(ctx) ? AXUIElementSetAttributeValue(focus, kAXSelectedTextAttribute, (__bridge CFStringRef)text) : kAXErrorFailure;
                if (applied != kAXErrorSuccess && valid(ctx)) {
                    AXValueRef original = AXValueCreate(kAXValueCFRangeType, &selection);
                    AXUIElementSetAttributeValue(focus, kAXSelectedTextRangeAttribute, original);
                    CFRelease(original);
                }
                CFRelease(focus);
                return applied == kAXErrorSuccess ? 0 : 2;
            }
        }
        CFRelease(focus);
        CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStatePrivate);
        if (!source) return 2;
        bool sent = valid(ctx);
        for (size_t i = 0; sent && i < prefixSize; ++i) sent = valid(ctx) && postKey(pid, source, kVK_Delete, NULL, 0);
        for (NSUInteger start = 0; sent && start < text.length; ) {
            UniChar buf[20];
            NSUInteger count = MIN(text.length - start, 20);
            if (count == 20 && CFStringIsSurrogateHighCharacter([text characterAtIndex:start + count - 1])) --count;
            [text getCharacters:buf range:NSMakeRange(start, count)];
            sent = valid(ctx) && postKey(pid, source, 0, buf, count);
            start += count;
        }
        CFRelease(source);
        return sent ? 0 : 2;
    }
}

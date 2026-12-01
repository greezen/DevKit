#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#import <stdatomic.h>
#import <unistd.h>

typedef void (*KeyCallback)(void *, int, pid_t, AXUIElementRef, bool);

// Blocks capture the observer weakly. A callback already in flight holds its own strong reference,
// which keeps the Rust context alive even if another thread concurrently stops the service.
@interface DKExpansionObserver : NSObject {
@public
    void *context;
    bool (*tracking)(void *);
    KeyCallback key;
    void (*releaseContext)(void *);
    atomic_bool active;
    AXUIElementRef focus;
    pid_t pid;
    bool perKeyFocus;
}
@property(nonatomic, strong) id globalMonitor;
@property(nonatomic, strong) id activationObserver;
@end

@implementation DKExpansionObserver
- (void)dealloc {
    if (focus) CFRelease(focus);
    if (releaseContext) releaseContext(context);
}
@end

static const int64_t ownEvent = 0x444b545850;
static int candidateKey(NSEvent *event, bool tracking) {
    if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) return -1;
    if (tracking && event.keyCode == kVK_Delete) return -2;
    NSString *characters = event.characters;
    if (characters.length != 1) return -1;
    unichar c = [characters characterAtIndex:0];
    if (c == ':' || (tracking && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                                  (c >= '0' && c <= '9') || c == '_' || c == '-'))) return c;
    return -1;
}

static AXUIElementRef copyFocused(pid_t pid, float timeout) {
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return NULL;
    AXUIElementSetMessagingTimeout(app, timeout);
    CFTypeRef element = NULL;
    AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute, &element);
    CFRelease(app);
    if (element && CFGetTypeID(element) == AXUIElementGetTypeID()) return (AXUIElementRef)element;
    if (element) CFRelease(element);
    return NULL;
}

static AXUIElementRef copyTarget(pid_t *pid, float timeout) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (!front || front.processIdentifier == getpid() || IsSecureEventInputEnabled()) return NULL;
    *pid = front.processIdentifier;
    AXUIElementRef target = copyFocused(*pid, timeout);
    if (!target) return NULL;
    AXUIElementSetMessagingTimeout(target, timeout);
    CFTypeRef subrole = NULL;
    AXError queried = AXUIElementCopyAttributeValue(target, kAXSubroleAttribute, &subrole);
    bool unavailable = queried != kAXErrorSuccess && queried != kAXErrorAttributeUnsupported &&
                       queried != kAXErrorNoValue && queried != kAXErrorNotImplemented;
    bool secure = subrole && CFEqual(subrole, kAXSecureTextFieldSubrole);
    if (subrole) CFRelease(subrole);
    if (unavailable || secure) { CFRelease(target); return NULL; }
    return target;
}

static int checkRange(AXUIElementRef focus, NSString *trigger, CFRange *selection);

static void clearFocus(DKExpansionObserver *observer) {
    if (observer->focus) CFRelease(observer->focus);
    observer->focus = NULL;
    observer->pid = 0;
}

static void observeKey(NSEvent *event, DKExpansionObserver *observer) {
    if (!observer || !atomic_load(&observer->active) || !NSThread.isMainThread) return;
    CGEventRef quartz = event.CGEvent;
    if (quartz && CGEventGetIntegerValueField(quartz, kCGEventSourceUserData) == ownEvent) return;
    NSEventType type = event.type;
    if (type == NSEventTypeFlagsChanged && (event.keyCode == kVK_Shift || event.keyCode == kVK_RightShift)) return;
    int candidate = -1;
    if (type == NSEventTypeKeyDown && !IsSecureEventInputEnabled())
        candidate = candidateKey(event, observer->tracking(observer->context));
    if (candidate == ':') {
        clearFocus(observer);
        observer->focus = copyTarget(&observer->pid, 0.04);
        // Only probe an empty range. When the editor exposes text, verify the entire trigger
        // on the worker. Otherwise keep the existing fallback by checking focus on each key.
        CFRange caret = {-1, 0};
        observer->perKeyFocus = observer->focus && checkRange(observer->focus, @"", &caret) == 0;
    } else if (candidate == -1 || (observer->focus &&
               NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != observer->pid)) {
        clearFocus(observer);
    } else if (observer->focus && observer->perKeyFocus) {
        AXUIElementRef current = copyFocused(observer->pid, 0.04);
        if (!current || !CFEqual(current, observer->focus)) clearFocus(observer);
        if (current) CFRelease(current);
    }
    if (atomic_load(&observer->active)) {
        observer->key(observer->context, observer->focus ? candidate : -1, observer->pid,
                      observer->focus, observer->perKeyFocus);
        if (observer->focus && !observer->tracking(observer->context)) clearFocus(observer);
    }
}

void *dk_mac_watch_start(void *context, bool prompt, bool (*tracking)(void *), KeyCallback key,
                         void (*releaseContext)(void *), int *error) {
    @autoreleasepool {
        DKExpansionObserver *observer = [DKExpansionObserver new];
        observer->context = context;
        observer->tracking = tracking;
        observer->key = key;
        observer->releaseContext = releaseContext;
        atomic_init(&observer->active, false);
        *error = 3;
        if (!NSThread.isMainThread) return NULL;
        if (!CGPreflightListenEventAccess() && !(prompt && CGRequestListenEventAccess())) {
            *error = 1; return NULL;
        }
        NSDictionary *options = prompt ? @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES} : nil;
        if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options) ||
                (!CGPreflightPostEventAccess() && !(prompt && CGRequestPostEventAccess()))) {
            *error = 2; return NULL;
        }
        __weak DKExpansionObserver *weakObserver = observer;
        NSEventMask mask = NSEventMaskKeyDown | NSEventMaskFlagsChanged | NSEventMaskLeftMouseDown |
                           NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
        observer.globalMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(NSEvent *event) {
            observeKey(event, weakObserver);
        }];
        if (!observer.globalMonitor) return NULL;
        // An app switch can happen without a key or click being delivered to the global monitor.
        observer.activationObserver = [NSWorkspace.sharedWorkspace.notificationCenter
            addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil
            queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                (void)note;
                DKExpansionObserver *live = weakObserver;
                if (live && atomic_load(&live->active)) {
                    clearFocus(live);
                    live->key(live->context, -1, 0, NULL, false);
                }
            }];
        atomic_store(&observer->active, true);
        *error = 0;
        return (__bridge_retained void *)observer;
    }
}

void dk_mac_watch_stop(void *handle) {
    if (!handle) return;
    DKExpansionObserver *observer = (__bridge_transfer DKExpansionObserver *)handle;
    atomic_store(&observer->active, false);
    void (^remove)(void) = ^{
        [NSEvent removeMonitor:observer.globalMonitor];
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:observer.activationObserver];
        observer.globalMonitor = nil;
        observer.activationObserver = nil;
    };
    if (NSThread.isMainThread) remove();
    else dispatch_async(dispatch_get_main_queue(), remove);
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

bool dk_mac_current(pid_t pid, AXUIElementRef expected, const uint8_t *prefix, size_t size,
                    int64_t *caret, bool perKeyFocus, bool *textVerified) {
    @autoreleasepool {
        pid_t current = 0;
        AXUIElementRef focus = copyTarget(&current, 0.12);
        bool same = focus && current == pid && CFEqual(focus, expected);
        if (same) {
            CFRange range = {-1, 0};
            NSString *trigger = [[NSString alloc] initWithBytes:prefix length:size encoding:NSUTF8StringEncoding];
            int checked = checkRange(focus, trigger, &range);
            *textVerified = checked == 1;
            same = checked == 1 || (checked == 0 && perKeyFocus);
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
                   const uint8_t *bytes, size_t size, void *ctx, bool (*valid)(void *), bool perKeyFocus) {
    @autoreleasepool {
        pid_t currentPid = 0;
        AXUIElementRef focus = copyTarget(&currentPid, 0.12);
        if (!focus) return 1;
        bool same = pid == currentPid && CFEqual(focus, expected);
        if (!same || !valid(ctx)) { CFRelease(focus); return 1; }
        NSString *trigger = [[NSString alloc] initWithBytes:prefix length:prefixSize encoding:NSUTF8StringEncoding];
        NSString *text = [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding];
        CFRange selection = {-1, 0};
        int checked = checkRange(focus, trigger, &selection);
        if (checked < 0 || (checked == 0 && !perKeyFocus) || selection.location != originalCaret || !valid(ctx)) { CFRelease(focus); return 1; }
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

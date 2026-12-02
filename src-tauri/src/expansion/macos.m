#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#import <stdatomic.h>
#import <unistd.h>

// The two fallback modes both require uninterrupted verification of the AX element from ':' onward.
typedef enum : uint8_t { RequireSuffix, TrackWithoutRange, TrackEmptyEditor } FocusMode;
typedef void (*KeyCallback)(void *, int, pid_t, AXUIElementRef, FocusMode);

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
    FocusMode focusMode;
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
static unichar foldTriggerWidth(unichar c) {
    // Fullwidth ASCII is a one-to-one mapping; case and the number of edited characters stay intact.
    return c >= 0xff01 && c <= 0xff5e ? c - 0xfee0 : c;
}

static int candidateKey(NSEvent *event, bool tracking) {
    if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) return -1;
    if (tracking && event.keyCode == kVK_Delete) return -2;
    NSString *characters = event.characters;
    if (characters.length != 1) return -1;
    unichar c = foldTriggerWidth([characters characterAtIndex:0]);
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

static bool sameFocusedElement(pid_t pid, AXUIElementRef expected, float timeout) {
    AXUIElementRef current = copyFocused(pid, timeout);
    bool same = current && CFEqual(current, expected);
    if (current) CFRelease(current);
    return same;
}

static CFStringRef editorAccessibilityAttribute(NSString *bundle) {
    if ([bundle isEqualToString:@"com.microsoft.VSCode"]) return CFSTR("AXManualAccessibility");
    if ([bundle isEqualToString:@"com.openai.codex"]) return CFSTR("AXEnhancedUserInterface");
    return NULL;
}

static bool usesEditorKeyInput(pid_t pid) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    return front.processIdentifier == pid && editorAccessibilityAttribute(front.bundleIdentifier) != NULL;
}

static bool isEditorTextControl(AXUIElementRef target) {
    CFTypeRef role = NULL;
    AXError error = AXUIElementCopyAttributeValue(target, kAXRoleAttribute, &role);
    bool editable = error == kAXErrorSuccess && role &&
                    (CFEqual(role, kAXTextAreaRole) || CFEqual(role, kAXTextFieldRole));
    if (role) CFRelease(role);
    return editable;
}

// A renderer can initially expose only the application shell. Ask the foreground editor
// for its accessibility tree before the user types, using its process-local AX attribute.
static void prepareEditorAccessibility(NSRunningApplication *front) {
    CFStringRef attribute = editorAccessibilityAttribute(front.bundleIdentifier);
    if (!attribute) return;
    pid_t pid = front.processIdentifier;
    AXUIElementRef focus = copyFocused(pid, 0.04);
    if (focus) {
        AXUIElementSetMessagingTimeout(focus, 0.04);
        bool ready = isEditorTextControl(focus);
        CFRelease(focus);
        if (ready) return;
    }
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (app) {
        AXUIElementSetMessagingTimeout(app, 0.04);
        AXUIElementSetAttributeValue(app, attribute, kCFBooleanTrue);
        CFRelease(app);
    }
}

typedef enum { NonWebControl, SingleLineWebControl, MultilineWebControl } WebControlKind;
typedef enum { UnknownTabBinding, UnicodeTab, AppKitLiteralTab } WebTabBinding;
typedef struct { WebControlKind kind; WebTabBinding tab; } WebInput;

static bool getWebControl(AXUIElementRef focus, bool *web, WebTabBinding *tab) {
    // Browsers publish these attribute names even when the element has no DOM ID or classes.
    CFArrayRef supported = NULL;
    AXError error = AXUIElementCopyAttributeNames(focus, &supported);
    NSArray *names = CFBridgingRelease(supported);
    if (error != kAXErrorSuccess || !names) return false;
    *web = [names containsObject:(__bridge NSString *)kAXDOMClassListAttribute] ||
           [names containsObject:(__bridge NSString *)kAXDOMIdentifierAttribute];
    // This attribute is published by Chromium, including when embedded in Electron.
    if ([names containsObject:@"ChromeAXNodeId"]) *tab = UnicodeTab;
    return true;
}

static bool isWebKitElement(AXUIElementRef focus) {
    pid_t pid = 0;
    if (AXUIElementGetPid(focus, &pid) != kAXErrorSuccess) return false;
    NSString *bundle = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
    return [bundle isEqualToString:@"com.apple.WebKit.WebContent"] ||
           [bundle hasPrefix:@"com.apple.WebKit.WebContent."] ||
           [bundle isEqualToString:@"com.apple.Safari"] || [bundle isEqualToString:@"com.apple.SafariTechnologyPreview"];
}

static bool isWritableWebText(AXUIElementRef target, WebControlKind *kind) {
    NSArray *attributes = @[(__bridge NSString *)kAXRoleAttribute, (__bridge NSString *)kAXEnabledAttribute];
    CFArrayRef result = NULL;
    AXError error = AXUIElementCopyMultipleAttributeValues(target, (__bridge CFArrayRef)attributes,
                                                           kAXCopyMultipleAttributeOptionStopOnError, &result);
    NSArray *values = CFBridgingRelease(result);
    if (error != kAXErrorSuccess || values.count != 2 || ![values[1] isEqual:(__bridge id)kCFBooleanTrue])
        return false;
    id role = values[0];
    bool singleLine = [role isEqual:(__bridge id)kAXTextFieldRole] || [role isEqual:(__bridge id)kAXComboBoxRole];
    if (!singleLine && ![role isEqual:(__bridge id)kAXTextAreaRole]) return false;
    // Read-only HTML inputs may expose writable selection and selected text. Ask specifically
    // whether the value is writable, without querying its contents or changing it.
    Boolean writable = false;
    if (AXUIElementIsAttributeSettable(target, kAXValueAttribute, &writable) != kAXErrorSuccess || !writable)
        return false;
    *kind = singleLine ? SingleLineWebControl : MultilineWebControl;
    return true;
}

static AXUIElementRef copyTarget(pid_t *pid, float timeout, WebInput *webInput) {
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
    bool web = false;
    WebInput input = { NonWebControl, UnknownTabBinding };
    if (unavailable || secure || !getWebControl(target, &web, &input.tab) ||
        (web && (!isWritableWebText(target, &input.kind) || !sameFocusedElement(*pid, target, timeout))) ||
        (!web && editorAccessibilityAttribute(front.bundleIdentifier) && !isEditorTextControl(target))) {
        CFRelease(target);
        return NULL;
    }
    if (webInput) *webInput = input;
    return target;
}

typedef enum { RangeRejected, RangeUnavailable, RangeEmptyEditor, RangeNotSynced, RangeMatches } RangeResult;
static RangeResult checkRange(AXUIElementRef focus, NSString *trigger, CFRange *selection, bool probeEmptyEditor);

static void clearFocus(DKExpansionObserver *observer) {
    if (observer->focus) CFRelease(observer->focus);
    observer->focus = NULL;
    observer->pid = 0;
    observer->focusMode = RequireSuffix;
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
        observer->focus = copyTarget(&observer->pid, 0.04, NULL);
        // Only probe an empty range. When the editor exposes text, verify the entire trigger
        // on the worker. Otherwise keep the existing fallback by checking focus on each key.
        CFRange caret = {-1, 0};
        if (observer->focus) {
            RangeResult checked = checkRange(observer->focus, @"", &caret, usesEditorKeyInput(observer->pid));
            if (checked == RangeUnavailable) observer->focusMode = TrackWithoutRange;
            if (checked == RangeEmptyEditor) observer->focusMode = TrackEmptyEditor;
        }
    } else if (candidate == -1 || (observer->focus &&
               NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != observer->pid)) {
        clearFocus(observer);
    } else if (observer->focus && observer->focusMode != RequireSuffix) {
        if (!sameFocusedElement(observer->pid, observer->focus, 0.04)) {
            clearFocus(observer);
        } else if (observer->focusMode == TrackEmptyEditor) {
            CFRange caret = {-1, 0};
            RangeResult checked = isEditorTextControl(observer->focus) && usesEditorKeyInput(observer->pid)
                                    ? checkRange(observer->focus, @"", &caret, true) : RangeRejected;
            if (checked == RangeRejected) clearFocus(observer);
            else if (checked != RangeEmptyEditor) observer->focusMode = RequireSuffix;
        }
    }
    if (atomic_load(&observer->active)) {
        observer->key(observer->context, observer->focus ? candidate : -1, observer->pid,
                      observer->focus, observer->focusMode);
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
                DKExpansionObserver *live = weakObserver;
                if (live && atomic_load(&live->active)) {
                    clearFocus(live);
                    live->key(live->context, -1, 0, NULL, RequireSuffix);
                    prepareEditorAccessibility(note.userInfo[NSWorkspaceApplicationKey]);
                }
            }];
        atomic_store(&observer->active, true);
        prepareEditorAccessibility(NSWorkspace.sharedWorkspace.frontmostApplication);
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

static bool permitsCommittedInput(AXUIElementRef focus) {
    CFTypeRef value = NULL;
    AXError error = AXUIElementCopyAttributeValue(focus, (__bridge CFStringRef)NSAccessibilityTextInputMarkedRangeAttribute, &value);
    // Some editors don't publish IME state. Keep their existing suffix/focus requirements.
    bool permitted = error == kAXErrorAttributeUnsupported || error == kAXErrorNoValue || error == kAXErrorNotImplemented;
    if (error == kAXErrorSuccess) {
        CFRange marked;
        permitted = !value || (CFGetTypeID(value) == AXValueGetTypeID() &&
            AXValueGetValue((AXValueRef)value, kAXValueCFRangeType, &marked) && marked.length == 0);
    }
    if (value) CFRelease(value);
    return permitted;
}

// Check only the configured trigger immediately before the caret where the app exposes range APIs.
static RangeResult checkRange(AXUIElementRef focus, NSString *trigger, CFRange *selection, bool probeEmptyEditor) {
    if (trigger.length && !permitsCommittedInput(focus)) return RangeRejected;
    CFTypeRef value = NULL;
    AXError query = AXUIElementCopyAttributeValue(focus, kAXSelectedTextRangeAttribute, &value);
    if (query != kAXErrorSuccess) return (query == kAXErrorAttributeUnsupported || query == kAXErrorNoValue || query == kAXErrorNotImplemented) ? RangeUnavailable : RangeRejected;
    bool hasRange = value && CFGetTypeID(value) == AXValueGetTypeID() &&
                    AXValueGetValue((AXValueRef)value, kAXValueCFRangeType, selection);
    if (value) CFRelease(value);
    if (!hasRange) return RangeUnavailable;
    if (selection->length || selection->location < 0) return RangeRejected;
    // copyTarget has already checked this known editor's text role and excluded secure fields.
    // A virtual text control can keep a zero caret and character count while its model changes.
    if (probeEmptyEditor && selection->location == 0) {
        CFTypeRef count = NULL;
        AXError error = AXUIElementCopyAttributeValue(focus, kAXNumberOfCharactersAttribute, &count);
        int64_t length = -1;
        bool empty = error == kAXErrorSuccess && count && CFGetTypeID(count) == CFNumberGetTypeID() &&
                     CFNumberGetValue((CFNumberRef)count, kCFNumberSInt64Type, &length) && length == 0;
        if (count) CFRelease(count);
        if (empty) return RangeEmptyEditor;
    }
    if (selection->location < (CFIndex)trigger.length) return RangeNotSynced;
    CFRange before = CFRangeMake(selection->location - trigger.length, trigger.length);
    AXValueRef range = AXValueCreate(kAXValueCFRangeType, &before);
    CFTypeRef typed = NULL;
    AXError error = AXUIElementCopyParameterizedAttributeValue(focus, kAXStringForRangeParameterizedAttribute, range, &typed);
    CFRelease(range);
    if (error != kAXErrorSuccess || !typed) {
        if (typed) CFRelease(typed);
        return (error == kAXErrorParameterizedAttributeUnsupported || error == kAXErrorNoValue || error == kAXErrorNotImplemented) ? RangeUnavailable : RangeRejected;
    }
    bool matches = CFGetTypeID(typed) == CFStringGetTypeID() && CFStringGetLength(typed) == (CFIndex)trigger.length;
    for (NSUInteger i = 0; matches && i < trigger.length; ++i) {
        matches = foldTriggerWidth(CFStringGetCharacterAtIndex(typed, i)) == foldTriggerWidth([trigger characterAtIndex:i]);
    }
    CFRelease(typed);
    return matches ? RangeMatches : RangeNotSynced;
}

static bool acceptsRange(RangeResult result, FocusMode mode) {
    return result == RangeMatches || (result == RangeUnavailable && mode == TrackWithoutRange) ||
           (result == RangeEmptyEditor && mode == TrackEmptyEditor);
}

bool dk_mac_current(pid_t pid, AXUIElementRef expected, const uint8_t *prefix, size_t size,
                    int64_t *caret, FocusMode mode, bool *textVerified, void *ctx, bool (*valid)(void *)) {
    @autoreleasepool {
        // The first probe follows the engine's 35 ms delay. Give a stale accessible text range
        // up to another 145 ms to catch up. Stop as soon as the target or revision changes.
        NSProcessInfo *clock = NSProcessInfo.processInfo;
        NSTimeInterval deadline = clock.systemUptime + 0.145;
        NSString *trigger = [[NSString alloc] initWithBytes:prefix length:size encoding:NSUTF8StringEncoding];
        bool knownEditor = usesEditorKeyInput(pid);
        *textVerified = false;
        while (valid(ctx)) {
            NSTimeInterval remaining = deadline - clock.systemUptime;
            if (remaining <= 0) return false;
            pid_t current = 0;
            // Budget for the focus checks, subrole, web attributes, role/enabled, writability,
            // marked range, selection, text, and the character count of a known virtual editor.
            AXUIElementRef focus = copyTarget(&current, (float)(remaining / (knownEditor ? 10 : 9)), NULL);
            if (!focus) return false;
            CFRange range = {-1, 0};
            RangeResult checked = RangeRejected;
            if (current == pid && CFEqual(focus, expected) && valid(ctx))
                checked = checkRange(focus, trigger, &range, mode == TrackEmptyEditor && knownEditor);
            CFRelease(focus);
            if (!valid(ctx) || clock.systemUptime >= deadline) return false;
            if (acceptsRange(checked, mode)) {
                *caret = range.location;
                *textVerified = checked == RangeMatches;
                return true;
            }
            if (checked != RangeNotSynced) return false;
            // Once this control returned a readable range, only an exact match may authorize it.
            mode = RequireSuffix;
            if (deadline - clock.systemUptime <= 0.020) return false;
            [NSThread sleepForTimeInterval:0.020];
        }
        return false;
    }
}

static bool postKey(pid_t pid, CGEventSourceRef source, CGKeyCode code, const UniChar *chars, size_t size, CGEventFlags flags) {
    CGEventRef down = CGEventCreateKeyboardEvent(source, code, true);
    CGEventRef up = CGEventCreateKeyboardEvent(source, code, false);
    if (down && up) {
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, ownEvent);
        CGEventSetIntegerValueField(up, kCGEventSourceUserData, ownEvent);
        CGEventSetFlags(down, flags); CGEventSetFlags(up, flags);
        if (chars) { CGEventKeyboardSetUnicodeString(down, size, chars); CGEventKeyboardSetUnicodeString(up, size, chars); }
        CGEventPostToPid(pid, down); CGEventPostToPid(pid, up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return down && up;
}

static int replaceWithKeys(pid_t pid, NSUInteger triggerLength, NSString *text, WebInput input, void *ctx, bool (*valid)(void *)) {
    if (input.kind != NonWebControl) {
        // An unknown Tab binding may move focus to the next field. Keep the trigger intact.
        if (input.tab == UnknownTabBinding && [text containsString:@"\t"]) return 2;
        if (input.kind == SingleLineWebControl) {
            text = [[text stringByReplacingOccurrencesOfString:@"\r" withString:@""]
                         stringByReplacingOccurrencesOfString:@"\n" withString:@""];
        } else if ([text containsString:@"\r"]) {
            text = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                         stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
        }
    }
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStatePrivate);
    if (!source) return 2;
    // WebKit needs the AppKit delete character as well as the physical Backspace key code.
    const UniChar backspace = NSDeleteCharacter;
    bool sent = valid(ctx);
    for (NSUInteger i = 0; sent && i < triggerLength; ++i)
        sent = valid(ctx) && postKey(pid, source, kVK_Delete, &backspace, 1, 0);
    for (NSUInteger start = 0; sent && start < text.length; ) {
        UniChar buf[20];
        NSUInteger count = MIN(text.length - start, 20);
        CGEventFlags flags = 0;
        UniChar first = [text characterAtIndex:start];
        // Cocoa can treat an entire Unicode event starting with a control as one editing command.
        // Emit that character separately. Shift-Return is a line break in a rich text editor.
        if (input.kind != NonWebControl && (first == '\n' || first == '\t')) {
            count = 1;
            buf[0] = first == '\n' ? '\r' : '\t';
            if (first == '\n') flags = kCGEventFlagMaskShift;
            else if (input.tab == AppKitLiteralTab) flags = kCGEventFlagMaskControl | kCGEventFlagMaskAlternate;
        } else {
            if (count == 20 && CFStringIsSurrogateHighCharacter([text characterAtIndex:start + count - 1])) --count;
            [text getCharacters:buf range:NSMakeRange(start, count)];
        }
        sent = valid(ctx) && postKey(pid, source, 0, buf, count, flags);
        start += count;
    }
    CFRelease(source);
    return sent ? 0 : 2;
}

int dk_mac_replace(pid_t pid, AXUIElementRef expected, int64_t originalCaret, const uint8_t *prefix, size_t prefixSize,
                   const uint8_t *bytes, size_t size, void *ctx, bool (*valid)(void *), FocusMode mode) {
    @autoreleasepool {
        if (!valid(ctx)) return 1;
        bool editorKeyInput = usesEditorKeyInput(pid);
        pid_t currentPid = 0;
        WebInput input;
        AXUIElementRef focus = copyTarget(&currentPid, 0.12, &input);
        if (!focus) return 1;
        bool same = pid == currentPid && CFEqual(focus, expected);
        if (!same || !valid(ctx)) { CFRelease(focus); return 1; }
        NSString *trigger = [[NSString alloc] initWithBytes:prefix length:prefixSize encoding:NSUTF8StringEncoding];
        NSString *text = [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding];
        if (input.kind != NonWebControl && input.tab == UnknownTabBinding && [text containsString:@"\t"] &&
            isWebKitElement(focus)) input.tab = AppKitLiteralTab;
        CFRange selection = {-1, 0};
        RangeResult checked = checkRange(focus, trigger, &selection, mode == TrackEmptyEditor && editorKeyInput);
        if (!acceptsRange(checked, mode) || selection.location != originalCaret || !valid(ctx) ||
            NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != pid) { CFRelease(focus); return 1; }
        // A web control can acknowledge both AX writes without updating its value or delivering
        // an input event to the page. Its normal input path updates the page's editing model.
        Boolean rangeSettable = false, textSettable = false;
        if (checked == RangeMatches && !editorKeyInput && input.kind == NonWebControl &&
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
        return replaceWithKeys(pid, trigger.length, text, input, ctx, valid);
    }
}

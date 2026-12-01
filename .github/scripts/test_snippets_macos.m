#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#include <assert.h>
#include <pthread.h>

// All keys and edit targets stay inside this process. Guard the API implicated in the crash
// even on machines where an earlier main-thread call happens to have initialized AppKit.
static void requireMain(const char *api) {
    if (!pthread_main_np()) {
        fprintf(stderr, "Background thread called %s\n", api);
        exit(77);
    }
}

typedef void (^KeyHandler)(NSEvent *);
static KeyHandler handler;
static unsigned registrations, removals;
static id token;
static const pid_t editorPid = 4242;
static CFStringRef editorFocus = CFSTR("fixture field");
static bool readableRange = true;
static CFStringRef currentFocus;
static NSMutableString *editor;
static NSNotificationCenter *notifications;

@interface PrivateWorkspace : NSObject
@end
@implementation PrivateWorkspace
- (NSRunningApplication *)frontmostApplication { return (NSRunningApplication *)self; }
- (pid_t)processIdentifier { return editorPid; }
- (NSNotificationCenter *)notificationCenter { return notifications; }
@end

static AXUIElementRef privateApp(pid_t pid) {
    requireMain("focused application");
    assert(pid == editorPid);
    return (AXUIElementRef)CFRetain(CFSTR("fixture application"));
}
static AXError privateAttribute(AXUIElementRef element, CFStringRef attribute, CFTypeRef *out) {
    assert(element != NULL);
    if (CFEqual(attribute, kAXFocusedUIElementAttribute)) *out = CFRetain(currentFocus);
    else if (CFEqual(attribute, kAXSelectedTextRangeAttribute)) {
        if (!readableRange) return kAXErrorAttributeUnsupported;
        CFRange caret = CFRangeMake(editor.length, 0);
        *out = AXValueCreate(kAXValueCFRangeType, &caret);
    } else { assert(CFEqual(attribute, kAXSubroleAttribute)); *out = NULL; }
    return kAXErrorSuccess;
}
static AXError privateText(AXUIElementRef element, CFStringRef attribute, CFTypeRef value, CFTypeRef *out) {
    assert(element && readableRange && CFEqual(attribute, kAXStringForRangeParameterizedAttribute));
    CFRange range;
    assert(AXValueGetValue(value, kAXValueCFRangeType, &range));
    *out = CFBridgingRetain([editor substringWithRange:NSMakeRange(range.location, range.length)] ?: @"");
    return kAXErrorSuccess;
}
static AXError privateTimeout(AXUIElementRef element, float timeout) {
    (void)element; (void)timeout;
    return kAXErrorSuccess;
}
#define CGPreflightListenEventAccess() true
#define CGRequestListenEventAccess() true
#define CGPreflightPostEventAccess() true
#define CGRequestPostEventAccess() true
#define AXIsProcessTrustedWithOptions(options) ((void)(options), true)
#define IsSecureEventInputEnabled() false
#define AXUIElementCreateApplication privateApp
#define AXUIElementCopyAttributeValue privateAttribute
#define AXUIElementCopyParameterizedAttributeValue privateText
#define AXUIElementGetTypeID() CFStringGetTypeID()
#define AXUIElementSetMessagingTimeout privateTimeout
#import "../../src-tauri/src/expansion/macos.m"

static void replaceClassMethod(Class cls, SEL selector, id block) {
    Method method = class_getClassMethod(cls, selector);
    assert(method);
    method_setImplementation(method, imp_implementationWithBlock(block));
}

static void prepareFramework(void) {
    requireMain("fixture setup");
    currentFocus = editorFocus;
    notifications = [NSNotificationCenter new];
    PrivateWorkspace *workspace = [PrivateWorkspace new];
    replaceClassMethod(NSWorkspace.class, @selector(sharedWorkspace), ^id(id cls) {
        (void)cls;
        return workspace;
    });
    replaceClassMethod(NSEvent.class, @selector(addGlobalMonitorForEventsMatchingMask:handler:),
        ^id(id cls, NSEventMask mask, KeyHandler incoming) {
            (void)cls;
            requireMain("addGlobalMonitorForEventsMatchingMask");
            assert(!handler && (mask & NSEventMaskKeyDown) && (mask & NSEventMaskFlagsChanged));
            ++registrations;
            handler = [incoming copy];
            token = [NSObject new];
            return token;
        });
    replaceClassMethod(NSEvent.class, @selector(removeMonitor:), ^(id cls, id incoming) {
        (void)cls;
        requireMain("removeMonitor");
        assert(incoming == token && handler);
        ++removals;
        handler = nil;
        token = nil;
    });
    Method convert = class_getClassMethod(NSEvent.class, @selector(eventWithCGEvent:));
    NSEvent *(*original)(id, SEL, CGEventRef) = (void *)method_getImplementation(convert);
    replaceClassMethod(NSEvent.class, @selector(eventWithCGEvent:), ^NSEvent *(id cls, CGEventRef cg) {
        requireMain("NSEvent.eventWithCGEvent");
        return original(cls, @selector(eventWithCGEvent:), cg);
    });
}

// The raw form carries only a scan code. The constructor may cache an unshifted character
// before flags are assigned. The explicit form models an input source supplying Unicode.
static NSEvent *key(CGKeyCode code, CGEventFlags flags, NSString *explicit, bool cached) {
    CGEventRef cg = cached ? CGEventCreateKeyboardEvent(NULL, code, true) : CGEventCreate(NULL);
    assert(cg);
    CGEventSetType(cg, kCGEventKeyDown);
    CGEventSetIntegerValueField(cg, kCGKeyboardEventKeycode, code);
    CGEventSetFlags(cg, flags);
    if (explicit) {
        UniChar chars[8];
        assert(explicit.length <= 8);
        [explicit getCharacters:chars range:NSMakeRange(0, explicit.length)];
        CGEventKeyboardSetUnicodeString(cg, explicit.length, chars);
    }
    NSEvent *event = [NSEvent eventWithCGEvent:cg];
    CFRelease(cg);
    assert(event);
    return event;
}

static void guardCharacters(NSEvent *event) {
    Method method = class_getInstanceMethod(object_getClass(event), @selector(characters));
    NSString *(*original)(id, SEL) = (void *)method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^NSString *(id keyEvent) {
        requireMain("NSEvent.characters");
        return original(keyEvent, @selector(characters));
    }));
}

typedef struct { CGKeyCode code; CGEventFlags flags; } PhysicalKey;

static PhysicalKey findKey(NSString *character) {
    // Read only the character assigned to each private event by this machine's layout.
    const CGEventFlags modifiers[] = { kCGEventFlagMaskShift, 0 };
    for (unsigned i = 0; i < 2; ++i) {
        for (CGKeyCode code = 0; code < 128; ++code) {
            if ([key(code, modifiers[i], nil, false).characters isEqualToString:character])
                return (PhysicalKey){code, modifiers[i]};
        }
    }
    fprintf(stderr, "The keyboard layout cannot produce %s without a shortcut modifier.\n", character.UTF8String);
    exit(1);
}

extern void *fixture_matcher(void);
extern bool fixture_tracking(void *);
extern bool fixture_key(void *, pid_t, int);
extern void fixture_drop(void *);
typedef struct {
    void *matcher;
    unsigned calls, hits, releases;
} Session;

static bool tracking(void *ctx) {
    requireMain("monitor tracking");
    return fixture_tracking(((Session *)ctx)->matcher);
}
static void input(void *ctx, int keycode, pid_t pid, AXUIElementRef focus, bool perKeyFocus) {
    requireMain("monitor key callback");
    Session *session = ctx;
    assert(!session->releases);
    ++session->calls;
    if (focus) assert(pid == editorPid && CFEqual(focus, currentFocus) && perKeyFocus == !readableRange);
    if (fixture_key(session->matcher, pid, keycode)) {
        assert([editor hasSuffix:@":ttt"]);
        [editor replaceCharactersInRange:NSMakeRange(editor.length - 4, 4) withString:@"1111"];
        ++session->hits;
    }
}
static void releaseContext(void *ctx) {
    Session *session = ctx;
    assert(session->releases++ == 0);
    fixture_drop(session->matcher);
}
static void *start(Session *session) {
    session->matcher = fixture_matcher();
    int error = -1;
    void *watch = dk_mac_watch_start(session, false, tracking, input, releaseContext, &error);
    assert(watch && !error && handler);
    return watch;
}
static void sendSequence(NSArray<NSEvent *> *events, Session *session) {
    editor = [NSMutableString string];
    unsigned hits = session->hits;
    for (NSEvent *event in events) {
        [editor appendString:event.characters];
        handler(event);
    }
    assert(session->hits == hits + 1 && [editor isEqualToString:@"1111"]);
}
static void inBackground(void (^operation)(void)) {
    NSThread *thread = [[NSThread alloc] initWithBlock:^{ @autoreleasepool { operation(); } }];
    [thread start];
    while (!thread.finished) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }
}

int main(void) {
    @autoreleasepool {
        prepareFramework();
        __block Session wrongThread = {0};
        inBackground(^{
            wrongThread.matcher = fixture_matcher();
            int error = 0;
            assert(!dk_mac_watch_start(&wrongThread, false, tracking, input, releaseContext, &error));
            assert(error == 3 && wrongThread.releases == 1);
        });
        assert(registrations == 0);
        Session first = {0}, second = {0};
        void *watch = start(&first);
        assert(registrations == 1);
        KeyHandler old = [handler copy];
        // A stray off-main callback must be discarded before AppKit decodes its characters.
        NSEvent *cold = key(kVK_ANSI_Semicolon, kCGEventFlagMaskShift, nil, false);
        guardCharacters(cold);
        unsigned before = first.calls;
        inBackground(^{ old(cold); });
        assert(first.calls == before);
        PhysicalKey colonKey = findKey(@":"), tKey = findKey(@"t"), aKey = findKey(@"a");
        NSEvent *colon = key(colonKey.code, colonKey.flags, nil, false);
        NSEvent *rawT = key(tKey.code, tKey.flags, nil, false);
        handler(colon);
        assert(tracking(&first));
        [notifications postNotificationName:NSWorkspaceDidActivateApplicationNotification object:nil];
        assert(!tracking(&first));
        sendSequence(@[colon, rawT, rawT, rawT], &first);
        NSEvent *cachedColon = key(colonKey.code, colonKey.flags, nil, true);
        assert(candidateKey(cachedColon, false) == ':');
        assert(candidateKey(key(aKey.code, kCGEventFlagMaskShift, nil, true), true) == 'A');
        assert(candidateKey(key(aKey.code, kCGEventFlagMaskAlphaShift, nil, true), true) == 'A');
        assert(candidateKey(key(kVK_ANSI_Semicolon, kCGEventFlagMaskShift, @";", true), true) == -1);
        assert(candidateKey(key(kVK_ANSI_A, 0, @"a", false), false) == -1);
        assert(candidateKey(key(kVK_ANSI_A, 0, @"：", false), false) == -1);
        assert(candidateKey(key(kVK_ANSI_A, 0, @"中", false), true) == -1);
        assert(candidateKey(key(kVK_ANSI_A, 0, @":a", false), true) == -1);
        assert(candidateKey(key(kVK_Delete, 0, nil, false), true) == -2);
        assert(candidateKey(key(kVK_Delete, 0, nil, false), false) == -1);
        for (NSNumber *flag in @[@(kCGEventFlagMaskCommand), @(kCGEventFlagMaskControl), @(kCGEventFlagMaskAlternate)]) {
            assert(candidateKey(key(kVK_ANSI_A, flag.unsignedLongLongValue, @":", false), false) == -1);
        }
        dk_mac_watch_stop(watch);
        assert(removals == 1 && !handler);
        before = first.calls;
        old(colon);
        assert(first.calls == before);

        void *next = start(&second);
        assert(registrations == 2);
        readableRange = false;
        // A different layout/input source supplies the same characters on different physical keys.
        NSEvent *movedColon = key(kVK_ANSI_A, 0, @":", false);
        NSEvent *movedT = key(kVK_ANSI_K, 0, @"t", false);
        handler(movedColon);
        currentFocus = CFSTR("another field in the same process");
        handler(movedT);
        assert(!tracking(&second));
        currentFocus = editorFocus;
        sendSequence(@[movedColon, movedT, movedT, movedT], &second);
        old(colon);
        assert(first.calls == before && second.hits == 1);
        old = nil;
        inBackground(^{ dk_mac_watch_stop(next); });
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
        while (removals < 2 && deadline.timeIntervalSinceNow > 0) {
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
        }
        assert(removals == 2 && !handler && first.releases == 1 && second.releases == 1);
        puts("Private macOS monitor passed main-thread delivery, restart, modifiers, and :ttt -> 1111.");
    }
    return 0;
}

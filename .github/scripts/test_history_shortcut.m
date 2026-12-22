#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <assert.h>
#include <unistd.h>

// These tests never register global hotkeys, activate other apps or post input.
static NSMutableSet *registered;
static NSMutableArray *fired;
static EventHandlerUPP handler;
static EventHotKeyID latest;
static UInt32 eventKind;
static int attempts, failAt;

static OSStatus registerKey(UInt32 key, UInt32 flags, EventHotKeyID entry, EventTargetRef target,
                            OptionBits options, EventHotKeyRef *output) {
    assert(NSThread.isMainThread && target && options == kEventHotKeyExclusive);
    if (++attempts == failAt) return eventHotKeyExistsErr;
    uintptr_t token = (flags << 8) | key;
    assert(![registered containsObject:@(token)]);
    [registered addObject:@(token)];
    *output = (EventHotKeyRef)token;
    latest = entry;
    return noErr;
}

static OSStatus unregisterKey(EventHotKeyRef ref) {
    assert(NSThread.isMainThread && [registered containsObject:@((uintptr_t)ref)]);
    [registered removeObject:@((uintptr_t)ref)];
    return noErr;
}

void DKClipShortcut(NSString *action) { [fired addObject:action]; }

@interface FixtureApp : NSObject
@property pid_t processIdentifier;
@property NSApplicationActivationPolicy activationPolicy;
@property(copy) NSString *bundleIdentifier, *localizedName;
@property(getter=isTerminated) BOOL terminated;
@end
static FixtureApp *front;
static BOOL canActivate, hidden;
static int activations;
@implementation FixtureApp
- (BOOL)activateWithOptions:(NSApplicationActivationOptions)options {
    assert(NSThread.isMainThread && !options);
    ++activations;
    if (canActivate) front = self;
    return canActivate;
}
- (BOOL)isActive { return self == front; }
@end

@interface FixtureDesktop : NSObject
@end
static FixtureDesktop *desktop;
static NSNotificationCenter *notifications;
static NSInteger revision;
NSInteger DKClipCount(void) { return revision; }
@implementation FixtureDesktop
+ (instancetype)sharedWorkspace { return desktop; }
- (NSNotificationCenter *)notificationCenter { return notifications; }
- (NSRunningApplication *)frontmostApplication { return (NSRunningApplication *)front; }
@end

void DKClipDismissPanel(BOOL restore) {
    assert(!restore);
    hidden = YES;
}

static BOOL trusted, secure, protectedField, prompted;
static int injected;
static CFStringRef focus;
static void (^onRead)(void);
static AXError readAttribute(AXUIElementRef element, CFStringRef attribute, CFTypeRef *out) {
    assert(element);
    if (CFEqual(attribute, kAXFocusedUIElementAttribute)) {
        *out = CFRetain(focus);
        if (onRead) onRead();
        return kAXErrorSuccess;
    }
    assert(CFEqual(attribute, kAXSubroleAttribute));
    if (!protectedField) return kAXErrorNoValue;
    *out = CFRetain(kAXSecureTextFieldSubrole);
    return kAXErrorSuccess;
}
static CGEventRef keyEvent(CGKeyCode key, bool down) {
    assert(key == kVK_ANSI_V);
    return (CGEventRef)CFRetain(down ? CFSTR("down") : CFSTR("up"));
}
static void post(pid_t pid, CGEventRef event) {
    assert(pid == 1001 && front.processIdentifier == pid);
    assert(CFEqual(event, injected % 2 ? CFSTR("up") : CFSTR("down")));
    ++injected;
}

#undef InstallApplicationEventHandler
#define InstallApplicationEventHandler(fn, count, events, data, output) \
    (assert((count) == 2 && (events)[0].eventClass == kEventClassKeyboard), \
     handler = (fn), *(output) = (EventHandlerRef)1, noErr)
#define RemoveEventHandler(ref) ((void)(ref), handler = NULL, (void)0)
#define GetApplicationEventTarget() ((EventTargetRef)1)
#define RegisterEventHotKey registerKey
#define UnregisterEventHotKey unregisterKey
#define GetEventParameter(ev, name, type, actual, size, bytes, out) ((void)(ev), *(out) = latest, noErr)
#define GetEventKind(event) eventKind
#define NSWorkspace FixtureDesktop
#undef NSApp
#define NSApp desktop
#define AXIsProcessTrusted() trusted
#define AXIsProcessTrustedWithOptions(x) (prompted = YES, (void)(x), trusted)
#define CGPreflightPostEventAccess() trusted
#define IsSecureEventInputEnabled() secure
#define AXUIElementCreateApplication(pid) ((void)(pid), (AXUIElementRef)CFRetain(CFSTR("application")))
#define AXUIElementGetTypeID() CFStringGetTypeID()
#define AXUIElementSetMessagingTimeout(element, duration) ((void)(element))
#define AXUIElementCopyAttributeValue readAttribute
#define CGEventCreateKeyboardEvent(src, key, down) keyEvent(key, down)
#define CGEventSetFlags(event, flags) assert((event) && (flags) == kCGEventFlagMaskCommand)
#define CGEventPostToPid post
#import "../../src-tauri/src/history/shortcut.m"

static void testRegistration(void) {
    registered = [NSMutableSet set];
    fired = [NSMutableArray array];
    NSString *error = nil;
    for (NSString *invalid in @[@"X", @"Shift+X", @"Ctrl+", @"Cmd+Cmd+A", @"Opt+Home", @"Cmd+vv"]) {
        assert(!DKClipSetHotkeys(@{@"open":invalid}, &error) && error.length && !registered.count);
    }
    assert(!DKClipSetHotkeys((@{@"next":@"Cmd+Shift+V", @"open":@"Shift+Cmd+V"}), &error));
    failAt = 1;
    assert(!DKClipSetHotkeys(@{@"open":@"Cmd+Shift+V"}, &error) && !handler && !registered.count);
    assert(DKClipSetHotkeys(@{@"open":@"Cmd+Shift+V"}, &error));
    assert([registered containsObject:@(((cmdKey | shiftKey) << 8) | kVK_ANSI_V)]);
    EventHotKeyID first = latest;
    failAt = attempts + 2;
    assert(!DKClipSetHotkeys((@{@"reset":@"Opt+Space", @"next":@"Ctrl+9"}), &error));
    assert(error.length && registered.count == 1);
    latest = first;
    eventKind = kEventHotKeyPressed;
    assert(handler(NULL, NULL, NULL) == noErr);
    assert(handler(NULL, NULL, NULL) == noErr);
    assert([fired isEqual:@[@"open"]]);
    eventKind = kEventHotKeyReleased;
    assert(handler(NULL, NULL, NULL) == noErr);
    assert(DKClipSetHotkeys((@{@"open":@"Opt+Space", @"next":@"Cmd+Shift+V", @"reset":@"Ctrl+9"}), &error));
    assert(registered.count == 3);
    latest = first;
    eventKind = kEventHotKeyPressed;
    assert(handler(NULL, NULL, NULL) == noErr && [fired.lastObject isEqual:@"next"]);
    latest.signature++;
    assert(handler(NULL, NULL, NULL) == eventNotHandledErr && fired.count == 2);
    assert(DKClipSetHotkeys(@{}, &error) && !registered.count);
}

static void testPaste(void) {
    desktop = [FixtureDesktop new];
    notifications = [NSNotificationCenter new];
    FixtureApp *dev = [FixtureApp new];
    dev.processIdentifier = getpid();
    FixtureApp *editor = [FixtureApp new];
    editor.localizedName = @"Editor";
    editor.processIdentifier = 1001;
    front = dev;
    DKClipObserveApps();
    assert(!DKClipTargetName().length && !DKClipTargetPID());
    front = editor;
    assert(DKClipTargetPID() == editor.processIdentifier);
    [notifications postNotificationName:NSWorkspaceDidActivateApplicationNotification object:desktop
                               userInfo:@{NSWorkspaceApplicationKey:editor}];
    front = dev;
    assert([DKClipTargetName() isEqual:@"Editor"]);
    int pid = DKClipTargetPID();
    assert(pid == editor.processIdentifier);
    revision = 7;
    NSString *error = nil;
    assert(!DKClipPasteAccess(NO) && !prompted);
    assert(!DKClipPaste(pid, revision, &error) && error.length && !hidden);
    assert(!prompted && !DKClipPasteAccess(YES) && prompted);
    trusted = YES;
    assert(DKClipPasteAccess(NO));
    assert(!DKClipPaste(pid, revision, &error) && !hidden && !injected);
    canActivate = YES;
    focus = CFSTR("input");
    activations = 0;
    assert(!DKClipPaste(pid + 1, revision, &error) && [error containsString:@"取消"]);
    assert(!DKClipPaste(pid, revision - 1, &error) && [error containsString:@"已复制"]);
    assert(!DKClipPaste(0, revision, &error));
    assert(!hidden && !injected && !activations && front == dev);
    assert(DKClipPaste(pid, revision, &error) && hidden && injected == 2 && front == editor);
    hidden = NO;
    assert(!DKClipPaste(pid + 1, revision, &error) && !hidden && injected == 2);
    assert(DKClipPaste(pid, revision, &error) && !hidden && injected == 4);
    secure = YES;
    assert(!DKClipPaste(pid, revision, &error));
    secure = NO;
    protectedField = YES;
    assert(!DKClipPaste(pid, revision, &error));
    protectedField = NO;
    onRead = ^{ focus = CFSTR("other"); };
    assert(!DKClipPaste(pid, revision, &error));
    onRead = ^{ ++revision; };
    assert(!DKClipPaste(pid, revision, &error));
    onRead = ^{ front = dev; };
    assert(!DKClipPaste(pid, revision, &error) && injected == 4);
    editor.terminated = YES;
    assert(!DKClipPaste(pid, revision, &error) && !DKClipTargetName().length && !DKClipTargetPID());
    DKClipStopObserving();
    assert(!handler && !registered.count);
}

int main(void) {
    @autoreleasepool {
        testRegistration();
        testPaste();
    }
}

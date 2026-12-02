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
static CFIndex selectedLength;
static CFRange markedRange;
static bool emptyAccessibilityHost, missingCharacterCount;
static NSNumber *characterCountOverride;
static NSString *editorBundle;
static CFStringRef editorRole = CFSTR("AXTextArea");
static CFStringRef webAttribute, fieldSubrole;
static bool fieldEnabled = true, valueWritable = true;
static AXError webMetadataError = kAXErrorSuccess;
static bool changeFocusDuringEditCheck;
static NSString *requestedAttribute;
static bool permitNativeEdit;
static unsigned postedDeletes, postedChunks, directWrites;
static CFRange writtenSelection;
static unsigned rangeReads;
static void (^onRangeRead)(unsigned);

@interface PrivateWorkspace : NSObject
@end
@implementation PrivateWorkspace
- (NSRunningApplication *)frontmostApplication { return (NSRunningApplication *)self; }
- (pid_t)processIdentifier { return editorPid; }
- (NSString *)bundleIdentifier { return editorBundle; }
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
    else if (CFEqual(attribute, kAXRoleAttribute)) *out = CFRetain(editorRole);
    else if (CFEqual(attribute, (__bridge CFStringRef)NSAccessibilityTextInputMarkedRangeAttribute)) {
        if (!markedRange.length) return kAXErrorNoValue;
        *out = AXValueCreate(kAXValueCFRangeType, &markedRange);
    }
    else if (CFEqual(attribute, kAXNumberOfCharactersAttribute)) {
        if (missingCharacterCount) return kAXErrorAttributeUnsupported;
        *out = CFBridgingRetain(characterCountOverride ?: @(emptyAccessibilityHost ? 0 : editor.length));
    }
    else if (CFEqual(attribute, kAXSelectedTextRangeAttribute)) {
        ++rangeReads;
        if (onRangeRead) onRangeRead(rangeReads);
        if (!readableRange) return kAXErrorAttributeUnsupported;
        CFRange caret = CFRangeMake(emptyAccessibilityHost ? 0 : (CFIndex)editor.length - selectedLength, selectedLength);
        *out = AXValueCreate(kAXValueCFRangeType, &caret);
    } else { assert(CFEqual(attribute, kAXSubroleAttribute)); *out = fieldSubrole ? CFRetain(fieldSubrole) : NULL; }
    return kAXErrorSuccess;
}
static AXError privateAttributeNames(AXUIElementRef element, CFArrayRef *out) {
    assert(element);
    if (webMetadataError != kAXErrorSuccess) return webMetadataError;
    *out = CFBridgingRetain(webAttribute ? @[(__bridge NSString *)webAttribute] : @[]);
    return kAXErrorSuccess;
}
static AXError privateAttributes(AXUIElementRef element, CFArrayRef names, AXCopyMultipleAttributeOptions options, CFArrayRef *out) {
    assert(element && options == kAXCopyMultipleAttributeOptionStopOnError);
    assert(([(__bridge NSArray *)names isEqual:@[(__bridge NSString *)kAXRoleAttribute, (__bridge NSString *)kAXEnabledAttribute]]));
    *out = CFBridgingRetain(@[(__bridge NSString *)editorRole, @(fieldEnabled)]);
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
static AXError privateSettable(AXUIElementRef element, CFStringRef attribute, Boolean *settable) {
    if (CFEqual(attribute, kAXValueAttribute)) {
        assert(element);
        if (changeFocusDuringEditCheck) currentFocus = CFSTR("new field");
        *settable = valueWritable;
        return kAXErrorSuccess;
    }
    assert(CFEqual(element, editorFocus) && permitNativeEdit);
    assert(CFEqual(attribute, kAXSelectedTextRangeAttribute) || CFEqual(attribute, kAXSelectedTextAttribute));
    *settable = true;
    return kAXErrorSuccess;
}
static AXError privateSet(AXUIElementRef element, CFStringRef attribute, CFTypeRef value) {
    if (CFEqual(element, CFSTR("fixture application"))) {
        assert(value == kCFBooleanTrue);
        requestedAttribute = [(__bridge NSString *)attribute copy];
        return kAXErrorSuccess;
    }
    assert(CFEqual(element, editorFocus) && permitNativeEdit);
    if (CFEqual(attribute, kAXSelectedTextRangeAttribute))
        assert(AXValueGetValue(value, kAXValueCFRangeType, &writtenSelection));
    else {
        assert(CFEqual(attribute, kAXSelectedTextAttribute));
        ++directWrites;
        // A Chromium editor acknowledges the write without updating its document model.
        if (!editorBundle)
            [editor replaceCharactersInRange:NSMakeRange(writtenSelection.location, writtenSelection.length)
                                  withString:(__bridge NSString *)value];
    }
    return kAXErrorSuccess;
}
static void privatePost(pid_t pid, CGEventRef event) {
    assert(permitNativeEdit && pid == editorPid);
    if (CGEventGetType(event) != kCGEventKeyDown) return;
    if (CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == kVK_Delete) {
        assert(editor.length > 0);
        [editor deleteCharactersInRange:NSMakeRange(editor.length - 1, 1)];
        ++postedDeletes;
    } else {
        UniChar chars[20];
        UniCharCount size = 0;
        CGEventKeyboardGetUnicodeString(event, 20, &size, chars);
        [editor appendString:[NSString stringWithCharacters:chars length:size]];
        ++postedChunks;
    }
}
// Range synchronization is driven by the fixture, including time spent waiting for the renderer.
// A busy or headless runner must exercise the same before/after-deadline cases.
static NSTimeInterval fixtureTime;
@interface FixtureClock : NSObject
+ (instancetype)processInfo;
- (NSTimeInterval)systemUptime;
@end
@implementation FixtureClock
+ (instancetype)processInfo { return [self new]; }
- (NSTimeInterval)systemUptime { return fixtureTime; }
@end
@interface FixtureThread : NSThread
@end
@implementation FixtureThread
+ (void)sleepForTimeInterval:(NSTimeInterval)interval { fixtureTime += interval; }
@end

// The production writer still builds real CGEvents. No WindowServer connection is needed to
// encode their keycodes/Unicode or deliver them to the process-local editing model above.
static CGEventSourceRef privateSource(CGEventSourceStateID state) {
    assert(state == kCGEventSourceStatePrivate);
    return (CGEventSourceRef)CFRetain(CFSTR("test source"));
}
static CGEventRef privateKeyboardEvent(CGEventSourceRef source, CGKeyCode code, bool down) {
    assert(CFEqual(source, CFSTR("test source")));
    return CGEventCreateKeyboardEvent(NULL, code, down);
}
#define NSProcessInfo FixtureClock
#define NSThread FixtureThread
#define CGEventSourceCreate privateSource
#define CGEventCreateKeyboardEvent privateKeyboardEvent
#define CGPreflightListenEventAccess() true
#define CGRequestListenEventAccess() true
#define CGPreflightPostEventAccess() true
#define CGRequestPostEventAccess() true
#define AXIsProcessTrustedWithOptions(options) ((void)(options), true)
#define IsSecureEventInputEnabled() false
#define AXUIElementCreateApplication privateApp
#define AXUIElementCopyAttributeValue privateAttribute
#define AXUIElementCopyAttributeNames privateAttributeNames
#define AXUIElementCopyMultipleAttributeValues privateAttributes
#define AXUIElementCopyParameterizedAttributeValue privateText
#define AXUIElementGetTypeID() CFStringGetTypeID()
#define AXUIElementGetPid(element, pid) ((void)(element), (void)(pid), kAXErrorInvalidUIElement)
#define AXUIElementSetMessagingTimeout privateTimeout
#define AXUIElementIsAttributeSettable privateSettable
#define AXUIElementSetAttributeValue privateSet
#define CGEventPostToPid privatePost
#import "../../src-tauri/src/expansion/macos.m"
#undef NSProcessInfo
#undef NSThread
#undef CGEventSourceCreate
#undef CGEventCreateKeyboardEvent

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
    FocusMode lastMode;
    bool deferEdit;
} Session;

static bool tracking(void *ctx) {
    requireMain("monitor tracking");
    return fixture_tracking(((Session *)ctx)->matcher);
}
static void input(void *ctx, int keycode, pid_t pid, AXUIElementRef focus, FocusMode mode) {
    requireMain("monitor key callback");
    Session *session = ctx;
    assert(!session->releases);
    ++session->calls;
    if (focus) assert(pid == editorPid && CFEqual(focus, currentFocus));
    session->lastMode = mode;
    if (fixture_key(session->matcher, pid, keycode)) {
        assert([editor hasSuffix:@":ttt"]);
        if (!session->deferEdit) [editor replaceCharactersInRange:NSMakeRange(editor.length - 4, 4) withString:@"1111"];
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

static bool fixtureValid(void *ctx) { return *(bool *)ctx; }

static bool currentSample(FocusMode mode, bool *revision, int64_t *caret, bool *verified) {
    rangeReads = 0;
    return dk_mac_current(editorPid, (AXUIElementRef)editorFocus, (const uint8_t *)":ttt", 4,
                          caret, mode, verified, revision, fixtureValid);
}

static void testDelayedAccessibilityText(void) {
    bool revision = true, verified = false;
    int64_t caret = -1;
    readableRange = true;
    editor = [NSMutableString stringWithString:@":ttt"];
    assert(currentSample(RequireSuffix, &revision, &caret, &verified) && verified && caret == 4 && rangeReads == 1);
    for (NSString *width in @[@"：ttt", @":ｔｔｔ", @"：ｔtｔ"]) {
        [editor setString:[@"前🌙" stringByAppendingString:width]];
        assert(currentSample(RequireSuffix, &revision, &caret, &verified) && verified && caret == (int64_t)editor.length);
    }
    // Neither case nor other compatibility characters should pass a width-only comparison.
    for (NSString *other in @[@"：ｔＴｔ", @"：ttⓣ", @"：ｔｔ文"]) {
        [editor setString:other];
        assert(!currentSample(RequireSuffix, &revision, &caret, &verified));
    }
    [editor setString:@"：ｔｔｔ"];
    markedRange = CFRangeMake(1, 3);
    assert(!currentSample(TrackWithoutRange, &revision, &caret, &verified) && !verified);
    assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, 4, (const uint8_t *)":ttt", 4,
                          (const uint8_t *)"1111", 4, &revision, fixtureValid, RequireSuffix) == 1);
    assert([editor isEqual:@"：ｔｔｔ"]);
    markedRange = CFRangeMake(0, 0);
    assert(currentSample(RequireSuffix, &revision, &caret, &verified) && verified);

    for (NSString *stale in @[@":tt", @"preceding:tt"]) {
        [editor setString:stale];
        fixtureTime = 0.0;
        onRangeRead = ^(unsigned count) { if (count == 3) [editor appendString:@"t"]; };
        bool matched = currentSample(RequireSuffix, &revision, &caret, &verified);
        if (!matched) fprintf(stderr, "Delayed range: %u samples in %.0f ms\n", rangeReads, fixtureTime * 1000);
        assert(matched && verified && caret == (int64_t)editor.length && rangeReads == 3);
        assert(fixtureTime >= 0.039 && fixtureTime <= 0.041);
    }
    // Even an exact result must be discarded if the AX request returned after the timeout.
    onRangeRead = ^(unsigned count) { if (count == 1) fixtureTime += 0.150; };
    assert(!currentSample(RequireSuffix, &revision, &caret, &verified) && !verified && rangeReads == 1);
    onRangeRead = nil;
    [editor setString:@":xxx"];
    assert(!currentSample(TrackWithoutRange, &revision, &caret, &verified) && !verified && rangeReads > 1);
    selectedLength = 1;
    assert(!currentSample(TrackWithoutRange, &revision, &caret, &verified) && rangeReads == 1);
    selectedLength = 0;

    onRangeRead = ^(unsigned count) { if (count == 1) currentFocus = CFSTR("different field"); };
    assert(!currentSample(TrackWithoutRange, &revision, &caret, &verified) && rangeReads == 1);
    currentFocus = editorFocus;
    __block bool cancelled = true;
    onRangeRead = ^(unsigned count) { if (count == 1) cancelled = false; };
    assert(!currentSample(TrackWithoutRange, &cancelled, &caret, &verified) && rangeReads == 1);
    onRangeRead = ^(unsigned count) { if (count == 2) readableRange = false; };
    assert(!currentSample(TrackWithoutRange, &revision, &caret, &verified) && rangeReads == 2);
    onRangeRead = nil;
    assert(currentSample(TrackWithoutRange, &revision, &caret, &verified) && !verified && rangeReads == 1);

    // A slow script cannot drop a previously verified text suffix when it finally replaces it.
    readableRange = true;
    [editor setString:@":ttt"];
    assert(currentSample(TrackWithoutRange, &revision, &caret, &verified) && verified);
    readableRange = false;
    assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, caret, (const uint8_t *)":ttt", 4,
                          (const uint8_t *)"1111", 4, &revision, fixtureValid, verified ? RequireSuffix : TrackWithoutRange) == 1);
}

static void typeInPrivateEditor(NSEvent *event) {
    [editor appendString:event.characters];
    handler(event);
}

static void testEmptyEditorProxy(void) {
    bool revision = true, verified = true;
    int64_t caret = -1;
    editorRole = kAXTextAreaRole;
    editorBundle = @"com.microsoft.VSCode";
    webAttribute = kAXDOMClassListAttribute;
    emptyAccessibilityHost = readableRange = permitNativeEdit = true;
    editor = [NSMutableString string];
    Session session = {.deferEdit = true};
    void *watch = start(&session);
    NSEvent *colon = key(kVK_ANSI_Semicolon, kCGEventFlagMaskShift, @":", false);
    NSEvent *t = key(kVK_ANSI_T, 0, @"t", false);
    postedDeletes = postedChunks = directWrites = 0;
    for (NSEvent *event in @[colon, t, t, t]) {
        typeInPrivateEditor(event);
        assert(session.lastMode == TrackEmptyEditor);
    }
    assert(session.hits == 1 && currentSample(session.lastMode, &revision, &caret, &verified));
    assert(!verified && caret == 0);
    assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, caret, (const uint8_t *)":ttt", 4,
                          (const uint8_t *)"1111", 4, &revision, fixtureValid, session.lastMode) == 0);
    assert([editor isEqualToString:@"1111"] && postedDeletes == 4 && directWrites == 0);

    [editor setString:@""];
    typeInPrivateEditor(colon);
    emptyAccessibilityHost = false;
    typeInPrivateEditor(t);
    assert(session.lastMode == RequireSuffix);
    emptyAccessibilityHost = true;
    typeInPrivateEditor(t); typeInPrivateEditor(t);
    assert(session.hits == 2 && session.lastMode == RequireSuffix);
    assert(!currentSample(session.lastMode, &revision, &caret, &verified));
    assert(!currentSample(TrackWithoutRange, &revision, &caret, &verified));

    typeInPrivateEditor(colon);
    currentFocus = CFSTR("another input");
    typeInPrivateEditor(t);
    assert(!tracking(&session));
    currentFocus = editorFocus;
    missingCharacterCount = true;
    typeInPrivateEditor(colon);
    assert(session.lastMode == RequireSuffix);
    missingCharacterCount = false;
    characterCountOverride = @1;
    typeInPrivateEditor(colon);
    assert(session.lastMode == RequireSuffix);
    characterCountOverride = nil;
    selectedLength = 1;
    assert(!currentSample(TrackEmptyEditor, &revision, &caret, &verified) && rangeReads == 1);
    selectedLength = 0;
    editorRole = kAXGroupRole;
    typeInPrivateEditor(colon);
    assert(!tracking(&session));
    editorRole = kAXTextAreaRole;
    editorBundle = nil;
    typeInPrivateEditor(colon);
    assert(session.lastMode == RequireSuffix);
    dk_mac_watch_stop(watch);
    webAttribute = NULL;
    emptyAccessibilityHost = permitNativeEdit = false;
}

static void testEditorInput(void) {
    bool revision = true;
    readableRange = true;
    permitNativeEdit = true;
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    for (NSString *bundle in @[@"com.microsoft.VSCode", @"com.openai.codex"]) {
        editorBundle = bundle;
        requestedAttribute = nil;
        editorRole = kAXGroupRole;
        prepareEditorAccessibility(front);
        NSString *attribute = [bundle isEqualToString:@"com.microsoft.VSCode"] ?
                              @"AXManualAccessibility" : @"AXEnhancedUserInterface";
        assert([requestedAttribute isEqualToString:attribute]);
        pid_t pid = 0;
        assert(!copyTarget(&pid, 0.04, NULL));
        editorRole = kAXTextAreaRole;
        requestedAttribute = nil;
        prepareEditorAccessibility(front);
        assert(!requestedAttribute);
        for (NSString *text in @[@"1111", @"第一行\n🙂第二行", @"1234567890123456789🙂结尾", @""]) {
            editor = [NSMutableString stringWithString:@"before :ttt"];
            postedDeletes = postedChunks = directWrites = 0;
            NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
            assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, 11,
                                  (const uint8_t *)":ttt", 4, bytes.bytes, bytes.length,
                                  &revision, fixtureValid, RequireSuffix) == 0);
            assert([editor isEqualToString:[@"before " stringByAppendingString:text]]);
            assert(postedDeletes == 4 && postedChunks == (text.length + 19) / 20 && directWrites == 0);
        }
    }
    editorBundle = nil;
    [editor setString:@":ttt"];
    postedDeletes = directWrites = 0;
    assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, 4, (const uint8_t *)":ttt", 4,
                          (const uint8_t *)"1111", 4, &revision, fixtureValid, RequireSuffix) == 0);
    assert([editor isEqualToString:@"1111"] && directWrites == 1 && postedDeletes == 0);
    // The web engine can be embedded in an otherwise unknown native application.
    editorBundle = @"test.app.with.embedded.form";
    for (NSString *name in @[(__bridge NSString *)kAXDOMClassListAttribute, (__bridge NSString *)kAXDOMIdentifierAttribute]) {
        webAttribute = (__bridge CFStringRef)name;
        [editor setString:@":ttt"];
        postedDeletes = directWrites = 0;
        assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, 4, (const uint8_t *)":ttt", 4,
                              (const uint8_t *)"1111", 4, &revision, fixtureValid, RequireSuffix) == 0);
        assert([editor isEqualToString:@"1111"] && directWrites == 0 && postedDeletes == 4);
    }
    // UTF-8 byte length is not the number of Backspace events needed for fullwidth text.
    NSData *wide = [@"：ｔｔｔ" dataUsingEncoding:NSUTF8StringEncoding];
    [editor setString:@"前🌙：tｔt"];
    postedDeletes = 0;
    assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, editor.length, wide.bytes, wide.length,
                          (const uint8_t *)"1111", 4, &revision, fixtureValid, RequireSuffix) == 0);
    assert([editor isEqual:@"前🌙1111"] && postedDeletes == 4);
    fieldSubrole = kAXSecureTextFieldSubrole;
    [editor setString:@":ttt"];
    postedDeletes = directWrites = 0;
    assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, 4, (const uint8_t *)":ttt", 4,
                          (const uint8_t *)"1111", 4, &revision, fixtureValid, RequireSuffix) == 1);
    assert([editor isEqualToString:@":ttt"] && !postedDeletes && !directWrites);
    fieldSubrole = webAttribute = NULL;
    editorBundle = nil;
    permitNativeEdit = false;
}

static void testWebEditingPermission(void) {
    bool revision = true, verified = false;
    int64_t caret = -1;
    editor = [NSMutableString stringWithString:@":ttt"];
    permitNativeEdit = true;
    struct { CFStringRef marker, role; WebControlKind kind; } controls[] = {
        {NULL, kAXTextFieldRole, NonWebControl},
        {kAXDOMIdentifierAttribute, kAXTextFieldRole, SingleLineWebControl},
        {kAXDOMClassListAttribute, kAXComboBoxRole, SingleLineWebControl},
        {kAXDOMIdentifierAttribute, kAXTextAreaRole, MultilineWebControl},
    };
    for (size_t i = 0; i < sizeof(controls) / sizeof(controls[0]); ++i) {
        webAttribute = controls[i].marker;
        editorRole = controls[i].role;
        WebInput input;
        pid_t pid = 0;
        AXUIElementRef target = copyTarget(&pid, 0.04, &input);
        assert(target && pid == editorPid && input.kind == controls[i].kind);
        CFRelease(target);
    }
    // A browser with an unknown Tab binding must keep both the trigger and the original focus.
    postedDeletes = postedChunks = 0;
    assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, 4, (const uint8_t *)":ttt", 4,
                          (const uint8_t *)"\tcode", 5, &revision, fixtureValid, RequireSuffix) == 2);
    assert([editor isEqual:@":ttt"] && !postedDeletes && !postedChunks);
    struct { CFStringRef role; bool enabled, writable; } rejected[] = {
        {kAXTextFieldRole, true, false}, {kAXTextAreaRole, true, false}, // HTML readonly, caret remains selectable.
        {kAXTextFieldRole, false, true}, // WebKit can mark a disabled field's AXValue as writable.
        {kAXButtonRole, true, false}, {kAXSliderRole, true, true}, {CFSTR("AXWebArea"), true, false},
    };
    NSEvent *colon = key(kVK_ANSI_Semicolon, kCGEventFlagMaskShift, @":", false);
    NSEvent *letter = key(kVK_ANSI_T, 0, @"t", false);
    Session session = {.deferEdit = true};
    void *watch = start(&session);
    for (size_t i = 0; i < sizeof(rejected) / sizeof(rejected[0]); ++i) {
        // The field can become read-only while a previously matched script runs.
        editorRole = kAXComboBoxRole;
        fieldEnabled = valueWritable = true;
        assert(currentSample(RequireSuffix, &revision, &caret, &verified) && verified);
        editorRole = rejected[i].role;
        fieldEnabled = rejected[i].enabled;
        valueWritable = rejected[i].writable;
        for (NSEvent *event in @[colon, letter, letter, letter]) handler(event);
        assert(!session.hits && !tracking(&session));
        assert(!currentSample(TrackWithoutRange, &revision, &caret, &verified) && rangeReads == 0);
        postedDeletes = postedChunks = directWrites = 0;
        assert(dk_mac_replace(editorPid, (AXUIElementRef)editorFocus, 4, (const uint8_t *)":ttt", 4,
                              (const uint8_t *)"1111", 4, &revision, fixtureValid, RequireSuffix) == 1);
        assert([editor isEqual:@":ttt"] && !postedDeletes && !postedChunks && !directWrites);
    }
    fieldEnabled = valueWritable = true;
    editorRole = kAXTextAreaRole;
    changeFocusDuringEditCheck = true;
    assert(!currentSample(RequireSuffix, &revision, &caret, &verified));
    changeFocusDuringEditCheck = false;
    currentFocus = editorFocus;
    webMetadataError = kAXErrorCannotComplete;
    assert(!currentSample(RequireSuffix, &revision, &caret, &verified));
    webMetadataError = kAXErrorSuccess;
    webAttribute = NULL;
    permitNativeEdit = false;
    dk_mac_watch_stop(watch);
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
        assert(candidateKey(key(kVK_ANSI_A, 0, @"：", false), false) == ':');
        assert(candidateKey(key(kVK_ANSI_A, 0, @"Ａ", false), true) == 'A');
        assert(candidateKey(key(kVK_ANSI_A, 0, @"ａ", false), true) == 'a');
        assert(candidateKey(key(kVK_ANSI_A, 0, @"９", false), true) == '9');
        assert(candidateKey(key(kVK_ANSI_A, 0, @"＿", false), true) == '_');
        assert(candidateKey(key(kVK_ANSI_A, 0, @"－", false), true) == '-');
        assert(candidateKey(key(kVK_ANSI_A, 0, @"ⓐ", false), true) == -1);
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
        testDelayedAccessibilityText();
        testEditorInput();
        testEmptyEditorProxy();
        testWebEditingPermission();
        puts("Private macOS monitor passed main-thread delivery, restart, modifiers, and text synchronization.");
    }
    return 0;
}

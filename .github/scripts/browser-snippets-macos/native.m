#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <node_api.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Exercise the production monitor, matcher, range checks and writer against Chromium's
// real Cocoa accessibility objects. Only the foreground route and keyboard transport are
// local: a hidden window has no system focus. Never listen to or post into the user session.
static NSView *renderer;
static id exposedFocus;
static NSPasteboard *privateBoard;
static unsigned posted, rendered;
static pid_t hostPid(void) { return getpid(); }

@interface PrivateDesktop : NSObject
+ (instancetype)sharedWorkspace;
- (NSRunningApplication *)frontmostApplication;
- (NSNotificationCenter *)notificationCenter;
+ (NSPasteboard *)fixturePasteboard;
@end
@implementation PrivateDesktop
+ (instancetype)sharedWorkspace { static id instance; if (!instance) instance = [self new]; return instance; }
- (NSRunningApplication *)frontmostApplication { return NSRunningApplication.currentApplication; }
- (NSNotificationCenter *)notificationCenter { return NSNotificationCenter.defaultCenter; }
+ (NSPasteboard *)fixturePasteboard { return privateBoard; }
@end

static void sendToHiddenView(pid_t pid, CGEventRef event) {
    NSCAssert(pid == hostPid() && renderer && !renderer.window.isVisible, @"unexpected input target");
    ++posted;
    NSEvent *key = [NSEvent eventWithCGEvent:event];
    if (key.type == NSEventTypeKeyDown) [renderer keyDown:key];
    else if (key.type == NSEventTypeKeyUp) [renderer keyUp:key];
}
#define NSWorkspace PrivateDesktop
// Monitor and test target share a process so they can query AX without prompting for TCC.
#define getpid() (-1)
#define CGEventPostToPid sendToHiddenView
#define IsSecureEventInputEnabled() false
#ifndef DEVKIT_MACOS_SOURCE
#define DEVKIT_MACOS_SOURCE "../../../src-tauri/src/expansion/macos.m"
#endif
#import DEVKIT_MACOS_SOURCE
#undef getpid
#undef NSWorkspace

extern void *fixture_matcher(void);
extern bool fixture_key(void *, int32_t, int32_t);
extern bool fixture_tracking(void *);
extern void fixture_drop(void *);
static DKExpansionObserver *observer;
static void *matcher;
static AXUIElementRef matchedElement;
static pid_t matchedPid;
static FocusMode matchedMode;

static void reset(void) {
    if (matchedElement) CFRelease(matchedElement);
    matchedElement = NULL;
    if (observer) clearFocus(observer);
    if (matcher) fixture_drop(matcher);
    matcher = fixture_matcher();
    observer = [DKExpansionObserver new];
    observer->tracking = fixture_tracking;
    observer->context = matcher;
    atomic_init(&observer->active, true);
    posted = rendered = 0;
}
static void decoded(void *context, int key, pid_t pid, AXUIElementRef element, FocusMode mode) {
    if (fixture_key(context, pid, key) && element) {
        matchedElement = (AXUIElementRef)CFRetain(element);
        matchedPid = pid;
        matchedMode = mode;
    }
}

static NSView *findRenderer(NSView *root) {
    if ([NSStringFromClass(root.class) containsString:@"RenderWidgetHostViewCocoa"]) return root;
    for (NSView *child in root.subviews) {
        NSView *found = findRenderer(child);
        if (found) return found;
    }
    return nil;
}
static id attribute(id node, NSString *key) {
    NSDictionary *methods = @{@"AXTitle":@"accessibilityLabel", @"AXDescription":@"accessibilityTitle",
                              @"AXDOMIdentifier":@"accessibilityIdentifier", @"AXChildren":@"accessibilityChildren",
                              @"AXRole":@"accessibilityRole"};
    SEL selector = NSSelectorFromString(methods[key]);
    if ([node respondsToSelector:selector]) {
        id value = ((id(*)(id, SEL))objc_msgSend)(node, selector);
        if (value) return value;
    }
    return [node respondsToSelector:@selector(accessibilityAttributeValue:)] ? [node accessibilityAttributeValue:key] : nil;
}
static id findControl(id node, NSString *label, int depth) {
    if (!node || depth>25) return nil;
    if ([label isEqual:@"page"] && [attribute(node,@"AXRole") isEqual:@"AXWebArea"]) return node;
    for (NSString *key in @[@"AXTitle",@"AXDescription",@"AXDOMIdentifier"])
        if ([attribute(node,key) isEqual:label]) return node;
    for (id item in attribute(node,@"AXChildren")) {
        if (item==node) continue;
        id found = findControl(item,label,depth+1);
        if (found) return found;
    }
    return nil;
}
static bool valid(void *ctx) { (void)ctx; return true; }

static NSString *invoke(NSString *command, NSString *value) {
    NSCAssert(NSThread.isMainThread, @"expected Cocoa main thread");
    if ([command isEqual:@"initialize"]) {
        for (NSWindow *window in NSApp.windows)
            if ((renderer = findRenderer(window.contentView))) break;
        NSCAssert(renderer && !renderer.window.isVisible, @"visible or missing test renderer");
        [renderer.window makeFirstResponder:renderer];
        Class cls = NSApp.class;
        SEL selector = @selector(accessibilityFocusedUIElement);
        Method focusMethod = class_getInstanceMethod(cls,selector);
        class_replaceMethod(cls,selector,imp_implementationWithBlock(^id(id self){return exposedFocus;}),method_getTypeEncoding(focusMethod));
        privateBoard = [NSPasteboard pasteboardWithUniqueName];
        Method general = class_getClassMethod(NSPasteboard.class,@selector(generalPasteboard));
        Method unique = class_getClassMethod(PrivateDesktop.class,@selector(fixturePasteboard));
        method_exchangeImplementations(general,unique);
        return NSRunningApplication.currentApplication.bundleIdentifier ?: @"unbundled";
    }
    if ([command isEqual:@"stats"]) {
        return [NSString stringWithFormat:@"{\"matched\":%d,\"rendered\":%u,\"posted\":%u,\"board\":%ld}",
                matchedElement != NULL, rendered, posted, (long)privateBoard.changeCount];
    }
    if ([command isEqual:@"finish"]) { [privateBoard releaseGlobally]; return @"ok"; }
    if ([command isEqual:@"reset"]) { reset(); observer->key = decoded; return @"ok"; }
    if ([command isEqual:@"focus"]) {
        exposedFocus = findControl(renderer.window.contentView,value,0);
        return exposedFocus ? @"ready" : @"loading";
    }
    if ([command isEqual:@"readyRange"]) {
        AXUIElementRef target = copyFocused(hostPid(), 0.04);
        if (!target) return @"pending";
        CFRange selection = {-1, 0};
        bool synced = checkRange(target, value, &selection, false) == RangeMatches;
        CFRelease(target);
        return synced ? @"synced" : @"pending";
    }
    if ([command isEqual:@"key"] || [command isEqual:@"imeKey"]) {
        // The observed key and the text committed by an input method can differ in width.
        unichar observed = [value characterAtIndex:0];
        unichar committed = [value characterAtIndex:value.length-1];
        BOOL colon = observed == ':' || observed == 0xff1a;
        NSCAssert(colon || observed == 't' || observed == 0xff54, @"unexpected test trigger");
        CGKeyCode code = colon ? kVK_ANSI_Semicolon : kVK_ANSI_T;
        for (int down = 1; down >= 0; --down) {
            CGEventRef cg = CGEventCreateKeyboardEvent(NULL,code,down);
            CGEventSetFlags(cg,colon ? kCGEventFlagMaskShift : 0);
            if (down) {
                CGEventKeyboardSetUnicodeString(cg,1,&observed);
                observeKey([NSEvent eventWithCGEvent:cg],observer);
                if ([command isEqual:@"imeKey"]) {
                    // Simulate a text service committing into Chromium's actual Cocoa input client.
                    [(id<NSTextInputClient>)renderer insertText:[NSString stringWithCharacters:&committed length:1]
                                                replacementRange:NSMakeRange(NSNotFound, 0)];
                    CFRelease(cg);
                    return @"ok";
                }
            }
            CGEventKeyboardSetUnicodeString(cg,1,&committed);
            NSEvent *event = [NSEvent eventWithCGEvent:cg];
            if (down) [renderer keyDown:event];
            else [renderer keyUp:event];
            CFRelease(cg);
        }
        return @"ok";
    }
    if ([command isEqual:@"expand"]) {
        if (!matchedElement) return @"unmatched";
        bool verified=false;
        int64_t caret=-1;
        const uint8_t *trigger=(const uint8_t *)":ttt";
        if (!dk_mac_current(matchedPid,matchedElement,trigger,4,&caret,matchedMode,&verified,NULL,valid)) return @"stale";
        ++rendered;  // The Rust engine can render the matched rule only after dk_mac_current.
        NSData *body=[value dataUsingEncoding:NSUTF8StringEncoding];
        int rc=dk_mac_replace(matchedPid,matchedElement,caret,trigger,4,body.bytes,body.length,NULL,valid,matchedMode);
        return [NSString stringWithFormat:@"rc=%d keys=%u verified=%d",rc,posted,verified];
    }
    return @"unknown action";
}

static NSString *stringArg(napi_env env, napi_value arg) {
    size_t size=0;
    napi_get_value_string_utf8(env,arg,NULL,0,&size);
    NSMutableData *data=[NSMutableData dataWithLength:size+1];
    napi_get_value_string_utf8(env,arg,data.mutableBytes,size+1,&size);
    return [[NSString alloc] initWithBytes:data.bytes length:size encoding:NSUTF8StringEncoding];
}
static napi_value call(napi_env env, napi_callback_info info) {
    size_t argc=2;
    napi_value args[2], result;
    napi_get_cb_info(env,info,&argc,args,NULL,NULL);
    @autoreleasepool {
        @try {
            NSString *reply=invoke(stringArg(env,args[0]),stringArg(env,args[1]));
            napi_create_string_utf8(env,reply.UTF8String,NAPI_AUTO_LENGTH,&result);
        } @catch(NSException *error) {
            napi_throw_error(env,NULL,error.reason.UTF8String);
            return NULL;
        }
    }
    return result;
}
NAPI_MODULE_INIT() {
    napi_value method;
    napi_create_function(env,"call",NAPI_AUTO_LENGTH,call,NULL,&method);
    napi_set_named_property(env,exports,"call",method);
    return exports;
}

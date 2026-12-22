#import "history.h"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <unistd.h>

// Carbon registrations and the previous application are owned by the main thread.
static EventHandlerRef keyHandler;
static NSDictionary<NSNumber *, NSString *> *actions;
static NSMutableDictionary<NSNumber *, NSValue *> *bindings;
static NSMutableSet<NSNumber *> *held;
static NSRunningApplication *previous;
static id observer;
static const OSType signature = 0x444B4348; // DKCH

static void onMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
}

// One Carbon ID per physical combination, so swapping actions reuses registrations.
static NSNumber *hotkeyID(NSString *shortcut) {
    static const UInt32 letters[] = {
        kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F,
        kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
        kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
        kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
        kVK_ANSI_Y, kVK_ANSI_Z, kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3,
        kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
    };
    NSArray<NSString *> *parts = [shortcut.lowercaseString componentsSeparatedByString:@"+"];
    if (parts.count < 2 || parts.count > 5) return nil;
    NSDictionary *modifiers = @{@"cmd":@(cmdKey), @"ctrl":@(controlKey), @"opt":@(optionKey), @"shift":@(shiftKey)};
    UInt32 flags = 0;
    for (NSUInteger i = 0; i + 1 < parts.count; ++i) {
        UInt32 flag = [modifiers[parts[i]] unsignedIntValue];
        if (!flag || (flags & flag)) return nil;
        flags |= flag;
    }
    if (!(flags & (cmdKey | controlKey | optionKey))) return nil;
    NSString *key = parts.lastObject;
    UInt32 code = kVK_Space;
    if (![key isEqual:@"space"]) {
        if (key.length != 1) return nil;
        NSRange position = [@"abcdefghijklmnopqrstuvwxyz0123456789" rangeOfString:key options:NSLiteralSearch];
        if (position.location == NSNotFound) return nil;
        code = letters[position.location];
    }
    return @((flags << 8) | code);
}

static OSStatus keyEventHandler(EventHandlerCallRef next, EventRef event, void *context) {
    (void)next; (void)context;
    EventHotKeyID key;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof(key), NULL, &key) != noErr ||
        key.signature != signature) return eventNotHandledErr;
    NSNumber *identifier = @(key.id);
    NSString *action = actions[identifier];
    if (!action) return eventNotHandledErr;
    if (GetEventKind(event) == kEventHotKeyReleased) {
        [held removeObject:identifier];
    } else if (![held containsObject:identifier]) {
        [held addObject:identifier];
        DKClipShortcut(action);
    }
    return noErr;
}

static NSString *applyHotkeys(NSDictionary *hotkeys) {
    if (![hotkeys isKindOfClass:NSDictionary.class]) return @"快捷键设置无效";
    NSMutableDictionary *requested = [NSMutableDictionary dictionary];
    for (NSString *action in hotkeys) {
        NSString *value = hotkeys[action];
        if (![@[@"open", @"next", @"reset"] containsObject:action] || ![value isKindOfClass:NSString.class])
            return @"快捷键设置无效";
        if (!value.length) continue;
        NSNumber *identifier = hotkeyID(value);
        if (!identifier) return @"快捷键需包含 Cmd、Ctrl 或 Opt，并搭配字母、数字或空格键";
        if (requested[identifier]) return @"剪贴板快捷键不能重复";
        requested[identifier] = action;
    }
    if (!keyHandler && requested.count) {
        const EventTypeSpec events[] = {{kEventClassKeyboard, kEventHotKeyPressed},
                                        {kEventClassKeyboard, kEventHotKeyReleased}};
        if (InstallApplicationEventHandler(keyEventHandler, 2, events, NULL, &keyHandler) != noErr)
            return @"无法启动剪贴板快捷键";
        bindings = [NSMutableDictionary dictionary];
        held = [NSMutableSet set];
    }
    // Keep every old registration until all additions have succeeded.
    NSMutableDictionary *added = [NSMutableDictionary dictionary];
    for (NSNumber *identifier in requested) {
        if (bindings[identifier]) continue;
        EventHotKeyID key = {signature, identifier.unsignedIntValue};
        EventHotKeyRef ref = NULL;
        if (RegisterEventHotKey(key.id & 0xff, key.id >> 8, key, GetApplicationEventTarget(),
                                kEventHotKeyExclusive, &ref) != noErr) {
            for (NSValue *value in added.allValues) UnregisterEventHotKey(value.pointerValue);
            if (!bindings.count) {
                RemoveEventHandler(keyHandler);
                keyHandler = NULL;
            }
            return [NSString stringWithFormat:@"快捷键 %@ 已被占用或不可用", hotkeys[requested[identifier]]];
        }
        added[identifier] = [NSValue valueWithPointer:ref];
    }
    for (NSNumber *identifier in bindings.allKeys) {
        if (requested[identifier]) continue;
        UnregisterEventHotKey(bindings[identifier].pointerValue);
        [bindings removeObjectForKey:identifier];
        [held removeObject:identifier];
    }
    [bindings addEntriesFromDictionary:added];
    actions = requested;
    if (!requested.count && keyHandler) {
        RemoveEventHandler(keyHandler);
        keyHandler = NULL;
    }
    return nil;
}

BOOL DKClipSetHotkeys(NSDictionary *hotkeys, NSString **error) {
    __block NSString *failure;
    onMain(^{ failure = applyHotkeys(hotkeys); });
    if (error) *error = failure;
    return failure == nil;
}

static BOOL externalApp(NSRunningApplication *app) {
    return app.processIdentifier > 0 && app.processIdentifier != getpid() && !app.terminated &&
        app.activationPolicy == NSApplicationActivationPolicyRegular &&
        ![app.bundleIdentifier isEqual:NSBundle.mainBundle.bundleIdentifier];
}

void DKClipObserveApps(void) {
    if (observer) return;
    NSRunningApplication *initial = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (externalApp(initial)) previous = initial;
    observer = [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *note) {
            NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
            if (externalApp(app)) previous = app;
        }];
}

void DKClipStopObserving(void) {
    if (observer) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:observer];
    observer = nil;
    previous = nil;
    applyHotkeys(@{});
}

static NSRunningApplication *targetApp(NSRunningApplication *front) {
    NSRunningApplication *target = front.processIdentifier == getpid() ? previous : front;
    return externalApp(target) ? target : nil;
}

NSString *DKClipTargetName(void) {
    __block NSString *name;
    onMain(^{ name = targetApp(NSWorkspace.sharedWorkspace.frontmostApplication).localizedName; });
    return name ?: @"";
}

int DKClipTargetPID(void) {
    __block pid_t pid;
    onMain(^{ pid = targetApp(NSWorkspace.sharedWorkspace.frontmostApplication).processIdentifier; });
    return pid;
}

static id focusedElement(pid_t pid) {
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    if (!app) return nil;
    AXUIElementSetMessagingTimeout(app, 0.12);
    CFTypeRef focus = NULL;
    AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute, &focus);
    CFRelease(app);
    id element = CFBridgingRelease(focus);
    if (!element || CFGetTypeID(focus) != AXUIElementGetTypeID()) return nil;
    AXUIElementSetMessagingTimeout((AXUIElementRef)focus, 0.12);
    CFTypeRef subrole = NULL;
    AXError result = AXUIElementCopyAttributeValue((AXUIElementRef)focus, kAXSubroleAttribute, &subrole);
    id role = CFBridgingRelease(subrole);
    if (result != kAXErrorSuccess && result != kAXErrorNoValue && result != kAXErrorAttributeUnsupported) return nil;
    return [role isEqual:(__bridge id)kAXSecureTextFieldSubrole] ? nil : element;
}

BOOL DKClipPasteAccess(BOOL prompt) {
    if (prompt && !AXIsProcessTrusted()) {
        NSDictionary *options = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options);
    }
    return AXIsProcessTrusted() && CGPreflightPostEventAccess();
}

// Called on the history worker after writing the selected entry. A timeout or
// focus change leaves the item available for manual paste, without retrying.
BOOL DKClipPaste(int expectedPID, NSInteger expectedChange, NSString **error) {
    if (!DKClipPasteAccess(NO)) {
        if (error) *error = @"已复制，请手动粘贴。自动粘贴需要 DevKit 的辅助功能权限。";
        return NO;
    }
    if (error) *error = @"已复制，无法确认目标应用或剪贴板内容，已取消自动粘贴。";
    if (expectedPID <= 0 || expectedChange < 0 || IsSecureEventInputEnabled()) return NO;
    __block NSRunningApplication *target;
    onMain(^{
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        NSRunningApplication *candidate = targetApp(front);
        if (candidate.processIdentifier != expectedPID || DKClipCount() != expectedChange) return;
        target = candidate;
        if (front.processIdentifier == getpid()) {
            // A sequential paste can also start in the toolbox or a pinned window.
            if ([target activateWithOptions:0]) DKClipDismissPanel(NO);
            else target = nil;
        }
    });
    if (!target || target.processIdentifier != expectedPID) return NO;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 0.6;
    while (!target.active && NSProcessInfo.processInfo.systemUptime < deadline) {
        pid_t front = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
        if (front > 0 && front != getpid() && front != expectedPID) return NO;
        [NSThread sleepForTimeInterval:0.01];
    }
    if (!target.active || target.terminated) return NO;
    id focus = focusedElement(expectedPID);
    if (!focus) return NO;
    CGEventRef down = CGEventCreateKeyboardEvent(NULL, kVK_ANSI_V, true);
    CGEventRef up = CGEventCreateKeyboardEvent(NULL, kVK_ANSI_V, false);
    BOOL ready = down && up && [focus isEqual:focusedElement(expectedPID)] && !IsSecureEventInputEnabled() &&
        target.processIdentifier == expectedPID && target.active && !target.terminated &&
        [target isEqual:NSWorkspace.sharedWorkspace.frontmostApplication] &&
        expectedChange == DKClipCount();
    if (ready) {
        CGEventSetFlags(down, kCGEventFlagMaskCommand);
        CGEventSetFlags(up, kCGEventFlagMaskCommand);
        CGEventPostToPid(expectedPID, down);
        CGEventPostToPid(expectedPID, up);
        if (error) *error = nil;
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    return ready;
}

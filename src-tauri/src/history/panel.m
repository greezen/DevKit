#import "history.h"
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

// Tauri owns the window. All access here, including the observers, is on the main thread.
static __weak NSWindow *panel;
static NSRunningApplication *returnTo;
static id resignObserver;

NSWindow *DKClipPanelWindow(void) { return panel; }

void DKClipDismissPanel(BOOL restoreFocus) {
    NSWindow *window = panel;
    if (!window.visible) return;
    NSRunningApplication *target = returnTo;
    returnTo = nil;
    if (restoreFocus && window.isKeyWindow && NSApp.active && target && !target.terminated) {
        [target activateWithOptions:0];
    }
    [window orderOut:nil];
    DKClipPanelClosed();
}

static NSRect panelFrame(NSSize size, NSRect area) {
    size.width = MIN(size.width, NSWidth(area));
    size.height = MIN(size.height, NSHeight(area));
    return NSMakeRect(round(NSMidX(area) - size.width / 2), round(NSMidY(area) - size.height / 2),
                      size.width, size.height);
}

static void configurePanel(NSWindow *window) {
    panel = window;
    window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace |
        NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorTransient |
        NSWindowCollectionBehaviorIgnoresCycle;
    window.level = NSFloatingWindowLevel;
    window.animationBehavior = NSWindowAnimationBehaviorNone;
    window.opaque = NO;
    window.backgroundColor = NSColor.clearColor;
    window.hasShadow = YES;
    window.contentView.wantsLayer = YES;
    window.contentView.layer.cornerRadius = 14;
    window.contentView.layer.masksToBounds = YES;

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (resignObserver) [center removeObserver:resignObserver];
    resignObserver = [center addObserverForName:NSWindowDidResignKeyNotification object:window
        queue:nil usingBlock:^(NSNotification *note) {
            // Wait for the new key window. Don't dismiss underneath a native chooser or sharing service.
            dispatch_async(dispatch_get_main_queue(), ^{
                if (note.object == panel && !panel.isKeyWindow && !panel.attachedSheet &&
                    !NSApp.modalWindow && !DKClipSharing()) DKClipDismissPanel(NO);
            });
        }];
}

bool dk_history_present(void *nativeWindow, void *webview, bool toggle) {
    NSWindow *window = (__bridge NSWindow *)nativeWindow;
    if (!window || !webview) return false;
    if (window != panel) configurePanel(window);
    if (toggle && window.isKeyWindow) {
        DKClipDismissPanel(YES);
        return false;
    }
    if (!window.isKeyWindow) {
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        returnTo = front.processIdentifier != NSProcessInfo.processInfo.processIdentifier &&
            front.activationPolicy == NSApplicationActivationPolicyRegular ? front : nil;
        NSPoint mouse = NSEvent.mouseLocation;
        NSScreen *screen = NSScreen.mainScreen;
        for (NSScreen *candidate in NSScreen.screens) {
            if (NSPointInRect(mouse, candidate.frame)) { screen = candidate; break; }
        }
        if (screen) [window setFrame:panelFrame(window.frame.size, screen.visibleFrame) display:NO];
    }
    [window makeKeyAndOrderFront:nil];
    [NSRunningApplication.currentApplication activateWithOptions:NSApplicationActivateIgnoringOtherApps];
    [window makeFirstResponder:(__bridge NSView *)webview];
    return true;
}

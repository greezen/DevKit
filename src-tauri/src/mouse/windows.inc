// Runs on the action queue. Avoid changing the process-wide AX timeout used by snippets.
static AXUIElementRef axElement(id object) {
    AXUIElementRef element = (__bridge AXUIElementRef)object;
    if (!element || CFGetTypeID(element) != AXUIElementGetTypeID()) return NULL;
    AXUIElementSetMessagingTimeout(element, 0.12);
    return element;
}

static id axRead(id object, CFStringRef attribute) {
    AXUIElementRef element = axElement(object);
    if (!element) return nil;
    CFTypeRef value = NULL;
    AXUIElementCopyAttributeValue(element, attribute, &value);
    return CFBridgingRelease(value);
}

static bool axSet(id object, CFStringRef attribute, CFTypeRef value) {
    AXUIElementRef element = axElement(object);
    return element && value && AXUIElementSetAttributeValue(element, attribute, value) == kAXErrorSuccess;
}

static bool axPress(id object) {
    AXUIElementRef element = axElement(object);
    return element && AXUIElementPerformAction(element, kAXPressAction) == kAXErrorSuccess;
}

static bool focusWindowAt(CGPoint origin) {
    // Use the topmost regular window's owner so hover hints do not affect hit testing.
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    pid_t pid = 0;
    for (NSDictionary *entry in windows) {
        CGRect frame;
        NSDictionary *bounds = entry[(__bridge id)kCGWindowBounds];
        if ([entry[(__bridge id)kCGWindowLayer] integerValue] != 0 || !bounds ||
            !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)bounds, &frame) ||
            !CGRectContainsPoint(frame, origin)) continue;
        pid = [entry[(__bridge id)kCGWindowOwnerPID] intValue];
        break;
    }
    if (pid <= 0) return false;
    id app = CFBridgingRelease(AXUIElementCreateApplication(pid));
    AXUIElementRef hit = NULL;
    if (!app || AXUIElementCopyElementAtPosition(axElement(app), origin.x, origin.y, &hit) != kAXErrorSuccess)
        return false;
    id item = CFBridgingRelease(hit);
    id window = [axRead(item, kAXRoleAttribute) isEqual:(__bridge id)kAXWindowRole]
                    ? item : axRead(item, kAXWindowAttribute);
    if (!axElement(window)) return false;

    NSRunningApplication *target = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (target.active && [window isEqual:axRead(app, kAXFocusedWindowAttribute)]) return true;
    if (!target.active && !axSet(app, kAXFrontmostAttribute, kCFBooleanTrue))
        [target activateWithOptions:0];
    AXUIElementPerformAction(axElement(window), kAXRaiseAction);
    axSet(window, kAXMainAttribute, kCFBooleanTrue);
    // Never send a shortcut to the old window when the target refuses activation.
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 0.2;
    do {
        if (target.active && [window isEqual:axRead(app, kAXFocusedWindowAttribute)]) return true;
        [NSThread sleepForTimeInterval:0.01];
    } while (NSProcessInfo.processInfo.systemUptime < deadline);
    return false;
}

static id menuCommand(id parent, NSString *title, NSUInteger depth, NSTimeInterval deadline) {
    if (!depth || !title.length) return nil;
    NSArray *children = axRead(parent, kAXChildrenAttribute);
    if (![children isKindOfClass:NSArray.class]) return nil;
    for (id child in children) {
        if (NSProcessInfo.processInfo.systemUptime >= deadline) break;
        if ([axRead(child, kAXTitleAttribute) isEqual:title] &&
            [axRead(child, kAXRoleAttribute) isEqual:(__bridge id)kAXMenuItemRole]) return child;
        id command = menuCommand(child, title, depth - 1, deadline);
        if (command) return command;
    }
    return nil;
}

static bool menuTitleIs(NSString *title, NSString *key, NSString *chinese) {
    NSBundle *appKit = [NSBundle bundleForClass:NSWindow.class];
    return [title isEqual:key] || [title isEqual:chinese] ||
        [title isEqual:[appKit localizedStringForKey:key value:nil table:@"MenuCommands"]];
}

// Finder puts Close Window before Close Tab, and changes the meaning of ⌘W
// when the last tab remains. Never pick a whole tab group or Close Other Tabs.
static id finderCloseCommand(NSArray *items, id (*readValue)(id, CFStringRef)) {
    id singleWindow = nil;
    for (id item in items) {
        NSString *title = readValue(item, kAXTitleAttribute);
        if (menuTitleIs(title, @"Close Tab", @"关闭标签页")) {
            return [readValue(item, kAXRoleAttribute) isEqual:(__bridge id)kAXMenuItemRole] &&
                   [readValue(item, kAXEnabledAttribute) isEqual:@YES] ? item : nil;
        }
        if (!menuTitleIs(title, @"Close Window", @"关闭窗口") ||
            [readValue(item, kAXIdentifierAttribute) isEqual:@"performCloseTabbedWindowGroup:"] ||
            ![readValue(item, kAXRoleAttribute) isEqual:(__bridge id)kAXMenuItemRole] ||
            ![readValue(item, kAXEnabledAttribute) isEqual:@YES]) continue;
        NSString *key = readValue(item, kAXMenuItemCmdCharAttribute);
        if ([key.uppercaseString isEqual:@"W"] &&
            [readValue(item, kAXMenuItemCmdModifiersAttribute) isEqual:@(kAXMenuItemModifierNone)])
            singleWindow = item;
    }
    return singleWindow;
}

static bool closeFinderTab(NSRunningApplication *front) {
    id app = CFBridgingRelease(AXUIElementCreateApplication(front.processIdentifier));
    id window = axRead(app, kAXFocusedWindowAttribute);
    if (!window || !front.active) return false;
    id bar = axRead(app, kAXMenuBarAttribute);
    for (id entry in axRead(bar, kAXChildrenAttribute)) {
        if (!menuTitleIs(axRead(entry, kAXTitleAttribute), @"File", @"文件")) continue;
        NSArray *menus = axRead(entry, kAXChildrenAttribute);
        NSArray *items = axRead(menus.firstObject, kAXChildrenAttribute);
        id command = finderCloseCommand(items, axRead);
        // AXPress can time out after taking effect. Never retry or also send ⌘W.
        return command && front.active && [window isEqual:axRead(app, kAXFocusedWindowAttribute)] &&
               axPress(command);
    }
    return false;
}

static NSArray<NSValue *> *visibleFrames(void) {
    NSMutableArray *frames = [NSMutableArray array];
    void (^collect)(void) = ^{
        NSArray<NSScreen *> *screens = NSScreen.screens;
        // AppKit measures y from the bottom of the primary display. AX measures from its top.
        CGFloat top = NSMaxY(screens.firstObject.frame);
        for (NSScreen *screen in screens) {
            NSRect frame = screen.visibleFrame;
            frame.origin.y = top - NSMaxY(frame);
            [frames addObject:[NSValue valueWithRect:frame]];
        }
    };
    if (NSThread.isMainThread) collect();
    else dispatch_sync(dispatch_get_main_queue(), collect);
    return frames;
}

static bool customFrame(NSString *argument, CGRect screen, CGRect *result) {
    NSArray<NSString *> *fields = [argument componentsSeparatedByString:@","];
    if (fields.count != 4) return false;
    NSCharacterSet *nonDigits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    for (NSString *field in fields) {
        if (!field.length || [field rangeOfCharacterFromSet:nonDigits].location != NSNotFound ||
            field.integerValue > 32767) return false;
    }
    CGFloat w = MIN(fields[2].integerValue, screen.size.width);
    CGFloat h = MIN(fields[3].integerValue, screen.size.height);
    if (w <= 0 || h <= 0) return false;
    *result = CGRectMake(screen.origin.x + MIN(fields[0].integerValue, screen.size.width - w),
                         screen.origin.y + MIN(fields[1].integerValue, screen.size.height - h), w, h);
    return true;
}

static bool windowTargetFrame(NSString *name, NSString *argument, CGRect current,
                              NSArray<NSValue *> *frames, CGRect *result) {
    NSUInteger index = NSNotFound;
    CGFloat largest = 0;
    for (NSUInteger i = 0; i < frames.count; i++) {
        CGRect overlap = CGRectIntersection(frames[i].rectValue, current);
        CGFloat area = overlap.size.width * overlap.size.height;
        if (area > largest) {
            largest = area;
            index = i;
        }
    }
    if (index == NSNotFound) return false;
    CGRect screen = frames[index].rectValue;
    if ([name isEqual:@"customWindow"]) return customFrame(argument, screen, result);
    if ([name isEqual:@"maximize"]) *result = screen;
    else if ([name isEqual:@"maxWidth"]) *result = CGRectMake(screen.origin.x, current.origin.y, screen.size.width, current.size.height);
    else if ([name isEqual:@"maxHeight"]) *result = CGRectMake(current.origin.x, screen.origin.y, current.size.width, screen.size.height);
    else if ([name isEqual:@"centerWindow"]) {
        *result = CGRectMake(round(CGRectGetMidX(screen) - current.size.width / 2),
                             round(CGRectGetMidY(screen) - current.size.height / 2),
                             current.size.width, current.size.height);
    } else if ([name isEqual:@"nextScreen"] || [name isEqual:@"previousScreen"]) {
        if (frames.count < 2) return false;
        NSUInteger offset = [name isEqual:@"nextScreen"] ? 1 : frames.count - 1;
        CGRect next = frames[(index + offset) % frames.count].rectValue;
        CGFloat w = MIN(current.size.width, next.size.width), h = MIN(current.size.height, next.size.height);
        CGFloat x = (current.origin.x - screen.origin.x) / MAX(1, screen.size.width - current.size.width);
        CGFloat y = (current.origin.y - screen.origin.y) / MAX(1, screen.size.height - current.size.height);
        *result = CGRectMake(next.origin.x + round(MAX(0, MIN(x, 1)) * (next.size.width - w)),
                             next.origin.y + round(MAX(0, MIN(y, 1)) * (next.size.height - h)), w, h);
    } else {
        bool left = [name isEqual:@"leftHalf"] || [name isEqual:@"topLeft"] || [name isEqual:@"bottomLeft"];
        bool right = [name isEqual:@"rightHalf"] || [name isEqual:@"topRight"] || [name isEqual:@"bottomRight"];
        bool top = [name isEqual:@"topHalf"] || [name isEqual:@"topLeft"] || [name isEqual:@"topRight"];
        bool bottom = [name isEqual:@"bottomHalf"] || [name isEqual:@"bottomLeft"] || [name isEqual:@"bottomRight"];
        if (!(left || right || top || bottom)) return false;
        CGFloat x = round(CGRectGetMidX(screen)), y = round(CGRectGetMidY(screen));
        CGFloat minX = right ? x : screen.origin.x, minY = bottom ? y : screen.origin.y;
        *result = CGRectMake(minX, minY, (left ? x : CGRectGetMaxX(screen)) - minX,
                             (top ? y : CGRectGetMaxY(screen)) - minY);
    }
    return true;
}

static bool moveWindow(id window, NSString *name, NSString *argument) {
    id position = axRead(window, kAXPositionAttribute), size = axRead(window, kAXSizeAttribute);
    CGRect current, target;
    if (!position || !size || CFGetTypeID((__bridge CFTypeRef)position) != AXValueGetTypeID() ||
        CFGetTypeID((__bridge CFTypeRef)size) != AXValueGetTypeID() ||
        !AXValueGetValue((__bridge AXValueRef)position, kAXValueCGPointType, &current.origin) ||
        !AXValueGetValue((__bridge AXValueRef)size, kAXValueCGSizeType, &current.size)) return false;

    static NSCache *history;
    if (!history) {
        history = [NSCache new];
        history.countLimit = 32;
    }
    if ([name isEqual:@"restoreWindow"]) {
        NSValue *previous = [history objectForKey:window];
        if (!previous) return false;
        target = previous.rectValue;
    } else if (!windowTargetFrame(name, argument, current, visibleFrames(), &target)) return false;
    if (CGRectEqualToRect(current, target)) return true;

    id point = CFBridgingRelease(AXValueCreate(kAXValueCGPointType, &target.origin));
    id extent = CFBridgingRelease(AXValueCreate(kAXValueCGSizeType, &target.size));
    // Shrink first when crossing displays. Repeat the resize on the destination display
    // because an app can clamp the initial request to the original display's bounds.
    bool resize = !CGSizeEqualToSize(current.size, target.size);
    if (resize) axSet(window, kAXSizeAttribute, (__bridge CFTypeRef)extent);
    bool moved = CGPointEqualToPoint(current.origin, target.origin) ||
                 axSet(window, kAXPositionAttribute, (__bridge CFTypeRef)point);
    bool sized = !resize || axSet(window, kAXSizeAttribute, (__bridge CFTypeRef)extent);
    if (!moved || !sized) {
        if (resize) axSet(window, kAXSizeAttribute, (__bridge CFTypeRef)size);
        if (moved) axSet(window, kAXPositionAttribute, (__bridge CFTypeRef)position);
        return false;
    }
    [history setObject:[NSValue valueWithRect:current] forKey:window];
    return true;
}

// Restrict the restore order to windows still owned by the current application.
static NSArray *restoreOrder(NSArray *windows, NSOrderedSet *recent) {
    NSMutableOrderedSet *ordered = [NSMutableOrderedSet orderedSet];
    for (id window in recent) {
        if ([windows containsObject:window]) [ordered addObject:window];
    }
    [ordered addObjectsFromArray:windows];
    return ordered.array;
}

static bool windowAction(NSString *name, NSString *argument) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (front.processIdentifier <= 0) return false;
    id app = CFBridgingRelease(AXUIElementCreateApplication(front.processIdentifier));
    if ([name isEqual:@"menuItem"]) {
        id command = menuCommand(axRead(app, kAXMenuBarAttribute), argument, 8, NSProcessInfo.processInfo.systemUptime + 1);
        return front.active && axPress(command);
    }
    static NSMutableOrderedSet *recent;
    if (!recent) recent = [NSMutableOrderedSet orderedSet];
    bool minimize = [name isEqual:@"minimize"] || [name isEqual:@"minimizeAll"];
    bool restoreOne = [name isEqual:@"unminimize"];
    if (minimize || restoreOne || [name isEqual:@"unminimizeAll"]) {
        NSArray *windows;
        if ([name isEqual:@"minimize"]) {
            id focused = axRead(app, kAXFocusedWindowAttribute);
            if (!focused) return false;
            windows = @[focused];
        } else {
            windows = axRead(app, kAXWindowsAttribute);
        }
        if (![windows isKindOfClass:NSArray.class]) return false;
        if (restoreOne) windows = restoreOrder(windows, recent);
        bool changed = false;
        for (id window in windows) {
            if (!front.active) break;
            if (![axRead(window, kAXMinimizedAttribute) isEqual:@(!minimize)]) continue;
            if (!axSet(window, kAXMinimizedAttribute, minimize ? kCFBooleanTrue : kCFBooleanFalse)) continue;
            changed = true;
            [recent removeObject:window];
            if (minimize) {
                [recent insertObject:window atIndex:0];
                if (recent.count > 32) [recent removeObjectAtIndex:32];
            }
            if (restoreOne) break;
        }
        return changed;
    }
    id window = axRead(app, kAXFocusedWindowAttribute);
    if (!window || !front.active) return false;
    if ([name isEqual:@"closeWindow"]) return axPress(axRead(window, kAXCloseButtonAttribute));
    if ([name isEqual:@"zoomWindow"]) return axPress(axRead(window, kAXZoomButtonAttribute));
    if ([name isEqual:@"fullscreen"] || [name isEqual:@"enterFullscreen"] || [name isEqual:@"exitFullscreen"]) {
        id active = axRead(window, CFSTR("AXFullScreen"));
        if (![active isKindOfClass:NSNumber.class]) return false;
        bool enable = [name isEqual:@"fullscreen"] ? ![active boolValue] : [name isEqual:@"enterFullscreen"];
        return [active boolValue] == enable || axSet(window, CFSTR("AXFullScreen"), enable ? kCFBooleanTrue : kCFBooleanFalse);
    }
    return moveWindow(window, name, argument);
}

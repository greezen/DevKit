#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

#include "../../src-tauri/src/mouse/windows.inc"
#include <assert.h>

static id menuValue(id item, CFStringRef attribute) {
    return item[(__bridge NSString *)attribute];
}

static void testFinderCloseCommand(void) {
    NSString *title = (__bridge NSString *)kAXTitleAttribute;
    NSString *enabled = (__bridge NSString *)kAXEnabledAttribute;
    NSString *key = (__bridge NSString *)kAXMenuItemCmdCharAttribute;
    NSString *modifiers = (__bridge NSString *)kAXMenuItemCmdModifiersAttribute;
    NSDictionary *window = @{title: @"关闭窗口", enabled: @YES, key: @"W", modifiers: @0,
        (__bridge NSString *)kAXRoleAttribute: (__bridge NSString *)kAXMenuItemRole,
        (__bridge NSString *)kAXIdentifierAttribute: @"performClose:"};
    NSMutableDictionary *tab = [window mutableCopy];
    tab[title] = @"关闭标签页";
    assert(finderCloseCommand(@[window, tab], menuValue) == tab);
    tab[title] = @"Close Tab";
    assert(finderCloseCommand(@[tab, window], menuValue) == tab);
    tab[enabled] = @NO;
    assert(!finderCloseCommand(@[window, tab], menuValue));

    assert(finderCloseCommand(@[window], menuValue) == window);
    NSMutableDictionary *single = [window mutableCopy];
    single[title] = @"Close Window";
    assert(finderCloseCommand(@[single], menuValue) == single);

    // A missing modifier mask must never be interpreted as plain Command.
    for (NSString *missing in @[key, modifiers, enabled]) {
        NSMutableDictionary *item = [window mutableCopy];
        [item removeObjectForKey:missing];
        assert(!finderCloseCommand(@[item], menuValue));
    }
    for (NSDictionary *change in @[
        @{title: @"关闭其他标签页"}, @{enabled: @NO}, @{key: @"Q"},
        @{modifiers: @(kAXMenuItemModifierShift)}, @{modifiers: @(kAXMenuItemModifierOption)},
        @{modifiers: @(kAXMenuItemModifierNoCommand)},
        @{(__bridge NSString *)kAXIdentifierAttribute: @"performCloseTabbedWindowGroup:"}
    ]) {
        NSMutableDictionary *item = [window mutableCopy];
        [item addEntriesFromDictionary:change];
        assert(!finderCloseCommand(@[item], menuValue));
    }
}

int main(void) {
    @autoreleasepool {
        testFinderCloseCommand();
        // Negative offsets and uneven visible heights model a second monitor on the left.
        NSArray *screens = @[[NSValue valueWithRect:NSMakeRect(0, 30, 1512, 900)],
                             [NSValue valueWithRect:NSMakeRect(-1280, -170, 1280, 700)]];
        CGRect window = CGRectMake(250, 80, 600, 400);
        CGRect result = CGRectZero;
        assert(windowTargetFrame(@"maximize", nil, window, screens, &result));
        assert(CGRectEqualToRect(result, CGRectMake(0, 30, 1512, 900)));
        assert(windowTargetFrame(@"bottomRight", nil, window, screens, &result));
        assert(CGRectEqualToRect(result, CGRectMake(756, 480, 756, 450)));
        assert(windowTargetFrame(@"centerWindow", nil, window, screens, &result));
        assert(CGRectEqualToRect(result, CGRectMake(456, 280, 600, 400)));
        assert(windowTargetFrame(@"previousScreen", nil, window, screens, &result));
        assert(CGRectContainsRect([screens[1] rectValue], result));
        assert(windowTargetFrame(@"leftHalf", nil, result, screens, &result));
        assert(CGRectEqualToRect(result, CGRectMake(-1280, -170, 640, 700)));
        assert(windowTargetFrame(@"customWindow", @"32,40,600,300", result, screens, &result));
        assert(CGRectEqualToRect(result, CGRectMake(-1248, -130, 600, 300)));
        assert(windowTargetFrame(@"customWindow", @"32767,32767,100,100", window, screens, &result));
        assert(CGRectEqualToRect(result, CGRectMake(1412, 830, 100, 100)));
        assert(windowTargetFrame(@"customWindow", @"0,0,32767,32767", window, screens, &result));
        assert(CGRectEqualToRect(result, [screens[0] rectValue]));
        for (NSString *bad in @[@"0,0,1", @"0,0,0,1", @"0,0,1,0", @"-1,0,1,1",
                                @"1,,1,1", @"1.5,0,1,1", @"0,0,32768,1", @"0,0,1,1,1"]) {
            assert(!windowTargetFrame(@"customWindow", bad, window, screens, &result));
        }
        assert(!windowTargetFrame(@"nextScreen", nil, window, @[screens[0]], &result));
        assert(!windowTargetFrame(@"spaceRight", nil, window, screens, &result));
        assert(!windowTargetFrame(@"maximize", nil, window, @[], &result));
        assert(!windowTargetFrame(@"maximize", nil, CGRectMake(-6000, -200, 10, 10), screens, &result));

        // Odd screen dimensions must not leave gaps or overlaps between adjacent tiles.
        CGRect odd = CGRectMake(0, 27, 1511, 899), left, right, top, bottom;
        screens = @[[NSValue valueWithRect:odd]];
        assert(windowTargetFrame(@"leftHalf", nil, window, screens, &left));
        assert(windowTargetFrame(@"rightHalf", nil, window, screens, &right));
        assert(CGRectEqualToRect(CGRectUnion(left, right), odd) && !CGRectIntersectsRect(left, right));
        assert(windowTargetFrame(@"topRight", nil, window, screens, &top));
        assert(windowTargetFrame(@"bottomRight", nil, window, screens, &bottom));
        assert(CGRectEqualToRect(CGRectUnion(top, bottom), right) && !CGRectIntersectsRect(top, bottom));
        NSOrderedSet *recent = [NSOrderedSet orderedSetWithArray:@[@"foreign", @"last", @"earlier"]];
        NSArray *order = restoreOrder(@[@"earlier", @"manual", @"last"], recent);
        assert(([order isEqual:@[@"last", @"earlier", @"manual"]]));
        (void)windowAction; (void)focusWindowAt; (void)closeFinderTab;
    }
}

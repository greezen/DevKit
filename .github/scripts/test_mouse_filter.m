#import "../../src-tauri/src/mouse/mouse.h"
#include <assert.h>

// Drive the callback directly. No event tap, device access or system input.
static struct { BOOL active; } appState;
#define NSApp appState
#define CGEventTapIsEnabled(port) true
#define DKMouseDevices() @[@{@"id":@"mouse"}]
#define DKMouseDevice(event) @"mouse"
#import "../../src-tauri/src/mouse/macos.m"

int main(void) {
    @autoreleasepool {
        tap = (CFMachPortRef)1;
        samples = [NSMutableArray array];
        pressed = [NSMutableSet set];
        settings = @{@"mappings":@[@{@"device":@"mouse", @"raw":@8, @"button":@3}],
                     @"drawing":@{@"onlyAssigned":@YES}, @"rules":@[]};
        CGEventRef down = CGEventCreateMouseEvent(NULL, kCGEventOtherMouseDown, CGPointZero, 8);
        assert(down);
        appState.active = YES;
        assert([status(YES)[@"devices"] count] == 1);
        assert(!filter(NULL, kCGEventOtherMouseDown, down, NULL));
        NSArray *events = status(YES)[@"events"];
        assert(events.count == 1);
        assert([events[0][@"button"] isEqual:@3] && [events[0][@"raw"] isEqual:@8]);
        assert([status(YES)[@"events"] count] == 0);
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, DKMouseTag);
        assert(filter(NULL, kCGEventOtherMouseDown, down, NULL) == down && !samples.count);
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, 0);

        // Focus can change between polls. Stop reporting immediately, but
        // keep hardware visible on the recognition tab even when inactive.
        appState.active = NO;
        assert(filter(NULL, kCGEventOtherMouseDown, down, NULL) == down && !samples.count);
        assert([status(YES)[@"devices"] count] == 1 && !pressed.count);
        appState.active = YES;
        status(YES);
        DKMouseInput(@"mouse", 8, YES);
        assert(samples.count == 1);
        assert([status(NO)[@"events"] count] == 0 && !diagnostics());
        assert([status(NO)[@"devices"] count] == 0);
        CFRelease(down);
        tap = NULL;
    }
}

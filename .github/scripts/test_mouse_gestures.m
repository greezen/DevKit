#import "../../src-tauri/src/mouse/mouse.h"
#include <assert.h>

// Exercise real Quartz events in-process. Never install an event tap, post
// system input, or execute a user action while running the test.
static NSMutableArray *logEntries;
static void replay(CGEventTapProxy proxy, CGEventRef event) {
    assert(proxy);
    [logEntries addObject:@(CGEventGetType(event))];
}
#define CGEventTapPostEvent(proxy, event) replay(proxy, event)
#import "../../src-tauri/src/mouse/gestures.m"
#import "../../src-tauri/src/mouse/drawing.m"

void DKMousePerform(NSDictionary *rule, CGPoint point) {
    assert(point.x == 0 && point.y == 0);
    [logEntries addObject:rule[@"id"]];
}
void DKMouseSimulate(NSDictionary *rule, CGPoint origin, CGPoint delta, BOOL ended) {
    (void)origin; (void)delta;
    [logEntries addObject:rule ? (ended ? @"end" : @"drag") : @"cancel"];
}
void DKMouseClearTrail(void) {}
void DKMouseTrail(NSArray *points, NSDictionary *drawing) { (void)points; (void)drawing; }
void DKMouseHint(NSString *title, CGPoint p, NSDictionary *drawing) { (void)title; (void)p; (void)drawing; }

static CGEventTapProxy proxy = (CGEventTapProxy)1;
static NSMutableDictionary *config;
static CGEventFlags flags;
static NSString *app = @"local";

static BOOL mouseEvent(CGEventType type, int button, int x, int y) {
    CGEventRef event = CGEventCreateMouseEvent(NULL, type, CGPointMake(x, y), button);
    CGEventSetFlags(event, flags);
    BOOL result;
    if (type == kCGEventMouseMoved || type == kCGEventRightMouseDragged ||
        type == kCGEventOtherMouseDragged || type == kCGEventLeftMouseDragged)
        result = DKMouseMove(proxy, event);
    else {
        BOOL down = type == kCGEventRightMouseDown || type == kCGEventLeftMouseDown || type == kCGEventOtherMouseDown;
        result = DKMouseButton(proxy, event, button, button, down, app, config);
    }
    CFRelease(event);
    return result;
}

static NSDictionary *makeRule(NSString *kind) {
    return @{@"app":@"", @"id":kind, @"enabled":@YES, @"trigger":kind, @"modifiers":@0,
             @"button":@1, @"secondary":@0, @"path":@[@[@0,@0],@[@100,@0]]};
}

static BOOL scroll(NSInteger direction) {
    CGEventRef event = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, 1);
    CGEventSetFlags(event, flags);
    CGEventSetLocation(event, CGPointZero);
    BOOL result = DKMouseWheelGesture(event, direction, app, config);
    CFRelease(event);
    return result;
}

static void expect(NSArray *expected) {
    if (![logEntries isEqual:expected]) NSLog(@"expected %@, got %@", expected, logEntries);
    assert([logEntries isEqual:expected]);
    [logEntries removeAllObjects];
}

#define down() mouseEvent(kCGEventRightMouseDown, 1, 0, 0)
#define up() mouseEvent(kCGEventRightMouseUp, 1, 0, 0)
#define move(x,y) mouseEvent(kCGEventRightMouseDragged, 1, (x), (y))

static void testRules(void) {
    NSDictionary *draw = makeRule(@"draw");
    NSMutableDictionary *local = [draw mutableCopy];
    local[@"app"] = app;
    local[@"id"] = @"localDraw";
    config[@"rules"] = @[draw,local,makeRule(@"wheel"),makeRule(@"chord")];
    assert(!mouseEvent(kCGEventLeftMouseDown, 0, 0, 0));
    assert(down() && move(3,2) && !up());
    expect(@[@(kCGEventRightMouseDown)]);
    assert(down() && move(0,50) && !up());
    expect(@[@(kCGEventRightMouseDown),@(kCGEventRightMouseDragged)]);
    assert(down() && move(30,1) && up());
    expect(@[@"localDraw"]);
    local[@"enabled"] = @NO;
    assert(down() && move(30,1) && up());
    expect(@[@"draw"]);
    flags = kCGEventFlagMaskCommand;
    assert(!down());
    flags = 0;
    assert(down() && scroll(0) && scroll(0) && !scroll(1) && up());
    expect(@[@"wheel",@"wheel"]);
    assert(down() && mouseEvent(kCGEventLeftMouseDown,0,0,0) && up());
    assert(mouseEvent(kCGEventLeftMouseDragged,0,20,0) && mouseEvent(kCGEventLeftMouseUp,0,20,0));
    expect(@[@"chord"]);
    config[@"blocked"] = @[@{@"app":app,@"button":@1}];
    assert(!down());
    config[@"blocked"] = @[];
    config[@"rules"] = @[makeRule(@"down"),makeRule(@"up")];
    assert(down() && up());
    expect(@[@"down",@"up"]);
    config[@"rules"] = @[makeRule(@"simulate")];
    assert(down() && move(15,5) && move(23,9) && up());
    assert(down() && move(25,0));
    DKMouseCancel();
    expect(@[@"drag",@"drag",@"end",@"drag",@"cancel"]);
    config[@"rules"] = @[makeRule(@"click"),makeRule(@"hold")];
    assert(down() && up());
    expect(@[@"click"]);
    assert(down() && !move(25,0) && !up());
    expect(@[@(kCGEventRightMouseDown)]);
    assert(down());
    active->target = -1; // Application switched before release.
    assert(up());
    expect(@[]);
    assert(down());
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.2]];
    assert(up());
    expect(@[@"hold"]);
    config[@"rules"] = @[makeRule(@"scroll")];
    assert(!down() && scroll(0) && !scroll(2));
    expect(@[@"scroll"]);
}

// Exercise the same rules the browser actually ships, without a second copy of their paths.
static void testDefaults(NSString *filename) {
    NSData *json = [NSData dataWithContentsOfFile:filename];
    config = [NSJSONSerialization JSONObjectWithData:json options:NSJSONReadingMutableContainers error:nil];
    NSArray *rules = config[@"rules"];
    assert(rules.count == 10);
    // A plain pointer move must not turn a right click into a close gesture.
    assert(down());
    assert(!mouseEvent(kCGEventMouseMoved, 0, 0, 80));
    assert(!mouseEvent(kCGEventMouseMoved, 0, 80, 80));
    assert(!up());
    expect(@[@(kCGEventRightMouseDown)]);
    // A second release without a new press must never close the next tab.
    assert(down() && move(0, 40) && move(0, 80) && move(40, 80) && move(80, 80));
    assert(up() && !up());
    expect(@[@"close"]);
    for (NSDictionary *rule in rules) {
        if (![rule[@"enabled"] boolValue]) continue;
        int button = [rule[@"button"] intValue];
        assert(mouseEvent(button == 1 ? kCGEventRightMouseDown : kCGEventOtherMouseDown, button, 0, 0));
        for (NSArray *point in [rule[@"path"] subarrayWithRange:NSMakeRange(1, [rule[@"path"] count]-1)])
            assert(mouseEvent(button == 1 ? kCGEventRightMouseDragged : kCGEventOtherMouseDragged,
                        button, [point[0] intValue], [point[1] intValue]));
        assert(mouseEvent(button == 1 ? kCGEventRightMouseUp : kCGEventOtherMouseUp, button, 0, 0));
        expect(@[rule[@"id"]]);
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        logEntries = [NSMutableArray array];
        config = [@{@"drawing":@{@"onlyAssigned":@YES,@"threshold":@8}} mutableCopy];
        testRules();
        if (argc > 1) testDefaults([NSString stringWithUTF8String:argv[1]]);
    }
    return 0;
}

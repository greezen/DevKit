#import "mouse.h"

static NSInteger modifiers(CGEventFlags flags) {
    return (flags & kCGEventFlagMaskControl ? 1 : 0) |
           (flags & kCGEventFlagMaskAlternate ? 2 : 0) |
           (flags & kCGEventFlagMaskShift ? 4 : 0) |
           (flags & kCGEventFlagMaskCommand ? 8 : 0) |
           (flags & kCGEventFlagMaskSecondaryFn ? 16 : 0);
}

static BOOL blocked(NSDictionary *config, NSString *app, NSInteger button) {
    for (NSDictionary *entry in config[@"blocked"]) {
        if ([entry[@"button"] integerValue] == button &&
            (![entry[@"app"] length] || [entry[@"app"] isEqual:app])) return YES;
    }
    return NO;
}

// Resolve once at button-down. A foreground change during a gesture must not
// reinterpret the same movement as a different application's command.
static NSArray *candidates(NSDictionary *config, NSString *app, NSInteger button, NSInteger flags) {
    NSMutableArray *local = [NSMutableArray array], *global = [NSMutableArray array];
    for (NSDictionary *r in config[@"rules"]) {
        if ([r[@"trigger"] isEqual:@"scroll"] || ![r[@"enabled"] boolValue] || [r[@"button"] integerValue] != button ||
            [r[@"modifiers"] integerValue] != flags) continue;
        if (![r[@"app"] length]) [global addObject:r];
        else if ([r[@"app"] isEqual:app]) [local addObject:r];
    }
    // Preserve global fallbacks except where a local trigger owns the
    // entire drag or press/release sequence.
    BOOL draws = NO, simulates = NO;
    for (NSDictionary *r in local) {
        NSString *kind = r[@"trigger"];
        if ([kind isEqual:@"down"] || [kind isEqual:@"up"]) return local;
        draws |= [kind isEqual:@"draw"];
        simulates |= [kind isEqual:@"simulate"];
    }
    if (!local.count) return global;
    for (NSDictionary *r in global) {
        NSString *kind = r[@"trigger"];
        if ([kind isEqual:@"down"] || [kind isEqual:@"up"] ||
            (draws && [kind isEqual:@"simulate"]) || (simulates && [kind isEqual:@"draw"])) continue;
        [local addObject:r];
    }
    return local;
}

@interface DKPress : NSObject {
@public
    NSInteger raw;
    pid_t target;
    CGPoint origin, previous;
    CGEventRef original;
    NSDictionary *drawing, *simulation;
    NSArray *rules;
    NSMutableArray *path, *drags;
    BOOL moved, fired, canDraw;
}
@end

@implementation DKPress
- (void)dealloc { if (original) CFRelease(original); }

- (NSDictionary *)find:(NSString *)trigger secondary:(NSInteger)secondary {
    for (NSDictionary *r in rules) {
        if ([r[@"trigger"] isEqual:trigger] &&
            (secondary < 0 || [r[@"secondary"] integerValue] == secondary)) return r;
    }
    return nil;
}

- (BOOL)isCurrent {
    return NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == target;
}

- (void)execute:(NSDictionary *)rule {
    if (!rule || !self.isCurrent) return;
    fired = YES;
    DKMouseClearTrail();
    NSString *title = [rule[@"note"] length] ? rule[@"note"] : rule[@"action"][@"label"];
    if ([drawing[@"showHint"] boolValue] &&
        [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)
        DKMouseHint(title, origin, drawing);
    DKMousePerform(rule, origin);
}

- (void)append:(CGPoint)p {
    if (path.count >= 512) {
        // Limit memory on very long drags. Keep the start and the latest point.
        for (NSInteger i = path.count - 2; i > 0; i -= 2) [path removeObjectAtIndex:i];
    }
    [path addObject:@[@(p.x), @(p.y)]];
}

- (NSDictionary *)match {
    NSDictionary *best = nil;
    CGFloat lowest = INFINITY;
    for (NSDictionary *r in rules) {
        if (![r[@"trigger"] isEqual:@"draw"]) continue;
        CGFloat distance = DKMouseDistance(path, r[@"path"]);
        if (distance <= 1 && distance < lowest) {
            lowest = distance;
            best = r;
        }
    }
    return best;
}

// Post through this callback's proxy, before the current drag/up. Posting at
// the head of the session instead can put a delayed down *after* the real up.
- (BOOL)restore:(CGEventTapProxy)proxy {
    if (!original || !proxy) return YES;
    CGEventTapPostEvent(proxy, original);
    for (id drag in drags) CGEventTapPostEvent(proxy, (__bridge CGEventRef)drag);
    return NO;
}

- (BOOL)finish:(CGEventTapProxy)proxy {
    DKMouseClearTrail();
    if (simulation && moved) {
        DKMouseSimulate(simulation, origin, CGPointZero, YES);
        return YES;
    }
    if (!self.isCurrent) return YES;
    [self execute:[self find:@"up" secondary:-1]];
    if (fired) return YES;
    NSDictionary *rule = moved ? [self match] : [self find:@"click" secondary:-1];
    if (rule) [self execute:rule];
    else if ([simulation[@"action"][@"value"] isEqual:@"smartZoom"])
        DKMouseSimulate(simulation, origin, CGPointZero, YES);
    else return [self restore:proxy];
    return YES;
}
@end

static DKPress *active;
static NSMutableIndexSet *consumed;

void DKMouseCancel(void) {
    if (active && active->simulation && active->moved) DKMouseSimulate(nil, CGPointZero, CGPointZero, YES);
    active = nil;
    [consumed removeAllIndexes];
    DKMouseClearTrail();
}

BOOL DKMouseButton(CGEventTapProxy proxy, CGEventRef event, NSInteger raw, NSInteger button, BOOL down, NSString *app, NSDictionary *config) {
    if (!down) {
        if ([consumed containsIndex:raw]) {
            [consumed removeIndex:raw];
            return YES;
        }
        if (!active || raw != active->raw) return NO;
        DKPress *press = active;
        active = nil;
        return [press finish:proxy];
    }
    [consumed removeIndex:raw];
    if (active && raw == active->raw) DKMouseCancel(); // Recover from a missing release.
    if (button < 0 || button > 7 || blocked(config, app, button)) return NO;
    if (active) {
        if (active->moved) return NO;
        NSDictionary *chord = [active find:@"chord" secondary:button];
        if (!chord) return NO;
        if (!consumed) consumed = [NSMutableIndexSet indexSet];
        [consumed addIndex:raw];
        [active execute:chord];
        return YES;
    }

    CGEventFlags flags = event ? CGEventGetFlags(event) : CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState);
    NSInteger mask = modifiers(flags);
    if (button == 0 && !mask) return NO;
    NSArray *rules = candidates(config, app, button, mask);
    BOOL allowEmpty = ![config[@"drawing"][@"onlyAssigned"] boolValue] && button != 0 && !mask;
    if (!rules.count && !allowEmpty) return NO;

    DKPress *press = [DKPress new];
    press->rules = rules;
    press->target = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    press->raw = raw;
    press->drawing = config[@"drawing"];
    press->simulation = [press find:@"simulate" secondary:-1];
    press->canDraw = allowEmpty || [press find:@"draw" secondary:-1] != nil;
    press->original = event ? CGEventCreateCopy(event) : NULL;
    CGEventRef location = event ?: CGEventCreate(NULL);
    press->origin = press->previous = CGEventGetLocation(location);
    if (!event) CFRelease(location);
    press->path = [NSMutableArray array];
    [press append:press->origin];
    active = press;
    [press execute:[press find:@"down" secondary:-1]];
    NSDictionary *hold = [press find:@"hold" secondary:-1];
    if (hold) {
        __weak DKPress *pending = press;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (active && active == pending && !active->moved && !active->fired) [active execute:hold];
        });
    }
    return YES;
}

BOOL DKMouseMove(CGEventTapProxy proxy, CGEventRef event) {
    BOOL dragged = CGEventGetType(event) != kCGEventMouseMoved;
    if (dragged && [consumed containsIndex:CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber)]) return YES;
    DKPress *press = active;
    if (!press) return NO;
    // Standard Quartz buttons produce a matching drag. Do not turn unrelated
    // pointer movement into a gesture. HID-only bindings may lack drag events.
    if (!dragged && press->original && press->raw <= 2) return NO;
    if (dragged && CGEventGetIntegerValueField(event, kCGMouseEventButtonNumber) != press->raw) return NO;
    if (press->fired || [press find:@"up" secondary:-1]) return dragged;
    CGPoint p = CGEventGetLocation(event);
    if (!press->moved && hypot(p.x - press->origin.x, p.y - press->origin.y) <
        [press->drawing[@"threshold"] doubleValue]) return dragged;
    CGPoint delta = CGPointMake(p.x - press->previous.x, p.y - press->previous.y);
    if (!press->moved && !press.isCurrent) {
        press->fired = YES;
        return dragged;
    }
    press->moved = YES;
    if (press->simulation) {
        DKMouseSimulate(press->simulation, press->origin, delta, NO);
    } else if (press->canDraw) {
        if (hypot(delta.x, delta.y) < 1.5) return dragged;
        if (dragged) {
            // Retain a bounded sample for native drags that match no drawing.
            if (!press->drags) press->drags = [NSMutableArray array];
            if (press->drags.count >= 32) {
                for (NSInteger i = 31; i >= 1; i -= 2) [press->drags removeObjectAtIndex:i];
            }
            CGEventRef copy = CGEventCreateCopy(event);
            if (copy) [press->drags addObject:CFBridgingRelease(copy)];
        }
        [press append:p];
        if ([press->drawing[@"showTrail"] boolValue]) DKMouseTrail(press->path, press->drawing);
    } else {
        // A click-only binding must not break native dragging.
        active = nil;
        return [press restore:proxy];
    }
    press->previous = p;
    return dragged;
}

BOOL DKMouseWheelGesture(CGEventRef event, NSInteger direction, NSString *app, NSDictionary *config) {
    if (direction < 0) return NO;
    if (active) {
        if (active->moved) return NO;
        NSDictionary *rule = [active find:@"wheel" secondary:direction];
        if (!rule) return NO;
        [active execute:rule];
        return YES;
    }
    NSInteger mask = modifiers(CGEventGetFlags(event));
    NSDictionary *match = nil;
    for (NSDictionary *rule in config[@"rules"]) {
        if (![rule[@"trigger"] isEqual:@"scroll"] || ![rule[@"enabled"] boolValue] ||
            [rule[@"secondary"] integerValue] != direction || [rule[@"modifiers"] integerValue] != mask) continue;
        if ([rule[@"app"] isEqual:app]) {
            match = rule;
            break;
        }
        if (![rule[@"app"] length]) match = rule;
    }
    if (!match || blocked(config, app, 2)) return NO;
    DKPress *wheel = [DKPress new];
    wheel->target = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    wheel->drawing = config[@"drawing"];
    wheel->origin = CGEventGetLocation(event);
    [wheel execute:match];
    return YES;
}

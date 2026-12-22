#import "mouse.h"

static NSPanel *overlayPanel(NSRect frame, NSView *view) {
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    panel.releasedWhenClosed = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.opaque = NO;
    panel.hasShadow = NO;
    panel.ignoresMouseEvents = YES;
    panel.hidesOnDeactivate = NO;
    panel.canHide = NO;
    panel.excludedFromWindowsMenu = YES;
    panel.animationBehavior = NSWindowAnimationBehaviorNone;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle |
        NSWindowCollectionBehaviorStationary;
    panel.level = NSPopUpMenuWindowLevel;
    panel.contentView = view;
    [panel orderFrontRegardless];
    return panel;
}

// Quartz points start at the primary display's top left. AppKit's origin is its bottom left.
static NSPoint localPoint(NSArray *point, NSPoint topLeft) {
    return NSMakePoint([point[0] doubleValue] - topLeft.x, topLeft.y - [point[1] doubleValue]);
}

static NSArray *stroke;
static NSMutableArray<NSPanel *> *trails;

@interface DKTrailView : NSView
@property(nonatomic) NSPoint topLeft;
@property(nonatomic) CGFloat width;
@property(nonatomic, strong) NSColor *color;
@end

@implementation DKTrailView
- (void)drawRect:(NSRect)dirtyRect {
    NSRectFillUsingOperation(dirtyRect, NSCompositingOperationClear);
    NSBezierPath *path = [NSBezierPath bezierPath];
    path.lineCapStyle = NSLineCapStyleRound;
    path.lineJoinStyle = NSLineJoinStyleRound;
    for (NSArray *point in stroke) {
        NSPoint p = localPoint(point, self.topLeft);
        if (path.isEmpty) [path moveToPoint:p];
        else [path lineToPoint:p];
    }
    path.lineWidth = self.width + 2;
    [[NSColor colorWithWhite:1 alpha:0.65] setStroke];
    [path stroke];
    path.lineWidth = self.width;
    [self.color setStroke];
    [path stroke];
}
@end

void DKMouseClearTrail(void) {
    for (NSPanel *panel in trails) [panel close];
    trails = nil;
    stroke = nil;
}

void DKMouseTrail(NSArray *path, NSDictionary *drawing) {
    if (![drawing[@"showTrail"] boolValue] || path.count < 2) return;
    // Keep the live, main-thread path. AppKit coalesces the invalidations between frames.
    static NSUInteger lastCount;
    BOOL appended = stroke == path && path.count == lastCount + 1;
    stroke = path;
    lastCount = path.count;
    if (!trails) {
        NSMutableArray *batch = trails = [NSMutableArray array];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (batch != trails) return; // Released before the first frame.
            unsigned rgb = 0;
            [[NSScanner scannerWithString:[drawing[@"color"] substringFromIndex:1]] scanHexInt:&rgb];
            NSColor *color = [NSColor colorWithSRGBRed:(rgb >> 16) / 255.0
                green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
            NSArray<NSScreen *> *screens = NSScreen.screens;
            for (NSScreen *screen in screens) {
                NSRect frame = screen.frame;
                DKTrailView *view = [[DKTrailView alloc] initWithFrame:(NSRect){NSZeroPoint, frame.size}];
                view.topLeft = NSMakePoint(NSMinX(frame), NSMaxY(screens.firstObject.frame) - NSMinY(frame));
                view.width = [drawing[@"width"] doubleValue];
                view.color = color;
                [batch addObject:overlayPanel(frame, view)];
            }
        });
        return;
    }
    for (NSPanel *panel in trails) {
        DKTrailView *view = (DKTrailView *)panel.contentView;
        if (!appended) {
            view.needsDisplay = YES; // The recognizer resampled the stroke.
            continue;
        }
        NSPoint a = localPoint(path[path.count - 2], view.topLeft);
        NSPoint b = localPoint(path.lastObject, view.topLeft);
        NSRect segment = NSMakeRect(MIN(a.x, b.x), MIN(a.y, b.y), fabs(a.x - b.x), fabs(a.y - b.y));
        CGFloat pad = ceil(view.width / 2) + 2;
        [view setNeedsDisplayInRect:NSInsetRect(segment, -pad, -pad)];
    }
}

static NSPanel *hint;
static NSUInteger hintRevision;

static NSRect hintFrame(NSPoint p, NSRect bounds, CGFloat textWidth) {
    CGFloat width = MIN(MIN(420, ceil(textWidth) + 28), NSWidth(bounds));
    CGFloat height = 38;
    CGFloat x = MIN(MAX(p.x - width / 2, NSMinX(bounds)), NSMaxX(bounds) - width);
    CGFloat y = p.y - 24 - height;
    if (y < NSMinY(bounds)) y = p.y + 24;
    y = MIN(MAX(y, NSMinY(bounds)), NSMaxY(bounds) - height);
    return NSMakeRect(round(x), round(y), width, height);
}

void DKMouseHint(NSString *title, CGPoint origin, NSDictionary *drawing) {
    NSUInteger revision = ++hintRevision;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (revision != hintRevision) return;
        [hint close];
        hint = nil;
        if (![drawing[@"showHint"] boolValue] ||
            ![title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return;
        NSArray<NSScreen *> *screens = NSScreen.screens;
        if (!screens.count) return;
        NSPoint point = NSMakePoint(origin.x, NSMaxY(screens.firstObject.frame) - origin.y);
        NSScreen *target = screens.firstObject;
        for (NSScreen *screen in screens) {
            if (NSMouseInRect(point, screen.frame, NO)) { target = screen; break; }
        }
        NSTextField *label = [NSTextField labelWithString:title];
        label.font = [NSFont systemFontOfSize:15 weight:NSFontWeightMedium];
        label.textColor = NSColor.whiteColor;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.maximumNumberOfLines = 1;
        NSRect frame = hintFrame(point, target.visibleFrame, label.intrinsicContentSize.width);
        NSView *view = [[NSView alloc] initWithFrame:(NSRect){NSZeroPoint, frame.size}];
        view.wantsLayer = YES;
        view.layer.backgroundColor = [NSColor colorWithWhite:0.09 alpha:0.9].CGColor;
        view.layer.cornerRadius = 11;
        label.frame = NSInsetRect(view.bounds, 14, floor((NSHeight(frame) - label.intrinsicContentSize.height) / 2));
        [view addSubview:label];
        hint = overlayPanel(frame, view);
        int64_t delay = [drawing[@"hintDuration"] doubleValue] * NSEC_PER_SEC;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay), dispatch_get_main_queue(), ^{
            if (revision == hintRevision) {
                [hint close];
                hint = nil;
            }
        });
    });
}

void DKMouseClearOverlay(void) {
    DKMouseClearTrail();
    ++hintRevision;
    [hint close];
    hint = nil;
}

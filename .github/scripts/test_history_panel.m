#import <AppKit/AppKit.h>
#include <assert.h>
#import "../../src-tauri/src/history/panel.m"

// No real window, focus changes, system clipboard or global hooks.
static int closed;
void DKClipPanelClosed(void) { ++closed; }
BOOL DKClipSharing(void) { return NO; }

@interface FixturePanel : NSObject
@property(getter=isVisible) BOOL visible;
@end
@implementation FixturePanel
- (void)orderOut:(id)sender {
    assert(!sender && self.visible);
    self.visible = NO;
}
@end

int main(void) {
    @autoreleasepool {
        // The secondary display may be to the left of or below the primary display.
        NSRect area = NSMakeRect(-1920, -100, 1920, 1000);
        NSRect frame = panelFrame(NSMakeSize(820, 520), area);
        assert(NSEqualRects(frame, NSMakeRect(-1370, 140, 820, 520)));
        area = NSMakeRect(80, 40, 750, 450);
        assert(NSEqualRects(panelFrame(NSMakeSize(1200, 800), area), area));

        FixturePanel *history = [FixturePanel new], *toolbox = [FixturePanel new];
        history.visible = toolbox.visible = YES;
        DKClipDismissPanel(NO);
        assert(!closed && toolbox.visible);
        panel = (NSWindow *)history;
        DKClipDismissPanel(NO);
        DKClipDismissPanel(NO);
        assert(!history.visible && toolbox.visible && closed == 1);
        assert(DKClipPanelWindow() == (NSWindow *)history);
    }
}

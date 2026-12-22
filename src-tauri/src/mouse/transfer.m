#import "mouse.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *const filename = @"DevKit-鼠标手势.json";

static NSData *exportData(NSArray *rules) {
    if (![rules isKindOfClass:NSArray.class] || !rules.count || rules.count > 1024) return nil;
    NSDictionary *file = @{@"format":@"devkit.mouse.v1", @"rules":rules};
    if (![NSJSONSerialization isValidJSONObject:file]) return nil;
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:file
        options:NSJSONWritingWithoutEscapingSlashes error:nil];
    return bytes.length <= 4 * 1024 * 1024 ? bytes : nil;
}

@interface DKMouseRuleDrag : NSObject <NSDraggingSource, NSFilePromiseProviderDelegate>
@end

static NSError *writePromise(NSData *bytes, NSURL *url) {
    NSError *error = nil;
    [bytes writeToURL:url options:NSDataWritingWithoutOverwriting error:&error];
    return error;
}

@implementation DKMouseRuleDrag
- (NSDragOperation)draggingSession:(NSDraggingSession *)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    return context == NSDraggingContextOutsideApplication ? NSDragOperationCopy : NSDragOperationNone;
}

- (NSString *)filePromiseProvider:(NSFilePromiseProvider *)provider fileNameForType:(NSString *)type {
    (void)provider; (void)type;
    return filename;
}

- (void)filePromiseProvider:(NSFilePromiseProvider *)provider writePromiseToURL:(NSURL *)url
         completionHandler:(void (^)(NSError *))completionHandler {
    completionHandler(writePromise(provider.userInfo, url));
}
@end

static BOOL dragFile(NSData *bytes) {
    NSWindow *window = NSApp.keyWindow;
    NSView *view = window.contentView;
    if (!view || !(NSEvent.pressedMouseButtons & 1)) return NO;
    NSEvent *event = NSApp.currentEvent;
    // WebKit IPC can arrive after the original mouseDown left the event loop.
    // In that case, describe the ongoing press locally; never post an input event.
    if ((event.type != NSEventTypeLeftMouseDown && event.type != NSEventTypeLeftMouseDragged) ||
        event.window != window) {
        event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
            location:window.mouseLocationOutsideOfEventStream modifierFlags:NSEvent.modifierFlags
            timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
            context:nil eventNumber:0 clickCount:1 pressure:1];
    }
    if (!event) return NO;

    // The delegate is weak. The data belongs to each individual promise, so
    // Finder can finish a previous drop after a new selection has been made.
    static DKMouseRuleDrag *source;
    if (!source) source = [DKMouseRuleDrag new];
    // NSFilePromiseProvider raises an exception if LaunchServices cannot
    // resolve the UTI (e.g. when running under a restricted test sandbox).
    if (![UTTypeJSON conformsToType:UTTypeData]) return NO;
    NSFilePromiseProvider *provider = [[NSFilePromiseProvider alloc]
        initWithFileType:UTTypeJSON.identifier delegate:source];
    provider.userInfo = bytes;
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:provider];
    NSPoint p = [view convertPoint:event.locationInWindow fromView:nil];
    NSImage *icon = [NSWorkspace.sharedWorkspace iconForContentType:UTTypeJSON];
    [item setDraggingFrame:NSMakeRect(p.x - 20, p.y - 20, 40, 40) contents:icon];
    @try {
        return [view beginDraggingSessionWithItems:@[item] event:event source:source] != nil;
    } @catch (NSException *exception) {
        // IPC may have arrived while another view was already tracking a drag.
        return NO;
    }
}

NSDictionary *DKMouseExport(NSArray *rules, BOOL drag) {
    NSData *bytes = exportData(rules);
    if (!bytes) return @{@"error":@"请选择有效的鼠标规则，文件不能超过 4 MiB。"};
    if (drag) {
        if (!dragFile(bytes)) return @{@"error":@"请按住左键拖到访达，或使用「导出」。"};
        return @{};
    }
    NSSavePanel *panel = NSSavePanel.savePanel;
    panel.allowedContentTypes = @[UTTypeJSON];
    panel.nameFieldStringValue = filename;
    panel.prompt = @"导出";
    if ([panel runModal] != NSModalResponseOK) return @{};
    NSError *error = nil;
    if (![bytes writeToURL:panel.URL options:NSDataWritingAtomic error:&error])
        return @{@"error":error.localizedDescription ?: @"无法保存鼠标规则。"};
    return @{};
}

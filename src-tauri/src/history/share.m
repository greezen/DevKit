#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import "history.h"

static NSData *decoded(NSString *base64) {
    return [base64 isKindOfClass:NSString.class] ?
        [[NSData alloc] initWithBase64EncodedString:base64 options:0] : nil;
}

static NSArray *fileItems(NSArray *payload, NSString *text) {
    NSMutableArray *files = [NSMutableArray array];
    // A filename can contain a newline. Use the original per-item URLs whenever
    // available and never fall back to splitting a malformed payload.
    if (payload.count) {
        for (NSDictionary *item in payload) {
            NSData *data = decoded(item[NSPasteboardTypeFileURL]);
            if (!data.length) return nil;
            NSString *string = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            NSURLComponents *url = string.length ? [NSURLComponents componentsWithString:string] : nil;
            if (![url.scheme.lowercaseString isEqual:@"file"] ||
                (url.host.length && ![url.host.lowercaseString isEqual:@"localhost"]) ||
                ![url.path hasPrefix:@"/"]) return nil;
            [files addObject:[NSURL fileURLWithPath:url.path]];
        }
    } else {
        for (NSString *path in [text componentsSeparatedByString:@"\n"]) {
            if (![path hasPrefix:@"/"]) return nil;
            [files addObject:[NSURL fileURLWithPath:path]];
        }
    }
    return files;
}

// The preview only contains the first image. Validate each additional raster
// before decoding it, including the actual format behind a pasteboard type.
static NSImage *shareImage(NSString *base64) {
    NSData *data = decoded(base64);
    if (!data.length) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSImage *image = nil;
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    if (CGImageSourceGetCount(source) && [@[NSPasteboardTypePNG, @"public.jpeg", NSPasteboardTypeTIFF] containsObject:type]) {
        NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
        NSUInteger width = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
        NSUInteger height = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
        if (width && height && width <= 24000000 / height) {
            CGImageRef frame = CGImageSourceCreateImageAtIndex(source, 0, NULL);
            if (frame) {
                image = [[NSImage alloc] initWithCGImage:frame size:NSZeroSize];
                CGImageRelease(frame);
            }
        }
    }
    CFRelease(source);
    return image;
}

static NSArray *shareItems(NSDictionary *record) {
    NSString *kind = record[@"kind"], *text = record[@"text"];
    NSArray *payload = record[@"payload"];
    if ([kind isEqual:@"file"]) return fileItems(payload, text);
    if ([kind isEqual:@"image"]) {
        NSMutableArray *images = [NSMutableArray array];
        for (NSUInteger i = 0; i < MAX(1UL, payload.count); i++) {
            NSDictionary *item = payload.count ? payload[i] : nil;
            NSImage *image = shareImage((i == 0 ? record[@"png"] : nil) ?: item[NSPasteboardTypePNG] ?:
                                        item[@"public.jpeg"] ?: item[NSPasteboardTypeTIFF]);
            if (!image) return nil;
            [images addObject:image];
        }
        return images;
    }
    if (!text.length) return nil;
    if ([kind isEqual:@"link"]) {
        NSString *value = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSURL *url = [NSURL URLWithString:value];
        if (url.host.length && [@[@"http", @"https"] containsObject:url.scheme.lowercaseString]) return @[url];
    }
    return @[text];
}

// AppKit's picker delegate is weak. Keep the picker and its items alive until
// selection or cancellation. All access to this slot is on the main thread.
static NSSharingServicePicker *activePicker;
BOOL DKClipSharing(void) { return activePicker != nil; }

@interface DKClipShareDelegate : NSObject <NSSharingServicePickerDelegate>
@end
@implementation DKClipShareDelegate
- (void)sharingServicePicker:(NSSharingServicePicker *)picker didChooseSharingService:(NSSharingService *)service {
    (void)service;
    if (activePicker == picker) activePicker = nil;
}
@end

BOOL DKClipShare(NSDictionary *record, NSString **error) {
    NSArray *items = shareItems(record);
    if (!items.count) {
        if (error) *error = @"无法读取这条记录的分享内容。";
        return NO;
    }
    __block NSString *failure = nil;
    void (^present)(void) = ^{
        NSWindow *window = DKClipPanelWindow();
        NSView *view = window.contentView;
        if (!NSApp.active || !window.visible || window.miniaturized || window != NSApp.keyWindow ||
            !view || NSIsEmptyRect(view.bounds)) {
            failure = @"请在剪贴板窗口中打开分享面板。";
            return;
        }
        if (activePicker) {
            failure = @"请先关闭当前分享面板。";
            return;
        }
        NSPoint point = [view convertPoint:window.mouseLocationOutsideOfEventStream fromView:nil];
        if (!NSPointInRect(point, view.bounds)) point = NSMakePoint(NSMidX(view.bounds), NSMidY(view.bounds));
        static DKClipShareDelegate *delegate;
        if (!delegate) delegate = [DKClipShareDelegate new];
        activePicker = [[NSSharingServicePicker alloc] initWithItems:items];
        activePicker.delegate = delegate;
        [activePicker showRelativeToRect:NSMakeRect(point.x, point.y, 1, 1) ofView:view preferredEdge:NSMinYEdge];
    };
    if (NSThread.isMainThread) present();
    else dispatch_sync(dispatch_get_main_queue(), present);
    if (error) *error = failure;
    return !failure;
}

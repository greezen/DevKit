#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#include <assert.h>
#import "../../src-tauri/src/history/vision.m"

// All inputs are generated in memory. Never read the screen or pasteboard.
static NSString *fixture(NSString *text, CIImage *qr) {
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:960 pixelsHigh:480 bitsPerSample:8
        samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    [NSColor.whiteColor setFill];
    NSRectFill(NSMakeRect(0, 0, 960, 480));
    if (qr) {
        CIContext *context = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @YES}];
        CGImageRef image = [context createCGImage:qr fromRect:qr.extent];
        CGContextRef canvas = NSGraphicsContext.currentContext.CGContext;
        CGContextSetInterpolationQuality(canvas, kCGInterpolationNone);
        CGContextDrawImage(canvas, CGRectMake(80, 80, qr.extent.size.width * 10, qr.extent.size.height * 10), image);
        CGImageRelease(image);
    } else {
        [text drawAtPoint:NSMakePoint(70, 180) withAttributes:@{
            NSFontAttributeName: [NSFont systemFontOfSize:72],
            NSForegroundColorAttributeName: NSColor.blackColor
        }];
    }
    [NSGraphicsContext restoreGraphicsState];
    NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [png base64EncodedStringWithOptions:0];
}

int main(void) {
    @autoreleasepool {
        NSString *error = nil;
        for (NSString *invalid in @[@"", @"!", @"Zm9v", @"iVBORw0KGgo="]) {
            assert(!DKClipRecognize(invalid, @"fast", &error) && error.length);
        }
        NSString *text = fixture(@"Clipboard History", nil);
        assert(!DKClipRecognize(text, @"other", &error) && error.length);
        assert(!DKClipRecognize(text, @"qr", &error) && error.length);
        NSString *mixed = fixture(@"DevKit 鼠标手势", nil);
        for (NSString *mode in @[@"fast", @"accurate"]) {
            NSString *result = DKClipRecognize(text, mode, &error);
            assert(!error && [result containsString:@"Clipboard"] && [result containsString:@"History"]);
            result = DKClipRecognize(mixed, mode, &error);
            assert(!error && [result containsString:@"DevKit"] && [result containsString:@"鼠标手势"]);
        }
        NSString *zh = DKClipRecognize(fixture(@"剪贴板历史记录", nil), @"accurate", &error);
        assert(!error && [zh containsString:@"历史记录"]);
        NSString *payload = @"https://example.invalid/devkit";
        CIFilter *generator = [CIFilter filterWithName:@"CIQRCodeGenerator"];
        [generator setValue:[payload dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
        NSString *qr = fixture(nil, generator.outputImage);
        assert([DKClipRecognize(qr, @"qr", NULL) isEqual:payload]);
    }
    return 0;
}

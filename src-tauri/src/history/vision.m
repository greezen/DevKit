#import "history.h"
#import <ImageIO/ImageIO.h>
#import <Vision/Vision.h>

// Check dimensions before decompression, then bound the work passed to Vision.
static VNImageRequestHandler *clipImage(NSString *png, BOOL fast, NSString **error) {
    const NSUInteger maxBytes = 8 * 1024 * 1024;
    if (![png isKindOfClass:NSString.class] || !png.length || png.length > 4 * ((maxBytes + 2) / 3)) {
        if (error) *error = @"请提供不超过 8 MiB 的 PNG 图片。";
        return nil;
    }
    NSData *data = [[NSData alloc] initWithBase64EncodedString:png options:0];
    if (data.length < 33 || data.length > maxBytes || memcmp(data.bytes, "\x89PNG\r\n\x1a\n", 8)) {
        if (error) *error = @"无法读取 PNG 图片。";
        return nil;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source || !CGImageSourceGetCount(source)) {
        if (source) CFRelease(source);
        if (error) *error = @"无法读取 PNG 图片。";
        return nil;
    }
    NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    NSUInteger width = [info[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue];
    NSUInteger height = [info[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue];
    if (!width || !height || width > 16384 || height > 16384 || width * height > 24000000) {
        CFRelease(source);
        if (error) *error = @"图片尺寸无效。长边上限为 16384 像素，总像素上限为 2400 万。";
        return nil;
    }
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: fast ? @2400 : @4096
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!image) {
        if (error) *error = @"无法解码 PNG 图片。";
        return nil;
    }
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    CGImageRelease(image);
    return handler;
}

static VNRecognizeTextRequest *textRequest(BOOL fast) {
    VNRecognizeTextRequest *request = [VNRecognizeTextRequest new];
    request.recognitionLevel = fast ? VNRequestTextRecognitionLevelFast : VNRequestTextRecognitionLevelAccurate;
    NSArray *available = [request supportedRecognitionLanguagesAndReturnError:NULL];
    // Some fast models are Latin-only and silently drop Chinese in mixed text.
    // Keep the smaller image and skip correction in fast mode even on those Macs.
    if (fast && ![available containsObject:@"zh-Hans"]) {
        request.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        available = [request supportedRecognitionLanguagesAndReturnError:NULL];
    }
    request.usesLanguageCorrection = !fast;
    NSMutableArray *languages = [NSMutableArray array];
    for (NSString *language in @[@"zh-Hans", @"zh-Hant", @"en-US"]) {
        if ([available containsObject:language]) [languages addObject:language];
    }
    if (languages.count) request.recognitionLanguages = languages;
    return request;
}

NSString *DKClipRecognize(NSString *png, NSString *mode, NSString **error) {
    @autoreleasepool {
        if (error) *error = nil;
        BOOL fast = [mode isEqual:@"fast"];
        BOOL qr = [mode isEqual:@"qr"];
        if (!fast && !qr && ![mode isEqual:@"accurate"]) {
            if (error) *error = @"不支持的图片识别模式。";
            return nil;
        }
        VNImageRequestHandler *handler = clipImage(png, fast, error);
        if (!handler) return nil;
        VNDetectBarcodesRequest *codes = qr ? [VNDetectBarcodesRequest new] : nil;
        VNRecognizeTextRequest *text = qr ? nil : textRequest(fast);
        if (qr) codes.symbologies = @[VNBarcodeSymbologyQR];
        VNRequest *request = qr ? (VNRequest *)codes : text;
        if (![handler performRequests:@[request] error:NULL]) {
            if (error) *error = @"系统无法识别这张图片，请重试。";
            return nil;
        }
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        for (VNBarcodeObservation *code in codes.results) {
            if (code.payloadStringValue.length) [lines addObject:code.payloadStringValue];
        }
        for (VNRecognizedTextObservation *line in text.results) {
            NSString *value = [line topCandidates:1].firstObject.string;
            if (value.length) [lines addObject:value];
        }
        if (!lines.count) {
            if (error) *error = qr ? @"没有识别出包含文字的二维码。" : @"没有识别出文字。";
            return nil;
        }
        return [lines componentsJoinedByString:@"\n"];
    }
}

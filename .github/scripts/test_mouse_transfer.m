#import "../../src-tauri/src/mouse/transfer.m"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        assert(DKMouseExport(@[], YES)[@"error"]);
        NSString *large = [@"字" stringByPaddingToLength:1500000 withString:@"字" startingAtIndex:0];
        assert(DKMouseExport(@[@{@"note":large}], YES)[@"error"]);
        NSArray *rules = @[@{@"id":@"test", @"note":@"中文/🖱", @"enabled":@NO}];
        NSURL *url = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
            URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"json"]];
        NSData *bytes = exportData(rules);
        if ([UTTypeJSON conformsToType:UTTypeData]) {
            DKMouseRuleDrag *delegate = [DKMouseRuleDrag new];
            NSFilePromiseProvider *promise = [[NSFilePromiseProvider alloc]
                initWithFileType:UTTypeJSON.identifier delegate:delegate];
            promise.userInfo = bytes;
            NSString *name = [delegate filePromiseProvider:promise fileNameForType:promise.fileType];
            assert([name isEqual:@"DevKit-鼠标手势.json"]);
            __block int calls = 0;
            [delegate filePromiseProvider:promise writePromiseToURL:url completionHandler:^(NSError *error) {
                assert(!error);
                ++calls;
            }];
            assert(calls == 1);
        } else {
            assert(!writePromise(bytes, url));
        }
        NSData *saved = [NSData dataWithContentsOfURL:url];
        NSDictionary *decoded = [NSJSONSerialization JSONObjectWithData:saved options:0 error:nil];
        assert([decoded[@"format"] isEqual:@"devkit.mouse.v1"]);
        assert([decoded[@"rules"] isEqual:rules]);
        assert(writePromise(exportData(@[@{@"id":@"second"}]), url));
        assert([[NSData dataWithContentsOfURL:url] isEqual:saved]);
        assert([NSFileManager.defaultManager removeItemAtURL:url error:nil]);
    }
}

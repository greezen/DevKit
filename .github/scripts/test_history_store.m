#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <assert.h>

// Only the platform crypto routines are real. Never touch the user's keychain.
static NSData *savedKey;
static NSUInteger keyReads, keyWrites;
static OSStatus keyStatus;
static NSString *testBundle = @"app.devkit.toolbox.preview";
@interface ClipboardBundle : NSObject
@end
@implementation ClipboardBundle
+ (instancetype)mainBundle { return [self new]; }
- (NSString *)bundleIdentifier { return testBundle; }
@end
static void checkService(CFDictionaryRef attributes) {
    NSString *service = [(__bridge NSDictionary *)attributes objectForKey:(__bridge id)kSecAttrService];
    assert([service isEqual:[testBundle stringByAppendingString:@".clipboard-history"]]);
}
static OSStatus readKey(CFDictionaryRef query, CFTypeRef *result) {
    checkService(query);
    ++keyReads;
    assert([(__bridge NSDictionary *)query objectForKey:(__bridge id)kSecReturnData]);
    if (keyStatus != errSecSuccess) return keyStatus;
    if (!savedKey) return errSecItemNotFound;
    *result = CFBridgingRetain(savedKey);
    return errSecSuccess;
}
static OSStatus addKey(CFDictionaryRef attributes, CFTypeRef *result) {
    checkService(attributes);
    assert(!result && !savedKey);
    ++keyWrites;
    savedKey = [(__bridge NSDictionary *)attributes objectForKey:(__bridge id)kSecValueData];
    assert(savedKey.length);
    return errSecSuccess;
}
#define SecItemCopyMatching readKey
#define SecItemAdd addKey
#define NSBundle ClipboardBundle
#import "../../src-tauri/src/history/store.m"
#undef NSBundle

int main(void) {
    @autoreleasepool {
        NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *error = nil;
        assert([DKClipLoad(directory, &error) isEqual:@[]] && !error);
        NSString *firstID = NSUUID.UUID.UUIDString;
        NSString *secondID = NSUUID.UUID.UUIDString.lowercaseString;
        assert(DKClipDelete(directory, firstID, &error));
        assert(!DKClipDelete(directory, @"../bad", &error));
        assert(!DKClipSave(directory, @{@"id":@"../bad"}, &error));
        assert(!keyReads && !keyWrites);
        NSDictionary *first = @{@"id":firstID, @"lastUsed":@101, @"text":@"secret-emoji-test-🎉"};
        NSDictionary *second = @{@"id":secondID, @"lastUsed":@102,
            @"payload":@[@{@"public.png": [@"A" stringByPaddingToLength:65536 withString:@"A" startingAtIndex:0]}]};
        assert(DKClipSave(directory, first, &error) && !error);
        assert(DKClipSave(directory, second, &error));
        assert(keyWrites == 1);
        assert(([DKClipLoad(directory, &error) isEqual:@[second, first]]));
        NSString *path = [directory stringByAppendingPathComponent:[firstID stringByAppendingPathExtension:@"clip"]];
        NSData *encrypted = [NSData dataWithContentsOfFile:path];
        NSData *marker = [first[@"text"] dataUsingEncoding:NSUTF8StringEncoding];
        assert(encrypted.length && [encrypted rangeOfData:marker options:0 range:NSMakeRange(0, encrypted.length)].location == NSNotFound);
        struct stat st;
        assert(!stat(path.fileSystemRepresentation, &st) && !(st.st_mode & 077));
        assert(DKClipSave(directory, first, &error));
        assert(![encrypted isEqual:[NSData dataWithContentsOfFile:path]]);
        NSMutableDictionary *update = [first mutableCopy];
        update[@"lastUsed"] = @103;
        update[@"pinned"] = @YES;
        assert(DKClipSave(directory, update, &error));
        assert(([DKClipLoad(directory, &error) isEqual:@[update, second]]));
        NSData *oldKey = savedKey;
        savedKey = nil;
        assert(!DKClipLoad(directory, &error) && error.length);
        assert(!DKClipSave(directory, first, &error) && error.length);
        assert(keyWrites == 1);
        savedKey = [@"bad key data" dataUsingEncoding:NSUTF8StringEncoding];
        assert(!DKClipLoad(directory, &error) && error.length);
        assert(!DKClipSave(directory, first, &error) && error.length);
        assert(keyWrites == 1);
        savedKey = oldKey;
        keyStatus = errSecAuthFailed;
        assert(!DKClipLoad(directory, &error) && !DKClipSave(directory, first, &error));
        keyStatus = errSecSuccess;
        assert(([DKClipLoad(directory, &error) isEqual:@[update, second]]));
        NSMutableData *corrupt = [NSMutableData dataWithContentsOfFile:path];
        ((uint8_t *)corrupt.mutableBytes)[corrupt.length - 1] ^= 1;
        assert([corrupt writeToFile:path atomically:YES]);
        assert(!DKClipLoad(directory, &error) && error.length);
        assert(DKClipDelete(directory, firstID, &error));
        NSString *secondPath = clipPath(directory, secondID);
        assert([NSFileManager.defaultManager copyItemAtPath:secondPath toPath:path error:NULL]);
        assert(!DKClipLoad(directory, &error) && error.length); // Authenticated ID must match the filename.
        assert(!truncate(path.fileSystemRepresentation, recordLimit + 2048));
        assert(!DKClipLoad(directory, &error) && error.length);
        assert(DKClipDelete(directory, firstID, &error));
        assert(!symlink(secondPath.fileSystemRepresentation, path.fileSystemRepresentation));
        assert(!DKClipLoad(directory, &error) && error.length);
        assert(DKClipDelete(directory, firstID, &error));
        assert([DKClipLoad(directory, &error) isEqual:@[second]]);
        assert(DKClipDelete(directory, secondID, &error));
        assert(![DKClipLoad(directory, &error) count] && !error);
        testBundle = @"app.devkit.toolbox";
        savedKey = nil;
        assert(DKClipSave(directory, first, &error) && keyWrites == 2);
        assert([DKClipLoad(directory, &error) isEqual:@[first]]);
        assert([NSFileManager.defaultManager removeItemAtPath:directory error:NULL]);
    }
}

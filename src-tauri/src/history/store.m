#import "history.h"
#import <Security/Security.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static const NSUInteger recordLimit = 32 * 1024 * 1024;
static const NSUInteger historyLimit = 128 * 1024 * 1024;

static BOOL validClipID(NSString *identifier) {
    if (![identifier isKindOfClass:NSString.class] || identifier.length != 36) return NO;
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:identifier];
    return [uuid.UUIDString isEqual:identifier.uppercaseString];
}

static BOOL validClipRecord(NSDictionary *record) {
    return [record isKindOfClass:NSDictionary.class] && validClipID(record[@"id"]) &&
           [record[@"lastUsed"] isKindOfClass:NSNumber.class];
}

static NSString *clipPath(NSString *directory, NSString *identifier) {
    return [directory stringByAppendingPathComponent:[identifier stringByAppendingPathExtension:@"clip"]];
}

static NSArray<NSString *> *clipNames(NSString *directory) {
    struct stat info;
    if (lstat(directory.fileSystemRepresentation, &info)) return errno == ENOENT ? @[] : nil;
    if (!S_ISDIR(info.st_mode)) return nil;
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:NULL];
    return [names pathsMatchingExtensions:@[@"clip"]];
}

// Use the login keychain on locally signed macOS builds. The private key is
// generated in memory and saved as a non-synchronizing item on the first write.
static id clipPrivateKey(NSString *newDirectory) {
    // Match Tauri's per-bundle data directory. Preserve the original service
    // for regular builds and never open its history key from a preview build.
    NSString *bundle = NSBundle.mainBundle.bundleIdentifier ?: @"app.devkit.toolbox";
    NSMutableDictionary *query = [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: [bundle stringByAppendingString:@".clipboard-history"],
        (__bridge id)kSecAttrAccount: @"DevKit Clipboard v1",
        (__bridge id)kSecReturnData: @YES
    } mutableCopy];
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    NSData *data = CFBridgingRelease(result);
    NSDictionary *attributes = @{
        // Select the modern SecKey implementation rather than legacy CDSA.
        // These keys exist only in memory. SecItemAdd below handles storage.
        (__bridge id)kSecUseDataProtectionKeychain: @YES,
        (__bridge id)kSecAttrIsPermanent: @NO,
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
        (__bridge id)kSecAttrKeySizeInBits: @256,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate
    };
    if (status == errSecSuccess && data.length) {
        return CFBridgingRelease(SecKeyCreateWithData((__bridge CFDataRef)data,
                                 (__bridge CFDictionaryRef)attributes, NULL));
    }
    // An unavailable or missing old key must never cause a silent key rotation.
    if (status != errSecItemNotFound || !newDirectory) return nil;
    NSArray *existing = clipNames(newDirectory);
    if (!existing || existing.count) return nil;
    id key = CFBridgingRelease(SecKeyCreateRandomKey((__bridge CFDictionaryRef)attributes, NULL));
    if (!key) return nil;
    data = CFBridgingRelease(SecKeyCopyExternalRepresentation((__bridge SecKeyRef)key, NULL));
    if (!data.length) return nil;
    [query removeObjectForKey:(__bridge id)kSecReturnData];
    query[(__bridge id)kSecValueData] = data;
    return SecItemAdd((__bridge CFDictionaryRef)query, NULL) == errSecSuccess ? key : nil;
}

static BOOL writeClip(NSString *path, NSData *data) {
    // mkstemp keeps both the staging file and the replaced record owner-only.
    char *tmp = strdup([[path stringByAppendingString:@".XXXXXX"] fileSystemRepresentation]);
    if (!tmp) return NO;
    int fd = mkstemp(tmp);
    BOOL ok = NO;
    if (fd >= 0) {
        BOOL complete = write(fd, data.bytes, data.length) == (ssize_t)data.length;
        ok = close(fd) == 0 && complete && rename(tmp, path.fileSystemRepresentation) == 0;
        if (!ok) unlink(tmp);
    }
    free(tmp);
    return ok;
}

static NSData *readClip(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return nil;
    struct stat info;
    NSMutableData *data = nil;
    // Bound the allocation before decryption, allowing room for ECIES framing.
    if (!fstat(fd, &info) && S_ISREG(info.st_mode) && info.st_size > 0 &&
        (uint64_t)info.st_size <= recordLimit + 1024) {
        data = [NSMutableData dataWithLength:(NSUInteger)info.st_size];
        if (read(fd, data.mutableBytes, data.length) != info.st_size) data = nil;
    }
    close(fd);
    return data;
}

NSArray<NSDictionary *> *DKClipLoad(NSString *directory, NSString **error) {
    if (error) *error = nil;
    NSArray *names = clipNames(directory);
    if (!names) {
        if (error) *error = @"无法访问剪贴板历史目录。";
        return nil;
    }
    if (!names.count) return @[];
    id key = clipPrivateKey(nil);
    if (!key) {
        if (error) *error = @"无法从钥匙串读取剪贴板密钥，原记录已保留。";
        return nil;
    }
    NSMutableArray *records = [NSMutableArray arrayWithCapacity:names.count];
    NSUInteger remaining = historyLimit;
    for (NSString *name in names) {
        @autoreleasepool {
            NSData *ciphertext = readClip([directory stringByAppendingPathComponent:name]);
            NSData *data = ciphertext ? CFBridgingRelease(SecKeyCreateDecryptedData((__bridge SecKeyRef)key,
                kSecKeyAlgorithmECIESEncryptionCofactorVariableIVX963SHA256AESGCM, (__bridge CFDataRef)ciphertext, NULL)) : nil;
            if (data.length > recordLimit || data.length > remaining) {
                if (error) *error = @"剪贴板历史超过读取上限，原记录已保留。";
                return nil;
            }
            NSDictionary *record = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
            if (!validClipRecord(record) || ![record[@"id"] isEqual:name.stringByDeletingPathExtension]) {
                if (error) *error = @"无法解密或验证剪贴板历史，原记录已保留。";
                return nil;
            }
            [records addObject:record];
            remaining -= data.length;
        }
    }
    [records sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"lastUsed"] compare:a[@"lastUsed"]];
    }];
    return records;
}

BOOL DKClipSave(NSString *directory, NSDictionary *record, NSString **error) {
    if (error) *error = nil;
    NSData *data = validClipRecord(record) && [NSJSONSerialization isValidJSONObject:record]
        ? [NSJSONSerialization dataWithJSONObject:record options:NSJSONWritingWithoutEscapingSlashes error:NULL] : nil;
    if (!data.length || data.length > recordLimit) {
        if (error) *error = @"剪贴板记录格式无效或超过 32 MiB。";
        return NO;
    }
    struct stat info;
    if (![NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES
                        attributes:@{NSFilePosixPermissions: @0700} error:NULL] ||
        lstat(directory.fileSystemRepresentation, &info) || !S_ISDIR(info.st_mode)) {
        if (error) *error = @"无法创建剪贴板历史目录。";
        return NO;
    }
    id key = clipPrivateKey(directory);
    id publicKey = key ? CFBridgingRelease(SecKeyCopyPublicKey((__bridge SecKeyRef)key)) : nil;
    if (!publicKey) {
        if (error) *error = @"无法使用钥匙串中的剪贴板密钥，本次未记录。";
        return NO;
    }
    NSData *ciphertext = CFBridgingRelease(SecKeyCreateEncryptedData((__bridge SecKeyRef)publicKey,
        kSecKeyAlgorithmECIESEncryptionCofactorVariableIVX963SHA256AESGCM, (__bridge CFDataRef)data, NULL));
    if (!ciphertext.length || !writeClip(clipPath(directory, record[@"id"]), ciphertext)) {
        if (error) *error = @"无法加密或保存剪贴板记录。";
        return NO;
    }
    return YES;
}

BOOL DKClipDelete(NSString *directory, NSString *identifier, NSString **error) {
    if (error) *error = nil;
    if (validClipID(identifier)) {
        struct stat info;
        if (lstat(directory.fileSystemRepresentation, &info)) {
            if (errno == ENOENT) return YES;
        } else if (S_ISDIR(info.st_mode) &&
                   (!unlink(clipPath(directory, identifier).fileSystemRepresentation) || errno == ENOENT)) {
            return YES;
        }
    }
    if (error) *error = @"无法删除剪贴板记录。";
    return NO;
}

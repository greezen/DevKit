#import "history.h"

dispatch_queue_t DKClipQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("devkit.clipboard", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

// The history queue owns all mutable state. Only the preference file is plaintext.
// Never accept a clipboard payload or filesystem path from the webview.
static NSNumber *nowMS(void) {
    return @((long long)(NSDate.date.timeIntervalSince1970 * 1000));
}

static NSDictionary *defaultSettings(void) {
    return @{@"enabled":@NO, @"days":@7, @"primary":@"paste", @"plain":@NO, @"reorder":@YES,
             @"ocr":@"off", @"allowRemote":@NO, @"timeout":@60, @"newline":@YES,
             @"excluded":@[], @"hotkeys":@{@"open":@"", @"next":@"", @"reset":@""}};
}

static BOOL numberIn(id number, NSArray *options) {
    return [number isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)number) != CFBooleanGetTypeID() && [options containsObject:number];
}

static BOOL validSettings(NSDictionary *s) {
    if (s.count != defaultSettings().count) return NO;
    for (NSString *field in @[@"enabled",@"plain",@"reorder",@"newline",@"allowRemote"]) {
        if (s[field] != (__bridge id)kCFBooleanTrue && s[field] != (__bridge id)kCFBooleanFalse) return NO;
    }
    if (!numberIn(s[@"days"], @[@1,@7,@30,@90,@180,@365,@0]) ||
        !numberIn(s[@"timeout"], @[@30,@60,@180]) ||
        ![@[@"paste",@"copy"] containsObject:s[@"primary"]] ||
        ![@[@"off",@"fast",@"accurate"] containsObject:s[@"ocr"]]) return NO;
    NSArray *excluded = s[@"excluded"];
    if (![excluded isKindOfClass:NSArray.class] || excluded.count > 256) return NO;
    for (NSString *app in excluded) {
        if (![app isKindOfClass:NSString.class] || !app.length || app.length > 255 ||
            [app rangeOfString:@"[^A-Za-z0-9._-]" options:NSRegularExpressionSearch].location != NSNotFound) return NO;
    }
    NSDictionary *keys = s[@"hotkeys"];
    if (![keys isKindOfClass:NSDictionary.class] || keys.count != 3) return NO;
    for (NSString *action in @[@"open",@"next",@"reset"]) {
        NSString *key = keys[action];
        if (![key isKindOfClass:NSString.class] || key.length > 40) return NO;
        if (key.length && [key rangeOfString:@"^(?=.*(?:Cmd|Ctrl|Opt)\\+)(?:(?:Cmd|Ctrl|Opt|Shift)\\+){1,4}(?:[A-Z0-9]|Space)\\z"
                                     options:NSRegularExpressionSearch].location == NSNotFound) return NO;
    }
    return YES;
}

static NSString *pngFor(NSDictionary *record) {
    return record[@"png"] ?: [record[@"payload"] firstObject][@"public.png"];
}

static NSDictionary *publicItem(NSDictionary *record, BOOL full) {
    NSMutableDictionary *item = [record mutableCopy];
    [item removeObjectForKey:@"payload"];
    [item removeObjectForKey:@"size"];
    if (full) {
        item[@"png"] = pngFor(record);
    } else {
        [item removeObjectForKey:@"png"];
        [item removeObjectForKey:@"ocr"];
        NSString *text = item[@"text"];
        if (text.length > 180) {
            // Do not split a surrogate pair when encoding the list as JSON.
            NSUInteger length = CFStringIsSurrogateHighCharacter([text characterAtIndex:179]) ? 179 : 180;
            item[@"text"] = [text substringToIndex:length];
        }
    }
    return item;
}

static BOOL containsQuery(NSDictionary *record, NSString *query) {
    if (!query.length) return YES;
    for (NSString *field in @[@"name",@"text",@"app",@"source",@"ocr"]) {
        if ([record[field] localizedCaseInsensitiveContainsString:query]) return YES;
    }
    return NO;
}

@implementation DKClipEngine {
    NSString *directory, *preferences, *warning, *loadError;
    NSDictionary *settings;
    NSMutableArray<NSDictionary *> *records;
    NSInteger change;
    NSTimeInterval lastPurge, lastPaste;
    NSUInteger cursor;
}

- (instancetype)initWithDirectory:(NSString *)path {
    if ((self = [super init])) {
        directory = [path stringByAppendingPathComponent:@"clipboard-history"];
        preferences = [path stringByAppendingPathComponent:@"clipboard-settings.json"];
        settings = defaultSettings();
    }
    return self;
}

- (BOOL)forget:(NSDictionary *)record error:(NSString **)error {
    if (!DKClipDelete(directory, record[@"id"], error)) return NO;
    [records removeObjectIdenticalTo:record];
    cursor = 0;
    return YES;
}

- (BOOL)purge:(NSString **)error {
    lastPurge = NSDate.date.timeIntervalSince1970;
    NSInteger days = [settings[@"days"] integerValue];
    if (!days) return YES;
    NSTimeInterval cutoff = (lastPurge - days * 86400) * 1000;
    for (NSDictionary *item in [records copy]) {
        if (![item[@"pinned"] boolValue] && [item[@"lastUsed"] doubleValue] < cutoff &&
            ![self forget:item error:error]) return NO;
    }
    return YES;
}

- (BOOL)load:(NSString **)error retry:(BOOL)retry {
    if (records) return YES;
    // Focus and search refresh the list. Never reopen a Keychain prompt for them.
    if (!loadError || retry) {
        records = [DKClipLoad(directory, error) mutableCopy];
        loadError = records ? nil : (*error ?: @"无法读取历史记录。");
    }
    if (loadError) {
        *error = loadError;
        return NO;
    }
    return [self purge:error];
}

- (void)start {
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:preferences options:0 error:&readError];
    if (!data && readError.code == NSFileReadNoSuchFileError &&
        ![NSFileManager.defaultManager fileExistsAtPath:directory]) return;
    NSDictionary *saved = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![saved isKindOfClass:NSDictionary.class] || !validSettings(saved)) {
        // Never use the default expiry to purge records whose policy is unknown.
        NSMutableDictionary *safe = [settings mutableCopy];
        safe[@"days"] = @0;
        settings = safe;
        warning = @"剪贴板设置无法读取，已停止记录和自动清理。请重新保存设置。";
        return;
    }
    settings = saved;
    if (![settings[@"enabled"] boolValue]) return;
    NSString *error = nil;
    if (![self load:&error retry:NO] || !DKClipSetHotkeys(settings[@"hotkeys"], &error)) {
        NSMutableDictionary *off = [settings mutableCopy];
        off[@"enabled"] = @NO;
        settings = off;
        if (!loadError) warning = error ?: @"无法恢复剪贴板历史。";
        return;
    }
    change = DKClipCount();
}

- (BOOL)configure:(NSDictionary *)patch error:(NSString **)error {
    NSMutableDictionary *next = [settings mutableCopy];
    [next addEntriesFromDictionary:patch];
    if (!validSettings(next)) { *error = @"剪贴板设置无效。"; return NO; }
    BOOL enabled = [next[@"enabled"] boolValue];
    if (enabled && ![self load:error retry:YES]) return NO;
    if (!DKClipSetHotkeys(enabled ? next[@"hotkeys"] : @{}, error)) return NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:next options:0 error:nil];
    if (![NSFileManager.defaultManager createDirectoryAtPath:preferences.stringByDeletingLastPathComponent
                               withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil] ||
        ![data writeToFile:preferences options:NSDataWritingAtomic error:nil]) {
        if (enabled) DKClipSetHotkeys([settings[@"enabled"] boolValue] ? settings[@"hotkeys"] : @{}, NULL);
        else settings = next;
        *error = @"剪贴板设置保存失败，请检查目录权限。";
        return NO;
    }
    settings = next;
    warning = nil;
    cursor = 0;
    // Only capture copies made after consent, including on resume.
    if (enabled) change = DKClipCount();
    if (records && ![self purge:error]) return NO;
    DKClipNotify();
    return YES;
}

- (NSDictionary *)find:(NSString *)identifier {
    for (NSDictionary *item in records) if ([item[@"id"] isEqual:identifier]) return item;
    return nil;
}

- (BOOL)save:(NSMutableDictionary *)item error:(NSString **)error {
    const NSUInteger limit = 96 * 1024 * 1024;
    [item removeObjectForKey:@"size"];
    NSUInteger size = [NSJSONSerialization dataWithJSONObject:item
                                            options:NSJSONWritingWithoutEscapingSlashes error:nil].length + 32;
    if (size > 32 * 1024 * 1024) { *error = @"单条记录过大。"; return NO; }
    item[@"size"] = @(size);
    NSDictionary *previous = [self find:item[@"id"]];
    NSUInteger total = size;
    for (NSDictionary *other in records) if (other != previous) total += [other[@"size"] unsignedIntegerValue];
    // An interrupted eviction may have left an over-budget library on disk.
    // Do not grow it beyond the reader's limit before the user frees space.
    if (total - size > limit) {
        *error = @"历史记录超出容量，请先释放空间。";
        return NO;
    }
    NSMutableArray *remove = [NSMutableArray array];
    for (NSDictionary *old in records.reverseObjectEnumerator) {
        if (total <= limit && records.count - (previous != nil) - remove.count < 500) break;
        if (old == previous || [old[@"pinned"] boolValue]) continue;
        [remove addObject:old];
        total -= [old[@"size"] unsignedIntegerValue];
    }
    if (total > limit || records.count - (previous != nil) - remove.count >= 500) {
        *error = @"固定记录已占满容量，请先取消固定或删除部分记录。";
        return NO;
    }
    // Keep the old history intact if encryption or the atomic write fails.
    if (!DKClipSave(directory, item, error)) return NO;
    if (previous) [records removeObjectIdenticalTo:previous];
    NSUInteger index = 0;
    while (index < records.count && [records[index][@"lastUsed"] compare:item[@"lastUsed"]] == NSOrderedDescending) index++;
    [records insertObject:[item copy] atIndex:index];
    for (NSDictionary *old in remove) if (![self forget:old error:error]) return NO;
    DKClipNotify();
    return YES;
}

- (void)poll {
    if (![settings[@"enabled"] boolValue]) return;
    NSString *error = nil;
    if (NSDate.date.timeIntervalSince1970 - lastPurge > 60) {
        NSUInteger old = records.count;
        if (![self purge:&error]) warning = error;
        if (old != records.count) DKClipNotify();
    }
    NSInteger current = DKClipCount();
    if (current == change) return;
    cursor = 0;
    change = current;
    NSMutableDictionary *item = [DKClipRead(settings[@"excluded"], [settings[@"allowRemote"] boolValue]) mutableCopy];
    if (!item || current != DKClipCount()) return;
    if ([item[@"png"] isEqual:[item[@"payload"] firstObject][@"public.png"]]) [item removeObjectForKey:@"png"];
    NSNumber *now = nowMS();
    item[@"id"] = NSUUID.UUID.UUIDString;
    item[@"name"] = @"";
    item[@"pinned"] = @NO;
    item[@"created"] = item[@"lastUsed"] = now;
    for (NSDictionary *old in records) {
        if ([old[@"kind"] isEqual:item[@"kind"]] && [old[@"text"] isEqual:item[@"text"]] &&
            [old[@"payload"] isEqual:item[@"payload"]]) {
            for (NSString *key in @[@"id",@"name",@"pinned",@"created",@"ocr"]) item[key] = old[key];
            break;
        }
    }
    if (![self save:item error:&error]) {
        warning = error ?: @"保存剪贴板记录失败。";
        DKClipNotify();
        return;
    }
    if (warning) { warning = nil; DKClipNotify(); }
    if (!item[@"ocr"] && [item[@"kind"] isEqual:@"image"] && ![settings[@"ocr"] isEqual:@"off"]) {
        [self scheduleRecognition:item];
    }
}

- (void)scheduleRecognition:(NSDictionary *)item {
    NSString *png = pngFor(item), *mode = settings[@"ocr"];
    if (!png) return;
    // Vision must not block observing the next copy. Only keep weak references
    // to queued images so deletion or clearing also drops pending work.
    __weak NSString *pending = png;
    NSString *identifier = item[@"id"];
    static dispatch_queue_t analysis;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ analysis = dispatch_queue_create("devkit.clipboard.vision", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(analysis, ^{
        @autoreleasepool {
            NSString *input = pending;
            if (!input) return;
            NSString *ignored = nil;
            NSString *result = DKClipRecognize(input, mode, &ignored);
            if (!result.length) return;
            dispatch_async(DKClipQueue(), ^{
                NSDictionary *old = [self find:identifier];
                if (!old || ![self->settings[@"enabled"] boolValue] || ![self->settings[@"ocr"] isEqual:mode] ||
                    ![pngFor(old) isEqual:input]) return;
                NSMutableDictionary *updated = [old mutableCopy];
                updated[@"ocr"] = result;
                NSString *failure = nil;
                if (![self save:updated error:&failure]) self->warning = failure;
            });
        }
    });
}

- (NSDictionary *)list:(NSDictionary *)request {
    NSString *query = [request[@"query"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *kind = request[@"kind"] ?: @"all";
    NSMutableArray *fixed = [NSMutableArray array], *others = [NSMutableArray array];
    for (NSDictionary *record in records) {
        BOOL pinned = [record[@"pinned"] boolValue];
        if (![kind isEqual:@"all"] && ![record[@"kind"] isEqual:kind] &&
            !(pinned && [kind isEqual:@"pinned"])) continue;
        if (containsQuery(record, query)) [(pinned ? fixed : others) addObject:publicItem(record, NO)];
    }
    [fixed addObjectsFromArray:others];
    int pid = DKClipTargetPID();
    NSString *target = DKClipTargetName();
    return @{@"supported":@YES, @"canPaste":@(DKClipPasteAccess(NO)), @"settings":settings, @"items":fixed, @"total":@(records.count),
             @"target":target ?: @"", @"targetPid":@(pid == DKClipTargetPID() ? pid : 0), @"error":loadError ?: warning ?: @""};
}

- (BOOL)use:(NSDictionary *)record format:(NSString *)format pasteTo:(NSNumber *)target
    sequential:(BOOL)sequential error:(NSString **)error {
    BOOL paste = target != nil;
    if (!format || [format isEqual:@"auto"]) {
        BOOL plain = paste && [settings[@"plain"] boolValue] && ![record[@"kind"] isEqual:@"file"] &&
                     [record[@"formats"] containsObject:@"plain"];
        format = plain ? @"plain" : @"original";
    }
    if (![record[@"formats"] containsObject:format]) { *error = @"此记录没有所选格式。"; return NO; }
    BOOL newline = sequential && [settings[@"newline"] boolValue] &&
                   ![record[@"kind"] isEqual:@"file"] && ![record[@"kind"] isEqual:@"image"];
    NSInteger written = DKClipWrite(record, format, newline);
    if (written < 0) { *error = @"无法写入剪贴板。"; return NO; }
    change = written;
    if (paste && !DKClipPaste(target.intValue, written, error)) return NO;
    if (!sequential) {
        cursor = 0;
        if ([settings[@"reorder"] boolValue]) {
            NSMutableDictionary *updated = [record mutableCopy];
            updated[@"lastUsed"] = nowMS();
            // The paste already happened. A save failure must not invite a second paste.
            NSString *failure = nil;
            if (![self save:updated error:&failure]) { warning = failure; DKClipNotify(); }
        }
    }
    return YES;
}

- (NSDictionary *)handle:(NSDictionary *)request error:(NSString **)error {
    NSString *op = request[@"op"];
    if ([op isEqual:@"requestPasteAccess"]) return @{@"canPaste":@(DKClipPasteAccess(YES))};
    if ([op isEqual:@"configure"] || [op isEqual:@"deactivate"]) {
        NSDictionary *patch = [op isEqual:@"deactivate"] ? @{@"enabled":@NO} : request[@"settings"];
        if (![patch isKindOfClass:NSDictionary.class]) { *error = @"缺少剪贴板设置。"; return nil; }
        return [self configure:patch error:error] ? @{} : nil;
    }
    if ([op isEqual:@"reset"]) { cursor = 0; return @{}; }
    BOOL retry = [op isEqual:@"list"] && request[@"retry"] == (__bridge id)kCFBooleanTrue;
    if (![self load:error retry:retry]) {
        if (![op isEqual:@"list"]) return nil;
        if (!loadError) warning = *error ?: @"无法读取历史记录。";
        *error = nil;
    }
    if ([op isEqual:@"list"]) {
        if (records && NSDate.date.timeIntervalSince1970 - lastPurge > 60) {
            NSString *failure = nil;
            if (![self purge:&failure]) warning = failure;
        }
        if (request[@"query"] && ![request[@"query"] isKindOfClass:NSString.class]) {
            *error = @"无效的搜索条件。";
            return nil;
        }
        return [self list:request];
    }
    if ([op isEqual:@"clear"]) {
        NSNumber *minutes = request[@"minutes"];
        id includePinned = request[@"includePinned"];
        if (!numberIn(minutes, @[@0,@5,@15,@30,@60,@1440]) ||
            (includePinned != (__bridge id)kCFBooleanFalse && includePinned != (__bridge id)kCFBooleanTrue)) {
            *error = @"请选择要删除的时间范围。";
            return nil;
        }
        long long cutoff = minutes.integerValue ? nowMS().longLongValue - minutes.integerValue * 60000 : 0;
        for (NSDictionary *record in [records copy]) {
            if (!([record[@"pinned"] boolValue] && ![includePinned boolValue]) &&
                [record[@"lastUsed"] longLongValue] >= cutoff && ![self forget:record error:error]) {
                DKClipNotify();
                return nil;
            }
        }
        DKClipNotify();
        return @{};
    }
    NSNumber *target = [request[@"targetPid"] isKindOfClass:NSNumber.class] ? request[@"targetPid"] : @0;
    if ([op isEqual:@"next"]) {
        [self poll];
        if (!records.count) { *error = @"还没有可粘贴的记录。"; return nil; }
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - lastPaste >= [settings[@"timeout"] doubleValue]) cursor = 0;
        if (cursor >= records.count) { *error = @"已粘贴到最后一项，请重置顺序。"; return nil; }
        if (![self use:records[cursor] format:@"auto" pasteTo:target sequential:YES error:error]) return nil;
        lastPaste = now;
        cursor++;
        return @{};
    }
    NSDictionary *record = [self find:request[@"id"]];
    if (!record) { *error = @"找不到这条剪贴板记录。"; return nil; }
    if ([op isEqual:@"detail"]) return publicItem(record, YES);
    if ([op isEqual:@"delete"]) {
        if (![self forget:record error:error]) return nil;
        DKClipNotify();
        return @{};
    }
    if ([op isEqual:@"copy"] || [op isEqual:@"paste"]) {
        return [self use:record format:request[@"format"] pasteTo:([op isEqual:@"paste"] ? target : nil)
                    sequential:NO error:error] ? @{} : nil;
    }
    if ([op isEqual:@"share"]) return DKClipShare(record, error) ? @{} : nil;
    NSMutableDictionary *item = [record mutableCopy];
    if ([op isEqual:@"recognize"]) {
        NSString *mode = request[@"mode"];
        NSString *png = pngFor(record);
        if (!png || ![@[@"qr",@"fast",@"accurate"] containsObject:mode]) {
            *error = @"请选择可识别的图片。";
            return nil;
        }
        NSInteger before = DKClipCount();
        NSString *text = DKClipRecognize(png, mode, error);
        if (!text.length) return nil;
        if (DKClipCount() != before) {
            [self poll];
            *error = @"识别期间剪贴板已变化，已保留新复制的内容。";
            return nil;
        }
        NSInteger written = DKClipWrite(@{@"text":text}, @"plain", NO);
        if (written < 0) { *error = @"已识别，复制失败。"; return nil; }
        change = written;
        cursor = 0;
        if (![mode isEqual:@"qr"]) {
            item[@"ocr"] = text;
            NSString *failure = nil;
            if (![self save:item error:&failure]) { warning = failure; DKClipNotify(); }
        }
        return @{@"text":text};
    }
    if ([op isEqual:@"pin"]) {
        item[@"pinned"] = @(![record[@"pinned"] boolValue]);
    } else if ([op isEqual:@"rename"]) {
        NSString *name = request[@"name"];
        if (![name isKindOfClass:NSString.class] || name.length > 256) {
            *error = @"名称最多 256 个字符。";
            return nil;
        }
        item[@"name"] = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    } else if ([op isEqual:@"edit"]) {
        NSString *text = request[@"text"];
        if (![text isKindOfClass:NSString.class] || !text.length || [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 1024 * 1024 ||
            [@[@"file",@"image"] containsObject:record[@"kind"]]) {
            *error = @"只可编辑非空文本，最大 1 MiB。";
            return nil;
        }
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
        item[@"text"] = text;
        item[@"kind"] = @"text";
        item[@"count"] = @1;
        item[@"bytes"] = @(data.length);
        item[@"formats"] = @[@"original",@"plain"];
        item[@"payload"] = @[@{@"public.utf8-plain-text":[data base64EncodedStringWithOptions:0]}];
        [item removeObjectsForKeys:@[@"png",@"ocr",@"width",@"height"]];
    } else { *error = @"未知的剪贴板操作。"; return nil; }
    return [self save:item error:error] ? @{} : nil;
}

- (BOOL)enabled { return [settings[@"enabled"] boolValue]; }
@end

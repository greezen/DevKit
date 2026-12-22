#import "../../src-tauri/src/history/engine.m"
#include <assert.h>

// Exercise the real engine with a private settings directory. All pasteboard,
// keychain, hotkey, application and UI boundaries are in-memory substitutes.
static NSMutableArray<NSDictionary *> *saved;
static NSDictionary *mockRead, *shortcuts, *written;
static NSArray *exclusions;
static BOOL allowRemoteRead, appendNewline;
static BOOL copyDuringRecognition;
static NSInteger mockCount, reads, pastes;
static NSInteger loadAttempts;
static NSString *loadFailure;

NSInteger DKClipCount(void) { return mockCount; }
NSDictionary *DKClipRead(NSArray<NSString *> *excluded, BOOL allowRemote) {
    reads++;
    exclusions = [excluded copy];
    allowRemoteRead = allowRemote;
    return mockRead;
}
NSInteger DKClipWrite(NSDictionary *record, NSString *format, BOOL newline) {
    assert(format.length);
    written = record;
    appendNewline = newline;
    return ++mockCount;
}
int DKClipTargetPID(void) { return 42; }
BOOL DKClipPasteAccess(BOOL prompt) { return prompt; }
BOOL DKClipPaste(int expectedPID, NSInteger expectedChange, NSString **error) {
    assert(expectedPID == 42 && expectedChange == mockCount);
    (void)error;
    pastes++;
    return YES;
}
BOOL DKClipSetHotkeys(NSDictionary *hotkeys, NSString **error) {
    (void)error;
    shortcuts = [hotkeys copy];
    return YES;
}
void DKClipObserveApps(void) {}
void DKClipStopObserving(void) {}
void DKClipNotify(void) {}
void DKClipShortcut(NSString *action) { (void)action; }
NSString *DKClipTargetName(void) { return @"Test"; }
BOOL DKClipShare(NSDictionary *record, NSString **error) {
    (void)record; (void)error;
    return NO;
}
NSString *DKClipRecognize(NSString *png, NSString *mode, NSString **error) {
    (void)png; (void)mode; (void)error;
    if (copyDuringRecognition) ++mockCount;
    return @"Recognized";
}

NSArray<NSDictionary *> *DKClipLoad(NSString *directory, NSString **error) {
    (void)directory;
    loadAttempts++;
    if (loadFailure) {
        *error = loadFailure;
        return nil;
    }
    return [saved sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"lastUsed" ascending:NO]]];
}
BOOL DKClipDelete(NSString *directory, NSString *identifier, NSString **error) {
    (void)directory; (void)error;
    [saved filterUsingPredicate:[NSPredicate predicateWithFormat:@"id != %@", identifier]];
    return YES;
}
BOOL DKClipSave(NSString *directory, NSDictionary *record, NSString **error) {
    DKClipDelete(directory, record[@"id"], error);
    [saved insertObject:[record copy] atIndex:0];
    return YES;
}

static DKClipEngine *engine;
static NSDictionary *request(NSDictionary *params) {
    NSString *error = nil;
    NSDictionary *result = [engine handle:params error:&error];
    assert(result && !error);
    return result;
}
static void rejected(NSDictionary *params) {
    NSString *error = nil;
    assert(![engine handle:params error:&error] && error.length);
}
static NSDictionary *list(void) {
    return request(@{@"op":@"list", @"query":@"", @"kind":@"all"});
}
static void configure(NSDictionary *patch) {
    request(@{@"op":@"configure", @"settings":patch});
}
static NSDictionary *syntheticText(NSString *text) {
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    return @{@"kind":@"text", @"text":text, @"source":@"com.test", @"app":@"Test",
             @"payload":@[@{@"public.utf8-plain-text":[bytes base64EncodedStringWithOptions:0]}],
             @"formats":@[@"original", @"plain"], @"count":@1, @"bytes":@(bytes.length)};
}
static void capture(NSString *text) {
    mockRead = syntheticText(text);
    mockCount++;
    [engine poll];
}

static void testCapture(void) {
    assert([list()[@"settings"][@"enabled"] isEqual:@NO]);
    capture(@"before opt-in");
    assert(!reads && !saved.count);
    configure(@{@"enabled":@YES, @"excluded":@[@"app.example"],
                @"hotkeys":@{@"open":@"Ctrl+Shift+V", @"next":@"", @"reset":@""}});
    [engine poll];
    assert(!reads && !saved.count && [shortcuts[@"open"] isEqual:@"Ctrl+Shift+V"]);
    capture(@"alpha");
    [engine poll];
    assert(reads == 1 && !allowRemoteRead && [exclusions containsObject:@"app.example"]);
    NSString *first = list()[@"items"][0][@"id"];
    request(@{@"op":@"pin", @"id":first});
    request(@{@"op":@"rename", @"id":first, @"name":@"Pinned Name"});
    configure(@{@"allowRemote":@YES});
    capture(@"alpha");
    assert(allowRemoteRead && saved.count == 1);
    NSString *prefix = [@"文" stringByPaddingToLength:210 withString:@"文" startingAtIndex:0];
    NSString *full = [prefix stringByAppendingString:@"SearchTail"];
    capture(full);
    NSArray *items = list()[@"items"];
    assert(items.count == 2 && [items[0][@"id"] isEqual:first] && [items[0][@"pinned"] boolValue]);
    assert(!items[0][@"payload"] && [items[1][@"text"] length] <= 180);
    NSDictionary *filtered = request(@{@"op":@"list", @"query":@"searchtail", @"kind":@"text"});
    assert([filtered[@"total"] integerValue] == 2 && [filtered[@"items"] count] == 1);
    NSString *second = filtered[@"items"][0][@"id"];
    NSDictionary *detail = request(@{@"op":@"detail", @"id":second});
    assert([detail[@"text"] isEqual:full] && !detail[@"payload"]);
    filtered = request(@{@"op":@"list", @"query":@"pinned name", @"kind":@"pinned"});
    assert([filtered[@"items"] count] == 1 && [filtered[@"items"][0][@"id"] isEqual:first]);
    request(@{@"op":@"edit", @"id":second, @"text":@"edited"});
    request(@{@"op":@"copy", @"id":second, @"format":@"plain"});
    assert(!pastes && [written[@"text"] isEqual:@"edited"]);
    NSInteger before = reads;
    [engine poll];
    assert(reads == before && saved.count == 2); // Don't record our own write.
}

static void testSequence(void) {
    request(@{@"op":@"clear", @"minutes":@5, @"includePinned":@NO});
    assert(saved.count == 1 && [saved[0][@"pinned"] boolValue]);
    request(@{@"op":@"clear", @"minutes":@0, @"includePinned":@YES});
    assert(!saved.count);
    capture(@"older");
    capture(@"newer");
    request(@{@"op":@"next", @"targetPid":@42});
    assert([written[@"text"] isEqual:@"newer"] && appendNewline);
    [engine poll];
    request(@{@"op":@"next", @"targetPid":@42});
    assert([written[@"text"] isEqual:@"older"] && pastes == 2);
    request(@{@"op":@"reset"});
    request(@{@"op":@"next", @"targetPid":@42});
    assert([written[@"text"] isEqual:@"newer"]);
    capture(@"new sequence");
    request(@{@"op":@"next", @"targetPid":@42});
    assert([written[@"text"] isEqual:@"new sequence"] && pastes == 4);
}

static void testImageProjection(void) {
    NSString *png = @"ZmFrZQ==";
    mockRead = @{@"kind":@"image", @"text":@"", @"source":@"com.test", @"app":@"Test",
                 @"payload":@[@{@"public.png":png}], @"png":png, @"width":@1, @"height":@1,
                 @"formats":@[@"original", @"png"], @"count":@1, @"bytes":@4};
    mockCount++;
    [engine poll];
    NSDictionary *images = request(@{@"op":@"list", @"kind":@"image", @"query":@"Test"});
    assert([images[@"items"] count] == 1);
    NSDictionary *image = images[@"items"][0];
    assert(!image[@"payload"] && !image[@"png"]);
    NSDictionary *detail = request(@{@"op":@"detail", @"id":image[@"id"]});
    assert(!detail[@"payload"] && [detail[@"png"] isEqual:png]);
    copyDuringRecognition = YES;
    mockRead = syntheticText(@"copied while recognizing");
    NSDictionary *priorWrite = written;
    rejected(@{@"op":@"recognize", @"id":image[@"id"], @"mode":@"accurate"});
    assert(written == priorWrite && [saved[0][@"text"] isEqual:@"copied while recognizing"]);
    request(@{@"op":@"delete", @"id":saved[0][@"id"]});
    copyDuringRecognition = NO;
    request(@{@"op":@"recognize", @"id":image[@"id"], @"mode":@"accurate"});
    assert([written[@"text"] isEqual:@"Recognized"]);
    images = request(@{@"op":@"list", @"kind":@"image", @"query":@"recognized"});
    assert([images[@"items"] count] == 1 && !images[@"items"][0][@"ocr"]);
    request(@{@"op":@"delete", @"id":image[@"id"]});
}

static void testRestart(NSString *directory) {
    NSDictionary *settings = list()[@"settings"];
    rejected(@{@"op":@"clear", @"minutes":@NO, @"includePinned":@YES});
    for (NSDictionary *bad in @[@{@"enabled":@"true"}, @{@"days":@2}, @{@"days":@NO}, @{@"timeout":@0},
                                  @{@"ocr":@"unknown"}, @{@"excluded":@[@1]}]) {
        rejected(@{@"op":@"configure", @"settings":bad});
        assert([list()[@"settings"] isEqual:settings]);
    }
    NSInteger before = reads;
    engine = [[DKClipEngine alloc] initWithDirectory:directory];
    [engine start];
    [engine poll];
    NSDictionary *state = list();
    assert([state[@"canPaste"] isEqual:@NO]);
    assert([request(@{@"op":@"requestPasteAccess"})[@"canPaste"] isEqual:@YES]);
    assert(reads == before && [state[@"settings"] isEqual:settings] && [state[@"items"] count] == 3);
    NSString *identifier = state[@"items"][0][@"id"];
    request(@{@"op":@"delete", @"id":identifier});
    rejected(@{@"op":@"detail", @"id":identifier});
    assert(saved.count == 2);
    request(@{@"op":@"deactivate"});
    capture(@"while paused");
    assert(![list()[@"settings"][@"enabled"] boolValue] && ![shortcuts[@"open"] length]);
    configure(@{@"enabled":@YES});
    [engine poll];
    assert(reads == before && saved.count == 2);
}

static void testLoadRetry(NSString *directory) {
    NSDictionary *retry = @{@"op":@"list", @"retry":@YES};
    shortcuts = nil;
    loadAttempts = 0;
    loadFailure = @"Keychain denied";
    engine = [[DKClipEngine alloc] initWithDirectory:directory];
    [engine start];
    assert(!engine.enabled && loadAttempts == 1);
    assert([list()[@"error"] isEqual:loadFailure]);
    assert([request(@{@"op":@"list", @"retry":@NO})[@"error"] isEqual:loadFailure]);
    assert([request(@{@"op":@"list", @"retry":@1})[@"error"] isEqual:loadFailure]);
    rejected(@{@"op":@"detail", @"id":saved[0][@"id"], @"retry":@YES});
    assert(loadAttempts == 1);

    loadFailure = @"Keychain locked";
    assert([request(retry)[@"error"] isEqual:loadFailure]);
    assert([list()[@"error"] isEqual:loadFailure] && loadAttempts == 2);
    loadFailure = nil;
    NSDictionary *restored = request(retry);
    assert(![restored[@"error"] length] && [restored[@"items"] count] == saved.count);
    assert(!engine.enabled && !shortcuts.count);
    NSInteger before = reads;
    capture(@"must not resume automatically");
    assert(reads == before && ![list()[@"error"] length] && loadAttempts == 3);

    // A paused engine loads on first view. Enabling recording can retry that failure.
    configure(@{@"enabled":@NO});
    engine = [[DKClipEngine alloc] initWithDirectory:directory];
    [engine start];
    loadFailure = @"Keychain denied";
    assert([list()[@"error"] isEqual:loadFailure] && loadAttempts == 4);
    configure(@{@"plain":@YES});
    assert([list()[@"error"] isEqual:loadFailure] && loadAttempts == 4);
    rejected(@{@"op":@"configure", @"settings":@{@"enabled":@YES}});
    assert(!engine.enabled && [list()[@"error"] isEqual:loadFailure] && loadAttempts == 5);
    loadFailure = nil;
    configure(@{@"enabled":@YES});
    assert(engine.enabled && ![list()[@"error"] length] && loadAttempts == 6);
}

static void testRetention(NSString *directory) {
    // Seed the mock store with an old pinned item, an expired unpinned item,
    // an older survivor and a fresh copy. No sleeps or system clock changes.
    [saved removeAllObjects];
    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    for (NSNumber *ageMinutes in @[@12000, @11999, @20, @1]) {
        NSMutableDictionary *record = [syntheticText(ageMinutes.stringValue) mutableCopy];
        record[@"id"] = NSUUID.UUID.UUIDString;
        record[@"pinned"] = @(ageMinutes.intValue == 12000);
        record[@"created"] = record[@"lastUsed"] = @(now - ageMinutes.longLongValue * 60000);
        record[@"name"] = ageMinutes.stringValue;
        [saved addObject:record];
    }
    engine = [[DKClipEngine alloc] initWithDirectory:directory];
    [engine start];
    NSArray *items = list()[@"items"];
    assert(items.count == 3 && [items[0][@"name"] isEqual:@"12000"]);
    request(@{@"op":@"clear", @"minutes":@5, @"includePinned":@YES});
    items = list()[@"items"];
    assert(items.count == 2 && [items[1][@"name"] isEqual:@"20"]);
    // A broken settings file must not change a user's retention to seven days.
    NSMutableDictionary *old = [saved[0] mutableCopy];
    old[@"id"] = NSUUID.UUID.UUIDString;
    old[@"pinned"] = @NO;
    old[@"lastUsed"] = @(now - 30LL * 86400000);
    [saved addObject:old];
    NSString *preferences = [directory stringByAppendingPathComponent:@"clipboard-settings.json"];
    assert([@"{" writeToFile:preferences atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    engine = [[DKClipEngine alloc] initWithDirectory:directory];
    [engine start];
    loadFailure = @"Keychain denied";
    assert(!engine.enabled && [list()[@"error"] isEqual:loadFailure] && saved.count == 3);
    loadFailure = nil;
    NSDictionary *restored = request(@{@"op":@"list", @"retry":@YES});
    assert([restored[@"items"] count] == 3 && [restored[@"error"] containsString:@"设置"]);
}

int main(void) {
    @autoreleasepool {
        NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        saved = [NSMutableArray array];
        engine = [[DKClipEngine alloc] initWithDirectory:directory];
        [engine start];
        testCapture();
        testSequence();
        testImageProjection();
        testRestart(directory);
        testLoadRetry(directory);
        testRetention(directory);
        assert([NSFileManager.defaultManager removeItemAtPath:directory error:NULL]);
    }
}

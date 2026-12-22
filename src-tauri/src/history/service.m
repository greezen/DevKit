#import "history.h"
#include <stdatomic.h>

static DKClipEngine *engine;
static dispatch_source_t timer;
static atomic_bool stopped;
static void (*signalApp)(int, const char *);

void DKClipNotify(void) {
    if (!atomic_load(&stopped)) signalApp(0, NULL);
}

void DKClipPanelClosed(void) {
    if (!atomic_load(&stopped)) signalApp(3, NULL);
}

// Never wait for this queue on the main thread. Hotkeys, sharing and paste
// restoration all need a responsive main run loop.
static void updateWatching(void) {
    if (!engine.enabled) {
        if (timer) {
            dispatch_source_cancel(timer);
            timer = nil;
            // Pausing capture releases hotkeys in configure, but existing
            // entries still need the previous application for manual selection.
            dispatch_async(dispatch_get_main_queue(), ^{ DKClipWatchSource(NO); });
        }
        return;
    }
    if (timer || atomic_load(&stopped)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!atomic_load(&stopped)) { DKClipObserveApps(); DKClipWatchSource(YES); }
    });
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, DKClipQueue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC),
                              300 * NSEC_PER_MSEC, 40 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        @autoreleasepool {
            if (!atomic_load(&stopped)) [engine poll];
        }
    });
    dispatch_resume(timer);
}

void DKClipShortcut(NSString *action) {
    int target = [action isEqual:@"next"] ? DKClipTargetPID() : 0;
    dispatch_async(DKClipQueue(), ^{
        @autoreleasepool {
            if (!engine.enabled || atomic_load(&stopped)) return;
            if ([action isEqual:@"open"]) {
                // A quick Copy → Open can arrive before the timer. Read it
                // while the source application is still in the foreground.
                [engine poll];
                signalApp(1, NULL);
                return;
            }
            NSString *error = nil;
            if (![engine handle:@{@"op":action, @"targetPid":@(target)} error:&error]) signalApp(2, error.UTF8String);
            else if ([action isEqual:@"reset"]) signalApp(2, "已重置粘贴顺序");
        }
    });
}

void dk_history_init(const char *path, void (*callback)(int, const char *)) {
    NSString *directory = [NSString stringWithUTF8String:path];
    signalApp = callback;
    dispatch_async(DKClipQueue(), ^{
        @autoreleasepool {
            engine = [[DKClipEngine alloc] initWithDirectory:directory];
            [engine start];
            updateWatching();
        }
    });
}

void dk_history_stop(void) {
    atomic_store(&stopped, true);
    DKClipWatchSource(NO);
    DKClipStopObserving();
    dispatch_async(DKClipQueue(), ^{ if (timer) dispatch_source_cancel(timer); });
}

// The Rust worker frees the result and never exposes an arbitrary file or
// pasteboard payload over IPC. Only the local toolbox and history windows have this capability.
char *dk_history_request(const uint8_t *bytes, size_t length) {
    __block char *reply = NULL;
    dispatch_sync(DKClipQueue(), ^{
        @autoreleasepool {
            if (!engine || atomic_load(&stopped)) return;
            NSData *data = [NSData dataWithBytesNoCopy:(void *)bytes length:length freeWhenDone:NO];
            NSDictionary *params = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![params isKindOfClass:NSDictionary.class]) return;
            NSString *error = nil;
            NSDictionary *result = [engine handle:params error:&error];
            if ([params[@"op"] isEqual:@"configure"] || [params[@"op"] isEqual:@"deactivate"]) updateWatching();
            if ([params[@"op"] isEqual:@"deactivate"]) {
                dispatch_async(dispatch_get_main_queue(), ^{ DKClipDismissPanel(NO); DKClipStopObserving(); });
            } else if (!engine.enabled && [params[@"op"] isEqual:@"list"] && [result[@"total"] integerValue]) {
                dispatch_async(dispatch_get_main_queue(), ^{ if (!atomic_load(&stopped)) DKClipObserveApps(); });
            }
            NSDictionary *response = result ? @{@"data":result} : @{@"error":error ?: @"无法完成剪贴板操作。"};
            NSData *encoded = [NSJSONSerialization dataWithJSONObject:response
                                                     options:NSJSONWritingWithoutEscapingSlashes error:nil];
            if (encoded) reply = strndup(encoded.bytes, encoded.length);
        }
    });
    return reply;
}

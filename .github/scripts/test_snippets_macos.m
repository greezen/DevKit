#import "../../src-tauri/src/expansion/macos.m"
#include <assert.h>

// Exercise the same decoder as the listen-only callback using private, unposted events.
static CGEventRef makeKey(CGKeyCode code, CGEventFlags flags, NSString *characters) {
    CGEventRef event = CGEventCreate(NULL);
    assert(event);
    CGEventSetType(event, kCGEventKeyDown);
    CGEventSetIntegerValueField(event, kCGKeyboardEventKeycode, code);
    CGEventSetFlags(event, flags);
    if (characters) {
        UniChar buffer[8];
        assert(characters.length <= 8);
        [characters getCharacters:buffer range:NSMakeRange(0, characters.length)];
        CGEventKeyboardSetUnicodeString(event, characters.length, buffer);
    }
    return event;
}

static void expectKey(CGKeyCode code, CGEventFlags flags, NSString *characters, bool tracking, int expected) {
    CGEventRef event = makeKey(code, flags, characters);
    assert(candidateKey(event, tracking) == expected);
    CFRelease(event);
}

static void checkKeyboardLayout(void) {
    // Find the colon on the layout of this runner without changing its input source.
    for (CGKeyCode code = 0; code < 128; ++code) {
        const CGEventFlags flags[] = {0, kCGEventFlagMaskShift};
        for (size_t i = 0; i < 2; ++i) {
            CGEventRef event = makeKey(code, flags[i], nil);
            bool colon = [[NSEvent eventWithCGEvent:event].characters isEqualToString:@":"];
            if (colon) assert(candidateKey(event, false) == ':');
            CFRelease(event);
            if (colon) return;
        }
    }
    fprintf(stderr, "The test keyboard layout must support ':' without Option or Control.\n");
    abort();
}

int main(void) {
    @autoreleasepool {
        NSThread *worker = [[NSThread alloc] initWithBlock:^{
            @autoreleasepool {
                assert(!NSThread.isMainThread);
                checkKeyboardLayout();
                expectKey(kVK_ANSI_A, 0, @":", false, ':');
                expectKey(kVK_ANSI_A, 0, @"a", false, -1);
                expectKey(kVK_ANSI_A, 0, @"a", true, 'a');
                expectKey(kVK_ANSI_A, kCGEventFlagMaskShift, @"A", true, 'A');
                expectKey(kVK_ANSI_A, 0, @"：", false, -1);
                expectKey(kVK_ANSI_A, 0, @"中", true, -1);
                expectKey(kVK_ANSI_A, 0, @":a", true, -1);
                expectKey(kVK_Delete, 0, nil, true, -2);
                expectKey(kVK_Delete, 0, nil, false, -1);
                expectKey(kVK_ANSI_Semicolon, kCGEventFlagMaskControl, @":", true, -1);
                expectKey(kVK_ANSI_Semicolon, kCGEventFlagMaskAlternate, @":", true, -1);
                expectKey(kVK_ANSI_Semicolon, kCGEventFlagMaskCommand, @":", true, -1);
            }
        }];
        [worker start];
        while (!worker.finished) {
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
        puts("macOS background keyboard decoding passed.");
    }
    return 0;
}

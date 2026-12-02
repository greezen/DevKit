#import <WebKit/WebKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <assert.h>

static WKWebView *view;

// Feed the production CGEvents to the real WebKit input handler in our own hidden window.
// This exercises browser editing and DOM events without posting keys to the desktop.
static void postToTestView(pid_t pid, CGEventRef event) {
    assert(pid == getpid() && view && !view.window.isVisible);
    NSEvent *key = [NSEvent eventWithCGEvent:event];
    if (key.type == NSEventTypeKeyDown) [view keyDown:key];
    else [view keyUp:key];
}
#define CGEventPostToPid postToTestView
#import "../../src-tauri/src/expansion/macos.m"

static id evaluate(NSString *script) {
    __block id result;
    __block bool finished = false;
    [view evaluateJavaScript:script completionHandler:^(id value, NSError *error) {
        if (error) { fprintf(stderr, "%s\n", error.localizedDescription.UTF8String); exit(1); }
        result = value;
        finished = true;
    }];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!finished && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert(finished);
    return result;
}

static void waitForValue(NSString *script, id expected) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    id actual;
    do {
        actual = evaluate(script);
        if ([actual isEqual:expected]) return;
    } while (deadline.timeIntervalSinceNow > 0);
    fprintf(stderr, "Expected %s, got %s\n", [expected description].UTF8String, [actual description].UTF8String);
    exit(1);
}

static bool valid(void *unused) { (void)unused; return true; }

int main(void) {
    @autoreleasepool {
        [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 600, 400)
            styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        view = [[WKWebView alloc] initWithFrame:window.contentView.bounds configuration:config];
        window.contentView = view;
        [window makeFirstResponder:view];
        [view loadHTMLString:@"<form><input id='single'><button>Submit</button></form>"
              "<textarea id='multi'></textarea><div id='rich' contenteditable></div>"
              "<script>window.submits=0;onsubmit=e=>{e.preventDefault();window.submits++};"
              "window.model='';oninput=e=>{if(e.isTrusted)window.model=e.target.value??e.target.innerText};</script>"
              baseURL:nil];
        waitForValue(@"!!document.querySelector('textarea')", @YES);
        CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStatePrivate);
        assert(source);
        for (NSString *field in @[@"single", @"multi", @"rich"]) {
            evaluate([NSString stringWithFormat:@"{const e=document.getElementById('%@'); e.focus(); "
                "if(e.isContentEditable){e.textContent='前尾';getSelection().collapse(e.firstChild,1)} "
                "else{e.value='前尾';e.setSelectionRange(1,1)} window.model=''}", field]);
            NSString *trigger = [field isEqual:@"single"] ? @":ttt" : [field isEqual:@"multi"] ? @"：ｔｔｔ" : @":ｔtｔ";
            for (NSUInteger i = 0; i < trigger.length; ++i) {
                UniChar unit = [trigger characterAtIndex:i];
                assert(postKey(getpid(), source, i == 0 ? kVK_ANSI_Semicolon : kVK_ANSI_T, &unit, 1, 0));
                waitForValue(@"window.model", [NSString stringWithFormat:@"前%@尾", [trigger substringToIndex:i + 1]]);
            }
            bool single = [field isEqual:@"single"];
            NSString *body = @"\t\n第一行中文🙂\r\n\r下一行";
            NSString *result = single ? @"\t第一行中文🙂下一行" : @"\t\n第一行中文🙂\n\n下一行";
            WebInput input = { single ? SingleLineWebControl : MultilineWebControl, AppKitLiteralTab };
            assert(replaceWithKeys(getpid(), trigger.length, body, input, NULL, valid) == 0);
            NSString *expected = [NSString stringWithFormat:@"前%@尾", result];
            waitForValue(@"window.model", expected);
            waitForValue(@"document.activeElement.value??document.activeElement.innerText", expected);
            waitForValue(@"document.activeElement.id", field);
            waitForValue(@"window.submits", @0);
            // The next typed character must land after the expansion and before the original suffix.
            const UniChar marker = '!';
            assert(postKey(getpid(), source, kVK_ANSI_1, &marker, 1, 0));
            waitForValue(@"window.model", [NSString stringWithFormat:@"前%@!尾", result]);
        }
        CFRelease(source);
        puts("WebKit input, textarea and contenteditable updated their DOM value and trusted input model.");
    }
    return 0;
}

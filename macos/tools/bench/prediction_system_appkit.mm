// Integration with the registered IMK server. Events go only to this fixture's
// own NSTextViews, through AppKit's normal keyDown and text input context.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#include <cstdio>
#include <initializer_list>

static void drain(NSTimeInterval seconds) {
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:seconds];
    while(end.timeIntervalSinceNow>0) {
        NSEvent *event=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end
            inMode:NSDefaultRunLoopMode dequeue:YES];
        if(event) [NSApp sendEvent:event];
    }
}
static void keys(NSTextView *field, std::initializer_list<CGKeyCode> codes) {
    CGEventSourceRef source=CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    for(CGKeyCode code:codes) {
        CGEventRef event=CGEventCreateKeyboardEvent(source,code,true);
        [field keyDown:[NSEvent eventWithCGEvent:event]];
        CFRelease(event);
        drain(.12);
    }
    CFRelease(source);
}
static bool expect(NSTextView *field, NSString *expected, const char *operation) {
    if([field.string isEqual:expected]) return true;
    std::fprintf(stderr,"%s: expected %s, got %s\n",operation,expected.UTF8String,field.string.UTF8String);
    return false;
}
int main() { @autoreleasepool {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSApp finishLaunching];
    NSWindow *window=[[NSWindow alloc] initWithContentRect:NSMakeRect(100,100,440,240)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    window.title=@"言泉系统输入验证";
    auto fieldAt=[&](CGFloat y) {
        NSTextView *field=[[NSTextView alloc] initWithFrame:NSMakeRect(0,y,440,75)];
        field.automaticTextReplacementEnabled=NO;
        field.automaticSpellingCorrectionEnabled=NO;
        [window.contentView addSubview:field];
        return field;
    };
    NSTextView *first=fieldAt(160), *second=fieldAt(80), *third=fieldAt(0);
    [window makeKeyAndOrderFront:nil];
    [window makeFirstResponder:first];
    [NSApp activateIgnoringOtherApps:YES];
    drain(.3);
    NSString *source=@"com.hustmobile.inputmethod.Cassotis";
    if(![first.inputContext.selectedKeyboardInputSource isEqual:source]) {
        std::fprintf(stderr,"Select the installed Cassotis input source before running the system fixture.\n");
        return 2;
    }
    auto effort=[](NSTextView *field) {
        keys(field,{kVK_ANSI_N,kVK_ANSI_U,kVK_ANSI_L,kVK_ANSI_I});
        bool composing=field.hasMarkedText;
        keys(field,{kVK_Space});
        return composing && expect(field,@"努力","pinyin selection");
    };
    if(!effort(first)) return 1;
    keys(first,{kVK_DownArrow,kVK_Return,kVK_DownArrow,kVK_Return});
    if(!expect(first,@"努力学习方法","two system IMK selections")) return 1;
    [window makeFirstResponder:second]; drain(.3);
    if(!effort(second)) return 1;
    keys(second,{kVK_ANSI_M,kVK_ANSI_I,kVK_ANSI_N,kVK_ANSI_G,kVK_ANSI_T,kVK_ANSI_I,kVK_ANSI_A,kVK_ANSI_N,kVK_Space});
    if(!expect(second,@"努力明天","ignore suggestions and type")) return 1;
    [window makeFirstResponder:third]; drain(.3);
    if(!effort(third)) return 1;
    second.string=@"努力";
    [window makeFirstResponder:second];
    second.selectedRange=NSMakeRange(2,0);
    drain(.3);
    keys(second,{kVK_DownArrow,kVK_Return});
    if(!expect(third,@"努力","original field after focus change") ||
       !expect(second,@"努力\n","new field with identical text")) return 1;
    [window orderOut:nil];
    std::puts("PASS: installed input source, effort chain, manual typing and identical text in another field");
    return 0;
}}

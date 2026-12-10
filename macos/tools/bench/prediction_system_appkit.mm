// Integration with the registered IMK server. Events go only to this fixture's
// own NSTextViews, through AppKit's normal keyDown and text input context.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <cstdio>
#include <cstdlib>
#include <initializer_list>
#include <unistd.h>

static void drain(NSTimeInterval seconds) {
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:seconds];
    while(end.timeIntervalSinceNow>0) {
        NSEvent *event=[NSApp nextEventMatchingMask:NSEventMaskAny untilDate:end
            inMode:NSDefaultRunLoopMode dequeue:YES];
        if(event) [NSApp sendEvent:event];
    }
}
static void requireFixtureFocus(NSTextView *field) {
    NSRunningApplication *front=NSWorkspace.sharedWorkspace.frontmostApplication;
    if(front.processIdentifier!=getpid() && ![front.bundleIdentifier isEqual:@"com.hustmobile.inputmethod.Cassotis"]) {
        std::fprintf(stderr,"System fixture lost the foreground to another application.\n");
        std::exit(77);
    }
    if(!NSApp.active || !field.window.keyWindow || field.window.firstResponder!=field) {
        std::fprintf(stderr,"The test field lost focus during its input sequence.\n");
        std::exit(1);
    }
}
static void keys(NSTextView *field, std::initializer_list<CGKeyCode> codes) {
    CGEventSourceRef source=CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    for(CGKeyCode code:codes) {
        for(bool down : {true,false}) {
            requireFixtureFocus(field);
            CGEventRef event=CGEventCreateKeyboardEvent(source,code,down);
            if(CGPreflightPostEventAccess()) CGEventPostToPid(getpid(),event);
            else if(down) [field keyDown:[NSEvent eventWithCGEvent:event]];
            else [field keyUp:[NSEvent eventWithCGEvent:event]];
            CFRelease(event);
            drain(down?.035:.12);
            requireFixtureFocus(field);
        }
    }
    CFRelease(source);
}
static id attribute(AXUIElementRef element, CFStringRef name) {
    CFTypeRef value=nullptr;
    if(AXUIElementCopyAttributeValue(element,name,&value)!=kAXErrorSuccess) return nil;
    return CFBridgingRelease(value);
}
static bool hasCandidate(AXUIElementRef element, NSString *label, unsigned depth=0) {
    if([attribute(element,kAXDescriptionAttribute) isEqual:label]) return true;
    if(depth>=10) return false;
    for(id child in attribute(element,kAXChildrenAttribute))
        if(hasCandidate((__bridge AXUIElementRef)child,label,depth+1)) return true;
    return false;
}
static bool waitForChoice(NSTextView *field, NSString *word) {
    // Do not request Accessibility access. When the driver already has it,
    // send selection keys only after the input method exposes the actual word.
    if(!AXIsProcessTrusted()) { drain(.25); return true; }
    NSString *label=[@"候选 1，" stringByAppendingString:word];
    NSDate *end=[NSDate dateWithTimeIntervalSinceNow:1.5];
    do {
        drain(.025);
        requireFixtureFocus(field);
        // The input method may be synchronously reading this text view while
        // Accessibility inspects its panel. Keep the host's run loop serving IMK.
        dispatch_group_t group=dispatch_group_create();
        __block bool found=false;
        dispatch_group_async(group,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{ @autoreleasepool {
            for(NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:
                                               @"com.hustmobile.inputmethod.Cassotis"]) {
                AXUIElementRef process=AXUIElementCreateApplication(app.processIdentifier);
                AXUIElementSetMessagingTimeout(process,.25);
                for(id window in attribute(process,kAXWindowsAttribute))
                    if(hasCandidate((__bridge AXUIElementRef)window,label)) { found=true; break; }
                CFRelease(process);
                if(found) break;
            }
        }});
        while(dispatch_group_wait(group,DISPATCH_TIME_NOW)!=0 && end.timeIntervalSinceNow>0) {
            drain(.01);
            requireFixtureFocus(field);
        }
        if(dispatch_group_wait(group,DISPATCH_TIME_NOW)==0 && found) return true;
    } while(end.timeIntervalSinceNow>0);
    std::fprintf(stderr,"The installed input method did not show %s.\n",word.UTF8String);
    return false;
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
        if(!composing) std::fprintf(stderr,"No marked pinyin after nuli. Check the input source's Chinese mode.\n");
        keys(field,{kVK_Space});
        return composing && expect(field,@"努力","pinyin selection");
    };
    if(!effort(first)) return 1;
    if(!waitForChoice(first,@"学习")) return 1;
    keys(first,{kVK_DownArrow,kVK_Return});
    if(!expect(first,@"努力学习","first system IMK selection")) return 1;
    if(!waitForChoice(first,@"方法")) return 1;
    keys(first,{kVK_DownArrow,kVK_Return});
    if(!expect(first,@"努力学习方法","second system IMK selection")) return 1;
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

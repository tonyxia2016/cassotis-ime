// Runs the production input session, panel and socket client against an AppKit
// text view. The caller supplies the socket of a disposable helper.
#import "InputSession.h"
#import "CandidateAppearance.h"
#import <Carbon/Carbon.h>
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <vector>

@interface CassotisInputSession (BenchTick)
- (void)tick;
@end

@interface BenchField : NSTextView
@property(nonatomic) BOOL hideRange;
@property(nonatomic) BOOL reportZeroLength;
@property(nonatomic) BOOL simulateEmptyParagraph;
@property(nonatomic) BOOL staleInitialCaret;
@property(nonatomic) NSTimeInterval successorCaretDelay;
@property(nonatomic) NSTimeInterval successorCaretReadyAt;
@property(nonatomic) NSRange previousCaret;
@property(nonatomic, copy) void (^onSelectionRead)(void);
@property(nonatomic, copy) NSString *hostIdentifier;
@property(nonatomic) NSUInteger committedLayoutBreaks;
@property(nonatomic) NSTimeInterval wroteAt;
@property(nonatomic) NSTimeInterval markedAt;
@end
@implementation BenchField
- (NSString *)bundleIdentifier { return self.hostIdentifier; }
- (NSRange)selectedRange {
    if(self.onSelectionRead) {
        NSRange previous=[super selectedRange];
        void (^action)(void)=self.onSelectionRead;
        self.onSelectionRead=nil;
        action();
        return previous;
    }
    if(NSProcessInfo.processInfo.systemUptime<self.successorCaretReadyAt) return self.previousCaret;
    return self.staleInitialCaret?NSMakeRange(11,0):[super selectedRange];
}
- (NSInteger)length { return self.reportZeroLength?0:(NSInteger)self.string.length; }
- (NSString *)uniqueClientIdentifierString { return NSProcessInfo.processInfo.globallyUniqueString; }
- (NSAttributedString *)attributedSubstringFromRange:(NSRange)range {
    return self.hideRange ? nil : [self.textStorage attributedSubstringFromRange:range];
}
- (NSString *)stringFromRange:(NSRange)range actualRange:(NSRangePointer)actual {
    NSString *document=self.string;
    if(self.simulateEmptyParagraph && self.hasMarkedText && NSIntersectionRange(range,self.markedRange).length)
        return nil;
    if(self.simulateEmptyParagraph && !self.hasMarkedText) {
        NSUInteger count=document.length?self.committedLayoutBreaks:1;
        document=[document stringByPaddingToLength:document.length+count withString:@"\n" startingAtIndex:0];
    }
    if(self.hideRange || NSMaxRange(range)>document.length) return nil;
    *actual=range;
    return [document substringWithRange:range];
}
- (NSDictionary *)attributesForCharacterIndex:(NSUInteger)index lineHeightRectangle:(NSRect *)rect {
    (void)index;
    *rect=[self firstRectForCharacterRange:self.selectedRange actualRange:nullptr];
    return @{};
}
// IMK and NSTextInputClient use different selector names for this method.
- (void)setMarkedText:(id)text selectionRange:(NSRange)selection replacementRange:(NSRange)range {
    self.markedAt=NSProcessInfo.processInfo.systemUptime;
    if([text length]) self.staleInitialCaret=NO;
    [super setMarkedText:text selectedRange:selection replacementRange:range];
}
- (void)insertText:(id)text replacementRange:(NSRange)range {
    NSRange before=[super selectedRange];
    [super insertText:text replacementRange:range];
    self.wroteAt=NSProcessInfo.processInfo.systemUptime;
    if(self.successorCaretDelay>0 && [text isEqual:@"学习"]) {
        self.previousCaret=before;
        self.successorCaretReadyAt=self.wroteAt+self.successorCaretDelay;
    }
}
@end

static void check(bool passed, const char *what) {
    if(!passed) { std::fprintf(stderr,"FAIL: %s\n",what); std::exit(1); }
}
static BOOL key(CassotisInputSession *session, NSString *text, uint16_t code=0, NSEventModifierFlags flags=0) {
    NSEvent *event=[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:0 context:nil characters:text
        charactersIgnoringModifiers:text isARepeat:NO keyCode:code];
    return [session handleEvent:event];
}
static NSButton *button(NSView *view, NSString *identifier) {
    if([view isKindOfClass:NSButton.class] && [view.accessibilityIdentifier isEqual:identifier]) return (NSButton *)view;
    for(NSView *child in view.subviews) {
        NSButton *found=button(child,identifier);
        if(found) return found;
    }
    return nil;
}
static void checkRerankedClick(BenchField *field) {
    CassotisCandidatePanel *panel=[[CassotisCandidatePanel alloc] init];
    __block NSInteger picked=-1;
    panel.selection=^(NSInteger slot) { picked=slot; };
    __block BOOL correctWord=NO;
    panel.wordSelection=^(const CassotisCandidateChoice &choice) {
        picked=choice.index;
        correctWord=choice.revision==2 && choice.page==0 && choice.word.text=="县" &&
            choice.preedit=="单xian" && choice.query=="xian";
    };
    cassotis::Result shown;
    shown.preedit="单xian"; shown.query="xian"; shown.pages=1; shown.candidateRevision=1;
    shown.candidates={{"县","xian"},{"先","xian"}};
    [panel showResult:shown client:field];
    NSButton *pressed=button(panel.contentView,@"candidate-0");
    NSButton *removed=button(panel.contentView,@"candidate-1");
    shown.candidates={{"线","xian"},{"县","xian"}};
    shown.candidateRevision=2;
    [panel showResult:shown client:field refreshing:YES];
    check(pressed && pressed==button(panel.contentView,@"candidate-1"),"reranking retains the pressed word's button");
    [removed sendAction:removed.action to:removed.target];
    check(picked==-1,"a removed word cannot select its old slot");
    check([pressed accessibilityPerformPress] && picked==1 && correctWord,
          "a queued press submits the displayed word and its new verified slot");
    picked=-1;
    [panel showResult:shown client:field];
    [pressed sendAction:pressed.action to:pressed.target];
    check(picked==-1,"a new input invalidates old buttons even with identical candidates");
    [panel orderOut:nil];
}
static void letters(CassotisInputSession *session, NSString *text) {
    for(NSUInteger i=0;i<text.length;++i)
        check(key(session,[text substringWithRange:NSMakeRange(i,1)]),"unhandled pinyin letter");
}
static void effort(CassotisInputSession *session, BenchField *field) {
    letters(session,@"nuli");
    check(key(session,@" ",kVK_Space),"pinyin selection");
    check([field.string isEqual:@"努力"],"initial host commit");
}
static void checkPairedPunctuation(CassotisInputSession *session, BenchField *field, cassotis::EngineClient &admin) {
    auto settings=admin.state(false);
    for(bool full : {true,false}) for(bool prediction : {true,false}) {
        [session deactivate];
        field.string=@"";
        settings.flags=(settings.flags&~3)|(full?2:0); // Chinese punctuation or ASCII pass-through
        settings.predictionEnabled=prediction;
        admin.setState(settings);
        [session activate:field];
        auto expect=[&](NSString *body,const char *what) {
            NSString *text=[NSString stringWithFormat:full?@"（%@）":@"(%@)",body];
            check([field.string isEqual:text] && !field.hasMarkedText &&
                  NSEqualRanges(field.selectedRange,NSMakeRange(1+body.length,0)),what);
        };
        // Type both delimiters before moving left, including keys passed on to the host.
        if(!key(session,@"(",kVK_ANSI_9,NSEventModifierFlagShift))
            [field insertText:@"(" replacementRange:NSMakeRange(NSNotFound,0)];
        if(!key(session,@")",kVK_ANSI_0,NSEventModifierFlagShift))
            [field insertText:@")" replacementRange:NSMakeRange(NSNotFound,0)];
        check(NSEqualRanges(field.selectedRange,NSMakeRange(2,0)),"caret after typing the pair");
        check(!key(session,@"\uF702",kVK_LeftArrow),"pass left arrow through to the editor");
        [field moveLeft:nil];
        expect(@"","caret inside the pair");
        letters(session,@"nuli");
        field.markedAt=0;
        if(prediction) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.12]];
        check(prediction?key(session,@" ",kVK_Space):key(session,@"1",kVK_ANSI_1),"select by keyboard inside the pair");
        expect(@"努力","first commit inside the pair");
        check(!field.markedAt,"no redundant marked text during reranking or after commit");
        letters(session,@"mingtian");
        field.markedAt=0;
        NSButton *first=button(session.panel.contentView,@"candidate-0");
        check([first accessibilityPerformPress],"click the next word inside the pair");
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.10]];
        expect(@"努力明天","second commit stays inside the pair after pending updates");
        check(!field.markedAt,"no empty marked text after candidate click");
        letters(session,@"a");
        check(key(session,@"\x1b",kVK_Escape),"cancel inside the pair");
        expect(@"努力明天","cancel clears only the outstanding marked text");
    }
}
static double percentile(std::vector<double> values) {
    std::sort(values.begin(),values.end());
    return values[(values.size()-1)*95/100];
}
int main(int argc, char **argv) { @autoreleasepool {
    if(argc!=3 && argc!=4) return 2;
    [NSApplication sharedApplication];
    NSString *expected=[NSString stringWithUTF8String:argv[1]];
    check(![expected isEqual:CassotisSocketPath()] && [expected containsString:@"/cassotis-"],
        "supply the private socket of a disposable helper");
    cassotis::EngineClient admin;
    check(admin.connect(expected.UTF8String),"private helper unavailable");
    auto settings=admin.state(false);
    settings.predictionEnabled=true; settings.mode=0; settings.scheme=0; admin.setState(settings);
    NSWindow *window=[[NSWindow alloc] initWithContentRect:NSMakeRect(40,80,440,160)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    BenchField *field=[[BenchField alloc] initWithFrame:window.contentView.bounds];
    field.hostIdentifier=@"com.apple.TextEdit";
    field.identifier=@"scratch.one"; window.contentView=field;
    [window makeFirstResponder:field];
    checkRerankedClick(field);
    CassotisInputSession *session=[[CassotisInputSession alloc] initWithSocketPath:expected];
    auto blank=[&] {
        [session deactivate]; field.string=@""; field.selectedRange=NSMakeRange(0,0);
        field.hideRange=NO; [session activate:field];
    };
    if(argc==4 && std::atoi(argv[3])) {
        const int samples=std::max(1,std::atoi(argv[2]));
        std::vector<double> marked, firstCandidate, tab, hostCommit;
        unsigned noTab=0, noMarked=0, noCandidate=0;
        for(int i=0;i<samples;++i) { @autoreleasepool {
            blank();
            letters(session,@"nul");
            field.markedAt=0;
            const auto now=[] { return NSProcessInfo.processInfo.systemUptime; };
            const double edit=now();
            check(key(session,@"i"),"final edit");
            if(field.markedAt>=edit) marked.push_back((field.markedAt-edit)*1000);
            else ++noMarked;
            bool sawCandidate=false, sawTab=false;
            do {
                [session.panel.contentView layoutSubtreeIfNeeded];
                NSButton *first=button(session.panel.contentView,@"candidate-0");
                if(!sawCandidate && first.enabled && session.panel.visible) {
                    firstCandidate.push_back((now()-edit)*1000); sawCandidate=true;
                }
                NSButton *suggestion=button(session.panel.contentView,@"candidate-completion");
                if(!sawTab && suggestion.enabled && session.panel.visible && !suggestion.hidden) {
                    tab.push_back((now()-edit)*1000); sawTab=true;
                }
                if(sawCandidate && sawTab) break;
                [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
            } while(now()-edit<.9);
            noCandidate+=!sawCandidate;
            noTab+=!sawTab;
            const double press=now();
            check(key(session,@" ",kVK_Space) && [field.string isEqual:@"努力"] && field.wroteAt>=press,"host commit");
            hostCommit.push_back((field.wroteAt-press)*1000);
        }}
        // Capture the suggestion exposed by the real panel, then dispatch the
        // configured completion key and read the text back from the host.
        unsigned tabCommits=0;
        for(int i=0;i<std::min(10,samples);++i) { @autoreleasepool {
            blank();
            letters(session,@"nuli");
            const auto deadline=NSProcessInfo.processInfo.systemUptime+.9;
            NSButton *suggestion=nil;
            do {
                suggestion=button(session.panel.contentView,@"candidate-completion");
                if(suggestion.enabled && session.panel.visible) break;
                [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
            } while(NSProcessInfo.processInfo.systemUptime<deadline);
            NSString *label=suggestion.accessibilityLabel;
            check(suggestion.enabled && [label hasPrefix:@"补全，"],"visible Tab offer");
            NSString *offered=[label substringFromIndex:[@"补全，" length]];
            check(key(session,@"\t",kVK_Tab) && [field.string isEqual:offered],"Tab commits the offered text");
            ++tabCommits;
        }}
        auto p95=[](const auto& v) { return v.empty()?0.:percentile(v); };
        std::printf("{\"measurement_version\":2,\"backend\":\"coreml\",\"samples\":%d,\"missing_marked\":%u,"
            "\"missing_candidate\":%u,\"missing_tab\":%u,\"key_to_marked_p95_ms\":%.3f,\"key_to_candidate_p95_ms\":%.3f,"
            "\"key_to_tab_p95_ms\":%.3f,\"space_to_host_p95_ms\":%.3f,\"tab_host_matches\":%u}\n",
            samples,noMarked,noCandidate,noTab,p95(marked),p95(firstCandidate),p95(tab),p95(hostCommit),tabCommits);
        checkPairedPunctuation(session,field,admin);
        [session deactivate];
        return noCandidate || noMarked ? 1 : 0;
    }
    blank(); letters(session,@"nuli");
    NSButton *completion=button(session.panel.contentView,@"candidate-completion");
    NSView *footer=completion.superview;
    check(footer.subviews.count==1 && NSEqualRects(completion.frame,footer.bounds),
          "completion occupies the full footer when typing valid pinyin");
    const double firstSelection=NSProcessInfo.processInfo.systemUptime;
    key(session,@" ",kVK_Space);
    const double firstReady=NSProcessInfo.processInfo.systemUptime;
    const double firstObserveMs=(firstReady-field.wroteAt)*1000, firstEndToEndMs=(firstReady-firstSelection)*1000;
    check(session.panel.visible && [field.string isEqual:@"努力"],"prediction panel in AppKit");
    for(int i=0;i<5;++i) {
        NSButton *item=button(session.panel.contentView,[NSString stringWithFormat:@"candidate-%d",i]);
        check([item.attributedTitle.string hasPrefix:[NSString stringWithFormat:@"%d ",i+1]],
              "number each prediction before keyboard navigation");
    }
    check(key(session,@"\uF701",kVK_DownArrow),"enter list");
    check(key(session,@"\r",kVK_Return),"accept highlighted item");
    check([field.string isEqual:@"努力学习"],"keyboard choice appends to editor");
    NSButton *oldButton=button(session.panel.contentView,@"candidate-0");
    check(oldButton!=nil,"clickable successor button");
    [oldButton sendAction:oldButton.action to:oldButton.target];
    [oldButton sendAction:oldButton.action to:oldButton.target];
    check([field.string isEqual:@"努力学习方法"],"stale double click");
    [session selectCandidate:0]; check([field.string isEqual:@"努力学习方法就是"],"third list");
    field.successorCaretDelay=.045;
    blank(); effort(session,field); [session selectCandidate:0];
    check([field.string isEqual:@"努力学习"] && !session.panel.visible,"wait for the native successor caret");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.12]];
    [session selectCandidate:0];
    check([field.string isEqual:@"努力学习方法"],"accept the successor after a delayed native readback");
    field.successorCaretDelay=0;
    blank(); effort(session,field);
    field.onSelectionRead=^{ [session selectCandidate:0]; };
    [session tick];
    check([field.string isEqual:@"努力学习"] && session.panel.visible,"an old range reply cannot dismiss a successor");
    [session selectCandidate:0];
    check([field.string isEqual:@"努力学习方法"],"the successor survives a reentrant IMK read");
    blank(); effort(session,field); letters(session,@"mingtian"); key(session,@" ",kVK_Space);
    check([field.string isEqual:@"努力明天"],"ignore predictions and type a new word");
    blank(); effort(session,field); field.selectedRange=NSMakeRange(1,0); [session selectCandidate:0];
    check([field.string isEqual:@"努力"] && !session.panel.visible,"moved caret");
    blank(); effort(session,field); field.selectedRange=NSMakeRange(0,1); [session selectCandidate:0];
    check([field.string isEqual:@"努力"] && !session.panel.visible,"nonempty selection");
    blank(); effort(session,field); field.string=@"外部"; field.selectedRange=NSMakeRange(2,0); [session selectCandidate:0];
    check([field.string isEqual:@"外部"] && !session.panel.visible,"external same-length edit");
    blank();
    NSString *left=[@"😀" stringByAppendingString:[@"" stringByPaddingToLength:63 withString:@"甲" startingAtIndex:0]];
    NSString *right=[[@"" stringByPaddingToLength:63 withString:@"乙" startingAtIndex:0] stringByAppendingString:@"😀"];
    field.string=[left stringByAppendingString:right];
    field.selectedRange=NSMakeRange(left.length,0);
    letters(session,@"nuli"); key(session,@" ",kVK_Space); [session selectCandidate:0];
    NSString *prefix=[left stringByAppendingString:@"努力学习"];
    check([field.string isEqual:[prefix stringByAppendingString:right]] && session.panel.visible,
          "insert in the middle with surrogate pairs at both readback boundaries");
    NSString *changed=[prefix stringByAppendingString:[right stringByReplacingCharactersInRange:NSMakeRange(0,1) withString:@"丙"]];
    field.string=changed; field.selectedRange=NSMakeRange(prefix.length,0); [session selectCandidate:0];
    check([field.string isEqual:changed] && !session.panel.visible,"same-length edit to the right of an unchanged caret");
    blank(); effort(session,field); field.hideRange=YES; [session selectCandidate:0];
    check([field.string isEqual:@"努力"] && !session.panel.visible,"unreadable document");
    field.reportZeroLength=YES;
    field.hostIdentifier=@"com.google.Chrome";
    blank(); effort(session,field); [session selectCandidate:0];
    check(!session.panel.visible && [field.string isEqual:@"努力"],"opaque browser text cannot authorize a successor");
    field.string=@"改动"; field.selectedRange=NSMakeRange(2,0); [session selectCandidate:0];
    check([field.string isEqual:@"改动"],"stale browser selection cannot append after a host edit");
    field.reportZeroLength=NO;
    blank(); effort(session,field); [session selectCandidate:0];
    check([field.string isEqual:@"努力学习"],"browser native field with a reported length can confirm a successor");
    field.hostIdentifier=@"test.cassotis.unknown-host"; field.reportZeroLength=YES;
    blank(); effort(session,field); [session selectCandidate:0];
    check([field.string isEqual:@"努力"] && !session.panel.visible,"unidentified zero-length host");
    field.hostIdentifier=nil;
    blank(); effort(session,field); [session selectCandidate:0];
    check([field.string isEqual:@"努力"] && !session.panel.visible,"a missing client identity cannot use the foreground app");
    field.hostIdentifier=@"com.apple.TextEdit";
    blank(); effort(session,field); [session selectCandidate:0]; [session selectCandidate:0];
    check([field.string isEqual:@"努力学习方法"],"successive choices with no reported length");
    blank(); effort(session,field);
    field.string=@"改写"; field.selectedRange=NSMakeRange(2,0); [session selectCandidate:0];
    check([field.string isEqual:@"改写"] && !session.panel.visible,"rewritten anchor with no reported length");
    blank(); effort(session,field);
    field.string=@"努力尾"; field.selectedRange=NSMakeRange(2,0); [session selectCandidate:0];
    check([field.string isEqual:@"努力尾"] && !session.panel.visible,"new text beyond the previous right edge");
    blank(); field.string=@"记录\n甲😀乙"; field.selectedRange=NSMakeRange(3,0);
    letters(session,@"nuli"); key(session,@" ",kVK_Space); [session selectCandidate:0];
    check([field.string isEqual:@"记录\n努力学习甲😀乙"],"right context in an editor rejecting overlong requests");
    field.string=@"记录\n努力学习乙😀甲"; field.selectedRange=NSMakeRange(7,0); [session selectCandidate:0];
    check([field.string isEqual:@"记录\n努力学习乙😀甲"] && !session.panel.visible,"rewritten right context");
    blank(); effort(session,field); field.hideRange=YES; [session selectCandidate:0];
    check([field.string isEqual:@"努力"] && !session.panel.visible,"no range readback and no reported length");
    field.simulateEmptyParagraph=YES;
    auto settle=[] { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.10]]; };
    blank(); field.staleInitialCaret=YES; effort(session,field); settle();
    [session selectCandidate:0]; [session selectCandidate:0];
    check([field.string isEqual:@"努力学习方法"],"new editor acquires its true empty-document caret during composition");
    blank(); field.string=@"甲"; field.selectedRange=NSMakeRange(1,0); field.staleInitialCaret=YES;
    letters(session,@"nuli"); key(session,@" ",kVK_Space); settle(); [session selectCandidate:0];
    check([field.string isEqual:@"甲努力"] && !session.panel.visible,"a missing prefix cannot be reconstructed in the middle");
    for(NSUInteger finalBreaks : {0u,2u}) {
        field.committedLayoutBreaks=finalBreaks;
        blank(); effort(session,field);
        check(!session.panel.visible,"the empty paragraph has not confirmed its final layout yet");
        settle(); [session selectCandidate:0]; [session selectCandidate:0];
        check([field.string isEqual:@"努力学习方法"],"choices after the host settles its empty paragraph");
        field.committedLayoutBreaks=1; [session selectCandidate:0];
        check([field.string isEqual:@"努力学习方法"] && !session.panel.visible,"right edge frozen after publication");
    }
    blank(); effort(session,field);
    field.string=@"努力尾"; field.selectedRange=NSMakeRange(2,0); settle();
    check(!session.panel.visible,"unrelated text to the right while waiting for the host");
    field.committedLayoutBreaks=3;
    blank(); effort(session,field); settle();
    check(!session.panel.visible,"three trailing line breaks exceed the empty-paragraph exception");
    field.committedLayoutBreaks=0;
    blank(); effort(session,field);
    [session deactivate]; [session activate:field]; settle(); [session selectCandidate:0];
    check([field.string isEqual:@"努力"] && !session.panel.visible,"returning to the field discards its pending observation");
    blank(); effort(session,field); letters(session,@"mingtian"); key(session,@" ",kVK_Space); settle();
    check([field.string isEqual:@"努力明天"],"ordinary typing cancels the deferred observation");
    field.simulateEmptyParagraph=NO;
    field.reportZeroLength=NO;
    blank(); effort(session,field); check(key(session,@"\x1b",kVK_Escape) && !session.panel.visible,"passive Escape");
    blank(); effort(session,field);
    check(key(session,@" ",kVK_Space) && [field.string isEqual:@"努力学习"],"Space selects the first prediction");
    check(key(session,@" ",kVK_Space) && [field.string isEqual:@"努力学习方法"],"Space selects from the next list");
    check(key(session,@"1",kVK_ANSI_Keypad1,NSEventModifierFlagNumericPad) && [field.string isEqual:@"努力学习方法就是"],
          "keypad number selects a prediction");
    blank(); effort(session,field);
    check(key(session,@"4",kVK_ANSI_4) && [field.string isEqual:@"努力奋斗"],"select fourth prediction directly");
    check(session.panel.visible && !button(session.panel.contentView,@"candidate-2"),"short prediction list");
    check(!key(session,@"3",kVK_ANSI_3) && !session.panel.visible && [field.string isEqual:@"努力奋斗"],
          "unlisted number on a short prediction list reaches the host");
    blank(); effort(session,field);
    NSMenu *inputMenu=[session modeMenuWithTarget:session action:@selector(toggle:)];
    check(session.panel.visible,"IMK rebuilding its menu must preserve a published prediction");
    [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidBeginTrackingNotification object:inputMenu];
    check(!session.panel.visible,"opening the menu dismisses predictions");
    auto down=[&] { check(key(session,@"\uF701",kVK_DownArrow),"enter or advance in prediction list"); };
    blank(); effort(session,field); down();
    check(key(session,@"3",kVK_ANSI_3) && [field.string isEqual:@"努力工作"],"select third item by number");
    blank(); effort(session,field); down();
    check(key(session,@"\uF700",kVK_UpArrow),"up at the first item");
    down();
    check(key(session,@" ",kVK_Space) && [field.string isEqual:@"努力提高"],"Space confirms the moved highlight");
    blank(); effort(session,field);
    for(int i=0;i<7;++i) down();
    check(key(session,@"\r",kVK_Return) && [field.string isEqual:@"努力做到"],"down stops at the last item");
    blank(); effort(session,field); down();
    check(!key(session,@"9",kVK_ANSI_9) && !session.panel.visible &&
          [field.string isEqual:@"努力"],"invalid number still reaches the host");
    // Match ordinary event handling and the field against the same session with
    // prediction disabled. An unhandled key is then delivered by IMK to the host.
    auto comparePassive=[&](NSString *text,uint16_t code,NSEventModifierFlags flags=0) {
        auto result=[&](bool enabled) {
            settings.predictionEnabled=enabled; admin.setState(settings);
            blank(); effort(session,field);
            check(session.panel.visible==enabled,"starting passive state");
            BOOL handled=key(session,text,code,flags);
            check(!session.panel.visible,"ordinary event dismisses the panel");
            return @[@(handled),[field.string copy],[session.preedit copy]];
        };
        NSArray *with=result(true), *without=result(false);
        check([with isEqual:without],"passive prediction changed ordinary key handling");
    };
    comparePassive(@" ",kVK_Space,NSEventModifierFlagControl);
    comparePassive(@"\t",kVK_Tab); comparePassive(@"\r",kVK_Return);
    comparePassive(@"\uF702",kVK_LeftArrow); comparePassive(@"\uF703",kVK_RightArrow);
    comparePassive(@"\x7f",kVK_Delete); comparePassive(@".",kVK_ANSI_Period);
    comparePassive(@"c",kVK_ANSI_C,NSEventModifierFlagCommand);
    settings.predictionEnabled=true; admin.setState(settings);
    blank(); effort(session,field); [session deactivate]; [session selectCandidate:0];
    check([field.string isEqual:@"努力"] && !session.panel.visible,"focus change");
    blank(); effort(session,field);
    NSButton *previousFieldButton=button(session.panel.contentView,@"candidate-0");
    BenchField *other=[[BenchField alloc] initWithFrame:field.frame]; other.string=@"努力";
    other.selectedRange=field.selectedRange;
    [session activate:other];
    [previousFieldButton sendAction:previousFieldButton.action to:previousFieldButton.target];
    check([other.string isEqual:@"努力"] && [field.string isEqual:@"努力"],"same text in another input client");
    std::vector<double> afterInsert, endToEnd, painted;
    const int runs=std::max(1,std::atoi(argv[2]));
    for(int i=0;i<runs;++i) { @autoreleasepool {
        blank(); letters(session,@"nuli");
        // Give AppKit a normal run-loop transaction between user operations.
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        const double start=NSProcessInfo.processInfo.systemUptime;
        key(session,@" ",kVK_Space);
        check(session.panel.visible && [field.string isEqual:@"努力"],"displayable prediction");
        const double ready=NSProcessInfo.processInfo.systemUptime;
        afterInsert.push_back((ready-field.wroteAt)*1000);
        endToEnd.push_back((ready-start)*1000);
        [session.panel displayIfNeeded];
        painted.push_back((NSProcessInfo.processInfo.systemUptime-field.wroteAt)*1000);
    }}
    checkPairedPunctuation(session,field,admin);
    [session deactivate]; [window orderOut:nil];
    std::printf("{\"samples\":%d,\"insert_to_panel_p95_ms\":%.3f,\"key_to_panel_p95_ms\":%.3f,"
        "\"forced_display_p95_ms\":%.3f,\"first_insert_to_panel_ms\":%.3f,\"first_key_to_panel_ms\":%.3f}\n",
        runs,percentile(afterInsert),percentile(endToEnd),percentile(painted),firstObserveMs,firstEndToEndMs);
    return 0;
}}

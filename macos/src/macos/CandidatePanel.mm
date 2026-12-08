#import "InputSession.h"
#import "ProductName.h"
#import <InputMethodKit/InputMethodKit.h>
#import "CandidateAppearance.h"
#include <cmath>

BOOL CassotisClientCaretRect(id client, NSRect *rect) {
    @try {
        // IMK uses an inline-composition index, including when it is empty.
        // A document selectedRange offset breaks Terminal's rectangle lookup.
        NSRect line=NSZeroRect;
        [client attributesForCharacterIndex:0 lineHeightRectangle:&line];
        if(std::isfinite(line.origin.x) && std::isfinite(line.origin.y) &&
           std::isfinite(line.size.width) && std::isfinite(line.size.height) &&
           line.size.width>=0 && line.size.height>0) { *rect=line; return YES; }
    } @catch(NSException *e) { (void)e; }
    return NO;
}
NSRect CassotisPanelFrameAtCaret(NSRect caret, NSSize size, NSRect visible) {
    size.width=MIN(size.width,visible.size.width); size.height=MIN(size.height,visible.size.height);
    CGFloat x=MIN(MAX(caret.origin.x,NSMinX(visible)),NSMaxX(visible)-size.width);
    constexpr CGFloat clearance=8;
    CGFloat y=NSMinY(caret)-size.height-clearance;
    if(y<NSMinY(visible)) y=MIN(NSMaxY(caret)+clearance,NSMaxY(visible)-size.height);
    return NSMakeRect(x,MAX(y,NSMinY(visible)),size.width,size.height);
}

@implementation CassotisCandidatePanel {
    NSUInteger _revision;
    __weak id _lastClient;
    std::string _lastQuery, _lastPreedit;
    NSRect _lastCaret, _lastVisible;
    NSPoint _pointerAtPresentation;
    BOOL _trackingClick, _hovering;
}
- (instancetype)init {
    self=[super initWithContentRect:NSMakeRect(0,0,300,100)
        styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    if(self) {
        self.level=NSPopUpMenuWindowLevel;
        self.floatingPanel=YES; self.hidesOnDeactivate=NO;
        self.collectionBehavior=NSWindowCollectionBehaviorCanJoinAllSpaces|
            NSWindowCollectionBehaviorFullScreenAuxiliary|NSWindowCollectionBehaviorIgnoresCycle;
        self.hasShadow=YES; self.opaque=NO; self.backgroundColor=NSColor.clearColor;
        self.accessibilityLabel=[CassotisShortName() stringByAppendingString:@"候选词"];
    }
    return self;
}
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
- (BOOL)holdsCandidatesUnderPointer {
    if(_trackingClick) return YES;
    NSPoint point=NSEvent.mouseLocation;
    if(!self.visible || !NSPointInRect(point,self.frame)) {
        _pointerAtPresentation=point; _hovering=NO;
    } else if(!NSEqualPoints(point,_pointerAtPresentation)) _hovering=YES;
    return _hovering;
}
- (void)sendEvent:(NSEvent *)event {
    if(event.type!=NSEventTypeLeftMouseDown) { [super sendEvent:event]; return; }
    _trackingClick=YES;
    @try { [super sendEvent:event]; }
    @finally { _trackingClick=NO; }
}
- (void)clicked:(NSButton *)sender {
    // An event queued before a candidate refresh must not select the new row
    // at the old numerical position.
    if(![sender isDescendantOf:self.contentView]) return;
    const auto *choice=CassotisChoiceForButton(sender);
    if(choice && self.wordSelection) self.wordSelection(*choice);
    else if(self.selection) self.selection(sender.tag);
}
- (void)deleteClicked:(id)sender {
    if([sender isKindOfClass:NSButton.class]) {
        if([sender isDescendantOf:self.contentView] && self.deletion) self.deletion([sender tag]);
    } else if([sender isKindOfClass:NSMenuItem.class]) {
        NSArray<NSNumber *> *identity=[sender representedObject];
        if(identity.count==2 && identity[0].unsignedIntegerValue==_revision && self.deletion)
            self.deletion(identity[1].integerValue);
    }
}
- (void)showResult:(const cassotis::Result &)r client:(id)client {
    [self showResult:r client:client refreshing:NO];
}
- (void)showResult:(const cassotis::Result &)r client:(id)client refreshing:(BOOL)refreshing {
    ++_revision;
    if(!refreshing) { _pointerAtPresentation=NSEvent.mouseLocation; _hovering=_trackingClick; }
    const bool prediction=r.predictionMode==cassotis::PredictionMode::List;
    if((r.preedit.empty() && !prediction) || (r.candidates.empty() && r.rawInput.empty() && r.completion.empty() && r.warnings.empty())) { [self orderOut:nil]; return; }
    NSRect caret=NSMakeRect(NSEvent.mouseLocation.x,NSEvent.mouseLocation.y,1,20);
    if(!CassotisClientCaretRect(client,&caret) && prediction) { [self orderOut:nil]; return; }
    NSScreen *screen=NSScreen.mainScreen;
    // Insertion rectangles may have zero width; rect intersection would then
    // miss the caret's display and fall back to the application's main screen.
    NSPoint anchor=NSMakePoint(NSMinX(caret),NSMidY(caret));
    for(NSScreen *candidate in NSScreen.screens) if(NSPointInRect(anchor,candidate.frame)) { screen=candidate; break; }
    NSRect visible=screen.visibleFrame;
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    BOOL reuse=refreshing && self.visible && _lastClient==client && !r.preedit.empty() &&
        r.preedit==_lastPreedit && r.query==_lastQuery;
    NSView *view=CassotisCandidateView(r,CassotisCandidateFontSize(defaults),
        [defaults stringForKey:@"CandidateFontFamily"],CassotisCandidateTheme(defaults),
        visible.size.width-16,NSApp.effectiveAppearance,
        self,@selector(clicked:),@selector(deleteClicked:),_revision,self.completionKey,reuse?self.contentView:nil);
    if(view!=self.contentView) self.contentView=view;
    NSSize fitting=self.contentView.fittingSize;
    fitting.width=MAX(180,fitting.width);
    NSRect anchorCaret=caret;
    if(r.candidatePages.size()>1 && self.visible && _lastClient==client && _lastQuery==r.query &&
        fabs(NSMinY(caret)-NSMinY(_lastCaret))<0.5 && NSEqualRects(visible,_lastVisible))
        anchorCaret.origin.x=NSMinX(self.frame);
    [self setFrame:CassotisPanelFrameAtCaret(anchorCaret,fitting,visible) display:YES];
    _lastClient=client; _lastQuery=r.query; _lastPreedit=r.preedit; _lastCaret=caret; _lastVisible=visible;
    [self orderFrontRegardless];
}
@end

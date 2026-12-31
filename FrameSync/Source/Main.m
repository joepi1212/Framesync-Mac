// FrameSync for Apple Silicon. No screen capture, playback hooks or network calls.
#ifdef FS_CROSS
#import "MacAPI.h"
#else
#import <Cocoa/Cocoa.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#endif
#import <pthread.h>
#import <string.h>
#import "Trend.h"
#import "Apply.h"
#import "Safety.h"
#import <unistd.h>
#import <stdlib.h>

#define CSV_HEADER "utc,scan,display_id,reference_id,pixel_width,pixel_height,mode_hz,link_hz,predicted_offset_ms_within_one_frame,sample_gaps,status,drift_us_per_s,event,source\n"

#define N 8
#define F(...) [NSString stringWithFormat:__VA_ARGS__]
static Mode modeInfo(CGDisplayModeRef m) {
    if(!m) return (Mode){0};
    return (Mode){ CGDisplayModeGetRefreshRate(m), CGDisplayModeGetWidth(m),
        CGDisplayModeGetHeight(m),CGDisplayModeGetPixelWidth(m),
        CGDisplayModeGetPixelHeight(m),CGDisplayModeGetIOFlags(m) };
}
static Mode current(CGDirectDisplayID d) {
    CGDisplayModeRef m=CGDisplayCopyDisplayMode(d);
    Mode result=modeInfo(m);
    if(m) CGDisplayModeRelease(m);
    return result;
}
static double nowSeconds(void) { return CVGetCurrentHostTime()/CVGetHostClockFrequency(); }
static NSString *rateName(double r) { return fs_known(r)? F(@"%.3f",r):@"—"; }

// The block retains a separate sampler, never a display link or UI object.
@interface Sampler : NSObject {
@public pthread_mutex_t lock;
    Clock clockData;
}
- (Clock)read;
@end
@implementation Sampler
- (instancetype)init {
    if((self=[super init])) pthread_mutex_init(&lock,NULL);
    return self;
}
- (Clock)read {
    pthread_mutex_lock(&lock);
    Clock c=clockData;
    pthread_mutex_unlock(&lock);
    return c;
}
- (void)dealloc { pthread_mutex_destroy(&lock); }
@end

@interface Trace : NSView { @public History hist; double scale; }
@end
@implementation Trace
- (void)drawRect:(NSRect)dirty {
    NSRect b=self.bounds;
    [[NSColor quaternaryLabelColor] setFill];
    NSRectFill(NSMakeRect(0,b.size.height/2,b.size.width,1));
    if(!fs_known(scale)) return;
    [[NSColor systemTealColor] setFill];
    for(unsigned a=0;a<hist.count;a++){
        double ms=fs_point(&hist,a);
        if(!isfinite(ms)) continue;
        double x=(FS_HISTORY-hist.count+a)*(b.size.width-2)/(FS_HISTORY-1);
        double y=(.5+ms*scale/1000.)*(b.size.height-3);
        NSRectFill(NSMakeRect(x,y,2,3));
    }
}
@end

@interface Channel : NSObject {
@public
    CGDirectDisplayID d;
    Mode m;
    CVDisplayLinkRef link;
    id cadence;
    Sampler *sampler;
    NSButton *use,*master;
    NSTextField *name,*mode,*nominal,*measured,*offset,*state,*gaps;
    Trace *graph;
    Clock snapshot;
    Trend trend;
    unsigned long seenGaps;
    BOOL mirrored;
}
- (void)start;
- (void)stop;
- (BOOL)live;
@end
@implementation Channel
- (BOOL)live { return link!=NULL || cadence!=nil; }
- (void)cadence:(id)sender {
    Sampler *s=sampler;
    if(!s) return;
    double t=0;
    if(@available(macOS 14.0, *)) {
        CADisplayLink *dl=sender;
        t=dl.targetTimestamp>0 ? dl.targetTimestamp : dl.timestamp;
    }
    if(t<=0) return;
    pthread_mutex_lock(&s->lock);
    fs_push(&s->clockData,t,m.hz);
    pthread_mutex_unlock(&s->lock);
}
- (void)start {
    if([self live] || mirrored || (use && !use.state)) return;
    sampler=[Sampler new];
    Sampler *s=sampler;
    double freq=CVGetHostClockFrequency(), hz=m.hz;
    if(@available(macOS 14.0, *)) {
        NSScreen *screen=nil;
        for(NSScreen *candidate in [NSScreen screens]) {
            if([[candidate.deviceDescription objectForKey:@"NSScreenNumber"] unsignedIntValue]==d) {
                screen=candidate; break;
            }
        }
        if(screen) {
            cadence=[screen displayLinkWithTarget:self selector:@selector(cadence:)];
            [cadence addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
            return;
        }
    }
    if(CVDisplayLinkCreateWithCGDisplay(d,&link)!=kCVReturnSuccess) {link=NULL;return;}
    CVReturn err=CVDisplayLinkSetOutputHandler(link,^CVReturn(CVDisplayLinkRef dl,
            const CVTimeStamp *now,const CVTimeStamp *out,CVOptionFlags in,CVOptionFlags *flags){
        if(out && (out->flags & kCVTimeStampHostTimeValid)) {
            pthread_mutex_lock(&s->lock); // Wait briefly; a skipped sample would look like a gap.
            fs_push(&s->clockData,out->hostTime/freq,hz);
            pthread_mutex_unlock(&s->lock);
        }
        return kCVReturnSuccess;
    });
    if(err!=kCVReturnSuccess || CVDisplayLinkStart(link)!=kCVReturnSuccess) [self stop];
}
- (void)stop {
    if(cadence){
        if(@available(macOS 14.0, *)) [(CADisplayLink *)cadence invalidate];
        cadence=nil;
    }
    if(link){CVDisplayLinkStop(link);CVDisplayLinkRelease(link);link=NULL;}
    sampler=nil; snapshot=(Clock){0}; seenGaps=0;
}
- (void)dealloc { [self stop]; }
@end

static NSTextField *label(NSView *v, int x,int y,int w,int size,BOOL bold,NSString *text) {
    NSTextField *t=[NSTextField labelWithString:text];
    t.frame=NSMakeRect(x,y,w,size+7);
    t.font=bold?[NSFont boldSystemFontOfSize:size]:[NSFont systemFontOfSize:size];
    t.lineBreakMode=NSLineBreakByTruncatingTail;
    [v addSubview:t]; return t;
}
static NSButton *button(NSView *v,id owner,SEL action,int x,int y,int w,NSString *title,BOOL box) {
    NSButton *b=box?[NSButton checkboxWithTitle:title target:owner action:action]:
        [NSButton buttonWithTitle:title target:owner action:action];
    b.frame=NSMakeRect(x,y,w,30); [v addSubview:b]; return b;
}
static void paint(NSTextField *t,NSString *value,NSColor *color) {
    t.stringValue=value; t.textColor=color;
}
static void alert(NSString *title, NSString *details) {
    NSAlert *a=[NSAlert new]; a.messageText=title; a.informativeText=details; [a runModal];
}
static CGDisplayModeRef candidate(CGDirectDisplayID d, Mode cur,double hz) {
    CFDictionaryRef opts=(__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes:@YES
    };
    CFArrayRef list=CGDisplayCopyAllDisplayModes(d,opts);
    if(!list) return NULL;
    CGDisplayModeRef found=NULL;
    for(CFIndex i=0;i<CFArrayGetCount(list);i++){
        CGDisplayModeRef op=(CGDisplayModeRef)CFArrayGetValueAtIndex(list,i);
        if(fs_compatible(cur,modeInfo(op),hz) && CGDisplayModeIsUsableForDesktopGUI(op)) {
            found=CGDisplayModeRetain(op); break;
        }
    }
    CFRelease(list); return found;
}

@interface Monitor : NSObject <NSApplicationDelegate> {
    NSWindow *win;
    NSStatusItem *item;
    NSView *rows;
    NSButton *showLock,*match,*reapply,*revert;
    BOOL needReference;
    BOOL haveSaved;
    int savedCount;
    CGDirectDisplayID savedIDs[N];
    CGDisplayModeRef savedModes[N];
    NSString *event,*latched;
    FILE *autosave;
    NSTimer *timer;
    NSTextField *saveNote;
    NSTextField *summary,*note;
    Channel *ch[N];
    int count,ref;
    BOOL redraw, busy, changed;
    unsigned long generation;
    id activity;
    NSMutableArray *log;
    NSISO8601DateFormatter *dateFormat;
}
@end
@implementation Monitor
- (void)show:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
    [win makeKeyAndOrderFront:nil];
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    log=[NSMutableArray array];
    autosave=fs_autosave_open(getenv("HOME"),(long)time(NULL),(long)getpid(),CSV_HEADER);
    dateFormat=[NSISO8601DateFormatter new];
    item=[[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    item.button.title=@"FS"; item.button.target=self; item.button.action=@selector(show:);
    win=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,984,664)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    win.releasedWhenClosed=NO; win.title=@"FrameSync   /   Output monitor   •   0.2.2";
    NSView *v=win.contentView;
    label(v,24,608,360,26,YES,@"FrameSync");
    summary=label(v,25,580,930,14,YES,@"Detecting displays…");
    reapply=button(v,self,@selector(match:),400,608,150,@"Reapply group…",NO);
    revert=button(v,self,@selector(revert:),554,608,92,@"Revert",NO);
    event=@"start";
    showLock=button(v,self,@selector(lock:),650,609,126,@"Show Lock",YES);
    showLock.state=NSControlStateValueOn;
    match=button(v,self,@selector(match:),780,608,182,@"Match rates…",NO);
    match.enabled=NO; reapply.enabled=NO; revert.enabled=NO;
    const int xx[]={24,70,144,352,438,524,614,680,807};
    NSString *titles[]={@"Use",@"Ref",@"Output  /  pixels",@"Mode Hz",@"Link Hz",@"Δ ms pred.",@"Gaps",@"Last 60 ticks",@"Status / drift µs/s"};
    for(int i=0;i<9;i++){
        NSTextField *h=label(v,xx[i],538,(i<8?xx[i+1]:970)-xx[i],12,YES,titles[i]);
        h.textColor=[NSColor secondaryLabelColor];
    }
    note=label(v,24,122,936,13,YES,@"");
    label(v,24,97,933,12,NO,@"Δ is a predicted macOS offset within one frame. Whole-frame slips and physical genlock cannot be verified here.");
    label(v,24,76,933,12,NO,@"Gaps count missed timing samples. Select only the show outputs. Click Ref on the timing reference. Close this window to keep monitoring.");
    button(v,self,@selector(rescan:),18,21,112,@"Rescan",NO);
    button(v,self,@selector(reset:),135,21,140,@"Reset history",NO);
    button(v,self,@selector(exportCSV:),279,21,130,@"Export CSV…",NO);
    button(v,self,@selector(quit:),867,21,98,@"Quit",NO);
    button(v,self,@selector(ack:),418,21,154,@"Review done",NO);
    saveNote=label(v,589,24,265,12,NO,autosave?@"Autosaving to ~/Library/Logs/FrameSync":@"Autosave failed • export manually");
    [win center]; [self show:nil]; [self rebuild];
    timer=[NSTimer scheduledTimerWithTimeInterval:1.0 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
}
- (void)clearSaved {
    for(int i=0;i<savedCount;i++) if(savedModes[i]) { CGDisplayModeRelease(savedModes[i]); savedModes[i]=NULL; }
    savedCount=0; haveSaved=NO;
}
- (void)saveOriginalModes {
    [self clearSaved];
    for(int i=0;i<count && savedCount<N;i++) if(ch[i]->use.state) {
        savedIDs[savedCount]=ch[i]->d;
        savedModes[savedCount]=CGDisplayCopyDisplayMode(ch[i]->d);
        savedCount++;
    }
    haveSaved=savedCount>=2;
}
- (void)applicationWillTerminate:(NSNotification *)n {
    [timer invalidate]; timer=nil;
    for(int i=0;i<count;i++) [ch[i] stop];
    [self clearSaved];
    if(activity) [[NSProcessInfo processInfo] endActivity:activity];
    if(autosave){fclose(autosave);autosave=NULL;}
}
- (void)quit:(id)sender { if(!busy) [NSApp terminate:nil]; }
- (void)applicationDidChangeScreenParameters:(NSNotification *)notification {
    generation++; redraw=YES; changed=YES; showLock.state=NSControlStateValueOn; match.enabled=NO; reapply.enabled=NO;
}
- (void)rebuild {
    unsigned prev[N]; int used=0;
    unsigned oldRef=count && ch[ref]->use.state ? ch[ref]->d : 0;
    BOOL foundRef=NO;
    for(int i=0;i<count;i++){
        if(ch[i]->use.state) prev[used++]=ch[i]->d;
        [ch[i] stop]; ch[i]=nil;
    }
    BOOL first=rows==nil;
    [rows removeFromSuperview];
    rows=[[NSView alloc] initWithFrame:NSMakeRect(0,150,984,384)];
    [win.contentView addSubview:rows];
    count=0; ref=0; redraw=NO; generation++;
    NSArray *screens=[NSScreen screens];
    for(NSUInteger k=0;k<screens.count && count<N;k++){
        NSScreen *s=[screens objectAtIndex:k];
        CGDirectDisplayID d=[[s.deviceDescription objectForKey:@"NSScreenNumber"] unsignedIntValue];
        if(!d) continue;
        int i=count++,y=336-i*48;
        Channel *a=ch[i]=[Channel new];
        a->d=d; a->m=current(d); a->mirrored=CGDisplayIsInMirrorSet(d);
        a->use=button(rows,self,@selector(group:),25,y+8,33,@"",YES);
        a->use.enabled=!a->mirrored;
        BOOL operatorScreen=(d==CGMainDisplayID()) || CGDisplayIsBuiltin(d);
        BOOL selected=first && screens.count<=4 && !operatorScreen;
        for(int p=0;p<used;p++) if(prev[p]==d) selected=YES;
        a->use.state=selected && !a->mirrored;
        a->master=button(rows,self,@selector(master:),60,y+8,71,@"Set",NO);
        a->master.tag=i;
        if(d==oldRef && a->use.state){ ref=i; foundRef=YES; }
        a->name=label(rows,144,y+22,202,13,YES,F(@"%d   %@",i+1,s.localizedName));
        a->mode=label(rows,144,y+3,204,11,NO,F(@"%zu × %zu   ·   ID %u",a->m.pw,a->m.ph,d));
        a->mode.textColor=[NSColor secondaryLabelColor];
        a->nominal=label(rows,352,y+13,84,13,NO,rateName(a->m.hz));
        a->measured=label(rows,438,y+13,82,13,NO,@"");
        a->offset=label(rows,524,y+13,86,13,NO,@"");
        a->gaps=label(rows,614,y+13,62,13,NO,@"");
        a->graph=[[Trace alloc] initWithFrame:NSMakeRect(680,y+7,108,33)];
        [rows addSubview:a->graph];
        a->state=label(rows,807,y+13,168,13,YES,@"");
    }
    if(oldRef && !foundRef) needReference=YES;
    [self group:nil];
}
- (void)group:(id)sender {
    if(sender && count && !ch[ref]->use.state) needReference=YES;
    generation++;
    if(count && !ch[ref]->use.state)
        for(int i=0;i<count;i++) if(ch[i]->use.state){ref=i;break;}
    for(int i=0;i<count;i++){
        Channel *a=ch[i];
        a->master.enabled=a->use.state && (needReference || i!=ref);
        a->master.title=!needReference && i==ref && a->use.state?@"Ref":@"Set";
        if(a->use.state) [a start]; else [a stop];
        a->graph->hist=(History){0}; fs_clear(&a->trend);
    }
    showLock.state=NSControlStateValueOn; [self update:NO];
}
- (void)master:(NSButton *)sender {
    if(sender.tag>=0 && sender.tag<count) {needReference=NO; ref=(int)sender.tag; [self group:sender];}
}
- (void)lock:(id)sender {
    [self update:NO];
}
- (void)ack:(id)sender {
    if(!redraw && !busy && !needReference){changed=NO;latched=nil;showLock.state=NSControlStateValueOn;[self update:NO];}
}
- (void)rescan:(id)sender { [self rebuild]; }
- (void)reset:(id)sender {
    if(busy) return;
    busy=YES;
    NSAlert *a=[NSAlert new]; a.messageText=@"Reset history?";
    a.informativeText=@"This clears the on-screen history, the export log and any latched warning. The autosaved file is kept.";
    [a addButtonWithTitle:@"Cancel"]; [a addButtonWithTitle:@"Reset"];
    BOOL yes=[a runModal]==NSAlertSecondButtonReturn;
    busy=NO;
    if(yes){[log removeAllObjects]; changed=NO; latched=nil; [self rebuild];}
}
- (void)tick:(NSTimer *)t {
    if(busy) return;
    if(redraw) [self rebuild];
    [self update:YES];
}
- (void)update:(BOOL)record {
    int selected=0,issues=0,different=0,alerts=0;
    for(int i=0;i<count;i++){
        Channel *a=ch[i];
        a->snapshot=a->sampler ? [a->sampler read] : (Clock){0};
        if(a->use.state) selected++;
    }
    if(selected && !activity) activity=[[NSProcessInfo processInfo]
        beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
        reason:@"Measure selected display refresh timing while the monitor window is closed"];
    if(!selected && activity) {
        [[NSProcessInfo processInfo] endActivity:activity]; activity=nil;
    }
    double now=nowSeconds();
    NSMutableString *chunk=[NSMutableString string];
    NSString *date=[dateFormat stringFromDate:[NSDate date]];
    for(int i=0;i<count;i++){
        Channel *a=ch[i],*base=ch[ref];
        Clock c=a->snapshot;
        BOOL use=a->use.state;
        Reading r=fs_reading(&a->trend,c,base->snapshot,a->m.hz,base->m.hz,now,i==ref,
                             [a live],!needReference && [base live],record && use);
        double delta=r.ms;
        BOOL ok=isfinite(delta);
        NSString *reason=a->mirrored?@"Mirrored":!use?@"Excluded":
            ![a live]?@"Link unavailable":F(@"%s",fs_reason(r.state));
        if(use && !ok) issues++;
        if(use && r.state==FS_RATE) different++;
        if(use && ok && fs_alert(r.state)) alerts++;
        NSString *drift=use && isfinite(r.usPerSec)?F(@"%+.1f",r.usPerSec):@"—";
        NSString *detail=use && isfinite(r.usPerSec)?F(@"%@  %@",reason,drift):reason;
        if(record && use && !needReference && fs_latches(r.state,c.gaps,a->seenGaps) && !latched)
            latched=F(@"Output %d: %s at %@",i+1,c.gaps>a->seenGaps?"Sample gap":fs_reason(r.state),date);
        if(record) a->seenGaps=c.gaps;
        a->measured.stringValue=use && fs_fresh(c,now)?rateName(c.rate):@"—";
        a->offset.stringValue=use && ok ? F(@"%+.3f",delta):@"—";
        a->gaps.stringValue=use?F(@"%lu",c.gaps):@"—";
        paint(a->state,detail,!use?[NSColor secondaryLabelColor]:!fs_alert(r.state)?[NSColor systemTealColor]:[NSColor systemOrangeColor]);
        a->graph->scale=base->m.hz;
        if(use && record) {
            fs_add(&a->graph->hist,delta);
            [chunk appendFormat:@"%@,%lu,%u,%u,%zu,%zu,%@,%@,%@,%lu,%@,%@,%@,macOS\n",date,generation,
                a->d,needReference?0:base->d,a->m.pw,a->m.ph,rateName(a->m.hz),a->measured.stringValue,
                a->offset.stringValue,c.gaps,reason,drift,event];
        }
        [a->graph setNeedsDisplay:YES];
    }
    if(record){
        if(selected) event=@"";
        if(chunk.length) {
            if(autosave && (fputs(chunk.UTF8String,autosave)<0 || fflush(autosave))){
                fclose(autosave); autosave=NULL; saveNote.stringValue=@"Autosave failed • export manually";
            }
            [log addObject:chunk];
            if(log.count>900) [log removeObjectAtIndex:0];
        }
    }
    BOOL more=[NSScreen screens].count>N;
    BOOL warn=needReference || changed || alerts || issues || selected<2 || more || latched;
    NSString *text=more?@"More than eight desktops • monitoring the first eight only":
        needReference?@"Reference unavailable • click Set on a selected output to resume comparisons":
        changed?@"Display change • check the group, then click Review done":
        selected<2?@"Choose at least two independent outputs to compare":
        different?F(@"%d selected   /   %d refresh rate mismatch%@",selected,different,different==1?@"":@"es"):
        issues?F(@"%d selected   /   timing unavailable or unsettled on %d",selected,issues):
        alerts?F(@"%d selected   /   timing warnings on %d • check offset and drift",selected,alerts):
        latched?F(@"Earlier warning • %@ • click Review done",latched):
        F(@"%d outputs at %@ Hz   /   matching reported rates",selected,rateName(ch[ref]->m.hz));
    paint(summary,text,warn?[NSColor systemOrangeColor]:[NSColor labelColor]);
    item.button.title=warn?@"FS !":F(@"FS %d",selected);
    item.button.toolTip=text;
    BOOL locked=showLock.state;
    BOOL ready=!busy && !locked && !redraw && !changed && !needReference && !more && selected>=2;
    match.enabled=ready && different>0 && issues==different;
    reapply.enabled=ready && !issues;
    revert.enabled=!busy && !locked && haveSaved;
    paint(note,locked?@"Show Lock on   •   Monitoring only. No display changes.":@"Setup mode   •   Rate changes may blank displays. Reapply may be ignored if modes already match. Use only off air.",
        locked?[NSColor secondaryLabelColor]:[NSColor systemOrangeColor]);
}
- (void)exportCSV:(id)sender {
    if(!log.count){alert(@"No history yet",@"Select outputs and wait for at least one sample.");return;}
    NSSavePanel *panel=[NSSavePanel savePanel]; panel.nameFieldStringValue=@"FrameSync.csv";
    if([panel runModal]!=NSModalResponseOK) return;
    NSMutableString *csv=[NSMutableString stringWithString:@CSV_HEADER];
    for(NSUInteger i=0;i<log.count;i++) [csv appendString:[log objectAtIndex:i]];
    NSError *error=nil;
    if(![csv writeToURL:panel.URL atomically:YES encoding:NSUTF8StringEncoding error:&error])
        alert(@"Could not save the CSV",error.localizedDescription);
}
- (void)match:(id)sender {
    BOOL sameModes=sender==reapply;
    if(busy || redraw || changed || needReference || showLock.state || !count ||
       (sameModes ? !reapply.enabled : !match.enabled)) return;
    busy=YES;
    CGDisplayModeRef before[N]={0}, after[N]={0};
    unsigned long scan=generation;
    double hz=ch[ref]->m.hz;
    NSMutableString *plan=[NSMutableString string];
    NSString *problem=nil;
    int edits=0;
    for(int i=0;i<count;i++){
        Channel *a=ch[i]; if(!a->use.state) continue;
        before[i]=CGDisplayCopyDisplayMode(a->d);
        Mode orig=modeInfo(before[i]);
        if(!CGDisplayIsActive(a->d) || CGDisplayIsInMirrorSet(a->d) ||
            !fs_compatible(a->m,orig,a->m.hz) || !fs_known(hz)){
            problem=@"A mode changed or has an unknown rate. Rescan and check Displays in System Settings."; break;
        }
        if(sameModes){
            if(!fs_equal(orig.hz,hz)){problem=@"Rates must match before reapplying the group.";break;}
            after[i]=CGDisplayModeRetain(before[i]); edits++;
            [plan appendFormat:@"Output %d  (ID %u)   %zu × %zu   %.3f Hz\n",i+1,a->d,orig.pw,orig.ph,orig.hz];
            continue;
        }
        if(fs_equal(orig.hz,hz)) continue;
        after[i]=candidate(a->d,orig,hz);
        if(!after[i]){
            problem=F(@"Output %d has no compatible %.3f Hz mode with matching dimensions and flags. No changes applied.",i+1,hz);break;
        }
        edits++;
        [plan appendFormat:@"Output %d  (ID %u)     %.3f → %.3f Hz\n",i+1,a->d,orig.hz,hz];
    }
    if(problem) alert(@"Cannot match the group",problem);
    if(!problem && edits){
        NSAlert *a=[NSAlert new]; a.messageText=sameModes?@"Reapply existing modes together?":@"Match refresh rates for this login session?";
        a.informativeText=F(@"%@\nDisplays may blank or rearrange. Check HDR, color and routing afterward. Changes last until logout or until changed in Displays. Matching rates does not guarantee frame lock.",plan);
        if(sameModes) a.informativeText=F(@"%@\nExperimental. Displays may blank or rearrange. macOS often ignores a request to set a display to the mode it already has, so Reapply group can be a no-op and may not restart a clock. Compare timing before and after. This does not force frame lock.",plan);
        [a addButtonWithTitle:@"Cancel"]; [a addButtonWithTitle:@"Apply off air"];
        if([a runModal]==NSAlertSecondButtonReturn) {
            BOOL valid=scan==generation && !redraw && !showLock.state;
            for(int i=0;i<count && valid;i++) if(before[i]){
                CGDirectDisplayID d=ch[i]->d;
                CGDisplayModeRef same=CGDisplayCopyDisplayMode(d);
                valid=same && CGDisplayIsActive(d) && !CGDisplayIsInMirrorSet(d)
                    && CGDisplayModeGetIODisplayModeID(same)==CGDisplayModeGetIODisplayModeID(before[i])
                    && fs_compatible(ch[i]->m,modeInfo(same),ch[i]->m.hz);
                if(same) CGDisplayModeRelease(same);
            }
            if(!valid) alert(@"Display configuration changed",@"No changes applied. Rescan before trying again.");
            else {
                [self saveOriginalModes];
                CGDirectDisplayID ids[N]={0};
                for(int i=0;i<count;i++) ids[i]=ch[i]->d;
                CGError err=fs_apply(ids,after,count,showLock.state,redraw || changed,scan,&generation);
                if(err) alert(@"macOS rejected the change",F(@"Configuration error %d. Check Displays in System Settings.",err));
                else {
                    changed=YES;
                    showLock.state=NSControlStateValueOn;
                    event=sameModes?@"reapply_requested":@"match_requested";
                    BOOL verified=YES;
                    for(int i=0;i<count;i++) if(before[i] && !fs_compatible(ch[i]->m,current(ch[i]->d),hz)) verified=NO;
                    if(!verified) alert(@"Check display settings",@"macOS accepted the request but the new modes could not all be verified. Check Displays in System Settings.");
                }
            }
        }
    }
    for(int i=0;i<N;i++){
        if(before[i]) CGDisplayModeRelease(before[i]);
        if(after[i]) CGDisplayModeRelease(after[i]);
    }
    busy=NO; [self rebuild];
}
- (void)revert:(id)sender {
    if(busy || !haveSaved || showLock.state) {
        if(showLock.state) alert(@"Turn off Show Lock to revert",@"Revert restores the modes saved before the last Match rates or Reapply request.");
        return;
    }
    busy=YES;
    CGDisplayModeRef after[N]={0};
    CGDirectDisplayID ids[N]={0};
    int n=0;
    NSMutableString *plan=[NSMutableString string];
    for(int i=0;i<count && n<N;i++) {
        Channel *a=ch[i];
        ids[n]=a->d;
        for(int s=0;s<savedCount;s++) if(savedIDs[s]==a->d && savedModes[s]) {
            after[n]=CGDisplayModeRetain(savedModes[s]);
            Mode m=modeInfo(savedModes[s]);
            [plan appendFormat:@"Output %d  (ID %u)   %zu × %zu   %.3f Hz\n",i+1,a->d,m.pw,m.ph,m.hz];
            break;
        }
        n++;
    }
    NSAlert *ask=[NSAlert new];
    ask.messageText=@"Restore the saved display modes?";
    ask.informativeText=F(@"%@\nThis reapplies the configuration captured before the last change. Displays may blank.",plan);
    [ask addButtonWithTitle:@"Cancel"]; [ask addButtonWithTitle:@"Revert off air"];
    if([ask runModal]==NSAlertSecondButtonReturn) {
        unsigned long scan=generation;
        CGError err=fs_apply(ids,after,n,showLock.state,redraw || changed,scan,&generation);
        if(err) alert(@"macOS rejected the revert",F(@"Configuration error %d. Check Displays in System Settings.",err));
        else { changed=YES; event=@"revert_requested"; showLock.state=NSControlStateValueOn; }
    }
    for(int i=0;i<N;i++) if(after[i]) CGDisplayModeRelease(after[i]);
    busy=NO; [self rebuild];
}
@end

// Optional on-Mac diagnostic. Reads timing only, even if the GUI is open.
static int probeOutputs(int argc, const char *argv[]) {
    NSArray *screens=[NSScreen screens];
    Channel *all[N]={nil};
    BOOL wanted[N]={0};
    BOOL filter=argc>2;
    NSUInteger count=0;
    printf("FrameSync 0.2.2 • read-only output test • %lu desktop(s)\n",(unsigned long)screens.count);
    for(NSUInteger i=0;i<screens.count && count<N;i++){
        NSScreen *screen=[screens objectAtIndex:i];
        CGDirectDisplayID d=[[screen.deviceDescription objectForKey:@"NSScreenNumber"] unsignedIntValue];
        if(!d) continue;
        BOOL selected=!filter;
        if(filter) for(int a=2;a<argc;a++) if((CGDirectDisplayID)strtoul(argv[a],NULL,10)==d) selected=YES;
        if(!selected) continue;
        Channel *ch=all[count]=[Channel new];
        ch->d=d; ch->m=current(d); ch->mirrored=CGDisplayIsInMirrorSet(d);
        BOOL active=CGDisplayIsActive(d) && !ch->mirrored && fs_known(ch->m.hz);
        wanted[count]=active;
        if(active) [ch start];
        count++;
    }
    puts("Collecting ten seconds of display-link timing…");
    fflush(stdout);
    int base=-1;
    for(NSUInteger i=0;i<count;i++) if(wanted[i] && all[i] && [all[i] live]){base=(int)i;break;}
    Reading last[N]; FSState fault[N];
    for(int i=0;i<N;i++){last[i]=(Reading){NAN,NAN,FS_COLLECT};fault[i]=FS_COLLECT;}
    for(int t=0;t<10;t++){
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];
        if(base<0) continue;
        Clock r=[all[base]->sampler read];
        double now=nowSeconds();
        for(NSUInteger i=0;i<count;i++){
            Channel *a=all[i]; if(!a || ![a live]) continue;
            Clock c=[a->sampler read];
            last[i]=fs_reading(&a->trend,c,r,a->m.hz,all[base]->m.hz,now,(int)i==base,true,true,true);
            if(fs_latches(last[i].state,c.gaps,a->seenGaps)) fault[i]=c.gaps>a->seenGaps?FS_GAP:last[i].state;
            a->seenGaps=c.gaps;
        }
    }
    if(base>=0) printf("Reference for predicted offsets: ID %u\n",all[base]->d);
    int live=0, considered=0;
    for(NSUInteger i=0;i<count;i++){
        Channel *a=all[i];
        Clock c=a->sampler?[a->sampler read]:(Clock){0};
        BOOL fresh=[a live] && fs_fresh(c,nowSeconds()) && fs_known(c.rate);
        if(wanted[i]) { considered++; live+=fresh; }
        const char *state=a->mirrored?"mirrored":!CGDisplayIsActive(a->d)?"inactive":
            !fs_known(a->m.hz)?"timing-less":fresh?"timing received":"timing unavailable";
        printf("ID %u | %zu x %zu | mode %.3f Hz | link %.3f Hz | %lu gaps | %s\n",
            a->d,a->m.pw,a->m.ph,a->m.hz,fresh?c.rate:0,c.gaps,state);
        NSString *offStr=isfinite(last[i].ms)?F(@"%+.3f ms",last[i].ms):@"—";
        NSString *drStr=isfinite(last[i].usPerSec)?F(@"%+.1f us/s",last[i].usPerSec):@"—";
        printf("    predicted offset %s (within one frame) | drift %s | %s | warning seen: %s\n",
            offStr.UTF8String, drStr.UTF8String,
            [a live]?fs_reason(last[i].state):"no link",
            fault[i]==FS_COLLECT?"none":fs_reason(fault[i]));
        [a stop];
    }
    printf("%d of %d selected/active outputs have timing. Mirrored and timing-less displays are ignored. Hardware lock is unverified.\n",live,considered);
    return considered && live==considered?0:1;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app=[NSApplication sharedApplication];
        if(argc>=2 && !strcmp(argv[1],"--probe")) return probeOutputs(argc,argv);
        Monitor * __attribute__((objc_precise_lifetime)) controller=[Monitor new];
        app.delegate=controller;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [app run];
    }
    return 0;
}
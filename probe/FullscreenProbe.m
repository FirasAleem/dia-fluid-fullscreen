// Diagnostic local tweak (not shipped): logs Dia's fullscreen sequence with mach timestamps so it can be lined
// up with fscap's display-time samples. Output: ~/Library/Logs/FluidFullscreen/probe.log
//
// Logged: fullscreen key presses (f / Esc), NSWindow fullscreen notifications, toggleFullScreen: with caller
// stack, frame changes and window moves of the views that host web content, and, on every display refresh for
// 2.5 s after any of those, a snapshot of windows and the content views' geometry, visibility and layers.
#import "StdPatch/StdPatch.h"
#import <mach/mach_time.h>
#import <objc/message.h>
#import <notify.h>

static FILE *FPLog;
static CFTimeInterval FPUntil;
static id FPLink;
static id FPKeyMonitor;
static NSMutableArray *FPObservers;

static double FPNow(void) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return (double)mach_absolute_time() * tb.numer / tb.denom / 1e9;
}

static void FPWrite(NSString *line) {
    if (!FPLog) return;
    fprintf(FPLog, "%.6f %s\n", FPNow(), line.UTF8String);
    fflush(FPLog);
}

static const char *FPWatched[] = {
    "_TtC6Window20ContentContainerView", "_TtC11ContentPane15ContentPaneView", "WebContentsPaneHostView",
    "WebContentsHostView", "WebContentsViewCocoa", "RenderWidgetHostViewCocoa", "PaneHostCompositorOverlayView",
    "_TtC10TabSidebarP33_1737451677CA9CA733FCF78BBDD9DE8A24SidebarContainerRootView", NULL};

static NSString *FPShort(id object) {
    NSString *name = NSStringFromClass([object class]);
    NSRange r = [name rangeOfString:@"P33_"];
    return r.location == NSNotFound ? name : [name substringToIndex:r.location];
}

static NSString *FPLayer(CALayer *layer, int depth) {
    if (!layer || depth > 3) return @"";
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@%@%@ b=%@ op=%.2f%@", FPShort(layer),
        layer.hidden ? @"[H]" : @"", layer.contents ? [NSString stringWithFormat:@"<%@>", FPShort(layer.contents)] : @"",
        NSStringFromRect(layer.frame), layer.opacity, layer.animationKeys.count ? [NSString stringWithFormat:@" anim=%@", layer.animationKeys] : @""];
    if (layer.sublayers.count) {
        [s appendString:@" {"];
        for (CALayer *sub in layer.sublayers) [s appendFormat:@" %@;", FPLayer(sub, depth + 1)];
        [s appendString:@" }"];
    }
    return s;
}

static void FPSnapshot(NSString *why) {
    NSMutableString *s = [NSMutableString stringWithFormat:@"SNAP %@", why];
    for (NSWindow *w in NSApp.windows) {
        if (!w.visible && !w.isMiniaturized) continue;
        [s appendFormat:@"\n  W %@ %p frame=%@ fs=%d lvl=%ld a=%.2f key=%d occl=%lu", FPShort(w), w, NSStringFromRect(w.frame),
            (int)!!(w.styleMask & NSWindowStyleMaskFullScreen), (long)w.level, w.alphaValue, w.isKeyWindow,
            (unsigned long)w.occlusionState];
    }
    for (const char **name = FPWatched; *name; name++) {
        for (NSView *v in DPFindAllViews(*name)) {
            NSRect inWindow = v.window ? [v convertRect:v.bounds toView:nil] : v.frame;
            [s appendFormat:@"\n  V %@ %p win=%@ sup=%@ r=%@ hid=%d eff=%d a=%.2f", FPShort(v), v,
                v.window ? [NSString stringWithFormat:@"%p", v.window] : @"nil", FPShort(v.superview),
                NSStringFromRect(inWindow), v.hidden, v.hiddenOrHasHiddenAncestor, v.alphaValue];
            if (!strcmp(*name, "PaneHostCompositorOverlayView") || !strcmp(*name, "RenderWidgetHostViewCocoa") ||
                !strcmp(*name, "WebContentsViewCocoa"))
                [s appendFormat:@"\n    L %@", FPLayer(v.layer, 0)];
        }
    }
    FPWrite(s);
}

@interface FPTicker : NSObject
@end
@implementation FPTicker
- (void)tick:(CADisplayLink *)link {
    if (CACurrentMediaTime() > FPUntil) {
        [link invalidate];
        FPLink = nil;
        FPWrite(@"TICK end");
        return;
    }
    FPSnapshot([NSString stringWithFormat:@"tick target=%.6f", link.targetTimestamp]);
}
@end

static void FPArm(NSString *why) {
    FPWrite(why);
    FPUntil = CACurrentMediaTime() + 2.5;
    if (FPLink) return;
    static FPTicker *ticker;
    ticker = ticker ?: [FPTicker new];
    FPLink = [NSScreen.mainScreen displayLinkWithTarget:ticker selector:@selector(tick:)];
    [FPLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

static void FPToggle(NSWindow *self, SEL _cmd, id sender) {
    NSArray *stack = [NSThread callStackSymbols];
    FPArm([NSString stringWithFormat:@"toggleFullScreen: %@ fs=%d\n%@", FPShort(self),
        (int)!!(self.styleMask & NSWindowStyleMaskFullScreen),
        [[stack subarrayWithRange:NSMakeRange(0, MIN(stack.count, 24))] componentsJoinedByString:@"\n"]]);
    DPCallOriginal(FPToggle, self, sender);
    FPWrite(@"toggleFullScreen: returned");
}

static void FPSetFrameSize(NSView *self, SEL _cmd, NSSize size) {
    if (!NSEqualSizes(self.frame.size, size)) FPArm([NSString stringWithFormat:@"setFrameSize %@ %p %@ -> %@", FPShort(self), self, NSStringFromSize(self.frame.size), NSStringFromSize(size)]);
    DPCallOriginal(FPSetFrameSize, self, size);
}

static void FPMoveToWindow(NSView *self, SEL _cmd) {
    FPArm([NSString stringWithFormat:@"viewDidMoveToWindow %@ %p -> %p sup=%@", FPShort(self), self, self.window, FPShort(self.superview)]);
    DPCallOriginal(FPMoveToWindow, self);
}

static void FPMoveToSuperview(NSView *self, SEL _cmd) {
    FPArm([NSString stringWithFormat:@"viewDidMoveToSuperview %@ %p -> %@ %p", FPShort(self), self, FPShort(self.superview), self.superview]);
    DPCallOriginal(FPMoveToSuperview, self);
}

static void FPSetHidden(NSView *self, SEL _cmd, BOOL hidden) {
    if (self.hidden != hidden) FPArm([NSString stringWithFormat:@"setHidden %@ %p %d", FPShort(self), self, hidden]);
    DPCallOriginal(FPSetHidden, self, hidden);
}

// Experiment: while armed, hold a Hidden visibility update for 150 ms and drop it if the web contents view is back
// in a visible window by then. On only when ~/Library/Logs/FluidFullscreen/hold-visibility exists.
static CFTimeInterval FPArmedUntil;
static BOOL FPHoldEnabled, FPReevaluating;
static void FPVisibility(NSView *self, SEL _cmd, long visibility) {
    BOOL armed = CACurrentMediaTime() < FPArmedUntil;
    FPArm([NSString stringWithFormat:@"updateWebContentsVisibility %ld %@ %p win=%p hid=%d armed=%d", visibility, FPShort(self), self,
        self.window, self.hiddenOrHasHiddenAncestor, armed]);
    if (FPHoldEnabled && armed && visibility != 0 && !FPReevaluating) {
        __weak NSView *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            NSView *view = weakSelf;
            if (!view) return;
            FPWrite([NSString stringWithFormat:@"hold expired win=%p hid=%d", view.window, view.hiddenOrHasHiddenAncestor]);
            FPReevaluating = YES;
            if (view.window && !view.hiddenOrHasHiddenAncestor) ((void (*)(id, SEL))objc_msgSend)(view, @selector(updateWebContentsVisibility));
            else DPCallOriginal(FPVisibility, view, visibility);
            FPReevaluating = NO;
        });
        return;
    }
    DPCallOriginal(FPVisibility, self, visibility);
}

// Experiment: `notifyutil -p dev.fluidfullscreen.mirror` adds a second CALayerHost for the largest web content host
// (same contextId and hostingToken), scaled into the top-left corner with a green border; posting again removes it.
static CALayer *FPMirror;
static CALayer *FPLargestHost(CALayer *root) {
    CALayer *best = nil;
    NSMutableArray<CALayer *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count) {
        CALayer *l = queue.firstObject; [queue removeObjectAtIndex:0];
        if ([l isKindOfClass:NSClassFromString(@"CALayerHost")] && l.bounds.size.width * l.bounds.size.height > best.bounds.size.width * best.bounds.size.height) best = l;
        if (l.sublayers) [queue addObjectsFromArray:l.sublayers];
    }
    return best;
}
static void FPToggleMirror(void) {
    NSWindow *w = nil;
    for (NSWindow *c in NSApp.windows) if (DPIsKind(c, DPDiaWindow) && c.visible) { w = c; break; }
    if (FPMirror) { [FPMirror removeFromSuperlayer]; FPMirror = nil; FPWrite(@"MIRROR removed"); return; }
    CALayer *host = FPLargestHost(w.contentView.superview.layer ?: w.contentView.layer);
    if (!host) { FPWrite(@"MIRROR no host"); return; }
    id ctx = DPValueForKey(host, @"contextId"), token = DPValueForKey(host, @"hostingToken");
    CALayer *m = [NSClassFromString(@"CALayerHost") new];
    DPSetValueForKey(m, @"contextId", ctx);
    if (token) DPSetValueForKey(m, @"hostingToken", token);
    DPWithoutAnimation(^{
        m.anchorPoint = CGPointZero;
        m.bounds = host.bounds;
        m.position = CGPointMake(20, 20);
        m.transform = CATransform3DMakeScale(0.35, 0.35, 1);
        m.borderWidth = 6;
        m.borderColor = NSColor.greenColor.CGColor;
        [w.contentView.layer addSublayer:m];
    });
    FPMirror = m;
    FPWrite([NSString stringWithFormat:@"MIRROR added ctx=%@ token=%@ host=%@", ctx, token, host]);
}

static void FPInstall(void) {
    if (FPLog) return;
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/FluidFullscreen"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    FPLog = fopen([dir stringByAppendingPathComponent:@"probe.log"].fileSystemRepresentation, "a");
    FPWrite(@"probe on");
    FPHoldEnabled = [NSFileManager.defaultManager fileExistsAtPath:[dir stringByAppendingPathComponent:@"hold-visibility"]];
    FPWrite([NSString stringWithFormat:@"hold-visibility %d", FPHoldEnabled]);
    DPHook("WebContentsViewCocoa", @selector(updateWebContentsVisibility:), (IMP)FPVisibility);
    DPHook(DPDiaWindow, @selector(toggleFullScreen:), (IMP)FPToggle);
    for (const char **name = FPWatched; *name; name++) {
        DPHook(*name, @selector(setFrameSize:), (IMP)FPSetFrameSize);
        DPHook(*name, @selector(viewDidMoveToWindow), (IMP)FPMoveToWindow);
        DPHook(*name, @selector(viewDidMoveToSuperview), (IMP)FPMoveToSuperview);
        DPHook(*name, @selector(setHidden:), (IMP)FPSetHidden);
    }
    int token;
    notify_register_dispatch("dev.fluidfullscreen.mirror", &token, dispatch_get_main_queue(), ^(int t) { FPToggleMirror(); });
    FPObservers = [NSMutableArray array];
    for (NSString *n in @[NSWindowWillEnterFullScreenNotification, NSWindowDidEnterFullScreenNotification,
                          NSWindowWillExitFullScreenNotification, NSWindowDidExitFullScreenNotification,
                          NSWindowDidResizeNotification, NSWindowDidChangeScreenNotification]) {
        [FPObservers addObject:[NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSWindow *w = note.object;
            FPArm([NSString stringWithFormat:@"%@ %@ %p frame=%@", note.name, FPShort(w), w, NSStringFromRect(w.frame)]);
            FPSnapshot(note.name);
        }]];
    }
    FPKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        if ([e.charactersIgnoringModifiers isEqualToString:@"f"] || e.keyCode == 53)
        {
            FPArmedUntil = CACurrentMediaTime() + 1.0;
            FPArm([NSString stringWithFormat:@"KEY %@ eventTime=%.6f", e.keyCode == 53 ? @"esc" : @"f", e.timestamp]);
        }
        return e;
    }];
}

DP_PATCH(FluidFullscreenProbe) {
    .key = @"fluidFullscreenProbe",
    .defaultOn = YES,
    .title = @"Fluid Fullscreen Probe",
    .detail = @"Diagnostic: logs the fullscreen transition sequence to ~/Library/Logs/FluidFullscreen.",
    .symbol = @"waveform.path.ecg",
    .tint = @"systemGrayColor",
    .relaunch = YES,
    .install = FPInstall,  // diagnostic only: always installs at launch
};

// Fluid Fullscreen — a DiaTweaks Local Tweak.
//
// Stock Dia, on an HTML fullscreen request, moves the web contents into a freshly built fullscreen pane. That pane's
// compositor needs ~250–650 ms before it shows the video, so the transition shows grey (enter) or black (exit).
// Chromium itself already lays the element out fullscreen inside the *existing* pane within a frame, with the video
// never stopping. So this tweak never lets Dia swap panes:
//
//   • The page's request is answered by the tweak, not by Dia's handler: the window goes native fullscreen, the
//     sidebar is hidden and the existing pane is laid out over the whole window. The web contents never leaves its
//     compositor, so there is always live content.
//   • The motion is drawn by an overlay window holding a mirror of that pane's CALayerHost (same remote context, the
//     window server draws it; nothing is copied), over a black backdrop. Entering, Dia's window stays under it while it
//     zooms (the page area covered, the rest dimming) and is hidden before the Space change; leaving, from the start.
//   • Enter: zoom first (page area → screen, WebKit's geometry), *then* ask AppKit for the Space change, so the motion
//     never runs while the window server is switching Spaces. The overlay is one of the windows AppKit animates and is
//     resized by 1 pt per frame (macOS 27 shows such windows frozen otherwise). Dia's window takes its fullscreen size
//     early in the Space slide, while the overlay is briefly not nudged, so the page's redraw at the new size is not
//     seen; the page is kept "visible" to Chromium meanwhile so it can redraw.
//   • 0.4: the zoom starts and ends at the video's own rectangle (asked from the page by a read-only script, ahead of
//     the request, just after a click or an f/Esc key has reached the page). Exit shrinks the live video into its place
//     while the page grows round it.
//   • 0.5: a held frame covers the page's layout switch both ways (the page draws its own video into a canvas; the
//     browser refuses that for cross-origin and DRM video, which keep the uncovered switch). Behind it the pane takes its
//     final size at once (fullscreen entering, windowed leaving), so the page lays itself out once and the window's
//     resize asks nothing more of it; the frame fades into the live video once the page reports that layout. Without a
//     held frame, exit re-poses 1:1 at landing. Dia 1.62's inset, rounded pane is made to fill the screen.
//   • No cost outside fullscreen: other keys, Dia's own controls and pages without a video run nothing; hooks on hot
//     paths (commits, visibility, frames) do one check and return unless a transition is running.
//   • (0.3 exit, kept as the fallback when no video answers) the page leaves fullscreen first, the overlay holds the fullscreen picture;
//     then the page slides 1:1 from the screen's top-left into its window position, so it never shrinks and regrows.
//   • Chromium's CATransactionCoordinator would hold this process's commits (and so the overlay) while the pane
//     resizes; its pre-commit wait is skipped while the overlay is up (Dia's window is invisible anyway).
//   • Leaving through the window (green button, menu, Mission Control) also asks the page to leave fullscreen
//     (-[ArcWebContents exitFullscreen]). Requests that arrive mid-transition are queued and run when it lands.
// Reduce Motion or a Dia build without the expected classes keep Dia's stock behaviour. Watchdogs always restore Dia's
// window, sidebar and layout and remove the overlay.
#import "StdPatch/StdPatch.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <mach/mach_time.h>
#import <ImageIO/ImageIO.h>

#pragma mark - Settings and logging

// defaults write com.diapatches fluidFullscreenDuration -float 0.5        zoom duration in seconds (default 0.5)
// defaults write com.diapatches fluidFullscreenDiagnostics -bool YES       log to ~/Library/Logs/FluidFullscreen/tweak.log
// defaults write com.diapatches fluidFullscreenStockPanes -bool YES        Dia's own fullscreen (tweak inactive)
static NSString *const FFDurationKey = @"fluidFullscreenDuration";
static NSString *const FFDiagnosticsKey = @"fluidFullscreenDiagnostics";
extern DPPatch FluidFullscreen;

static void FFLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static BOOL FFDiagnostics(void) {
    static int on = -1;  // read once per launch
    if (on < 0) on = [DPSettingsDefaults() boolForKey:FFDiagnosticsKey];
    return on;
}
static void FFLog(NSString *format, ...) {
    if (!FFDiagnostics()) return;
    static FILE *file;
    if (!file) {
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/FluidFullscreen"];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
        file = fopen([dir stringByAppendingPathComponent:@"tweak.log"].fileSystemRepresentation, "a");
        if (!file) return;
    }
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    fprintf(file, "%.6f %s\n", (double)mach_absolute_time() * tb.numer / tb.denom / 1e9, line.UTF8String);
    fflush(file);
}

static double FFDuration(void) {
    double d = [DPSettingsDefaults() doubleForKey:FFDurationKey];
    return d >= 0.1 && d <= 2 ? d : 0.5;
}

#pragma mark - Dia structure

static const char *FFPaneHost = "WebContentsPaneHostView";
static const char *FFOverlayView = "PaneHostCompositorOverlayView";
static const char *FFWebContent = "_TtC3ADK18WebContentChromium";
static const char *FFSidebarCorner = "_TtC10TabSidebar17SidebarCornerView";  // window buttons + tab button, top left

static BOOL FFIsDiaWindow(NSWindow *window) { return window && DPIsKind(window, DPDiaWindow); }

/// The CALayerHost that shows a pane's compositor output, or nil if the pane has none.
static CALayer *FFHostIn(NSView *paneHost) {
    NSView *overlay = DPSubview(paneHost, FFOverlayView);
    for (CALayer *layer in overlay.layer.sublayers)
        if ([layer isKindOfClass:NSClassFromString(@"CALayerHost")] && [DPValueForKey(layer, @"contextId") unsignedIntValue]) return layer;
    return nil;
}

/// The pane host showing the focused web contents in `window`, else the largest visible one with a compositor host.
/// Views of `className` in `window` only (DPFindViews walks every view of every window of the app).
static void FFCollect(NSView *view, Class cls, NSMutableArray<NSView *> *out) {
    if ([view isKindOfClass:cls]) [out addObject:view];
    for (NSView *sub in view.subviews) FFCollect(sub, cls, out);
}
static NSArray<NSView *> *FFViewsIn(NSWindow *window, const char *className) {
    Class cls = objc_getClass(className);
    NSMutableArray<NSView *> *views = [NSMutableArray array];
    if (cls && window.contentView) FFCollect(window.contentView, cls, views);
    return views;
}

static NSView *FFActivePane(NSWindow *window) {
    NSView *best = nil;
    NSResponder *first = window.firstResponder;
    for (NSView *pane in FFViewsIn(window, FFPaneHost)) {
        if (pane.hiddenOrHasHiddenAncestor || !FFHostIn(pane)) continue;
        if ([first isKindOfClass:NSView.class] && [(NSView *)first isDescendantOf:pane]) return pane;
        if (!best || pane.bounds.size.width * pane.bounds.size.height > best.bounds.size.width * best.bounds.size.height) best = pane;
    }
    return best;
}

static NSRect FFScreenRect(NSView *view) { return [view.window convertRectToScreen:[view convertRect:view.bounds toView:nil]]; }

/// The frame AppKit gives a fullscreen window on `screen`: everything below a camera housing, if there is one.
/// Below the camera housing on a display that has one, as every fullscreen app (using the strip beside it put the
/// page's own title under the screen's top edge).
static NSRect FFFullscreenFrame(NSScreen *screen) {
    // AppKit keeps the menu bar's full height clear (33 pt on a 32 pt housing here); a frame 1 pt off makes AppKit resize
    // the window again at the end of the slide, and the page redraws at each size.
    NSRect frame = screen.frame;
    CGFloat top = screen.safeAreaInsets.top;
    if (top > 0) top = MAX(top, NSMaxY(screen.frame) - NSMaxY(screen.visibleFrame));
    frame.size.height -= top;
    return frame;
}



#pragma mark - Content fullscreen without a pane swap

@interface NSObject (FFArcWebContents)
- (void)exitFullscreen;  // -[ArcWebContents exitFullscreen], checked at install
@end

/// Windows whose page is fullscreen through this tweak → the web contents to tell when the window leaves first.
static NSMapTable<NSWindow *, id> *FFContentFullscreen;

static BOOL FFIsContentFullscreen(NSWindow *window) { return window && [FFContentFullscreen objectForKey:window] != nil; }

/// Dia 1.62 sets the pane a few points inside its frame (a border round it, rounded corners). In content fullscreen
/// every view from the pane up to the window that sits a few points inside its parent is made to fill it, and kept so.
static NSHashTable<NSView *> *FFFilled;
static NSMapTable<CALayer *, NSNumber *> *FFRadii;  // corner radii taken off, put back on leaving
/// Entering: the pane is given its fullscreen size behind the held frame and kept at it until the window has that size
/// too, so the page lays itself out once, early, and the window's resize in the Space change asks nothing of it.
static NSMapTable<NSView *, NSValue *> *FFHeldSizes;
static void FFFilled_setFrame(NSView *self, SEL _cmd, NSRect frame) {
    if (FFFilled.count && [FFFilled containsObject:self] && self.superview && FFIsContentFullscreen(self.window)) frame = self.superview.bounds;
    NSValue *held = FFHeldSizes.count ? [FFHeldSizes objectForKey:self] : nil;
    if (held) frame.size = held.sizeValue;
    DPCallOriginal(FFFilled_setFrame, self, frame);
}
static void FFHoldPane(NSView *pane, NSSize size) {
    FFHeldSizes = FFHeldSizes ?: [NSMapTable weakToStrongObjectsMapTable];
    DPHookClass(pane.class, @selector(setFrame:), (IMP)FFFilled_setFrame);
    [FFHeldSizes setObject:[NSValue valueWithSize:size] forKey:pane];
    pane.frame = (NSRect){pane.frame.origin, size};
}
static void FFFillPane(NSWindow *window) {
    NSMutableString *chain = FFDiagnostics() ? [NSMutableString string] : nil;
    for (NSView *v = FFActivePane(window); v.superview && v != window.contentView; v = v.superview) {
        NSRect b = v.superview.bounds, f = v.frame;
        CGFloat l = NSMinX(f) - NSMinX(b), r = NSMaxX(b) - NSMaxX(f), d = NSMinY(f) - NSMinY(b), u = NSMaxY(b) - NSMaxY(f);
        BOOL inset = !NSEqualRects(f, b) && MIN(MIN(l, r), MIN(d, u)) > -0.5 && MAX(MAX(l, r), MAX(d, u)) <= 16;
        [chain appendFormat:@"\n  %@ %@ in %@ radius %.1f border %.1f%@", NSStringFromClass(v.class), NSStringFromRect(f),
                            NSStringFromSize(b.size), v.layer.cornerRadius, v.layer.borderWidth, inset ? @" -> filled" : @""];
        if (v.layer.cornerRadius > 0 && ![FFRadii objectForKey:v.layer]) {  // square at the screen's edges
            [FFRadii setObject:@(v.layer.cornerRadius) forKey:v.layer];
            v.layer.cornerRadius = 0;
        }
        if (!inset && ![FFFilled containsObject:v]) continue;
        DPHookClass(v.class, @selector(setFrame:), (IMP)FFFilled_setFrame);
        [FFFilled addObject:v];
        v.frame = b;
    }
    if (chain) FFLog(@"pane chain:%@", chain);
}
static void FFUnfillPane(NSWindow *window) {
    for (NSView *v in FFFilled.allObjects) if (v.window == window || !v.window) [FFFilled removeObject:v];
    for (CALayer *layer in FFRadii.keyEnumerator.allObjects) {
        layer.cornerRadius = [FFRadii objectForKey:layer].doubleValue;
        [FFRadii removeObjectForKey:layer];
    }
}

static void FFRelayout(NSWindow *window) {
    BOOL full = FFIsContentFullscreen(window);
    if (!full) FFUnfillPane(window);  // before Dia lays them out again
    for (NSView *v in FFViewsIn(window, DPDiaSidebarContainerRoot)) v.hidden = full;
    for (NSView *v in FFViewsIn(window, DPDiaFloatingSidebar)) v.hidden = full;
    for (NSView *v in FFViewsIn(window, FFSidebarCorner)) v.hidden = full;
    NSArray<NSView *> *containers = FFViewsIn(window, DPDiaContentContainer);
    for (NSView *v in containers) [v.superview setNeedsLayout:YES];
    [window.contentView setNeedsLayout:YES];
    [window.contentView layoutSubtreeIfNeeded];
    // Dia may lay the container out only on its own schedule; set it directly as well.
    if (full) {
        for (NSView *v in containers)
            if (v.superview) v.frame = v.superview.bounds;
        FFFillPane(window);
    }
}

/// While the page is fullscreen, the content container covers the whole window (the sidebar is hidden).
static void FFContainer_setFrame(NSView *self, SEL _cmd, NSRect frame) {
    if (FFIsContentFullscreen(self.window) && self.superview) {
        frame = self.superview.bounds;
        self.layer.cornerRadius = 0;
    }
    DPCallOriginal(FFContainer_setFrame, self, frame);
}

static void FFSidebar_setHidden(NSView *self, SEL _cmd, BOOL hidden) {
    DPCallOriginal(FFSidebar_setHidden, self, (BOOL)(hidden || FFIsContentFullscreen(self.window)));
}

#pragma mark - Transition state

typedef NS_ENUM(NSInteger, FFPhase) { FFArmedEnter, FFEntering, FFArmedExit, FFExiting };

typedef struct { CATransform3D zoom; CGRect clip; } FFPose;

@interface FFTransition : NSObject
@property(nonatomic) FFPhase phase;
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) CFTimeInterval started;
@property(nonatomic) NSRect pageRect;       // the page area in screen coordinates while windowed
@property(nonatomic) NSRect windowedFrame;  // Dia's window frame while windowed
@property(nonatomic, weak) NSView *pane;
@property(nonatomic, strong) NSWindow *overlay;
@property(nonatomic, strong) CALayer *backdrop, *zoom, *clip, *mirror;
@property(nonatomic, strong) CALayer *still;
@property(nonatomic, strong) CALayer *pageBlack;
@property(nonatomic) CFTimeInterval zoomBegin;  // enter: when the zoom's motion began (media time)
@property(nonatomic, weak) id page;              // the web contents going fullscreen or coming back
@property(nonatomic) CGFloat laidOutWidth;       // the viewport width the page reports once laid out at the held size
@property(nonatomic) BOOL inlineZoom;           // enter: zooming the inline page until the held frame takes over
@property(nonatomic) BOOL stillAsked;           // exit: a held frame is on its way
@property(nonatomic) CFTimeInterval shrinkBegin; // exit: when the shrink's motion began (media time), 0 until then
@property(nonatomic, strong) id link;
@property(nonatomic) BOOL wiggle;
@property(nonatomic) BOOL slid;                       // exit: the slide has started
@property(nonatomic) BOOL zoomed;                     // enter: the zoom has started
@property(nonatomic) BOOL exitPosed, exitAnswered;
@property(nonatomic, copy) void (^startAsking)(void);                  // exit: the page reported its video, poses below are set
@property(nonatomic) FFPose exitFrom, exitTo;
@property(nonatomic) CFTimeInterval holdUntil;        // the overlay is left frozen (not nudged) until then
@property(nonatomic) BOOL toggled;                    // enter: AppKit's fullscreen has been requested
@property(nonatomic) BOOL pendingExit;                // the page asked to leave while we were entering
@property(nonatomic, copy) void (^pendingEnter)(void); // the page asked to enter again while we were leaving
@end
@implementation FFTransition
@end

static FFTransition *FFState;
static NSUInteger FFGeneration;
static NSMapTable<NSWindow *, NSValue *> *FFWindowedFrames, *FFPageRects, *FFVideoRects, *FFVideoSizes;  // video: overlay coords; its intrinsic size

static BOOL FFEnabled(void) {
    return FluidFullscreen.on && !FluidFullscreen.unavailable && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion &&
           ![DPSettingsDefaults() boolForKey:@"fluidFullscreenStockPanes"];
}

static void FFRunQueued(FFTransition *t);
static void FFTeardown(NSString *why) {
    FFTransition *t = FFState;
    if (!t) return;
    FFLog(@"teardown (%@) after %.0f ms", why, (CACurrentMediaTime() - t.started) * 1e3);
    [FFHeldSizes removeAllObjects];
    if (t.window && !(t.window.styleMask & NSWindowStyleMaskFullScreen) && FFIsContentFullscreen(t.window)) {
        // Ended (watchdog, refusal, turned off) with the window windowed but its page still fullscreen through us: put
        // the windowed layout and frame back and take the page out of fullscreen, so nothing stays half-switched.
        id contents = [FFContentFullscreen objectForKey:t.window];
        [FFContentFullscreen removeObjectForKey:t.window];
        if (!NSIsEmptyRect(t.windowedFrame)) [t.window setFrame:t.windowedFrame display:YES];
        FFRelayout(t.window);
        if (t.phase == FFArmedEnter || t.phase == FFEntering) [contents exitFullscreen];
        FFLog(@"restored the windowed layout after an unfinished transition");
    }
    [t.link invalidate];
    t.link = nil;
    DPWithoutAnimation(^{
        t.window.alphaValue = 1;
        [t.overlay.parentWindow removeChildWindow:t.overlay];
        [t.overlay orderOut:nil];
    });
    t.overlay = nil;
    FFState = nil;
    FFRunQueued(t);
}

/// Requests that arrived mid-transition run once it has ended, after a short pause for AppKit to settle.
static void FFWebContent_exit(id self, SEL _cmd, id contents);
static void FFRunQueued(FFTransition *t) {
    NSWindow *window = t.window;
    if (t.pendingExit && window) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            id contents = [FFContentFullscreen objectForKey:window];
            if (contents) FFWebContent_exit(nil, @selector(webContentsDidRequestExitFullscreen:), contents);
        });
    } else if (t.pendingEnter) {
        void (^enter)(void) = t.pendingEnter;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), enter);
    }
}

static void FFWatchdog(FFTransition *t, double seconds) {
    NSUInteger generation = t.generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (FFState && FFState.generation == generation) FFTeardown(@"watchdog");
    });
}

/// Reveals Dia's window under the overlay and fades the overlay out.
static void FFFinish(NSString *why) {
    FFTransition *t = FFState;
    if (!t || !t.overlay) return FFTeardown(why);
    t.window.alphaValue = 1;
    NSUInteger generation = t.generation;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        if (FFState && FFState.generation == generation) FFTeardown(why);
    }];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    fade.toValue = @0;
    fade.duration = 0.1;
    t.overlay.contentView.layer.opacity = 0;
    [t.overlay.contentView.layer addAnimation:fade forKey:@"ff.finish"];
    [CATransaction commit];
}

#pragma mark - Overlay and geometry

@interface FFFlippedView : NSView
@end
@implementation FFFlippedView
- (BOOL)isFlipped { return YES; }
@end

static NSWindow *FFMakeOverlay(NSRect frame) {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.opaque = NO;
    w.backgroundColor = NSColor.clearColor;
    w.hasShadow = NO;
    w.ignoresMouseEvents = YES;
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    w.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    FFFlippedView *root = [[FFFlippedView alloc] initWithFrame:(NSRect){NSZeroPoint, frame.size}];
    root.wantsLayer = YES;
    w.contentView = root;
    return w;
}

/// A second CALayerHost bound to the same remote context as `host`: the window server draws the same live content.
/// A second host of the pane's remote content. Made only when a transition starts, and only shown, never hidden: a
/// mirror made ahead and kept transparent (0.5 before this) froze the page's own picture after a click — one host of a
/// context is the authoritative one, and the page's GPU output follows that host's visibility. So the page's hosting
/// token is not handed over either (fluidFullscreenMirrorToken YES does, as before).
static CALayer *FFMirror(CALayer *host) {
    CALayer *mirror = [NSClassFromString(@"CALayerHost") new];
    if (!DPSetValueForKey(mirror, @"contextId", DPValueForKey(host, @"contextId"))) return nil;
    id token = [DPSettingsDefaults() boolForKey:@"fluidFullscreenMirrorToken"] ? DPValueForKey(host, @"hostingToken") : nil;
    if (token) DPSetValueForKey(mirror, @"hostingToken", token);
    mirror.anchorPoint = CGPointMake(0.5, 0.5);
    return mirror;
}

/// Rect in the overlay's flipped coordinates for a rect in screen coordinates.
static CGRect FFInOverlay(NSWindow *overlay, NSRect screen) {
    NSRect f = overlay.frame;
    return CGRectMake(screen.origin.x - f.origin.x, NSMaxY(f) - NSMaxY(screen), screen.size.width, screen.size.height);
}

static CGRect FFAspectFit(CGSize content, CGRect box) {
    CGFloat k = MIN(box.size.width / content.width, box.size.height / content.height);
    CGSize s = CGSizeMake(content.width * k, content.height * k);
    return CGRectMake(CGRectGetMidX(box) - s.width / 2, CGRectGetMidY(box) - s.height / 2, s.width, s.height);
}


/// Uniform transform for a layer with `bounds` (anchored at its centre) that scales by `k` and moves the centre of
/// `from` onto the centre of `to` (all in the layer's superlayer coordinates, which match its own at identity).
static CATransform3D FFMap(CGRect bounds, CGRect from, CGRect to, CGFloat k) {
    CGPoint c = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    CGFloat tx = CGRectGetMidX(to) - c.x - k * (CGRectGetMidX(from) - c.x), ty = CGRectGetMidY(to) - c.y - k * (CGRectGetMidY(from) - c.y);
    return CATransform3DScale(CATransform3DMakeTranslation(tx, ty, 0), k, k, 1);
}

/// `r` (superlayer coordinates) expressed in the layer's own coordinates under transform `m` (uniform, from FFMap).
static CGRect FFUnmap(CGRect bounds, CATransform3D m, CGRect r) {
    CGPoint c = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    CGFloat k = m.m11;
    return CGRectMake(c.x + (r.origin.x - c.x - m.m41) / k, c.y + (r.origin.y - c.y - m.m42) / k, r.size.width / k, r.size.height / k);
}

/// WebKit's geometry for content laid out over `full` shown at `rect`: scale uniformly until the full frame covers
/// `rect`, and clip to exactly `rect`. Aspect changes are hidden by the clip, never stretched.
static FFPose FFCover(CGRect bounds, CGRect full, CGRect rect) {
    CGFloat k = MAX(rect.size.width / full.size.width, rect.size.height / full.size.height);
    CATransform3D m = FFMap(bounds, full, rect, k);
    return (FFPose){m, FFUnmap(bounds, m, rect)};
}

static void FFAnimate(CALayer *layer, NSString *key, id from, id to, double duration) {
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:key];
    a.fromValue = from;
    a.toValue = to;
    a.duration = duration;
    // WebKit's fullscreen curve below 0.8 s: quick start, long gentle landing, no overshoot.
    a.timingFunction = duration >= 0.8 ? [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]
                                       : [CAMediaTimingFunction functionWithControlPoints:0.25 :0 :0 :1];
    a.fillMode = kCAFillModeBoth;
    // The final value without Core Animation's implicit animation: added after ours, it overrides it (a 0.25 s ease
    // toward the end value — seen when a zoom is re-timed mid-flight).
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [layer setValue:to forKeyPath:key];
    [CATransaction commit];
    [layer addAnimation:a forKey:[@"ff." stringByAppendingString:key]];
}

static void FFAnimatePose(FFTransition *t, FFPose from, FFPose to, double duration) {
    t.clip.anchorPoint = CGPointZero;
    FFAnimate(t.zoom, @"transform", [NSValue valueWithCATransform3D:from.zoom], [NSValue valueWithCATransform3D:to.zoom], duration);
    FFAnimate(t.clip, @"bounds", [NSValue valueWithRect:(NSRect){NSZeroPoint, from.clip.size}], [NSValue valueWithRect:(NSRect){NSZeroPoint, to.clip.size}], duration);
    FFAnimate(t.clip, @"position", [NSValue valueWithPoint:from.clip.origin], [NSValue valueWithPoint:to.clip.origin], duration);
}

/// The fullscreen frame in the overlay's coordinates: where the pane ends up after entering / starts before exiting.
static CGRect FFTarget(FFTransition *t) { return FFInOverlay(t.overlay, FFFullscreenFrame(t.overlay.screen ?: t.window.screen ?: NSScreen.mainScreen)); }

/// Where the mirror shows a pane of `size` (zoom-layer coordinates at identity). Entering, the pane grows into the
/// screen: fit it. Exiting, the page is shown 1:1 from its top-left corner.
static CGRect FFMirrorDest(FFTransition *t, CGSize size) {
    CGRect target = FFTarget(t);
    if (t.phase == FFArmedExit || t.phase == FFExiting) return (CGRect){target.origin, size};
    // Scale by the larger ratio: a video wider than both pane and screen is width-limited in both, so this is the
    // scale at which it is exactly as wide as it will be in fullscreen. The clip trims any overflow.
    CGFloat k = MAX(target.size.width / size.width, target.size.height / size.height);
    return CGRectMake(CGRectGetMidX(target) - size.width * k / 2, CGRectGetMidY(target) - size.height * k / 2, size.width * k, size.height * k);
}

/// Keeps the mirror the size of the pane's compositor output, aspect-fitted into the fullscreen frame: the remote
/// content is drawn 1:1 from its own size, which changes as Dia's window and the pane resize under the overlay.
static void FFPlaceMirror(FFTransition *t) {
    if (!t.pane || !t.mirror) return;
    CGSize size = t.pane.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    CGRect dest = FFMirrorDest(t, size);
    DPWithoutAnimation(^{
        t.mirror.bounds = (CGRect){CGPointZero, size};
        t.mirror.position = CGPointMake(CGRectGetMidX(dest), CGRectGetMidY(dest));
        t.mirror.transform = CATransform3DMakeScale(dest.size.width / size.width, dest.size.width / size.width, 1);
    });
}

/// Overlay contents: black backdrop, and the zoom layer (masked by `clip`) holding the pane's mirror.
/// An overlay window made ahead of time (on the click or key press that may lead to a transition) and kept transparent:
/// a new window takes 3-5 frames to reach the screen, a transparent one becomes visible in the next frame. It holds no
/// mirror until the transition starts (FFMirror).
static FFTransition *FFWarm;

static void FFDropWarm(void) {
    FFTransition *w = FFWarm;
    FFWarm = nil;
    [w.overlay.parentWindow removeChildWindow:w.overlay];
    [w.overlay orderOut:nil];
}

/// The overlay window and its layers, without the mirror (FFMirror says why it comes last).
static void FFMakeLayers(FFTransition *t, NSRect frame) {
    t.overlay = FFMakeOverlay(frame);
    CALayer *root = t.overlay.contentView.layer;
    t.backdrop = [CALayer layer];
    t.backdrop.backgroundColor = NSColor.blackColor.CGColor;
    t.backdrop.frame = root.bounds;
    [root addSublayer:t.backdrop];
    t.zoom = [CALayer layer];
    t.zoom.frame = root.bounds;
    t.clip = [CALayer layer];
    t.clip.backgroundColor = NSColor.blackColor.CGColor;
    t.clip.frame = root.bounds;
    t.zoom.mask = t.clip;
    // Black inside the clip around a scaled-down page. The zoom layer's own bounds shrink with its transform, so the
    // plate reaches far past them.
    CALayer *plate = [CALayer layer];
    plate.backgroundColor = NSColor.blackColor.CGColor;
    plate.frame = CGRectInset(root.bounds, -4 * root.bounds.size.width, -4 * root.bounds.size.height);
    [t.zoom addSublayer:plate];
    [root addSublayer:t.zoom];
}

static BOOL FFBuildOverlay(FFTransition *t, NSRect frame) {
    FFTransition *w = FFWarm;
    FFWarm = nil;
    CALayer *host = t.pane ? FFHostIn(t.pane) : nil;
    t.mirror = host ? FFMirror(host) : nil;
    BOOL warm = w && w.window == t.window && w.pane == t.pane && NSEqualRects(w.overlay.frame, frame);
    if (w && (!warm || !t.mirror)) { FFWarm = w; FFDropWarm(); }
    if (!t.mirror) return NO;
    if (warm) t.overlay = w.overlay, t.backdrop = w.backdrop, t.zoom = w.zoom, t.clip = w.clip;
    else FFMakeLayers(t, frame);
    // Without actions: a layer added to a window already on screen (the warm one) fades in from nothing over 0.25 s,
    // which showed as black turning into the page on every enter without a held frame (local files).
    DPWithoutAnimation(^{ [t.zoom addSublayer:t.mirror]; });
    FFPlaceMirror(t);
    return YES;
}

@interface FFTicker : NSObject
@end
@implementation FFTicker
- (void)tick:(id)link {
    FFTransition *t = FFState;
    if (!t || !t.overlay) return (void)[link invalidate];
    // Entering, the zoom runs before AppKit's Space change and needs no help: nothing to do until it is requested.
    if ((t.phase == FFArmedEnter && !t.toggled) || CACurrentMediaTime() < t.holdUntil) return;
    // Keep the window server compositing the overlay while the fullscreen Space is set up.
    NSRect f = t.overlay.frame;
    t.wiggle = !t.wiggle;
    f.size.width += t.wiggle ? 1 : -1;
    [t.overlay setFrame:f display:NO];
    FFPlaceMirror(t);
    static CFTimeInterval last;
    CFTimeInterval now = CACurrentMediaTime();
    if (last && now - last > 0.025) FFLog(@"tick gap %.0f ms", (now - last) * 1e3);
    last = now;
}
@end
static FFTicker *FFTick;

static void FFShowOverlay(FFTransition *t) {
    t.overlay.contentView.layer.opacity = 1;  // in the caller's transaction, with the starting pose
    if (t.overlay.parentWindow != t.window) [t.window addChildWindow:t.overlay ordered:NSWindowAbove];
    [t.overlay orderFront:nil];
    FFTick = FFTick ?: [FFTicker new];
    t.link = [(t.overlay.screen ?: NSScreen.mainScreen) displayLinkWithTarget:FFTick selector:@selector(tick:)];
    [t.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

static void FFWarmUp(NSWindow *window, NSView *pane, FFPhase phase) {
    CFTimeInterval now = CACurrentMediaTime();
    if (FFWarm && FFWarm.window == window && FFWarm.pane == pane && FFWarm.phase == phase) { FFWarm.started = now; return; }
    if (FFWarm) FFDropWarm();
    FFTransition *w = [FFTransition new];
    w.window = window, w.pane = pane, w.phase = phase, w.started = now;
    if (!window.screen) return;
    FFMakeLayers(w, window.screen.frame);
    DPWithoutAnimation(^{
        // Transparent through its layers, not the window's alpha: becoming visible then lands in the same commit as
        // the starting pose (a window alpha change reached the screen a frame before it).
        w.overlay.contentView.layer.opacity = 0;
        [window addChildWindow:w.overlay ordered:NSWindowAbove];
        [w.overlay orderFront:nil];
    });
    FFWarm = w;
    __block void (^check)(void);
    __weak __block void (^weakCheck)(void);
    weakCheck = check = ^{
        if (FFWarm != w) return;
        if (CACurrentMediaTime() - w.started > 1.0) return FFDropWarm();  // the request follows within ~0.1-0.3 s
        void (^next)(void) = weakCheck;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ if (next) next(); });
    };
    check();
}


#pragma mark - Page geometry (read-only script)

typedef struct { BOOL ok, fullscreen, stillable; CGRect element; CGSize video, viewport; } FFVideo;

/// Asks the page (read-only) for its largest video: element rect, intrinsic size and viewport in CSS px, and whether
/// the document is fullscreen. Sent from inside Chromium's fullscreen request it runs before the page is told, so it
/// still sees the inline layout.
// ponytail: top document only; inside a cross-origin iframe the iframe stands for its video (assumed to fill it).
/// `holdMs` (leaving): the first time the page is found out of fullscreen, hold its next frame — the first with the
/// inline layout — that long, so it reaches the screen with the overlay's matching pose, which needs the answer to
/// travel first. Video frames keep coming meanwhile: they are not drawn on the page's main thread.
/// JS that picks what goes fullscreen and defines `t` (the element to measure: a video, or an iframe whose video the
/// page cannot reach), `b` (the video, if reachable) and `f` (fullscreen now). In order: the fullscreen element (while
/// fullscreen; remembered for one second after leaving, so the exit ends where it started), the video or iframe under
/// the click (`point`: fractions of the viewport, or nil), the focused iframe (keyboard inside an embed), the largest
/// video. An element containing videos stands for its largest one.
static NSString *FFPickJS(NSValue *point) {
    NSString *p = point ? [NSString stringWithFormat:@"[%.4f,%.4f]", point.pointValue.x, point.pointValue.y] : @"null";
    return [NSString stringWithFormat:@"const P=%@,f=document.fullscreenElement,F=window.__fluidFullscreen||(window.__fluidFullscreen={}),"
        "big=l=>{let b=null,a=0;for(const v of l){const r=v.getBoundingClientRect();if(r.width*r.height>a){a=r.width*r.height;b=v}}return b};"
        "let e=null;if(f){F.el=f;clearTimeout(F.t);F.t=0}else if(F.el&&F.el.isConnected){e=F.el;if(!F.t)F.t=setTimeout(()=>{delete F.el;F.t=0},1000)}"
        // Under the click: the largest video, else embed, whose box holds the point (a page has few of either, so
        // this is a handful of rects, not a search of the page).
        "const V=document.getElementsByTagName('video');if(f)e=f;else if(!e&&P){const x=P[0]*innerWidth,y=P[1]*innerHeight,"
        "at=l=>{const o=[];for(const v of l){const r=v.getBoundingClientRect();if(x>=r.left&&x<=r.right&&y>=r.top&&y<=r.bottom)o.push(v)}return o};"
        "e=big(at(V))||big(at(document.getElementsByTagName('iframe')))}"
        "if(!e){const a=document.activeElement;if(a&&a.tagName=='IFRAME')e=a}if(!e)e=big(V);"
        "const b=!e?null:e.tagName=='VIDEO'?e:e.tagName=='IFRAME'?null:big(e.getElementsByTagName('video')),t=b||(e&&e.tagName=='IFRAME'?e:null);", p];
}

/// `probe`: also find out whether the page may draw the video into a canvas (a 1-pixel test draw), i.e. whether a held
/// frame is possible. `point`: where the click was (FFPickJS).
static void FFAskVideo(id contents, double holdMs, BOOL probe, NSValue *point, void (^done)(FFVideo v)) {
    if (![contents respondsToSelector:@selector(executeJavascript:completion:)]) return done((FFVideo){0});
    NSString *hold = holdMs > 0 ? [NSString stringWithFormat:@"if(!f&&!F.held){F.held=1;"
        "setTimeout(()=>{F.held=0},1000);requestAnimationFrame(()=>{const t=performance.now();"
        "while(performance.now()-t<%.0f);})}", holdMs] : @"";
    NSString *script = [NSString stringWithFormat:@"(()=>{%@%@if(!t)return (f?1:0)+',0,0,0,0,0,0,0,0,0';"
        "const r=t.getBoundingClientRect();let s=0;%@return [f?1:0,r.left,r.top,r.width,r.height,b?b.videoWidth:r.width,b?b.videoHeight:r.height,innerWidth,innerHeight,s].join(',')})()",
        FFPickJS(point), hold,
        // Once per video and source: the test draw reads the frame back from the GPU.
        probe ? @"const K=F.pk||(F.pk=new WeakMap),q=b&&K.get(b);if(q&&q[0]===b.currentSrc)s=q[1];else try{if(b&&b.videoWidth&&!b.mediaKeys&&b.readyState>1){"
                 "const c=document.createElement('canvas');c.width=c.height=1;const x=c.getContext('2d');x.drawImage(b,0,0,1,1);x.getImageData(0,0,1,1);s=1;K.set(b,[b.currentSrc,1])}}catch(e){K.set(b,[b.currentSrc,0])}" : @""];
    void (^answer)(id, BOOL) = ^(id result, BOOL ok) {
        NSArray<NSString *> *p = ok && [result isKindOfClass:NSString.class]
            ? [[result stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]] componentsSeparatedByString:@","] : nil;
        FFVideo v = {0};
        if (p.count == 10) {
            v.fullscreen = p[0].intValue == 1;
            v.stillable = p[9].intValue == 1;
            v.element = CGRectMake(p[1].doubleValue, p[2].doubleValue, p[3].doubleValue, p[4].doubleValue);
            v.video = CGSizeMake(p[5].doubleValue, p[6].doubleValue);
            v.viewport = CGSizeMake(p[7].doubleValue, p[8].doubleValue);
            v.ok = v.element.size.width >= 32 && v.element.size.height >= 32 && v.video.width >= 1 && v.video.height >= 1 && v.viewport.width >= 1;
        } else if (p.count) {
            v.fullscreen = p[0].intValue == 1;
        }
        if (NSThread.isMainThread) done(v);
        else dispatch_async(dispatch_get_main_queue(), ^{ done(v); });
    };
    ((void (*)(id, SEL, NSString *, id))objc_msgSend)(contents, @selector(executeJavascript:completion:), script, answer);
}

/// Asks every 4 ms, without waiting for answers, until one says the document's fullscreen state is `fullscreen` (the
/// page has relaid itself out), or gives up (ok = NO). Pipelined: one round trip (~20 ms) per question would report
/// the new layout only after it is on screen.
/// Delay after the page reports its new layout before the matching pose is committed: the frame with that layout
/// reaches the screen a little after the page has it.
static double FFSwitchDelay(NSString *key, double fallback) {
    id v = [DPSettingsDefaults() objectForKey:key];
    return v ? [v doubleValue] : fallback;
}

static void FFAskUntil(id contents, BOOL fullscreen, NSUInteger generation, CFTimeInterval deadline, void (^done)(FFVideo v)) {
    __block BOOL finished = NO;
    __block void (^ask)(void);
    __weak __block void (^weakAsk)(void);
    weakAsk = ask = ^{
        if (finished || !FFState || FFState.generation != generation) return;
        if (CACurrentMediaTime() > deadline) { finished = YES; return done((FFVideo){0}); }
        FFAskVideo(contents, fullscreen || FFState.still || FFState.stillAsked ? 0 : FFSwitchDelay(@"ffExitHoldMs", 24), NO, nil, ^(FFVideo v) {
            if (finished || !FFState || FFState.generation != generation) return;
            if (v.fullscreen == fullscreen && (v.ok || fullscreen)) { finished = YES; done(v); }
        });
        void (^next)(void) = weakAsk;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (next) next(); });
    };
    ask();
}

#pragma mark - Held frame

/// The page switches between its inline and fullscreen layouts in its own process, and the overlay's matching pose is
/// committed from this one: nothing reachable fences the two commits together, so they land up to ~2 frames apart.
/// Instead the switch is covered: the page draws its video into a canvas (a read-only script; the browser refuses
/// cross-origin and protected (EME) video there, so neither is ever read — those keep the uncovered switch), the
/// overlay shows that frame exactly over the live video and clips everything else away, the switch happens unseen
/// behind it, and the frame fades into the live video once the new layout is certainly on screen.
/// `holdMs`: afterwards, hold the page's next frame that long (busy rAF), so the frame is on screen first.
static BOOL FFStillsOn(void) { return ![DPSettingsDefaults() boolForKey:@"fluidFullscreenNoHeldFrame"]; }

/// How long after the switch is set off the new layout is certainly on screen: ~5 display frames, at least 50 ms.
static double FFStillCover(NSScreen *screen) {
    double v = FFSwitchDelay(@"ffStillCoverMs", 0) / 1e3;
    NSInteger hz = screen.maximumFramesPerSecond ?: 60;
    return v > 0 ? v : MAX(0.05, 5.0 / hz);
}

static void FFAskStill(id contents, double holdMs, NSValue *point, void (^done)(CGImageRef image, FFVideo v)) {
    if (!FFStillsOn() || ![contents respondsToSelector:@selector(executeJavascript:completion:)]) return done(NULL, (FFVideo){0});
    NSString *hold = holdMs > 0 ? [NSString stringWithFormat:@"requestAnimationFrame(()=>{const t=performance.now();while(performance.now()-t<%.0f);});", holdMs] : @"";
    NSString *script = [NSString stringWithFormat:@"(()=>{%@if(!b||!b.videoWidth||b.mediaKeys||b.readyState<2)return '';"
        "const r=b.getBoundingClientRect(),W=Math.min(b.videoWidth,2560),H=Math.round(b.videoHeight*W/b.videoWidth),c=document.createElement('canvas');"
        "c.width=W;c.height=H;let u;try{c.getContext('2d').drawImage(b,0,0,W,H);u=c.toDataURL('image/jpeg',0.92)}catch(e){return ''}%@"
        "return [f?1:0,r.left,r.top,r.width,r.height,b.videoWidth,b.videoHeight,innerWidth,innerHeight].join(',')+';'+u})()", FFPickJS(point), hold];
    CFTimeInterval asked = CACurrentMediaTime();
    void (^answer)(id, BOOL) = ^(id result, BOOL ok) {
      // Off the main thread: the ~0.2-0.4 MB answer, and decoding the JPEG once into plain pixels (with the decode left to
      // Core Animation it ran twice on the main thread, ~25 ms, right as the zoom took over).
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        NSString *text = ok && [result isKindOfClass:NSString.class] ? result : nil;
        NSRange semi = [text rangeOfString:@";"], comma = [text rangeOfString:@"base64,"];
        FFVideo v = {0};
        CGImageRef image = NULL;
        if (semi.location != NSNotFound && comma.location != NSNotFound) {
            NSArray<NSString *> *p = [[[text substringToIndex:semi.location] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]]
                                      componentsSeparatedByString:@","];
            if (p.count == 9) {
                v.fullscreen = p[0].intValue == 1;
                v.element = CGRectMake(p[1].doubleValue, p[2].doubleValue, p[3].doubleValue, p[4].doubleValue);
                v.video = CGSizeMake(p[5].doubleValue, p[6].doubleValue);
                v.viewport = CGSizeMake(p[7].doubleValue, p[8].doubleValue);
                v.ok = v.element.size.width >= 32 && v.element.size.height >= 32 && v.video.width >= 1 && v.viewport.width >= 1;
            }
            NSString *b64 = [[text substringFromIndex:NSMaxRange(comma)] stringByReplacingOccurrencesOfString:@"\\" withString:@""];
            NSData *data = [[NSData alloc] initWithBase64EncodedString:b64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
            CGImageSourceRef src = data ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
            CGImageRef jpeg = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
            if (src) CFRelease(src);
            if (jpeg) {
                size_t w = CGImageGetWidth(jpeg), h = CGImageGetHeight(jpeg);
                CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, space, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
                if (ctx) {
                    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), jpeg);
                    image = CGBitmapContextCreateImage(ctx);
                    CGContextRelease(ctx);
                }
                CGColorSpaceRelease(space);
                CGImageRelease(jpeg);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            FFLog(@"held frame %@ in %.0f ms (%lu chars)", image ? @"ready" : @"refused", (CACurrentMediaTime() - asked) * 1e3, (unsigned long)text.length);
            done(image, v);
            if (image) CGImageRelease(image);
        });
      });
    };
    ((void (*)(id, SEL, NSString *, id))objc_msgSend)(contents, @selector(executeJavascript:completion:), script, answer);
}

/// Places the held frame at `rect` in the zoom layer's coordinates (it then moves with the zoom), on top of the mirror.
static void FFPlaceStill(FFTransition *t, CGImageRef image, CGRect rect) {
    if (!t.still) {
        t.still = [CALayer layer];
        t.still.contentsGravity = kCAGravityResize;
        t.still.anchorPoint = CGPointZero;
        [t.zoom addSublayer:t.still];
    }
    if (image) t.still.contents = (__bridge id)image;
    t.still.frame = rect;
}

/// Holds the clip where it starts for `cover` seconds, then runs it to its end in the rest of `duration` (from now);
/// fades the held frame out over the ~80 ms after `cover` (ffStillFadeMs).
static void FFUncover(FFTransition *t, double cover, double duration) {
    CFTimeInterval at = [t.clip convertTime:CACurrentMediaTime() fromLayer:nil] + cover;
    for (NSString *key in @[ @"ff.bounds", @"ff.position" ]) {
        CABasicAnimation *a = (CABasicAnimation *)[[t.clip animationForKey:key] mutableCopy];
        if (!a) continue;
        a.beginTime = at;
        a.duration = MAX(0.05, duration - cover);
        [t.clip addAnimation:a forKey:key];
    }
    if (!t.still) return;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @1;
    fade.toValue = @0;
    fade.beginTime = [t.still convertTime:CACurrentMediaTime() fromLayer:nil] + cover;
    fade.duration = MAX(0.016, FFSwitchDelay(@"ffStillFadeMs", 80) / 1e3);
    fade.fillMode = kCAFillModeBoth;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    t.still.opacity = 0;
    [CATransaction commit];
    [t.still addAnimation:fade forKey:@"ff.still"];
}

/// Uncovers once the page reports the layout it is switching to at the held pane's size (fullscreen or not, at
/// `t.laidOutWidth`), two display frames later (it reaches the screen about then). The pane's compositor layer takes
/// the new size at once, so it says nothing about the page: YouTube takes 100+ ms to lay itself out fullscreen.
static void FFUncoverWhenLaidOut(FFTransition *t, BOOL fullscreen) {
    NSUInteger generation = t.generation;
    CFTimeInterval asked = CACurrentMediaTime();
    __block BOOL finished = NO;
    void (^uncover)(NSString *) = ^(NSString *how) {
        if (finished || !FFState || FFState.generation != generation) return;
        finished = YES;
        FFTransition *t = FFState;
        FFLog(@"page laid out at the held size after %.0f ms%@", (CACurrentMediaTime() - asked) * 1e3, how);
        NSInteger fps = (t.overlay.screen ?: NSScreen.mainScreen).maximumFramesPerSecond;
        double margin = 2.0 / MAX(30, MIN(240, fps ?: 60));  // two display frames
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(margin * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!FFState || FFState.generation != generation) return;
            [CATransaction begin];
            FFUncover(t, 0, MAX(0.05, t.started + FFDuration() - CACurrentMediaTime()));
            [CATransaction commit];
        });
    };
    __block void (^ask)(void);
    __weak __block void (^weakAsk)(void);
    weakAsk = ask = ^{
        if (finished || !FFState || FFState.generation != generation) return;
        if (CACurrentMediaTime() - asked > 0.4) return uncover(@" (gave up waiting)");
        FFAskVideo(t.page, 0, NO, nil, ^(FFVideo v) {
            if (v.fullscreen == fullscreen && fabs(v.viewport.width - FFState.laidOutWidth) < 2) uncover(@"");
        });
        void (^next)(void) = weakAsk;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (next) next(); });
    };
    ask();
}

#pragma mark - Asking ahead

/// Fullscreen needs a click or key press in the page, and the page relays itself out about as fast as it can answer a
/// question, so the question is asked on the click or key press (just after it has gone to the page, so it never delays
/// the page's request): it is usually in by the time the request comes, and otherwise the zoom starts when it lands.
@interface FFAhead : NSObject
@property(nonatomic, weak) id page;
@property(nonatomic) CFTimeInterval at;
@property(nonatomic) NSRect pageRect;
@property(nonatomic) BOOL answered;
@property(nonatomic) FFVideo video;
@property(nonatomic, strong) NSValue *point;  // the click, as fractions of the page's view (nil for a key press)
@property(nonatomic, strong) NSMutableArray<void (^)(FFVideo)> *waiters;
@end
@implementation FFAhead
@end

static NSHashTable *FFPages;  // Dia's page objects seen so far (weak)
static FFAhead *FFLastAsk;
static CFTimeInterval FFInputAt;  // the last click or key press (media time)

static void FFPage_setVisibility(id self, SEL _cmd, NSInteger visibility) {
    [FFPages addObject:self];
    DPCallOriginal(FFPage_setVisibility, self, visibility);
}

static NSView *FFNativeView(id page) {
    id view = [page respondsToSelector:@selector(nativeView)] ? ((id (*)(id, SEL))objc_msgSend)(page, @selector(nativeView)) : nil;
    return [view isKindOfClass:NSView.class] ? view : nil;
}

/// Only input that can start or end fullscreen: a click in a page, or `f` (most players) or Esc (leaving) typed into a
/// page. Anything else — typing, shortcuts, Dia's own controls — costs nothing; the request, if one comes anyway, is
/// answered at the request (a round trip later).
static BOOL FFMayToggle(NSEvent *event) {
    NSWindow *window = event.window;
    if (FFState || !FFIsDiaWindow(window)) return NO;
    if (event.type == NSEventTypeLeftMouseDown) return YES;
    static Class webView;
    webView = webView ?: NSClassFromString(@"RenderWidgetHostViewCocoa");
    if (event.isARepeat || (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) ||
        !webView || ![window.firstResponder isKindOfClass:webView])
        return NO;
    BOOL full = window.styleMask & NSWindowStyleMaskFullScreen;
    return full ? (event.keyCode == 53 /* Esc */ || [event.charactersIgnoringModifiers isEqualToString:@"f"])
                : [event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"f"];
}

static void FFAskAhead(NSEvent *event) {
    NSWindow *window = event.window;
    if (!FFEnabled() || FFState || !FFIsDiaWindow(window)) return;
    if (window.styleMask & NSWindowStyleMaskFullScreen) {
        NSView *pane = FFIsContentFullscreen(window) ? FFActivePane(window) : nil;
        if (pane) FFWarmUp(window, pane, FFArmedExit);
        return;
    }
    if (FFLastAsk && CACurrentMediaTime() - FFLastAsk.at < 0.15 && !FFLastAsk.answered) return;  // one in flight
    NSView *pane = FFActivePane(window);
    if (!pane) return;
    NSView *root = window.contentView.superview;
    NSView *hit = event.type == NSEventTypeLeftMouseDown ? [root hitTest:event.locationInWindow] : nil;
    id best = nil;
    for (id page in FFPages) {
        NSView *view = FFNativeView(page);
        if (view.window != window || view.hiddenOrHasHiddenAncestor || ![view isDescendantOf:pane]) continue;
        if (!best || (hit && [hit isDescendantOf:view])) best = page;
    }
    if (!best) return;
    FFAhead *ask = [FFAhead new];
    ask.page = best;
    ask.at = CACurrentMediaTime();
    ask.pageRect = FFScreenRect(pane);
    ask.waiters = [NSMutableArray array];
    NSView *view = FFNativeView(best);
    if (hit && view.bounds.size.width >= 1 && view.bounds.size.height >= 1) {
        NSPoint p = [view convertPoint:event.locationInWindow fromView:nil];
        CGFloat y = view.isFlipped ? p.y : view.bounds.size.height - p.y;
        ask.point = [NSValue valueWithPoint:NSMakePoint(p.x / view.bounds.size.width, y / view.bounds.size.height)];
    }
    FFLastAsk = ask;
    FFLog(@"asking ahead %.1f ms after the input", (ask.at - FFInputAt) * 1e3);
    __weak NSWindow *weakWindow = window;
    __weak NSView *weakPane = pane;
    FFAskVideo(best, 0, YES, ask.point, ^(FFVideo v) {
        ask.video = v;
        ask.answered = YES;
        // Only a page with a video gets the overlay made ahead (a window, shown transparent for up to a second).
        NSWindow *window = weakWindow;
        if (v.ok && !v.fullscreen && FFLastAsk == ask && !FFState && window && weakPane) FFWarmUp(window, weakPane, FFArmedEnter);
        for (void (^waiter)(FFVideo) in ask.waiters) waiter(v);
        [ask.waiters removeAllObjects];
    });
}

/// The answer asked ahead for `page` in `pageRect`, now or when it comes; NO if there is none to wait for.
static BOOL FFAskedAhead(id page, NSRect pageRect, void (^done)(FFVideo v)) {
    FFAhead *ask = FFLastAsk;
    if (!ask || ask.page != page || !NSEqualRects(ask.pageRect, pageRect) || CACurrentMediaTime() - ask.at > 3) return NO;
    if (ask.answered && (!ask.video.ok || ask.video.fullscreen)) return NO;
    if (ask.answered) done(ask.video);
    else [ask.waiters addObject:done];
    return YES;
}


/// The zoom pose that shows the fullscreen-laid-out pane with its video exactly over `rect` (overlay coordinates),
/// clipped to `clip`.
static FFPose FFVideoPose(FFTransition *t, CGSize video, CGRect rect, CGRect clip) {
    CGRect bounds = t.overlay.contentView.layer.bounds;
    CGSize size = t.pane.bounds.size;
    CGRect dest = FFMirrorDest(t, size), fit = FFAspectFit(video, (CGRect){CGPointZero, size});
    CGFloat k = dest.size.width / size.width;
    CGRect shown = CGRectMake(dest.origin.x + k * fit.origin.x, dest.origin.y + k * fit.origin.y, k * fit.size.width, k * fit.size.height);
    CATransform3D m = FFMap(bounds, shown, rect, rect.size.width / shown.size.width);
    return (FFPose){m, FFUnmap(bounds, m, clip)};
}

#pragma mark - Enter

/// Zoom from `start` to the fullscreen frame, committed before anything can hold this process's commits; it then runs
/// in the render server. Zoom first, then the Space change: the motion runs while no Space transition is in progress,
/// so the window server always composites it; AppKit's Space change then happens behind an overlay that already shows
/// the end state.
/// Re-times the animation under `key` to begin at `begin` (media time: the overlay's layers keep the default timing).
static void FFBeginAt(CALayer *layer, NSString *key, CFTimeInterval begin) {
    CABasicAnimation *a = (CABasicAnimation *)[[layer animationForKey:key] mutableCopy];
    if (!a) return;
    a.beginTime = begin;
    [layer addAnimation:a forKey:key];
}

/// `end`: NULL for the fullscreen frame. Called again while zooming (the held frame taking over from the inline page),
/// the new pose runs on the same clock, so the motion carries on where it is.
static void FFZoomIn(FFTransition *t, FFPose start, const FFPose *endPose, double cover) {
    BOOL first = !t.zoomed;
    t.zoomed = YES;
    NSWindow *window = t.window;
    FFPose end = endPose ? *endPose : (FFPose){CATransform3DIdentity, FFTarget(t)};
    double duration = FFDuration();
    CFTimeInterval now = CACurrentMediaTime();
    if (first) t.zoomBegin = now, t.started = now;
    [CATransaction begin];
    FFAnimatePose(t, start, end, duration);
    FFBeginAt(t.zoom, @"ff.transform", t.zoomBegin);
    if (first) FFAnimate(t.backdrop, @"opacity", @0, @1, duration);
    if (t.still) FFUncover(t, cover, MAX(0.05, t.zoomBegin + duration - now));
    else for (NSString *key in @[ @"ff.bounds", @"ff.position" ]) FFBeginAt(t.clip, key, t.zoomBegin);
    [CATransaction commit];
    [CATransaction flush];
    FFLog(@"zooming%@%@", t.still ? @" behind a held frame" : @"", first ? @"" : @" (taking over)");
    if (!first) return;
    NSUInteger generation = t.generation;
    // Dia's window goes once the backdrop over it is ~98% black (eased), well before the Space change: hidden in the
    // same moment as AppKit's toggle, the video stalled 150-190 ms at the slide's start in 3 of 16 YouTube enters.
    double lead = MIN(duration, MAX(0, FFSwitchDelay(@"ffHideWindowLeadMs", 150) / 1e3));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((duration - lead) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (FFState && FFState.generation == generation) window.alphaValue = 0;
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(duration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!FFState || FFState.generation != generation || (window.styleMask & NSWindowStyleMaskFullScreen)) return;
        FFState.toggled = YES;
        window.alphaValue = 0;
        [window toggleFullScreen:nil];
    });
}

static void FFWebContent_enter(id self, SEL _cmd, id contents, long long display, id origin) {
    NSWindow *window = NSApp.keyWindow ?: NSApp.mainWindow;
    NSView *pane = FFIsDiaWindow(window) ? FFActivePane(window) : nil;
    BOOL armable = FFEnabled() && !FFState && pane && window.screen && !(window.styleMask & NSWindowStyleMaskFullScreen) &&
                   [contents respondsToSelector:@selector(exitFullscreen)];
    if (FFState && FFState.window == window && (FFState.phase == FFArmedExit || FFState.phase == FFExiting) && FFEnabled()) {
        // Entering again while we are still leaving: run it once the exit has landed.
        __strong id target = self, strongContents = contents, strongOrigin = origin;
        FFState.pendingEnter = ^{ FFWebContent_enter(target, @selector(webContentsDidRequestEnterFullscreen:withDisplayId:requestingOrigin:), strongContents, display, strongOrigin); };
        return FFLog(@"enter queued behind the exit");
    }
    if (FFIsContentFullscreen(window) && FFEnabled()) {
        // Already fullscreen through us (a repeated request, e.g. one queued in Chromium behind an exit): Dia's own
        // handler would build its fullscreen pane over the window and never take it down, hiding the sidebar.
        return FFLog(@"enter ignored: already fullscreen");
    }
    if (!armable) {
        FFLog(@"stock enter (state=%@ phase=%ld fs=%d pane=%d)", FFState ? @"busy" : @"idle", (long)(FFState ? FFState.phase : -1),
              (int)!!(window.styleMask & NSWindowStyleMaskFullScreen), (int)!!pane);
        return DPCallOriginal(FFWebContent_enter, self, contents, display, origin);
    }
    FFTransition *t = [FFTransition new];
    t.phase = FFArmedEnter;
    t.window = window;
    t.pane = pane;
    t.pageRect = FFScreenRect(pane);
    t.windowedFrame = window.frame;
    t.generation = ++FFGeneration;
    t.started = CACurrentMediaTime();
    FFState = t;
    if (!FFBuildOverlay(t, window.screen.frame)) {
        FFState = nil;
        return DPCallOriginal(FFWebContent_enter, self, contents, display, origin);
    }
    // The page is already laying itself out fullscreen inside this pane. Start the zoom from the page area right now,
    // committed before anything can hold this process's commits; it then runs in the render server.
    CGRect bounds = t.overlay.contentView.layer.bounds, page = FFInOverlay(t.overlay, t.pageRect);
    FFPose pagePose = FFCover(bounds, FFTarget(t), page);
    // Held frame (below): the page keeps its inline layout until the frame is in, so the overlay starts by showing it
    // exactly as it is (pagePose is made for the fullscreen layout: it shows the inline page 1.7% too large). With the
    // video's place known from the click, the page area turns black around the live video at once.
    FFAhead *ahead = FFLastAsk;
    BOOL fresh = ahead && ahead.page == contents && NSEqualRects(ahead.pageRect, t.pageRect) && CACurrentMediaTime() - ahead.at < 3;
    BOOL refused = fresh && ahead.answered && ahead.video.ok && !ahead.video.stillable;
    BOOL covered = FFStillsOn() && !refused;
    CGRect dest = FFMirrorDest(t, pane.bounds.size);
    CATransform3D asIs = FFMap(bounds, dest, page, page.size.width / dest.size.width);
    FFPose start = covered ? (FFPose){asIs, FFUnmap(bounds, asIs, page)} : pagePose;
    __block CGRect aheadVideo = CGRectNull;
    CGRect (^inlineRect)(FFVideo) = ^CGRect(FFVideo v) {
        CGFloat k = page.size.width / v.viewport.width;
        CGRect e = v.element;
        return FFAspectFit(v.video, CGRectMake(page.origin.x + k * e.origin.x, page.origin.y + k * e.origin.y, k * e.size.width, k * e.size.height));
    };
    if (covered && fresh && ahead.answered && ahead.video.ok && !ahead.video.fullscreen) {
        aheadVideo = inlineRect(ahead.video);
        start.clip = FFUnmap(bounds, asIs, aheadVideo);
    }
    FFLog(@"request %.1f ms after the input (asked ahead: %@)", (CACurrentMediaTime() - FFInputAt) * 1e3,
          !fresh ? @"no" : ahead.answered ? @"answered" : @"on its way");
    DPWithoutAnimation(^{
        t.zoom.transform = start.zoom;
        t.clip.anchorPoint = CGPointZero;
        t.clip.frame = start.clip;
        t.backdrop.opacity = 0;
        if (covered) {
            t.pageBlack = [CALayer layer];
            t.pageBlack.backgroundColor = NSColor.blackColor.CGColor;
            t.pageBlack.frame = page;
            t.pageBlack.opacity = CGRectEqualToRect(start.clip, FFUnmap(bounds, asIs, page)) ? 0 : 1;
            [t.overlay.contentView.layer insertSublayer:t.pageBlack below:t.zoom];
        }
        FFShowOverlay(t);
    });
    [CATransaction flush];
    // The page holds its inline layout until the held frame is in (it is drawing it), so zoom that right away,
    // clipped to its video, along the very path the fullscreen layout will take: Core Animation interpolates a
    // uniform scale and a translation linearly, so a rect's image moves linearly between its two end rects
    // whichever layout it belongs to. The held frame then takes over mid-motion without a seam.
    __weak FFTransition *weakT = t;
    void (^zoomInline)(FFVideo) = ^(FFVideo v) {
        FFTransition *t = weakT;
        if (!t || FFState != t || t.zoomed || !v.ok || v.fullscreen) return;
        aheadVideo = inlineRect(v);
        FFPose from = {asIs, FFUnmap(bounds, asIs, aheadVideo)};
        CGRect end = FFVideoPose(t, v.video, aheadVideo, aheadVideo).clip;  // the video in fullscreen, at identity
        FFPose endPose = {FFMap(bounds, from.clip, end, end.size.width / from.clip.size.width), from.clip};
        t.inlineZoom = YES;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        t.pageBlack.opacity = 1;
        FFZoomIn(t, from, &endPose, 0);
        [CATransaction commit];
        [CATransaction flush];
    };
    if (!CGRectIsNull(aheadVideo)) zoomInline(ahead.video);
    // Asked ahead but not answered yet (the question goes after the key or click): zoom as soon as it answers.
    else if (covered && fresh && !ahead.answered) [ahead.waiters addObject:^(FFVideo v) { zoomInline(v); }];
    // Dia's window stays under the overlay while it zooms (the page area is covered; the rest dims under the backdrop
    // instead of vanishing at once) and is hidden once the backdrop is nearly opaque, before the Space change (FFZoomIn).
    NSUInteger generation = t.generation;
    if (FFSwitchDelay(@"ffKeepWindowWhileZooming", 1) <= 0)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (FFState && FFState.generation == generation) window.alphaValue = 0;
        });
    [FFContentFullscreen setObject:contents forKey:window];
    [FFWindowedFrames setObject:[NSValue valueWithRect:t.windowedFrame] forKey:window];
    [FFPageRects setObject:[NSValue valueWithRect:t.pageRect] forKey:window];
    [FFVideoRects removeObjectForKey:window], [FFVideoSizes removeObjectForKey:window];
    FFWatchdog(t, 3.5 + FFDuration());
    FFLog(@"enter (no pane swap): page %@", NSStringFromRect(t.pageRect));
    // Dia's handler is not called, so no pane swap: native fullscreen, as Dia would do it. The page still shows its
    // inline layout for a frame or two; ask it where its video is (the answer comes before it is told it is
    // fullscreen), then zoom from that rectangle. No video: zoom from the page area.
    __weak FFTransition *weak = t;
    void (^answered)(FFVideo) = ^(FFVideo v) {
        FFTransition *t = weak;
        if (!t || FFState != t || t.zoomed) return;
        if (!v.ok || v.fullscreen) { FFLog(@"no inline video (%d)", v.fullscreen); return FFZoomIn(t, pagePose, NULL, 0); }
        CGFloat s = page.size.width / v.viewport.width;
        CGRect element = CGRectMake(page.origin.x + s * v.element.origin.x, page.origin.y + s * v.element.origin.y,
                                    s * v.element.size.width, s * v.element.size.height);
        CGRect inlineVideo = FFAspectFit(v.video, element);
        [FFVideoRects setObject:[NSValue valueWithRect:inlineVideo] forKey:window], [FFVideoSizes setObject:[NSValue valueWithSize:v.video] forKey:window];
        FFLog(@"inline video %@", NSStringFromRect(inlineVideo));
        // The page relays itself out about as soon as it answers (measured: ~19 ms after the request, the answer
        // ~13-20 ms), so the zoom starts now; waiting for proof of the new layout showed it at the page area first.
        // Asked ahead, the answer is here when the request comes; the page has its new layout on screen ~15-20 ms
        // later, about when the overlay's first frame lands. Waiting a frame on Dia's busy main thread measured worse
        // (several frames of the new layout at the page area). ponytail: optional lead (ffEnterLeadMs), 0 by default.
        double lead = MAX(0, FFSwitchDelay(@"ffEnterLeadMs", 0) / 1e3 - (CACurrentMediaTime() - t.started));
        FFPose pose = FFVideoPose(t, v.video, inlineVideo, page);
        if (lead <= 0) return FFZoomIn(t, pose, NULL, 0);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(lead * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            FFTransition *t = weak;
            if (t && FFState == t && !t.zoomed) FFZoomIn(t, pose, NULL, 0);
        });
    };
    void (^uncovered)(void) = ^{
        if (FFAskedAhead(contents, t.pageRect, answered)) FFLog(@"using the answer asked ahead (%.0f ms ago)", (CACurrentMediaTime() - FFLastAsk.at) * 1e3);
        else FFAskVideo(contents, 0, NO, FFLastAsk.page == contents ? FFLastAsk.point : nil, answered);
    };
    if (!covered) uncovered();
    else {
        // Held frame: the page answers with its video drawn into a canvas and then holds its next frame (the first with
        // the fullscreen layout); meanwhile the overlay shows the live inline page as it is. On the answer, the frame
        // goes exactly over the inline video, the page area turns black, and the zoom starts; the page's switch to its
        // fullscreen layout happens behind the frame, which fades into the live video once the switch is on screen.
        double hold = FFSwitchDelay(@"ffEnterStillHoldMs", 32);
        __block BOOL went = NO;
        // No held frame after all while already zooming the inline page: hand over to the fullscreen layout at once.
        void (^handOver)(void) = ^{
            FFTransition *t = weak;
            if (!t || FFState != t) return;
            if (!t.inlineZoom) return uncovered();
            t.inlineZoom = NO;
            FFZoomIn(t, FFVideoPose(t, ahead.video.video, aheadVideo, page), NULL, 0);
        };
        FFAskStill(contents, hold, FFLastAsk.page == contents ? FFLastAsk.point : nil, ^(CGImageRef image, FFVideo v) {
            FFTransition *t = weak;
            if (!t || FFState != t || (t.zoomed && !t.inlineZoom) || went) return;
            went = YES;
            if (!image || !v.ok || v.fullscreen) return handOver();
            t.inlineZoom = NO;
            CGFloat s = page.size.width / v.viewport.width;
            CGRect element = CGRectMake(page.origin.x + s * v.element.origin.x, page.origin.y + s * v.element.origin.y,
                                        s * v.element.size.width, s * v.element.size.height);
            CGRect inlineVideo = FFAspectFit(v.video, element);
            [FFVideoRects setObject:[NSValue valueWithRect:inlineVideo] forKey:window], [FFVideoSizes setObject:[NSValue valueWithSize:v.video] forKey:window];
            // The page's switch to its fullscreen layout is behind the frame now: give the pane its fullscreen size in
            // the same go (Dia's window is invisible), so the page lays out once at its final size.
            NSSize full = FFFullscreenFrame(t.overlay.screen ?: window.screen).size;
            BOOL early = FFSwitchDelay(@"ffEarlyPaneSize", 1) > 0 && t.pane.bounds.size.width > 0;
            if (early) {
                t.page = contents;
                t.laidOutWidth = v.viewport.width * full.width / t.pane.bounds.size.width;
                FFHoldPane(t.pane, full);
            }
            FFPose pose = FFVideoPose(t, v.video, inlineVideo, inlineVideo);
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            t.pageBlack.opacity = 1;
            FFPlaceMirror(t);
            FFPlaceStill(t, image, pose.clip);  // the clip is the inline video in zoom coordinates
            FFZoomIn(t, pose, NULL, early ? 0.4 : hold / 1e3 + FFStillCover(t.overlay.screen));
            [CATransaction commit];
            [CATransaction flush];
            FFLog(@"inline video %@ (held frame)%@", NSStringFromRect(inlineVideo), early ? @", pane at its fullscreen size" : @"");
            if (early) FFUncoverWhenLaidOut(t, YES);
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            FFTransition *t = weak;
            if (!t || FFState != t || (t.zoomed && !t.inlineZoom) || went) return;
            went = YES;
            FFLog(@"no held frame in time");
            handOver();
        });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        FFTransition *t = weak;
        if (t && FFState == t && !t.zoomed) { FFLog(@"page did not answer: zooming from the page area"); FFZoomIn(t, pagePose, NULL, 0); }
    });
}

static NSArray *FFCustomEnter(id self, SEL _cmd, NSWindow *window) {
    FFTransition *t = FFState;
    if (!t || t.window != window || t.phase != FFArmedEnter || !t.overlay) return nil;  // AppKit's own transition
    return @[ window, t.overlay ];
}

static NSArray *FFCustomEnterOnScreen(id self, SEL _cmd, NSWindow *window, NSScreen *screen) {
    return FFCustomEnter(self, @selector(customWindowsToEnterFullScreenForWindow:), window);
}

static void FFStartEnter(NSWindow *window, NSScreen *screen) {
    FFTransition *t = FFState;
    if (!t || t.window != window || t.phase != FFArmedEnter) return;
    t.phase = FFEntering;
    // Dia's window takes its fullscreen size early in the Space slide. The page needs a few frames to redraw at the new
    // size and shows the old-size page meanwhile; the overlay is not nudged during that time, so the window server
    // mostly keeps showing its last frame (the finished zoom) and the swap is not seen. Resizing at landing instead
    // showed the old-size page for 1-4 frames at rest in about half of all enters.
    // ponytail: fixed timings, measured best of 0/0.06/0.12 s in; the page sometimes needs ~200 ms to redraw at the new
    // size, and the window server can refresh the overlay before that (about 1 enter in 8 shows it mid-slide).
    // With the pane already at its fullscreen size (held frame path) the page does not redraw: no pause.
    NSValue *held = t.pane ? [FFHeldSizes objectForKey:t.pane] : nil;
    const double delay = 0.12, hold = held && NSEqualSizes(held.sizeValue, FFFullscreenFrame(screen ?: window.screen).size) ? 0 : 0.3;
    NSUInteger generation = t.generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!FFState || FFState.generation != generation) return;
        FFState.holdUntil = CACurrentMediaTime() + hold;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (!FFState || FFState.generation != generation) return;
            FFLog(@"presize");
            // The mirror keeps its old scale until the pause ends (the ticker re-places it): if the window server
            // refreshes the overlay meanwhile, the page it shows is most likely still the old-size one.
            NSRect full = FFFullscreenFrame(screen ?: window.screen);
            [window setFrame:full display:YES];
            [FFHeldSizes removeAllObjects];
            FFRelayout(window);
            // Dia lays its inset pane out on its own schedule (1723×1074 here, then the full size at landing: two
            // redraws). Hold it at the full size now; FFLand lets go.
            if (FFState.pane) FFHoldPane(FFState.pane, full.size);
            if (FFState.pane) FFLog(@"pane %@ after the resize", NSStringFromSize(FFState.pane.bounds.size));
        });
    });
    FFLog(@"AppKit enter started after %.0f ms", (CACurrentMediaTime() - t.started) * 1e3);
    if (FFDiagnostics()) {
        NSUInteger generation = t.generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (!FFState || FFState.generation != generation) return;
            NSMutableString *tree = [NSMutableString string];
            __block void (^walk)(NSView *, int);
            __weak __block void (^weakWalk)(NSView *, int);
            weakWalk = walk = ^(NSView *v, int depth) {
                if (depth > 7) return;
                NSRect r = [v convertRect:v.bounds toView:nil];
                [tree appendFormat:@"%*s%@ %@%@\n", depth * 2, "", NSStringFromClass(v.class), NSStringFromRect(r), v.hiddenOrHasHiddenAncestor ? @" [hidden]" : @""];
                for (NSView *sub in v.subviews) weakWalk(sub, depth + 1);
            };
            walk(window.contentView.superview, 0);
            [tree writeToFile:[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/FluidFullscreen/tree.txt"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        });
    }
}
static void FFAnimateEnter(id self, SEL _cmd, NSWindow *window, double d) { FFStartEnter(window, window.screen); }
static void FFAnimateEnterOnScreen(id self, SEL _cmd, NSWindow *window, NSScreen *screen, double d) { FFStartEnter(window, screen); }

#pragma mark - Exit

static void FFSlideOut(FFTransition *t);

/// Exit: shrinks the live fullscreen video toward its inline place at once (stored on entering), from `full` (where the
/// fullscreen layout shows it, in zoom coordinates at identity), clipped to it. Called again (a better `full`), and then
/// by FFSlideOut (the page's inline layout), the new pose runs on the same clock, as the held frame does entering.
static BOOL FFShrinkAhead(FFTransition *t, CGRect full) {
    NSValue *end = [FFVideoRects objectForKey:t.window];
    if (!end || CGRectIsEmpty(full) || t.slid) return NO;
    CGRect bounds = t.overlay.contentView.layer.bounds, e = end.rectValue;
    FFPose from = {CATransform3DIdentity, full}, to = {FFMap(bounds, full, e, e.size.width / full.size.width), full};
    BOOL first = !t.shrinkBegin;
    if (first) t.shrinkBegin = t.started = CACurrentMediaTime();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    FFAnimatePose(t, from, to, FFDuration());
    for (NSString *key in @[ @"ff.bounds", @"ff.position" ]) FFBeginAt(t.clip, key, t.shrinkBegin);
    FFBeginAt(t.zoom, @"ff.transform", t.shrinkBegin);
    if (t.still) t.still.frame = full;
    [CATransaction commit];
    [CATransaction flush];
    if (first) FFLog(@"shrinking ahead from %@", NSStringFromRect(full));
    return YES;
}

/// Starts the reverse transition for `window`. `askPage`: the window is leaving first, so the page must be told.
static void FFBeginExit(NSWindow *window, BOOL askPage, void (^go)(void)) {
    id contents = [FFContentFullscreen objectForKey:window];
    if (!contents) return;
    if (FFState) FFTeardown(@"exit during a transition");
    NSView *pane = FFActivePane(window);
    NSValue *frame = [FFWindowedFrames objectForKey:window], *page = [FFPageRects objectForKey:window];
    FFTransition *t = [FFTransition new];
    t.phase = FFArmedExit;
    t.window = window;
    t.pane = pane;
    t.windowedFrame = frame.rectValue;
    t.pageRect = page.rectValue;
    t.generation = ++FFGeneration;
    t.started = CACurrentMediaTime();
    FFState = t;
    if (!pane || !frame || !FFBuildOverlay(t, window.screen.frame)) {
        FFLog(@"exit: no overlay");
        FFState = nil;
        go();
    } else {
        DPWithoutAnimation(^{
            t.clip.anchorPoint = CGPointZero;
            t.clip.frame = FFTarget(t);
            t.backdrop.opacity = 1;
            FFShowOverlay(t);
        });
        [CATransaction flush];
        // Moving at once, with the video where the fullscreen layout puts it (fit to the screen); the page corrects it.
        NSValue *size = [FFVideoSizes objectForKey:window];
        if (size) FFShrinkAhead(t, FFAspectFit(size.sizeValue, FFMirrorDest(t, pane.bounds.size)));
        NSUInteger generation = t.generation;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (FFState && FFState.generation == generation) window.alphaValue = 0;
        });
        FFWatchdog(t, 3);
        // Once the page has relaid itself out inline (still at the fullscreen width), ask where its video is now and
        // switch the overlay to show that layout with the video still exactly over its fullscreen rectangle.
        __weak FFTransition *weak = t;
        NSWindow *w = window;
        t.startAsking = ^{ FFAskUntil(contents, NO, generation, CACurrentMediaTime() + 0.3, ^(FFVideo v) {
            FFTransition *t = weak;
            if (!t || FFState != t) return;
            if (v.ok) {
                CGRect target = FFTarget(t), page = FFInOverlay(t.overlay, t.pageRect);
                CGFloat s = t.pane.bounds.size.width / v.viewport.width;
                CGRect dest = FFMirrorDest(t, t.pane.bounds.size);
                CGRect element = CGRectMake(dest.origin.x + s * v.element.origin.x, dest.origin.y + s * v.element.origin.y,
                                            s * v.element.size.width, s * v.element.size.height);
                CGRect now = FFAspectFit(v.video, element), full = FFAspectFit(v.video, target);
                NSValue *stored = [FFVideoRects objectForKey:w];
                CGRect end = stored ? stored.rectValue : CGRectOffset(now, page.origin.x - target.origin.x, page.origin.y - target.origin.y);
                CGRect bounds = t.overlay.contentView.layer.bounds;
                CATransform3D m0 = FFMap(bounds, now, full, full.size.width / now.size.width);
                CATransform3D m1 = FFMap(bounds, now, end, end.size.width / now.size.width);
                t.exitFrom = (FFPose){m0, FFUnmap(bounds, m0, full)};
                t.exitTo = (FFPose){m1, FFUnmap(bounds, m1, page)};
                FFLog(@"exit: video %@ -> %@", NSStringFromRect(now), NSStringFromRect(end));
            } else {
                FFLog(@"exit: no video answer");
                DPWithoutAnimation(^{ [t.still removeFromSuperlayer]; });
                t.still = nil;
            }
            // Straight away: every frame between the page's new layout and this pose shows the page small.
            if (t.slid) return;
            if (v.ok && t.shrinkBegin) {
                t.exitPosed = t.exitAnswered = YES;
                return FFSlideOut(t);  // already moving: the inline layout takes over on the same clock
            }
            if (v.ok) {
                t.exitPosed = YES;
                DPWithoutAnimation(^{
                    t.zoom.transform = t.exitFrom.zoom;
                    t.clip.frame = t.exitFrom.clip;
                    if (t.still) FFPlaceStill(t, NULL, t.exitFrom.clip);  // same place on screen: the clip is the video
                });
                [CATransaction flush];
            }
            t.exitAnswered = YES;
            if (t.phase == FFExiting) FFSlideOut(t);
        }); };
        // Held frame: the page draws its video into a canvas while still fullscreen; the frame goes exactly over the
        // live video and everything else is clipped away; only then is the page sent out of fullscreen, so its switch
        // to the inline layout (and the overlay's matching pose, which comes a moment apart) happens behind the frame.
        // Only once the frame is committed is the page sent out of fullscreen: its inline layout then reaches the screen
        // at least a frame after it (AppKit's exit, the page's relayout and the GPU's frame take ~30 ms). Starting the
        // exit while the frame was on its way let the inline layout through first in 4 of 10 exits (holding the page's
        // next frame from inside the page did not stop that).
        __block BOOL went = NO;
        void (^once)(void) = ^{
            if (went) return;
            went = YES;
            FFTransition *t = weak;
            if (FFState != t) return;
            // Behind the held frame, the pane takes its windowed size before the page leaves fullscreen: the page lays
            // itself out inline once, at its final size (at the fullscreen width first, it did so again when the window
            // shrank at landing, and the overlay showed that layout's video 40% smaller for a few frames).
            if (t.still && FFSwitchDelay(@"ffEarlyPaneSize", 1) > 0 && t.pageRect.size.width > 0 && t.laidOutWidth > 0) {
                t.page = contents;
                FFHoldPane(t.pane, t.pageRect.size);
                FFPlaceMirror(t);
                FFLog(@"exit: pane at its windowed size");
            }
            go();
        };
        t.stillAsked = FFStillsOn();
        FFAskStill(contents, 0, nil, ^(CGImageRef image, FFVideo v) {
            FFTransition *t = weak;
            if (!t || FFState != t) return;
            t.stillAsked = NO;
            if (went || !image || !v.ok || !v.fullscreen) return once();
            CGFloat s = t.pane.bounds.size.width / v.viewport.width;
            CGRect dest = FFMirrorDest(t, t.pane.bounds.size);
            CGRect element = CGRectMake(dest.origin.x + s * v.element.origin.x, dest.origin.y + s * v.element.origin.y,
                                        s * v.element.size.width, s * v.element.size.height);
            CGRect full = FFAspectFit(v.video, element);
            DPWithoutAnimation(^{ FFPlaceStill(t, image, full); });
            if (t.pane.bounds.size.width > 0) t.laidOutWidth = v.viewport.width * t.pageRect.size.width / t.pane.bounds.size.width;
            if (!FFShrinkAhead(t, full)) {
                DPWithoutAnimation(^{ t.clip.frame = full; });
                [CATransaction flush];
            }
            FFLog(@"exit: holding a frame over %@", NSStringFromRect(full));
            once();
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (weak) weak.stillAsked = NO;
            once();
        });
    }
    FFLog(@"exit (%@)", askPage ? @"window first" : @"page first");
}

static void FFWebContent_exit(id self, SEL _cmd, id contents) {
    NSWindow *window = NSApp.keyWindow ?: NSApp.mainWindow;
    if (!FFIsContentFullscreen(window)) { FFLog(@"stock exit"); return DPCallOriginal(FFWebContent_exit, self, contents); }
    FFTransition *running = (FFState && FFState.window == window) ? FFState : nil;
    if (running && (running.phase == FFArmedEnter || running.phase == FFEntering) && running.toggled) {
        // AppKit is already taking the window fullscreen: leave as soon as that has landed.
        running.pendingExit = YES;
        return FFLog(@"exit queued behind the enter");
    }
    if (!(window.styleMask & NSWindowStyleMaskFullScreen)) {
        // Leaving before the window went fullscreen (Esc during the zoom): put the windowed layout straight back.
        FFLog(@"exit before the window went fullscreen: cancelling");
        FFTeardown(@"cancelled");
        [FFContentFullscreen removeObjectForKey:window];
        FFRelayout(window);
        return;
    }
    if (FFState && FFState.window == window && (FFState.phase == FFArmedExit || FFState.phase == FFExiting)) return;  // ours
    FFBeginExit(window, NO, ^{
        // AppKit's exit tells the page it has left fullscreen (it keeps its fullscreen layout until then).
        if (FFState && FFState.window == window && FFState.startAsking) FFState.startAsking();
        if (window.styleMask & NSWindowStyleMaskFullScreen) [window toggleFullScreen:nil];
    });
}

static NSArray *FFCustomExit(id self, SEL _cmd, NSWindow *window) {
    // The window is leaving first (green button, menu, Mission Control): take the page out of fullscreen too.
    if (FFIsContentFullscreen(window) && !(FFState && FFState.window == window && FFState.phase == FFArmedExit)) {
        id contents = [FFContentFullscreen objectForKey:window];
        FFBeginExit(window, YES, ^{
            if (FFState && FFState.startAsking) FFState.startAsking();  // AppKit is already leaving and tells the page itself
            [contents exitFullscreen];
        });
    }
    FFTransition *t = FFState;
    if (!t || t.window != window || t.phase != FFArmedExit || !t.overlay) return nil;
    return @[ window, t.overlay ];
}

/// Exit: by the time AppKit starts, Chromium has already laid the page out normally at the fullscreen width, so its
/// elements are at their page size. The page slides 1:1 into the window's page area while the clip closes in on it and
/// the black fades — element sizes never change on the way, so nothing shrinks below its final size and then grows.
/// The window gets its windowed frame and sidebar back once the motion has finished (resizing earlier would make
/// Chromium hold this process's drawing mid-motion).
static void FFSlideOut(FFTransition *t) {
    if (t.slid) return;
    t.slid = YES;
    CGRect bounds = t.overlay.contentView.layer.bounds, target = FFTarget(t), page = FFInOverlay(t.overlay, t.pageRect);
    CGRect anchor = CGRectMake(target.origin.x, target.origin.y, page.size.width, page.size.height);  // page's top-left corner now
    CATransform3D slide = FFMap(bounds, anchor, page, 1);
    FFPose start = {CATransform3DIdentity, target}, end = {slide, FFUnmap(bounds, slide, page)};
    if (t.exitPosed) start = t.exitFrom, end = t.exitTo;  // the video shrinks from fullscreen into its place
    double duration = FFDuration();
    CFTimeInterval now = CACurrentMediaTime();
    BOOL carry = t.exitPosed && t.shrinkBegin;  // taking over the shrink that started ahead
    if (!carry) t.started = now;
    double left = carry ? MAX(0.05, t.shrinkBegin + duration - now) : duration;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    FFAnimatePose(t, start, end, duration);
    if (carry) {
        FFBeginAt(t.zoom, @"ff.transform", t.shrinkBegin);
        for (NSString *key in @[ @"ff.bounds", @"ff.position" ]) FFBeginAt(t.clip, key, t.shrinkBegin);
        if (t.still) t.still.frame = t.exitFrom.clip;  // same place on screen: the clip is the video
    }
    BOOL held = t.pane && [FFHeldSizes objectForKey:t.pane];
    if (t.exitPosed && t.still) FFUncover(t, held ? 0.4 : FFStillCover(t.overlay.screen), left);
    // Still in the fullscreen Space (the slide overlaps AppKit's exit): keep the backdrop opaque — showing the desktop
    // through it before the Space has switched made the window server hold the whole screen still.
    if (!(t.window.styleMask & NSWindowStyleMaskFullScreen)) FFAnimate(t.backdrop, @"opacity", @1, @0, duration);
    [CATransaction commit];
    [CATransaction flush];
    FFLog(@"%@ into %@", t.exitPosed ? @"shrinking the video" : @"sliding the page 1:1", NSStringFromRect(t.pageRect));
    if (held && t.exitPosed && t.still) FFUncoverWhenLaidOut(t, NO);
}

static void FFAnimateExit(id self, SEL _cmd, NSWindow *window, double d) {
    FFTransition *t = FFState;
    if (!t || t.window != window || t.phase != FFArmedExit) return;
    t.phase = FFExiting;
    FFLog(@"AppKit exit started");
    // The motion starts with AppKit's exit, over an opaque backdrop, once the page has said where its video went.
    if (t.exitAnswered) FFSlideOut(t);
}

#pragma mark - AppKit completion and failure

/// After the zoom: give Dia's window its final frame (and layout), then reveal it once the pane's compositor output
/// has the new size — the overlay holds the end state meanwhile.
static void FFLand(FFTransition *t, BOOL entered) {
    NSWindow *window = t.window;
    [FFHeldSizes removeAllObjects];
    NSRect frame = entered ? FFFullscreenFrame(window.screen ?: NSScreen.mainScreen) : t.windowedFrame;
    if (!entered) [FFContentFullscreen removeObjectForKey:window];
    CFTimeInterval a = CACurrentMediaTime();
    if (!NSEqualRects(window.frame, frame)) [window setFrame:frame display:YES];
    FFRelayout(window);
    FFPlaceMirror(t);

    FFLog(@"landed (%@): resize + layout %.0f ms", entered ? @"enter" : @"exit", (CACurrentMediaTime() - a) * 1e3);
    NSUInteger generation = t.generation;
    __block int polls = 0;
    __block BOOL reposed = NO;
    __block void (^poll)(void);
    __weak __block void (^weakPoll)(void);
    weakPoll = poll = ^{
        if (!FFState || FFState.generation != generation) return;
        NSView *pane = FFActivePane(window);
        CALayer *host = pane ? FFHostIn(pane) : nil;
        BOOL sized = host && fabs(host.bounds.size.width - pane.bounds.size.width) < 1 && fabs(host.bounds.size.height - pane.bounds.size.height) < 1;
        // Leaving with the page still laid out at the fullscreen width (no held frame to size the pane early behind):
        // the exit's pose fits that layout. Once the page has drawn at the window's size, show it 1:1 where the window
        // will (a page that scales with its width, such as a bare video, otherwise showed its video ~40% too small).
        FFTransition *t = FFState;
        if (!entered && sized && !reposed && t.pane == pane && CACurrentMediaTime() >= t.started + FFDuration()) {
            reposed = YES;
            CGRect bounds = t.overlay.contentView.layer.bounds, target = FFTarget(t), page = FFInOverlay(t.overlay, t.pageRect);
            CATransform3D m = FFMap(bounds, FFMirrorDest(t, pane.bounds.size), page, 1);
            if (!CATransform3DEqualToTransform(m, t.zoom.transform)) {
                FFPlaceMirror(t);
                DPWithoutAnimation(^{
                    [t.zoom removeAllAnimations];
                    [t.clip removeAllAnimations];
                    t.zoom.transform = m;
                    t.clip.frame = FFUnmap(bounds, m, page);  // every exit ends showing the page area
                });
                [CATransaction flush];
                FFLog(@"landed: page drawn at the window's size, shown 1:1 (%@)", NSStringFromRect(target));
            }
        }
        if ((sized && polls >= 3) || ++polls > 45) {
            FFLog(@"revealing after %d polls (%@)", polls, sized ? @"sized" : @"timeout");
            return FFFinish(entered ? @"entered" : @"exited");
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC), dispatch_get_main_queue(), weakPoll);
    };
    poll();
}

static void FFAppKitDone(NSWindow *window, BOOL entered) {
    FFTransition *t = FFState;
    if (!t || t.window != window) {
        if (!entered && FFIsContentFullscreen(window)) {
            // Left fullscreen without our exit: restore the windowed layout.
            [FFContentFullscreen removeObjectForKey:window];
            FFRelayout(window);
        }
        return;
    }
    double fade = 0;
    if (!entered) {
        FFSlideOut(t);  // no-op unless the page never answered
        // The motion ran during the Space change over an opaque backdrop; now the desktop can show through. The
        // overlay stays until the fade has finished.
        fade = MAX(0.3, FFDuration() - (CACurrentMediaTime() - t.started));
        [CATransaction begin];
        FFAnimate(t.backdrop, @"opacity", @1, @0, fade);
        // A fade, not a motion: the zoom's quick-start curve dropped most of the black in 20 ms and read as a cut.
        CABasicAnimation *a = (CABasicAnimation *)[[t.backdrop animationForKey:@"ff.opacity"] mutableCopy];
        a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [t.backdrop addAnimation:a forKey:@"ff.opacity"];
        [CATransaction commit];
    }
    // The animation runs for FFDuration from its start; let it land first.
    NSUInteger generation = t.generation;
    double left = MAX(fade, FFDuration() - (CACurrentMediaTime() - t.started));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (FFState && FFState.generation == generation) FFLand(FFState, entered);
    });
}

static void FFDidFail(id self, SEL _cmd, NSWindow *window) {
    FFTransition *t = FFState;
    if (t && t.window == window) {
        BOOL entering = t.phase == FFArmedEnter || t.phase == FFEntering;
        NSRect frame = t.windowedFrame;
        FFTeardown(@"AppKit transition failed");
        if (entering) {
            id contents = [FFContentFullscreen objectForKey:window];
            [FFContentFullscreen removeObjectForKey:window];
            [window setFrame:frame display:YES];
            FFRelayout(window);
            [contents exitFullscreen];
        }
    }
    IMP original = DPDiaIMP(object_getClass(self), _cmd);
    if (original && original != (IMP)FFDidFail) ((void (*)(id, SEL, NSWindow *))original)(self, _cmd, window);
}

#pragma mark - Chromium's commit hold

// Chromium's CATransactionCoordinator registers a pre-commit handler that blocks every Core Animation commit of this
// process until the GPU has a frame at the new size. During our transition Dia's window is invisible, so that
// atomicity buys nothing, while the hold freezes the overlay (its per-frame resize needs a commit). Pre-commit handlers
// registered by ArcCore are skipped while the overlay is up.
static BOOL FFFromArcCore(const void *address) {
    Dl_info info;
    return dladdr(address, &info) && info.dli_fname && strstr(info.dli_fname, "/ArcCore.framework/");
}

static void FFCATransaction_addCommitHandler(id self, SEL _cmd, void (^block)(void), long phase) {
    if (phase == 0 /* kCATransactionPhasePreCommit */ && block && FFState && FFState.overlay && FFFromArcCore(__builtin_return_address(0))) {
        void (^original)(void) = block;
        block = ^{
            if (FFState && FFState.overlay) return;
            original();
        };
    }
    DPCallOriginal(FFCATransaction_addCommitHandler, self, block, phase);
}

// Chromium pauses a page whose window it thinks is hidden. While entering, Dia's window is invisible behind the overlay
// and gets reported occluded, so the page could not redraw at its fullscreen size; keep it visible until we land.
static void FFWebContentsView_updateVisibility(id self, SEL _cmd, long visibility) {
    BOOL ours = NO;
    if (FFState && FFState.window && (FFState.phase == FFArmedEnter || FFState.phase == FFEntering)) {
        NSWindow *w = [self respondsToSelector:@selector(window)] ? [self window] : nil;
        ours = w == FFState.window || w == nil;
    }
    if (ours && visibility) {
        FFLog(@"web contents kept visible (was %ld)", visibility);
        visibility = 0;
    }
    DPCallOriginal(FFWebContentsView_updateVisibility, self, visibility);
}

static void FFWindow_setFrameDisplay(NSWindow *self, SEL _cmd, NSRect frame, BOOL display) {
    if (FFState && FFState.window == self && !NSEqualRects(frame, self.frame)) {
        NSArray *stack = [NSThread callStackSymbols];
        NSMutableString *who = [NSMutableString string];
        for (NSUInteger i = 1; i < MIN(stack.count, 7u); i++) {
            NSString *line = stack[i];
            NSRange r = [line rangeOfString:@"0x"];
            [who appendFormat:@" < %@", [[line substringFromIndex:r.location] componentsSeparatedByString:@" "].lastObject ?: line];
        }
        FFLog(@"window frame %@ -> %@%@", NSStringFromSize(self.frame.size), NSStringFromSize(frame.size), who);
    }
    DPCallOriginal(FFWindow_setFrameDisplay, self, frame, display);
}

#pragma mark - Install

static NSMutableArray *FFObservers;

static BOOL FFAdd(Class cls, SEL sel, IMP imp, const char *types) {
    if (class_getInstanceMethod(cls, sel)) return NO;
    return class_addMethod(cls, sel, imp, types);
}

static NSString *FFMissing(void) {
    if (!NSClassFromString(@"CALayerHost")) return @"CALayerHost";
    if (!objc_getClass(DPDiaWindow) || !objc_getClass(DPDiaWindowController)) return @"Dia's window classes";
    if (!objc_getClass(DPDiaContentContainer) || !objc_getClass(DPDiaSidebarContainerRoot)) return @"Dia's layout classes";
    if (!objc_getClass(FFPaneHost) || !objc_getClass(FFOverlayView)) return @"Dia's web content pane classes";
    Class contents = objc_getClass("ArcWebContents");
    if (!contents || !class_getInstanceMethod(contents, @selector(exitFullscreen))) return @"-[ArcWebContents exitFullscreen]";
    Class content = objc_getClass(FFWebContent);
    if (!class_getInstanceMethod(content, @selector(webContentsDidRequestEnterFullscreen:withDisplayId:requestingOrigin:)) ||
        !class_getInstanceMethod(content, @selector(webContentsDidRequestExitFullscreen:)))
        return @"Dia's fullscreen request handlers";
    if (class_getInstanceMethod(objc_getClass(DPDiaWindowController), @selector(window:startCustomAnimationToEnterFullScreenWithDuration:)))
        return @"Dia already has a custom fullscreen animation";
    return nil;
}

static void FFInstall(void) {
    NSString *missing = FFMissing();
    if (missing) {
        FluidFullscreen.unavailable = YES;
        NSLog(@"DiaPatches: Fluid Fullscreen is unavailable in this Dia: %@ not found.", missing);
        return;
    }
    FFContentFullscreen = [NSMapTable weakToStrongObjectsMapTable];
    FFWindowedFrames = [NSMapTable weakToStrongObjectsMapTable];
    FFPageRects = [NSMapTable weakToStrongObjectsMapTable];
    FFVideoRects = [NSMapTable weakToStrongObjectsMapTable];
    FFVideoSizes = [NSMapTable weakToStrongObjectsMapTable];
    FFFilled = [NSHashTable weakObjectsHashTable];
    FFRadii = [NSMapTable weakToStrongObjectsMapTable];
    DPHook(FFWebContent, @selector(webContentsDidRequestEnterFullscreen:withDisplayId:requestingOrigin:), (IMP)FFWebContent_enter);
    DPHook(FFWebContent, @selector(webContentsDidRequestExitFullscreen:), (IMP)FFWebContent_exit);
    FFPages = [NSHashTable weakObjectsHashTable];
    if (objc_getClass(DPDiaWebContents)) DPHook(DPDiaWebContents, @selector(setVisibility:), (IMP)FFPage_setVisibility);
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
        FFInputAt = CACurrentMediaTime();
        if (event.type == NSEventTypeKeyDown && event.keyCode == 53 && FFDiagnostics())
            FFLog(@"Esc: window %@ full %d, first responder %@, busy %d", event.window.className,
                  (int)!!(event.window.styleMask & NSWindowStyleMaskFullScreen), event.window.firstResponder.className, FFState != nil);
        // Once the event has gone to the page: asking (and warming the overlay) before it made the page's own
        // fullscreen request ~40 ms later — the question and the readback test ran in the page ahead of the key.
        if (FFMayToggle(event)) dispatch_async(dispatch_get_main_queue(), ^{ FFAskAhead(event); });
        return event;
    }];
    DPHook(DPDiaContentContainer, @selector(setFrame:), (IMP)FFContainer_setFrame);
    DPHook(DPDiaSidebarContainerRoot, @selector(setHidden:), (IMP)FFSidebar_setHidden);
    DPHook(DPDiaFloatingSidebar, @selector(setHidden:), (IMP)FFSidebar_setHidden);
    if (objc_getClass(FFSidebarCorner)) DPHook(FFSidebarCorner, @selector(setHidden:), (IMP)FFSidebar_setHidden);
    DPHookClass(object_getClass(CATransaction.class), @selector(addCommitHandler:forPhase:), (IMP)FFCATransaction_addCommitHandler);
    if (FFDiagnostics()) DPHookClass(NSWindow.class, @selector(setFrame:display:), (IMP)FFWindow_setFrameDisplay);  // who resizes
    DPHookClass(NSClassFromString(@"WebContentsViewCocoa"), NSSelectorFromString(@"updateWebContentsVisibility:"), (IMP)FFWebContentsView_updateVisibility);
    Class controller = objc_getClass(DPDiaWindowController);
    // Unarmed, these return nil / do nothing, which AppKit treats as "use the default transition".
    FFAdd(controller, @selector(customWindowsToEnterFullScreenForWindow:), (IMP)FFCustomEnter, "@24@0:8@16");
    FFAdd(controller, @selector(customWindowsToEnterFullScreenForWindow:onScreen:), (IMP)FFCustomEnterOnScreen, "@32@0:8@16@24");
    FFAdd(controller, @selector(window:startCustomAnimationToEnterFullScreenWithDuration:), (IMP)FFAnimateEnter, "v32@0:8@16d24");
    FFAdd(controller, @selector(window:startCustomAnimationToEnterFullScreenOnScreen:withDuration:), (IMP)FFAnimateEnterOnScreen, "v40@0:8@16@24d32");
    FFAdd(controller, @selector(customWindowsToExitFullScreenForWindow:), (IMP)FFCustomExit, "@24@0:8@16");
    FFAdd(controller, @selector(window:startCustomAnimationToExitFullScreenWithDuration:), (IMP)FFAnimateExit, "v32@0:8@16d24");
    for (NSString *name in @[ @"windowDidFailToEnterFullScreen:", @"windowDidFailToExitFullScreen:" ])
        if (!FFAdd(controller, NSSelectorFromString(name), (IMP)FFDidFail, "v24@0:8@16"))
            DPHook(DPDiaWindowController, NSSelectorFromString(name), (IMP)FFDidFail);
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    FFObservers = [NSMutableArray array];
    [FFObservers addObject:[nc addObserverForName:NSWindowDidEnterFullScreenNotification object:nil queue:nil usingBlock:^(NSNotification *n) { FFAppKitDone(n.object, YES); }]];
    [FFObservers addObject:[nc addObserverForName:NSWindowDidExitFullScreenNotification object:nil queue:nil usingBlock:^(NSNotification *n) { FFAppKitDone(n.object, NO); }]];
    [FFObservers addObject:[nc addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        if (FFState && FFState.window == n.object) FFTeardown(@"window closing");
        [FFContentFullscreen removeObjectForKey:n.object];
    }]];
    FFLog(@"installed (Dia %@)", NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"]);
}

static void FFApply(DPPatch *patch) {
    if (patch->on) return;
    FFTeardown(@"turned off");
    // Any page left fullscreen through us goes back to Dia's own handling.
    for (NSWindow *window in FFContentFullscreen.keyEnumerator.allObjects) {
        id contents = [FFContentFullscreen objectForKey:window];
        [FFContentFullscreen removeObjectForKey:window];
        FFRelayout(window);
        [contents exitFullscreen];
    }
}

DP_PATCH(FluidFullscreen) {
    .key = @"fluidFullscreen",
    .defaultOn = YES,
    .title = @"Fluid Fullscreen",
    .detail = @"Videos and other page elements zoom smoothly into and out of full screen, without the grey or black flash.",
    .symbol = @"arrow.up.left.and.arrow.down.right",
    .tint = @"systemBrownColor",
    .section = @"Window",
    .install = FFInstall,
    .apply = FFApply,
};

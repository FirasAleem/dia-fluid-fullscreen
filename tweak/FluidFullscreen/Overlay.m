// Fluid Fullscreen: the overlay window, its layers and the zoom geometry.

#import "FluidFullscreen.h"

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
CGRect FFInOverlay(NSWindow *overlay, NSRect screen) {
    NSRect f = overlay.frame;
    return CGRectMake(screen.origin.x - f.origin.x, NSMaxY(f) - NSMaxY(screen), screen.size.width, screen.size.height);
}

CGRect FFAspectFit(CGSize content, CGRect box) {
    CGFloat k = MIN(box.size.width / content.width, box.size.height / content.height);
    CGSize s = CGSizeMake(content.width * k, content.height * k);
    return CGRectMake(CGRectGetMidX(box) - s.width / 2, CGRectGetMidY(box) - s.height / 2, s.width, s.height);
}

/// Uniform transform for a layer with `bounds` (anchored at its centre) that scales by `k` and moves the centre of
/// `from` onto the centre of `to` (all in the layer's superlayer coordinates, which match its own at identity).
CATransform3D FFMap(CGRect bounds, CGRect from, CGRect to, CGFloat k) {
    CGPoint c = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    CGFloat tx = CGRectGetMidX(to) - c.x - k * (CGRectGetMidX(from) - c.x), ty = CGRectGetMidY(to) - c.y - k * (CGRectGetMidY(from) - c.y);
    return CATransform3DScale(CATransform3DMakeTranslation(tx, ty, 0), k, k, 1);
}

/// `r` (superlayer coordinates) expressed in the layer's own coordinates under transform `m` (uniform, from FFMap).
CGRect FFUnmap(CGRect bounds, CATransform3D m, CGRect r) {
    CGPoint c = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    CGFloat k = m.m11;
    return CGRectMake(c.x + (r.origin.x - c.x - m.m41) / k, c.y + (r.origin.y - c.y - m.m42) / k, r.size.width / k, r.size.height / k);
}

/// WebKit's geometry for content laid out over `full` shown at `rect`: scale uniformly until the full frame covers
/// `rect`, and clip to exactly `rect`. Aspect changes are hidden by the clip, never stretched.
FFPose FFCover(CGRect bounds, CGRect full, CGRect rect) {
    CGFloat k = MAX(rect.size.width / full.size.width, rect.size.height / full.size.height);
    CATransform3D m = FFMap(bounds, full, rect, k);
    return (FFPose){m, FFUnmap(bounds, m, rect)};
}

void FFAnimate(CALayer *layer, NSString *key, id from, id to, double duration) {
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

void FFAnimatePose(FFTransition *t, FFPose from, FFPose to, double duration) {
    t.clip.anchorPoint = CGPointZero;
    FFAnimate(t.zoom, @"transform", [NSValue valueWithCATransform3D:from.zoom], [NSValue valueWithCATransform3D:to.zoom], duration);
    FFAnimate(t.clip, @"bounds", [NSValue valueWithRect:(NSRect){NSZeroPoint, from.clip.size}], [NSValue valueWithRect:(NSRect){NSZeroPoint, to.clip.size}], duration);
    FFAnimate(t.clip, @"position", [NSValue valueWithPoint:from.clip.origin], [NSValue valueWithPoint:to.clip.origin], duration);
}

/// The fullscreen frame in the overlay's coordinates: where the pane ends up after entering / starts before exiting.
CGRect FFTarget(FFTransition *t) { return FFInOverlay(t.overlay, FFFullscreenFrame(t.overlay.screen ?: t.window.screen ?: NSScreen.mainScreen)); }

/// Where the mirror shows a pane of `size` (zoom-layer coordinates at identity). Entering, the pane grows into the
/// screen: fit it. Exiting, the page is shown 1:1 from its top-left corner.
CGRect FFMirrorDest(FFTransition *t, CGSize size) {
    CGRect target = FFTarget(t);
    if (t.phase == FFArmedExit || t.phase == FFExiting) return (CGRect){target.origin, size};
    // Scale by the larger ratio: a video wider than both pane and screen is width-limited in both, so this is the
    // scale at which it is exactly as wide as it will be in fullscreen. The clip trims any overflow.
    CGFloat k = MAX(target.size.width / size.width, target.size.height / size.height);
    return CGRectMake(CGRectGetMidX(target) - size.width * k / 2, CGRectGetMidY(target) - size.height * k / 2, size.width * k, size.height * k);
}

/// Keeps the mirror the size of the pane's compositor output, aspect-fitted into the fullscreen frame: the remote
/// content is drawn 1:1 from its own size, which changes as Dia's window and the pane resize under the overlay.
void FFPlaceMirror(FFTransition *t) {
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

BOOL FFBuildOverlay(FFTransition *t, NSRect frame) {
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

void FFShowOverlay(FFTransition *t) {
    t.overlay.contentView.layer.opacity = 1;  // in the caller's transaction, with the starting pose
    if (t.overlay.parentWindow != t.window) [t.window addChildWindow:t.overlay ordered:NSWindowAbove];
    [t.overlay orderFront:nil];
    FFTick = FFTick ?: [FFTicker new];
    t.link = [(t.overlay.screen ?: NSScreen.mainScreen) displayLinkWithTarget:FFTick selector:@selector(tick:)];
    [t.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

void FFWarmUp(NSWindow *window, NSView *pane, FFPhase phase) {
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

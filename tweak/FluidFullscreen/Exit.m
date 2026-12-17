// Fluid Fullscreen: leaving fullscreen.

#import "FluidFullscreen.h"

#pragma mark - Exit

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

void FFWebContent_exit(id self, SEL _cmd, id contents) {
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

NSArray *FFCustomExit(id self, SEL _cmd, NSWindow *window) {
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
void FFSlideOut(FFTransition *t) {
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

void FFAnimateExit(id self, SEL _cmd, NSWindow *window, double d) {
    FFTransition *t = FFState;
    if (!t || t.window != window || t.phase != FFArmedExit) return;
    t.phase = FFExiting;
    FFLog(@"AppKit exit started");
    // The motion starts with AppKit's exit, over an opaque backdrop, once the page has said where its video went.
    if (t.exitAnswered) FFSlideOut(t);
}

// Fluid Fullscreen: entering fullscreen.

#import "FluidFullscreen.h"

#pragma mark - Enter

/// Zoom from `start` to the fullscreen frame, committed before anything can hold this process's commits; it then runs
/// in the render server. Zoom first, then the Space change: the motion runs while no Space transition is in progress,
/// so the window server always composites it; AppKit's Space change then happens behind an overlay that already shows
/// the end state.
/// Re-times the animation under `key` to begin at `begin` (media time: the overlay's layers keep the default timing).
void FFBeginAt(CALayer *layer, NSString *key, CFTimeInterval begin) {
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

void FFWebContent_enter(id self, SEL _cmd, id contents, long long display, id origin) {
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

NSArray *FFCustomEnter(id self, SEL _cmd, NSWindow *window) {
    FFTransition *t = FFState;
    if (!t || t.window != window || t.phase != FFArmedEnter || !t.overlay) return nil;  // AppKit's own transition
    return @[ window, t.overlay ];
}

NSArray *FFCustomEnterOnScreen(id self, SEL _cmd, NSWindow *window, NSScreen *screen) {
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
void FFAnimateEnter(id self, SEL _cmd, NSWindow *window, double d) { FFStartEnter(window, window.screen); }
void FFAnimateEnterOnScreen(id self, SEL _cmd, NSWindow *window, NSScreen *screen, double d) { FFStartEnter(window, screen); }

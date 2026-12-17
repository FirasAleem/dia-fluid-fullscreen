// Fluid Fullscreen: AppKit's completion and failure callbacks, Chromium's commit hold.

#import "FluidFullscreen.h"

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

void FFAppKitDone(NSWindow *window, BOOL entered) {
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

void FFDidFail(id self, SEL _cmd, NSWindow *window) {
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

void FFCATransaction_addCommitHandler(id self, SEL _cmd, void (^block)(void), long phase) {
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
void FFWebContentsView_updateVisibility(id self, SEL _cmd, long visibility) {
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

void FFWindow_setFrameDisplay(NSWindow *self, SEL _cmd, NSRect frame, BOOL display) {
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

// Fluid Fullscreen: the transition in progress, teardown and the queue.

#import "FluidFullscreen.h"

#pragma mark - Transition state

@implementation FFTransition
@end

FFTransition *FFState;
NSUInteger FFGeneration;
NSMapTable<NSWindow *, NSValue *> *FFWindowedFrames, *FFPageRects, *FFVideoRects, *FFVideoSizes;  // video: overlay coords; its intrinsic size

BOOL FFEnabled(void) {
    return FluidFullscreen.on && !FluidFullscreen.unavailable && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion &&
           ![DPSettingsDefaults() boolForKey:@"fluidFullscreenStockPanes"];
}

static void FFRunQueued(FFTransition *t);
void FFTeardown(NSString *why) {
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

void FFWatchdog(FFTransition *t, double seconds) {
    NSUInteger generation = t.generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (FFState && FFState.generation == generation) FFTeardown(@"watchdog");
    });
}

/// Reveals Dia's window under the overlay and fades the overlay out.
void FFFinish(NSString *why) {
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

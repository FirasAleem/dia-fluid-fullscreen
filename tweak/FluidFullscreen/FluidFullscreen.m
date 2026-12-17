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
//
// Files: this one (settings, logging, Dia's structure, install, the patch); Panes.m (page fullscreen inside Dia's own
// pane); State.m (the transition in progress, teardown, the queue); Overlay.m (the overlay window, its layers, the zoom
// geometry); Page.m (the read-only page script, asking ahead); HeldFrame.m; Enter.m; Exit.m; Landing.m (AppKit's
// completion and failure, Chromium's commit hold). FluidFullscreen.h declares what they share.

#import "FluidFullscreen.h"

#pragma mark - Settings and logging

// defaults write com.diapatches fluidFullscreenDuration -float 0.5        zoom duration in seconds (default 0.5)
// defaults write com.diapatches fluidFullscreenDiagnostics -bool YES       log to ~/Library/Logs/FluidFullscreen/tweak.log
// defaults write com.diapatches fluidFullscreenStockPanes -bool YES        Dia's own fullscreen (tweak inactive)
static NSString *const FFDurationKey = @"fluidFullscreenDuration";
static NSString *const FFDiagnosticsKey = @"fluidFullscreenDiagnostics";

BOOL FFDiagnostics(void) {
    static int on = -1;  // read once per launch
    if (on < 0) on = [DPSettingsDefaults() boolForKey:FFDiagnosticsKey];
    return on;
}
void FFLog(NSString *format, ...) {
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

double FFDuration(void) {
    double d = [DPSettingsDefaults() doubleForKey:FFDurationKey];
    return d >= 0.1 && d <= 2 ? d : 0.5;
}

#pragma mark - Dia structure

static const char *FFPaneHost = "WebContentsPaneHostView";
static const char *FFOverlayView = "PaneHostCompositorOverlayView";
static const char *FFWebContent = "_TtC3ADK18WebContentChromium";
const char *FFSidebarCorner = "_TtC10TabSidebar17SidebarCornerView";  // window buttons + tab button, top left

BOOL FFIsDiaWindow(NSWindow *window) { return window && DPIsKind(window, DPDiaWindow); }

/// The CALayerHost that shows a pane's compositor output, or nil if the pane has none.
CALayer *FFHostIn(NSView *paneHost) {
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
NSArray<NSView *> *FFViewsIn(NSWindow *window, const char *className) {
    Class cls = objc_getClass(className);
    NSMutableArray<NSView *> *views = [NSMutableArray array];
    if (cls && window.contentView) FFCollect(window.contentView, cls, views);
    return views;
}

NSView *FFActivePane(NSWindow *window) {
    NSView *best = nil;
    NSResponder *first = window.firstResponder;
    for (NSView *pane in FFViewsIn(window, FFPaneHost)) {
        if (pane.hiddenOrHasHiddenAncestor || !FFHostIn(pane)) continue;
        if ([first isKindOfClass:NSView.class] && [(NSView *)first isDescendantOf:pane]) return pane;
        if (!best || pane.bounds.size.width * pane.bounds.size.height > best.bounds.size.width * best.bounds.size.height) best = pane;
    }
    return best;
}

NSRect FFScreenRect(NSView *view) { return [view.window convertRectToScreen:[view convertRect:view.bounds toView:nil]]; }

/// The frame AppKit gives a fullscreen window on `screen`: everything below a camera housing, if there is one.
/// Below the camera housing on a display that has one, as every fullscreen app (using the strip beside it put the
/// page's own title under the screen's top edge).
NSRect FFFullscreenFrame(NSScreen *screen) {
    // AppKit keeps the menu bar's full height clear (33 pt on a 32 pt housing here); a frame 1 pt off makes AppKit resize
    // the window again at the end of the slide, and the page redraws at each size.
    NSRect frame = screen.frame;
    CGFloat top = screen.safeAreaInsets.top;
    if (top > 0) top = MAX(top, NSMaxY(screen.frame) - NSMaxY(screen.visibleFrame));
    frame.size.height -= top;
    return frame;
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

// DiaTweaks' test mode (`make test`) switches tweaks on and off without a transition, then asks this. The tweak only
// acts while a transition runs, so at rest Dia must look untouched, on or off: nil when it does.
static NSString *FFVerify(DPPatch *patch) {
    if (FFState) return @"a fullscreen transition never finished";
    if (FFHeldSizes.count) return @"a page is still held at a fixed size";
    Class overlayView = NSClassFromString(@"FFFlippedView");
    for (NSWindow *window in NSApp.windows) {
        if (!window.isVisible) continue;
        // The overlay made ahead on a click or key is on screen but transparent through its layer, and goes within ~1.5 s.
        if ([window.contentView isKindOfClass:overlayView] && window.contentView.layer.opacity > 0) return @"the zoom overlay is still on screen";
        if (FFIsDiaWindow(window) && window.alphaValue < 1) return @"a Dia window was left hidden";
        if (FFIsContentFullscreen(window) && !(window.styleMask & NSWindowStyleMaskFullScreen)) return @"a window is still laid out for fullscreen";
    }
    return nil;
}

DP_PATCH(FluidFullscreen) {
    .key = @"fluidFullscreen",
    .defaultOn = YES,
    .title = @"Fluid Fullscreen",
    .detail = @"Videos and other page elements zoom smoothly into and out of full screen, without the grey or black flash.",
    .symbol = @"arrow.up.left.and.arrow.down.right",
    .tint = @"systemBrownColor",
    .section = @"Window",
    .classes = DPClasses(DPDiaWebContents, DPDiaWindow, DPDiaWindowController, DPDiaContentContainer, DPDiaSidebarContainerRoot,
                         DPDiaFloatingSidebar),
    .install = FFInstall,
    .apply = FFApply,
    .verify = FFVerify,
};

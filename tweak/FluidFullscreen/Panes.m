// Fluid Fullscreen: page fullscreen inside Dia's own pane (no pane swap).

#import "FluidFullscreen.h"

#pragma mark - Content fullscreen without a pane swap

/// Windows whose page is fullscreen through this tweak → the web contents to tell when the window leaves first.
NSMapTable<NSWindow *, id> *FFContentFullscreen;

BOOL FFIsContentFullscreen(NSWindow *window) { return window && [FFContentFullscreen objectForKey:window] != nil; }

/// Dia 1.62 sets the pane a few points inside its frame (a border round it, rounded corners). In content fullscreen
/// every view from the pane up to the window that sits a few points inside its parent is made to fill it, and kept so.
NSHashTable<NSView *> *FFFilled;
NSMapTable<CALayer *, NSNumber *> *FFRadii;  // corner radii taken off, put back on leaving
/// Entering: the pane is given its fullscreen size behind the held frame and kept at it until the window has that size
/// too, so the page lays itself out once, early, and the window's resize in the Space change asks nothing of it.
NSMapTable<NSView *, NSValue *> *FFHeldSizes;
static void FFFilled_setFrame(NSView *self, SEL _cmd, NSRect frame) {
    if (FFFilled.count && [FFFilled containsObject:self] && self.superview && FFIsContentFullscreen(self.window)) frame = self.superview.bounds;
    NSValue *held = FFHeldSizes.count ? [FFHeldSizes objectForKey:self] : nil;
    if (held) frame.size = held.sizeValue;
    DPCallOriginal(FFFilled_setFrame, self, frame);
}
void FFHoldPane(NSView *pane, NSSize size) {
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

void FFRelayout(NSWindow *window) {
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
void FFContainer_setFrame(NSView *self, SEL _cmd, NSRect frame) {
    if (FFIsContentFullscreen(self.window) && self.superview) {
        frame = self.superview.bounds;
        self.layer.cornerRadius = 0;
    }
    DPCallOriginal(FFContainer_setFrame, self, frame);
}

void FFSidebar_setHidden(NSView *self, SEL _cmd, BOOL hidden) {
    DPCallOriginal(FFSidebar_setHidden, self, (BOOL)(hidden || FFIsContentFullscreen(self.window)));
}

// Fluid Fullscreen: the read-only page script and asking it ahead of the request.

#import "FluidFullscreen.h"

#pragma mark - Page geometry (read-only script)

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
NSString *FFPickJS(NSValue *point) {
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
void FFAskVideo(id contents, double holdMs, BOOL probe, NSValue *point, void (^done)(FFVideo v)) {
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
double FFSwitchDelay(NSString *key, double fallback) {
    id v = [DPSettingsDefaults() objectForKey:key];
    return v ? [v doubleValue] : fallback;
}

void FFAskUntil(id contents, BOOL fullscreen, NSUInteger generation, CFTimeInterval deadline, void (^done)(FFVideo v)) {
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

#pragma mark - Asking ahead

/// Fullscreen needs a click or key press in the page, and the page relays itself out about as fast as it can answer a
/// question, so the question is asked on the click or key press (just after it has gone to the page, so it never delays
/// the page's request): it is usually in by the time the request comes, and otherwise the zoom starts when it lands.
@implementation FFAhead
@end

NSHashTable *FFPages;  // Dia's page objects seen so far (weak)
FFAhead *FFLastAsk;
CFTimeInterval FFInputAt;  // the last click or key press (media time)

void FFPage_setVisibility(id self, SEL _cmd, NSInteger visibility) {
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
BOOL FFMayToggle(NSEvent *event) {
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

void FFAskAhead(NSEvent *event) {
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
BOOL FFAskedAhead(id page, NSRect pageRect, void (^done)(FFVideo v)) {
    FFAhead *ask = FFLastAsk;
    if (!ask || ask.page != page || !NSEqualRects(ask.pageRect, pageRect) || CACurrentMediaTime() - ask.at > 3) return NO;
    if (ask.answered && (!ask.video.ok || ask.video.fullscreen)) return NO;
    if (ask.answered) done(ask.video);
    else [ask.waiters addObject:done];
    return YES;
}

/// The zoom pose that shows the fullscreen-laid-out pane with its video exactly over `rect` (overlay coordinates),
/// clipped to `clip`.
FFPose FFVideoPose(FFTransition *t, CGSize video, CGRect rect, CGRect clip) {
    CGRect bounds = t.overlay.contentView.layer.bounds;
    CGSize size = t.pane.bounds.size;
    CGRect dest = FFMirrorDest(t, size), fit = FFAspectFit(video, (CGRect){CGPointZero, size});
    CGFloat k = dest.size.width / size.width;
    CGRect shown = CGRectMake(dest.origin.x + k * fit.origin.x, dest.origin.y + k * fit.origin.y, k * fit.size.width, k * fit.size.height);
    CATransform3D m = FFMap(bounds, shown, rect, rect.size.width / shown.size.width);
    return (FFPose){m, FFUnmap(bounds, m, clip)};
}

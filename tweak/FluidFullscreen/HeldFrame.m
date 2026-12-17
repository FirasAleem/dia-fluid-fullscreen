// Fluid Fullscreen: the held frame over the layout switch.

#import "FluidFullscreen.h"

#pragma mark - Held frame

/// The page switches between its inline and fullscreen layouts in its own process, and the overlay's matching pose is
/// committed from this one: nothing reachable fences the two commits together, so they land up to ~2 frames apart.
/// Instead the switch is covered: the page draws its video into a canvas (a read-only script; the browser refuses
/// cross-origin and protected (EME) video there, so neither is ever read — those keep the uncovered switch), the
/// overlay shows that frame exactly over the live video and clips everything else away, the switch happens unseen
/// behind it, and the frame fades into the live video once the new layout is certainly on screen.
/// `holdMs`: afterwards, hold the page's next frame that long (busy rAF), so the frame is on screen first.
BOOL FFStillsOn(void) { return ![DPSettingsDefaults() boolForKey:@"fluidFullscreenNoHeldFrame"]; }

/// How long after the switch is set off the new layout is certainly on screen: ~5 display frames, at least 50 ms.
double FFStillCover(NSScreen *screen) {
    double v = FFSwitchDelay(@"ffStillCoverMs", 0) / 1e3;
    NSInteger hz = screen.maximumFramesPerSecond ?: 60;
    return v > 0 ? v : MAX(0.05, 5.0 / hz);
}

void FFAskStill(id contents, double holdMs, NSValue *point, void (^done)(CGImageRef image, FFVideo v)) {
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
void FFPlaceStill(FFTransition *t, CGImageRef image, CGRect rect) {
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
void FFUncover(FFTransition *t, double cover, double duration) {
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
void FFUncoverWhenLaidOut(FFTransition *t, BOOL fullscreen) {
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

// Fluid Fullscreen: declarations shared between its files. FluidFullscreen.m has the overview.

#import "StdPatch/StdPatch.h"
#import <dlfcn.h>
#import <objc/message.h>
#import <mach/mach_time.h>
#import <ImageIO/ImageIO.h>

extern DPPatch FluidFullscreen;

typedef NS_ENUM(NSInteger, FFPhase) { FFArmedEnter, FFEntering, FFArmedExit, FFExiting };
typedef struct { CATransform3D zoom; CGRect clip; } FFPose;
typedef struct { BOOL ok, fullscreen, stillable; CGRect element; CGSize video, viewport; } FFVideo;

@interface NSObject (FFArcWebContents)
- (void)exitFullscreen;  // -[ArcWebContents exitFullscreen], checked at install
@end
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
@interface FFAhead : NSObject
@property(nonatomic, weak) id page;
@property(nonatomic) CFTimeInterval at;
@property(nonatomic) NSRect pageRect;
@property(nonatomic) BOOL answered;
@property(nonatomic) FFVideo video;
@property(nonatomic, strong) NSValue *point;  // the click, as fractions of the page's view (nil for a key press)
@property(nonatomic, strong) NSMutableArray<void (^)(FFVideo)> *waiters;
@end

extern const char *FFSidebarCorner;
extern NSMapTable<NSWindow *, id> *FFContentFullscreen;
extern NSHashTable<NSView *> *FFFilled;
extern NSMapTable<CALayer *, NSNumber *> *FFRadii;
extern NSMapTable<NSView *, NSValue *> *FFHeldSizes;
extern FFTransition *FFState;
extern NSUInteger FFGeneration;
extern NSMapTable<NSWindow *, NSValue *> *FFWindowedFrames, *FFPageRects, *FFVideoRects, *FFVideoSizes;
extern NSHashTable *FFPages;
extern FFAhead *FFLastAsk;
extern CFTimeInterval FFInputAt;

// FluidFullscreen.m: settings, logging, Dia's structure, install and the patch
BOOL FFDiagnostics(void);
void FFLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
double FFDuration(void);
BOOL FFIsDiaWindow(NSWindow *window);
CALayer *FFHostIn(NSView *paneHost);
NSArray<NSView *> *FFViewsIn(NSWindow *window, const char *className);
NSView *FFActivePane(NSWindow *window);
NSRect FFScreenRect(NSView *view);
NSRect FFFullscreenFrame(NSScreen *screen);

// Panes.m: page fullscreen inside Dia's own pane (no pane swap)
BOOL FFIsContentFullscreen(NSWindow *window);
void FFHoldPane(NSView *pane, NSSize size);
void FFRelayout(NSWindow *window);
void FFContainer_setFrame(NSView *self, SEL _cmd, NSRect frame);
void FFSidebar_setHidden(NSView *self, SEL _cmd, BOOL hidden);

// State.m: the transition in progress, teardown and the queue
BOOL FFEnabled(void);
void FFTeardown(NSString *why);
void FFWatchdog(FFTransition *t, double seconds);
void FFFinish(NSString *why);

// Overlay.m: the overlay window, its layers and the zoom geometry
CGRect FFInOverlay(NSWindow *overlay, NSRect screen);
CGRect FFAspectFit(CGSize content, CGRect box);
CATransform3D FFMap(CGRect bounds, CGRect from, CGRect to, CGFloat k);
CGRect FFUnmap(CGRect bounds, CATransform3D m, CGRect r);
FFPose FFCover(CGRect bounds, CGRect full, CGRect rect);
void FFAnimate(CALayer *layer, NSString *key, id from, id to, double duration);
void FFAnimatePose(FFTransition *t, FFPose from, FFPose to, double duration);
CGRect FFTarget(FFTransition *t);
CGRect FFMirrorDest(FFTransition *t, CGSize size);
void FFPlaceMirror(FFTransition *t);
BOOL FFBuildOverlay(FFTransition *t, NSRect frame);
void FFShowOverlay(FFTransition *t);
void FFWarmUp(NSWindow *window, NSView *pane, FFPhase phase);

// Page.m: the read-only page script and asking it ahead of the request
NSString *FFPickJS(NSValue *point);
void FFAskVideo(id contents, double holdMs, BOOL probe, NSValue *point, void (^done)(FFVideo v));
double FFSwitchDelay(NSString *key, double fallback);
void FFAskUntil(id contents, BOOL fullscreen, NSUInteger generation, CFTimeInterval deadline, void (^done)(FFVideo v));
void FFPage_setVisibility(id self, SEL _cmd, NSInteger visibility);
BOOL FFMayToggle(NSEvent *event);
void FFAskAhead(NSEvent *event);
BOOL FFAskedAhead(id page, NSRect pageRect, void (^done)(FFVideo v));
FFPose FFVideoPose(FFTransition *t, CGSize video, CGRect rect, CGRect clip);

// HeldFrame.m: the held frame over the layout switch
BOOL FFStillsOn(void);
double FFStillCover(NSScreen *screen);
void FFAskStill(id contents, double holdMs, NSValue *point, void (^done)(CGImageRef image, FFVideo v));
void FFPlaceStill(FFTransition *t, CGImageRef image, CGRect rect);
void FFUncover(FFTransition *t, double cover, double duration);
void FFUncoverWhenLaidOut(FFTransition *t, BOOL fullscreen);

// Enter.m: entering fullscreen
void FFBeginAt(CALayer *layer, NSString *key, CFTimeInterval begin);
void FFWebContent_enter(id self, SEL _cmd, id contents, long long display, id origin);
NSArray *FFCustomEnter(id self, SEL _cmd, NSWindow *window);
NSArray *FFCustomEnterOnScreen(id self, SEL _cmd, NSWindow *window, NSScreen *screen);
void FFAnimateEnter(id self, SEL _cmd, NSWindow *window, double d);
void FFAnimateEnterOnScreen(id self, SEL _cmd, NSWindow *window, NSScreen *screen, double d);

// Exit.m: leaving fullscreen
void FFWebContent_exit(id self, SEL _cmd, id contents);
NSArray *FFCustomExit(id self, SEL _cmd, NSWindow *window);
void FFSlideOut(FFTransition *t);
void FFAnimateExit(id self, SEL _cmd, NSWindow *window, double d);

// Landing.m: AppKit's completion and failure callbacks, Chromium's commit hold
void FFAppKitDone(NSWindow *window, BOOL entered);
void FFDidFail(id self, SEL _cmd, NSWindow *window);
void FFCATransaction_addCommitHandler(id self, SEL _cmd, void (^block)(void), long phase);
void FFWebContentsView_updateVisibility(id self, SEL _cmd, long visibility);
void FFWindow_setFrameDisplay(NSWindow *self, SEL _cmd, NSRect frame, BOOL display);

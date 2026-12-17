# Dia: grey flash entering and black flash leaving HTML fullscreen (macOS 27.3)

**Build**: Dia 1.61.0 (93049), Chromium 159.0.8154.59, macOS 27.3 (26C62), MacBook Pro M1 Max (120 Hz).

**Steps**: play any video (local file or YouTube) in a windowed Dia window; press its fullscreen button or `f`;
then press Esc.

**What happens** (10 runs each, measured from screen captures at every display refresh):
- Entering: the video area turns a flat grey (the page background) for a median 275 ms (up to 558 ms) while the
  window still has its windowed size, then cuts to fullscreen. No zoom.
- Leaving: solid black for a median 704 ms, then a cut back to the window.

Safari 27.3, Arc 1.177 and QuickTime Player show no placeholder in the same test.

**Cause** (traced with a diagnostic build hooking view moves, frame changes and fullscreen notifications):
1. On the request Dia removes the windowed `ContentPaneView` / `WebContentsPaneHostView` /
   `PaneHostCompositorOverlayView` and builds new ones for fullscreen (+12–30 ms), then calls `toggleFullScreen:`
   (+32 ms).
2. The new `PaneHostCompositorOverlayView` gets its `CALayerHost` only at +250–310 ms — the new pane's compositor's
   first frame.
3. AppKit's default transition snapshots the window at ~+80–120 ms, i.e. the empty pane: grey.
4. On exit the swap back happens before the transition; the fullscreen pane's content is discarded and the cached
   windowed pane draws again only after ~600 ms: black.
5. Meanwhile Chromium's `CATransactionCoordinator` holds the browser process's Core Animation commits until the new
   pane's first frame, so nothing Dia draws during that window reaches the screen.

**Key observation**: if the pane swap is skipped (Dia's enter handler not called), Chromium lays the element out
fullscreen inside the *existing* pane within one frame and the video never stops. Keeping the web contents in its
pane and only hiding the sidebar/expanding the content area removes both flashes entirely.

**Suggested fixes**, in order of payoff:
1. For HTML (element) fullscreen, keep the web contents in its current pane host: hide the sidebar and let the content
   area fill the window instead of moving the contents into a new fullscreen pane. In a local experiment this gave
   0/10 placeholder frames on enter and on exit, with the longest video stall falling from 360 to 88 ms (enter) and
   750 to 67 ms (exit).
2. If the separate pane must stay: swap back only after `windowDidExitFullScreen:`, and on enter wait for the new
   pane's first frame before `toggleFullScreen:` (WebKit's ordering).
3. Implement `customWindowsToEnterFullScreenForWindow:` / `window:startCustomAnimationToEnterFullScreenOnScreen:…`
   so AppKit never snapshots a half-built window; on macOS 27 windows returned there are shown live only if they
   update during the Space transition.
4. When resizing into fullscreen, use AppKit's exact fullscreen frame (here 1728×1084, below the menu bar height, not
   the 32 pt camera-housing inset), or the page lays out twice.

A community workaround (DiaTweaks local tweak doing fix 1 from outside, plus an overlay for the zoom) is measured in
detail; method, raw captures and recordings are available on request.

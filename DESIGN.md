# Design

## Root cause in Dia (verified, see REVERSE_ENGINEERING.md)

1. On an HTML fullscreen request Dia tears down the windowed `ContentPaneView` / `WebContentsPaneHostView` /
   `PaneHostCompositorOverlayView` and builds new ones for fullscreen, then calls `toggleFullScreen:` (~+32 ms).
2. Each pane host owns a compositor whose output reaches the window through a `CALayerHost` (remote GPU-process
   context). The new fullscreen pane has **no `CALayerHost` until ~250–310 ms** after the request.
3. AppKit's default transition snapshots the window at ~+80–120 ms, i.e. while the new pane is empty: the page area
   shows its background (grey). On exit the fullscreen pane's content is destroyed by the swap back and the cached
   windowed pane draws again only ~600 ms later: black.
4. Keeping the tab "visible" through the swap (suppressing Chromium's Hidden visibility update) does not shorten
   (2): the delay is the new pane compositor's start-up, not visibility churn.

## Platform constraints found on macOS 27.3

- During the enter Space transition the window server shows a window's *own* Core Animation changes frozen, unless
  the window's size changes. Measured in FluidRef: transform/clip animations inside the window freeze; a 1 pt
  per-frame resize makes them live; identical frames, origin moves, alpha and shadow changes do not. Safari's
  WebKit zoom is frozen on entry for the same reason.
- Chromium's `CATransactionCoordinator` (present in ArcCore) holds the browser process's main-thread Core Animation
  commits while a GPU-synchronised resize is pending (~300 ms after Dia's pane swap). Anything in Dia's process
  that needs a commit during that window — including a per-frame nudge — lands late.
- A second `CALayerHost` bound to an existing `contextId` (with its `hostingToken`) displays the same remote
  content, in Dia's window or in another window of the process. No pixels are read.

## Architectures evaluated

| | Architecture | Result |
|---|---|---|
| A | Minimal repair of Dia's sequence (keep visibility, reorder swap and toggle) | Visibility hold: no gain (host still ~310 ms). "Exit first" (start AppKit's exit before Dia swaps): grey instead of black and the window restored to the wrong frame. Rejected: depends on Dia's internal ordering. |
| B | Live compositor-layer transform inside Dia's window | Not visible during the Space transition on 27.3 (window frozen); commits held by Chromium. Rejected. |
| C | Final geometry + inverse transform (WebKit / Firefox WIP ordering) | In FluidRef frozen at the start rect for the whole transition, then a jump; same in Safari 27.3. Rejected alone. |
| D | Dedicated presentation window | **Chosen**, as an overlay that *mirrors* Dia's own compositor hosts (no view reparenting, no browser isolation change). |
| E | AppKit custom fullscreen callbacks | Required for D: the overlay must be returned in `customWindowsToEnterFullScreenForWindow:` or it is hidden during the transition. |
| F | Window-frame interpolation | Live and smooth in FluidRef (58 ms stall), but would re-lay-out Dia and resize Chromium every frame under the same commit hold. Not viable in Dia. |
| G | Retained frame | Implemented without any capture: the mirror of the old pane keeps its last frame on screen. Protected content stays under the window server's rules. |

## Code layout

`tweak/FluidFullscreen/`: `FluidFullscreen.m` (the overview comment, settings, logging, Dia's structure, install,
`.verify` and the patch), `Panes.m` (page fullscreen inside Dia's own pane), `State.m` (the transition in progress,
teardown, the queue), `Overlay.m` (the overlay window, its layers, the zoom geometry), `Page.m` (the read-only page
script, asking ahead), `HeldFrame.m`, `Enter.m`, `Exit.m`, `Landing.m` (AppKit's completion and failure, Chromium's
commit hold). `FluidFullscreen.h` declares what more than one file uses; everything else stays `static`.

## Fluid Fullscreen 0.5 (implemented): held frame, final pane size early

0.4 left two visible faults: the page's switch between its inline and fullscreen layouts reached the screen a frame or
two apart from the overlay's matching pose (two processes, no shared commit), and the video stopped for ~125 ms each
way while Chromium redrew the page at the window's new size.

- **Held frame.** On the request the page draws its own video into a canvas and answers with it (JPEG, ≤2560 px wide);
  the browser refuses this for cross-origin and DRM video, which are never read and keep 0.4's uncovered switch. The
  frame goes exactly over the live video, everything else is clipped away, and the layout switch happens behind it.
  The JPEG is decoded once, off the main thread, into plain pixels (left to Core Animation it decoded twice on the
  main thread, ~25 ms, right as the zoom took over).
- **Final pane size, early.** Behind the held frame the pane is given its final size at once — the fullscreen frame's
  size entering (Dia's window is still windowed; the pane overflows it unseen), its windowed size leaving — and kept
  at it (`setFrame:` hook) until the window has that size too. The page lays itself out once, at its final size; the
  window's resize during the Space change then asks nothing of Chromium, so the overlay no longer pauses for it and
  the video stays live through the slide. Measured: video hold 125 → 58 ms entering, 125 → ~85 ms leaving.
- **Uncover on the page's word.** The pane's compositor layer takes the new size the moment the view resizes, so it
  says nothing about the page (it reported "drawn" after 8–17 ms every time; YouTube needs 100+ ms to lay itself out
  fullscreen, and the held frame faded over its old inline page, seen as ghosting and a small page in a corner).
  The frame now fades once the page itself reports the expected state at the expected viewport width (polled every
  8 ms, two frames' margin, 0.4 s cap).
- **Exit without a held frame** (local files: a `file://` video is cross-origin to the canvas): the page lays itself
  out inline at the fullscreen width and again at the window's width at landing; a page that scales with its width
  (a bare video, YouTube) showed its video ~40% too small for a few frames there. At landing the overlay now switches
  to a 1:1 pose of the page where the window will show it.
- **No implicit animations anywhere.** A layer added to a window already on screen fades in over 0.25 s: since the
  mirror is only made at the transition (below), it faded in from black on every enter without a held frame.
- **Freeze after a click (0.4.x).** A mirror made ahead of time with the page's hosting token copied froze the page
  until it was resized (the token is authority over where the GPU output goes). The mirror is now made only when a
  transition starts and does not take the token (`fluidFullscreenMirrorToken` restores the old behaviour).
- **Dia's window dims instead of vanishing.** Entering, the window stays under the overlay while it zooms (page area
  covered, sidebar and chrome dimming under the backdrop) and is hidden just before the Space change.
- **Dia 1.62** insets the pane 5 pt with rounded corners (a border round the page). In content fullscreen every view
  from the pane to the window that sits a few points inside its parent is made to fill it and kept so, and corner radii
  are taken off; all restored on exit.
- **No cost outside fullscreen.** The click/key monitor only acts on a mouse-down in a Dia window or an unmodified `f`
  (Esc/`f` in fullscreen) with the page focused, after the event has gone to the page; the page probe is cached per
  video; hot-path hooks check one pointer and return.

## Fluid Fullscreen 0.4 (superseded by 0.5): from and to the video's own rectangle

0.3 zoomed from the page area: on enter the page snapped to its fullscreen layout at the page area and then zoomed
(one jump); on exit it snapped from fullscreen to the small page and then slid (one large jump). 0.4 removes both by
knowing where the video is in the inline layout.

- **Where the video is**: `-[ArcWebContents executeJavascript:completion:]` runs a read-only script returning the
  largest `<video>`'s rect, intrinsic size, the viewport and `document.fullscreenElement`. Sent from inside Chromium's
  fullscreen request it runs before the page is told (probe: inline rect returned in 13–25 ms).
- **Enter timing**: the page has its fullscreen layout on screen ~19 ms after the request, about when that answer
  arrives, so waiting for it showed the jump for 3–6 frames. The question is therefore asked on the click or key press
  that leads to fullscreen (a local event monitor; Dia's page objects are collected from `setVisibility:` like Save Page
  As does): the answer is in before the request. A one-frame delay before starting measured worse (Dia's main thread
  stretches any wait).
- **Overlay ready ahead**: a new window took 3–5 frames to reach the screen. The overlay is built on the same click or
  key press, ordered in with its layers at opacity 0, and becomes visible in the same commit as the starting pose
  (window alpha changes reached the screen a frame before the pose). A plate inside the zoom layer keeps the area
  around the scaled-down page black.
- **Enter pose**: the fullscreen-laid-out pane's video (aspect-fit in the pane, then through the mirror's placement)
  is mapped onto the inline video rect, clipped to the page area: frame one shows the page area black with the video
  exactly where it was. Result: 22/24 enters continuous from 798 px wide; 2/24 show one stray frame.
- **Exit**: questions are sent every 4 ms without waiting (one ~20 ms round trip per question reported the new layout
  only after it was on screen) until the page reports it is out of fullscreen; the answer applies, synchronously, a
  pose that shows that inline layout with the video exactly over its fullscreen rectangle, clipped to it; the shrink
  then runs to the windowed video rect (recorded on enter) while the clip opens to the page area. The page keeps its
  fullscreen layout until AppKit's exit starts, so its new layout and our pose race: measured 1–2 wrong frames at the
  start in most exits (8–16 ms each).
- **Tried for the exit race** (BENCHMARKS.md): a fixed delay before the pose (worse); holding the page's main thread
  in a separate script (no effect: Chromium draws the new layout first) and inside the question via
  `requestAnimationFrame` (helps a little; kept at 24 ms); starting AppKit's exit only after the pose, with the page
  updated early by a 1 pt size nudge of `RenderWidgetHostViewCocoa` (consistent but never clean: 1–2 frames every
  time, average 15 ms); telling Dia's web view or window delegate early, or `exitFullscreen` again (the page does not
  update). Exact sync would need the GPU process's commit and the overlay's to be fenced together; nothing reachable
  from the browser process does that.
- **End of exit**: the backdrop now fades on ease-in-out after the Space change (the zoom's quick-start curve made it a
  cut).

## Fluid Fullscreen 0.3 (superseded by 0.4)

Key finding (probe, 2026-12-15): when Dia's enter handler is *not* called, Chromium still lays the element out
fullscreen inside the existing pane within a frame, and the video never stops. Both flashes come from Dia's pane swap,
so 0.3 does not use it at all.

Enter (`webContentsDidRequestEnterFullscreen:…` answered by the tweak, Dia's handler not called):
1. Record the page as fullscreen for this window (`FFContentFullscreen`), remember the window frame and page rect.
2. Build the overlay (borderless, transparent, child of Dia's window): black backdrop, a zoom layer with WebKit's
   geometry (cover scale + animated clip from the page rect to the screen) holding a mirror of the pane's `CALayerHost`.
   Commit the 0.5 s zoom at once; Dia's window goes to alpha 0 a frame later.
3. **Zoom first**: `toggleFullScreen:` is called only when the zoom has finished, so the motion never runs while the
   window server is switching Spaces (when it did, the motion froze or stuttered in most runs).
4. `customWindowsToEnterFullScreenForWindow:` returns `@[window, overlay]`; a display link resizes the overlay by 1 pt
   per frame so the window server keeps compositing it during the slide.
5. 120 ms into the slide, Dia's window takes its fullscreen frame (sidebar hidden, content area over the whole window)
   while the overlay is not nudged for 300 ms and the mirror keeps its old scale; the ticker re-places it afterwards.
   The page needs up to ~200 ms to redraw at the new size and shows the old-size frame meanwhile; this ordering keeps
   that out of sight (0/10 runs vs 4–6/8 when resizing at landing).
6. While entering, `-[WebContentsViewCocoa updateWebContentsVisibility:]` is kept at "visible": Dia's alpha-0 window is
   reported occluded ~0.5 s in, and an occluded page is paused by Chromium and cannot redraw at the new size.
7. After AppKit's enter, reveal Dia's window when the host is sized and fade the overlay out (0.1 s).

Exit (page request, Esc, or the window leaving first via the green button/menu → `-[ArcWebContents exitFullscreen]`):
the page leaves fullscreen first, the overlay holds the fullscreen picture through the Space change, then the page
slides **1:1** from the screen's top-left into its window position (no scaling: a scaled exit showed the page
shrinking and then growing back when Dia restored its windowed layout). Land, restore sidebar/layout, reveal.

Robustness:
- Requests that arrive mid-transition are queued (exit behind enter, enter behind exit) and run when it lands; an
  enter while the page is already fullscreen through the tweak is ignored (passing it to Dia built its own fullscreen
  pane over the window and hid the sidebar for good — found by the stress test).
- Esc before AppKit's toggle cancels in place; any transition that ends unfinished (watchdog, refusal, turning the tweak
  off) puts the windowed frame and layout back and takes the page out of fullscreen.
- The fullscreen frame is the screen minus the larger of the camera-housing inset and the menu-bar height (AppKit's
  frame here: 1728×1084; using the 32 pt housing inset made AppKit resize again by 1 pt, a second redraw).

Tried and dropped in this round (measured, see BENCHMARKS.md): resizing at landing; re-placing the mirror inside the
resize transaction or from a `CALayerHost` `setBounds:` hook (the layer is sized before the GPU draws); keeping
Chromium's commit hold during landing and faking `inLiveResize` (ArcCore registers no hold for these resizes);
`NSDisableScreenUpdates` (no effect on the remote content); a fixed delay before the reveal. No browser-side callback
marks the GPU's first frame at a new size (layer tree logged every 8 ms through a landing: same context, sized at
once), so step 5 uses measured margins (`ponytail:` comment in the source).

### What remains
- End-to-end ~1 s per direction: macOS's Space change is serial with the zoom by design.
- ~70–120 ms video hold around the Space change while the page redraws at the new size.
- The zoom starts from the page area, not the `<video>` rectangle.

## Fluid Fullscreen 0.1 (superseded by 0.3)

On the page's request (`ADK.WebContentChromium webContentsDidRequestEnterFullscreen:…`, before Dia handles it):

1. Find the active pane host and its `CALayerHost`; if none, do nothing (stock path).
2. Create a borderless, click-through, transparent overlay at the final fullscreen frame (screen minus the camera
   housing), ordered just above Dia's window (not a child: child windows are held with a resizing parent).
3. In it: black backdrop (opacity 0), a zoom layer with WebKit's geometry (uniform scale so the final frame covers the
   page rect, plus an animated clip that shows exactly the page rect at the start), and a mirror of the page's
   `CALayerHost` placed so the first frame is pixel-identical to the page.
4. Set Dia's window to alpha 0 (it is about to show an empty pane) and **commit and flush the whole zoom now**,
   before Dia's swap starts the synchronised resize; committed animations run in the render server.
5. Return `@[window, overlay]` from `customWindowsToEnterFullScreenForWindow:`; in the start callback only move Dia's
   window to its final frame (one layout pass, invisible).
6. A display link resizes the overlay by 1 pt per frame while the transition runs, and crossfades to a mirror of the
   new pane's `CALayerHost` as soon as Dia attaches it.
7. On `NSWindowDidEnterFullScreenNotification`, reveal Dia's window and fade the overlay out over 120 ms (waiting up
   to ~0.6 s more if the new pane has not presented yet).

Exit mirrors this: overlay with the fullscreen content at the request, backdrop opaque → transparent, zoom back to the
remembered page rect, landing on the windowed pane's own host.

Safety: Reduce Motion, missing classes/selectors, an existing custom animation in Dia, no compositor host, or an
unarmed window → `nil` from the callbacks = AppKit's stock transition. Watchdogs (0.8 s for AppKit to call back,
3 s overall) always restore Dia's window alpha and remove the overlay; window close, `windowDidFailTo…` and turning the
tweak off do the same. One transition at a time.

Motion: WebKit's `cubic-bezier(0.25, 0, 0, 1)` for durations under 0.8 s, AppKit's duration (0.5 s on 27.3) unless
`fluidFullscreenDuration` is set. Springs and other curves were left out: on 27.3 the window server freezes the
overlay for most of the transition, so curve differences are not visible in Dia (FluidRef supports `--curve spring`
for future comparison).

### What 0.1 left

- **Exit black (~560 ms)**: Dia's swap back destroys the fullscreen pane's content ~75 ms after the request and the
  windowed pane needs ~600 ms to draw. Fixing it needs Dia to swap panes *after* AppKit's exit (or keep the
  fullscreen compositor until then). That is an upstream change (UPSTREAM.md), not a safe tweak.
- **Frozen video during the Space slide**: the window server shows the overlay frozen while the fullscreen Space is
  set up because Chromium holds this process's commits; the same happens to Safari on 27.3.
- **Video-exact geometry**: the zoom starts from the page area, not the `<video>` element; Dia does not expose the
  fullscreen element's rect to the browser UI.

## Second round (v2), tried and rejected — 2026-12-15 afternoon

All measured on macOS 27.3 with Dia 1.61.0; code in commit `df6e5c1`.

- **Own-window capture** (`CGWindowListCreateImage` on Dia's window, no Screen Recording permission): works and
  never prompts, but the image contains only what Dia's main process draws — sidebar and chrome. The web page,
  composited from the GPU process's remote context, is blank on enter and the fullscreen frame is solid black on
  exit (saved captures inspected). So retained frames, locating the playing element by diffing captures, and showing
  the page behind the zoom are all impossible without granting Dia Screen Recording permission, which would weaken
  security and is out of scope.
- **Request-time timing**: by the time Dia's `webContentsDidRequestEnterFullscreen:` runs, Chromium has already
  answered the page, which lays the element out full-pane within the next frames; any measurement of the element in
  the page after the request is too late.
- **Stationary overlay** (all Spaces, `NSPopUpMenuWindowLevel`, not part of AppKit's transition): the window list
  shows the window server sliding it out with the old Space (x −310 → −1792 over ~350 ms) and marking it off-screen in
  the fullscreen Space. On 27.3 only windows returned to AppKit's transition are visible during it — and those are
  shown frozen unless resized every frame, which Chromium's held commits prevent in Dia.

Conclusion: v1 (mirrors in a listed overlay, animation committed before Dia starts) is the best this OS and Dia's
architecture allow from a tweak. The remaining limits need one of: Dia reordering its pane swap (UPSTREAM.md), Chromium
not holding commits during fullscreen, or a Screen Recording grant.

# Research: native fullscreen transitions on macOS

Status legend: **verified** (read in source or observed on this Mac), **reported** (stated by the project's own
developers in a bug/PR, not re-tested here), **hypothesis**.

## How AppKit's native fullscreen transition works

- `-[NSWindow toggleFullScreen:]` moves the window into its own Space. Without a delegate override, AppKit animates
  it itself: it snapshots the window before and after the resize and crossfades/zooms those snapshots while the
  Space transition runs. Live content (video, web content) is *not* drawn during that animation: whatever was in
  the window at snapshot time is what the user sees. (**verified** in the Chrome and Arc recordings here: the
  video frame number freezes for the whole animation; **reported** in Mozilla bug 1839425.)
- A window delegate can take over with `customWindowsToEnterFullScreenForWindow:` /
  `customWindowsToExitFullScreenForWindow:` plus `window:startCustomAnimationToEnterFullScreenOnScreen:withDuration:`
  (or the older `…WithDuration:`) and `window:startCustomAnimationToExitFullScreenWithDuration:`. AppKit then
  runs the Space transition and hands the app a duration; the window stays live, so anything the app animates
  with Core Animation is composited every frame by the render server.
- If AppKit's own snapshot is taken while the content is mid-rebuild (a layer swapped, a surface not yet
  presented), the snapshot shows that hole: the window background or the page background. That is the general
  mechanism behind "grey during fullscreen" reports in Firefox and, as measured here, behind Dia's blank frames.

## Safari / WebKit (`WKFullScreenWindowController.mm`, main, read 2026-12-15) — verified in source

- Dedicated fullscreen `NSWindow`; the web view is moved into it and a placeholder (snapshot) is left in the
  browser window. The window controller is the fullscreen delegate and implements the custom callbacks,
  returning `@[self.window]` for both enter and exit.
- **Preparation before ordering in**: `beganEnterFullScreenWithInitialFrame:finalFrame:` installs the zoom and
  mask animations with `speed = 0` inside a `CATransaction` with actions disabled, so the very first composited
  frame of the new window already shows the content at the *initial* rect. Only then does it call
  `enterFullScreenMode:`. When AppKit calls back with the duration, the same animations are re-added with
  `speed = 1`.
- **Zoom**: one `transform` `CABasicAnimation` on the clip layer from a transform that maps the final frame onto
  the smallest rect of the final aspect ratio around the initial frame, to identity.
- **Clip**: a black mask layer whose `bounds`/`position` animate from the largest rect with the initial aspect
  ratio inside the final frame, so aspect-ratio changes are hidden by clipping rather than distortion.
- **Background**: a background view's `backgroundColor` animates clear → black on enter (reverse on exit).
- **Curve**: `cubic-bezier(0.25, 0, 0, 1)` for durations under 0.8 s, otherwise ease-in-ease-out.
- **Exit**: the same animations with direction reversed; `destinationWindowToExitFullScreenForWindow:` returns
  the placeholder's window; a watchdog timer guards against a missing AppKit callback.
- Protected content: since 2025 WebKit asks the GPU process to hide DRM layers before taking the snapshots it
  uses for placeholders (WebKit bug 293772, **reported** via Mozilla bug 2075376 comment 2).

## Chromium

- Chromium once had a custom Cocoa transition (`browser_window_fullscreen_transition.mm`, which animated a
  snapshot and the live window). Commit `d9ee0c5` (Robert Sesek, 2018, Chromium bug 832676, "mac: Remove
  fullscreen support from BrowserWindowController") removed it with the Cocoa browser window; Chrome 71 shipped
  the Views browser window on macOS with AppKit's default animation. (**verified** commit message and file list.)
- Current `components/remote_cocoa/app_shim/native_widget_ns_window_bridge.mm` drives fullscreen through
  `NativeWidgetNSWindowFullscreenController` and plain `-[NSWindow toggleFullScreen:]`; there is no custom
  animation delegate. Arc's and Dia's ArcCore (Chromium 159.0.8154.59) contain the same machinery.
- Measured here (Chrome 159, local clip): enter is essentially a cut after ~150–200 ms; exit animates frozen
  snapshots (41–58 display updates showing an older video frame, ~0.5 s without new video frames).

## Firefox (Mozilla bugs, statuses read 2026-12-15)

- **1839425** "[macOS] video isn't shown during transition to full screen" — REOPENED. Root causes the
  Mozilla engineers found: the video's frame is destroyed and rebuilt when the page restyles for fullscreen,
  which gives the compositor a new external image and a new native layer; AppKit's snapshot catches the gap.
  Wrapping the delegate methods in `NSAnimationContext` grouping changed but did not fix it; switching all video
  to `AVSampleBufferDisplayLayer` landed and was backed out (regressions). (**reported**)
- **2078388** "Show black instead of grey where protected video is" — VERIFIED FIXED in 159: an opaque black
  layer under capture-protected video so the excluded layer shows black in AppKit's snapshots. (**reported**)
- **2075376** "Keep protected video visible during fullscreen transitions" — NEW, WIP patches (2026-10-08),
  not landed. The design: (1) keep the video's async image pipeline when its frame is reconstructed; (2) keep
  native compositor surfaces alive across picture-cache slices for at least a frame; (4) drive AppKit's custom
  fullscreen animation: *the window frame jumps to where the transition ends in one step and only the content
  scales*, so the page sees the final size from the first resize; Reduce Motion, browser (F11-style)
  fullscreen and refused transitions keep AppKit's default. Nightly-only prefs. (**reported**)

Lessons that transfer to Dia regardless of engine: keep the compositing surface alive across the
fullscreen re-layout; establish final geometry once and animate a transform rather than resizing every frame;
never let AppKit snapshot a half-rebuilt window; keep the stock path as the fallback.

## IINA (PR #6634, merged 2026-11-17; issues #6443 closed, #6622 and #5352 open) — verified in diff

Three causes of choppy fullscreen animation, all main-thread stalls during the AppKit animation:
1. When a frame is *skipped* during the animation, `mpv_render_context_render` still blocked until the frame's
   target time → pass `MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME = 0` together with `SKIP_RENDERING`.
2. The `syncUITimer` performed synchronous mpv property reads on the main thread every tick → defer while
   `fsState.isAnimatingToNativeFullScreen`, then catch up once.
3. `updateWindowParametersForMPV()` (window-scale property) ran on every resize during the animation → skip
   while animating, update once at the end and on failure paths.
Chromium analogue: anything synchronous on the browser main thread during the animation (layout of browser UI,
IPC round trips, forced resizes of the web contents every frame) has the same effect.

## mpv (`video/out/mac/window.swift`) — verified in source

Implements the custom callbacks and interpolates the *window frame* with
`NSAnimationContext.runAnimationGroup` + `window.animator().setFrame(screen.frame)`, duration = AppKit's minus
50 ms or `--macos-fs-animation-duration`. Exit first jumps to an intermediate frame, then animates. Native
fullscreen is the default (`--native-fs`).

## VLC (`VLCVideoWindowCommon.m`, master) — verified in source

Native fullscreen: custom callbacks, animator `setFrame:` over `0.5 * duration` (respecting Reduce Motion via
`runAnimationRespectingPreferencesWithDuration`). Non-native fullscreen: reparents the video view into a separate
borderless fullscreen window inside `NSAnimationContext` grouping and fades with `NSViewAnimation`s.

## Arc and Dia (summary; details in REVERSE_ENGINEERING.md)

Both embed ArcCore with Chromium 159.0.8154.59. Neither delegate implements the custom fullscreen callbacks;
both get AppKit's default animation. Measured on this Mac Arc's local-clip transition is *not* a live zoom (see
BENCHMARKS.md); the "smooth Arc" impression needs re-checking on YouTube.

## Measured on macOS 27.3 (BENCHMARKS.md)

- Safari 27.3: enter zoom frozen at the start rectangle with a stale frame, then a cut (no placeholder); exit is a
  live zoom (45 geometry steps, video advancing). WebKit's ordering alone no longer gives a live enter on 27.3.
- Arc 1.177: AppKit snapshot crossfade, video frozen ~0.6–0.8 s, exit a cut. No placeholder.
- QuickTime Player: smooth geometry, video stalls ~0.6–0.9 s. IINA 1.5.2 (after PR #6634): smooth geometry, video
  stalls ~0.6 s on enter and 1.2–1.8 s on exit on this Mac.
- Chrome 159: enter a near-cut; exit animates frozen snapshots.
- AppKit on 27.3 freezes a window's own Core Animation changes during the enter Space transition unless its size
  changes (FluidRef experiments); window-frame interpolation (mpv/VLC) stays live in a process without compositor
  synchronisation.

Not measured: mpv (installed; window placement not automated in time), Infuse, Apple TV, Firefox and VLC (not
installed — covered from source and bug trackers only).

# Upstream notes

## For DiaTweaks (pull request description)

**Fluid Fullscreen** — a live zoom instead of the grey/black flashes when page content enters or leaves native
fullscreen in Dia.

Dia moves the web contents into a new fullscreen pane for HTML fullscreen; that pane's compositor shows nothing for
~250–650 ms (grey on enter, black on exit). Chromium already lays the element out fullscreen in the existing pane, so
the tweak answers the page's request itself and never swaps panes: the window goes native fullscreen with the sidebar
hidden and the content area over the whole window. The motion is drawn by a transparent overlay mirroring the pane's
`CALayerHost` (no pixel capture): zoom first, then AppKit's Space change (custom-transition delegate methods); exit
holds the fullscreen picture through the Space change and slides the page 1:1 into the window.

Measured (macOS 27.3, Dia 1.61.0, 10 runs each): placeholder runs enter 10/10 → 0/10, exit 10/10 → 0/10; longest
video stall median 360 → 88 ms (enter), 750 → 67 ms (exit); 100-cycle stress clean. Method and data: BENCHMARKS.md.

Hooks: `ADK.WebContentChromium` enter/exit request methods, AppKit custom-fullscreen delegate methods on
`Window.PlatformWindowController` (only when absent), `WebContentsViewCocoa updateWebContentsVisibility:` (only while
entering), `+[CATransaction addCommitHandler:forPhase:]` (ArcCore pre-commit waits skipped while the overlay is up).
No offsets, no Chromium symbols. Off switch and `fluidFullscreenStockPanes` restore Dia's behaviour.

## For The Browser Company (Dia)

The flashes come from ordering, not from AppKit:

1. **Enter**: create (or pre-warm) the fullscreen pane's compositor and wait for its first frame *before* calling
   `toggleFullScreen:`, or keep the web contents in the existing pane host and only change chrome. WebKit waits for
   the final-size layout before ordering its fullscreen window in.
2. **Exit**: swap the web contents back to the windowed pane *after* `windowDidExitFullScreen:`, keeping the
   fullscreen pane's compositor until then; or keep the cached windowed pane's compositor drawing while hidden.
3. Implement `customWindowsToEnterFullScreenForWindow:` / `window:startCustomAnimationToEnterFullScreenOnScreen:…`
   so AppKit never snapshots a half-built window.
4. During the transition avoid browser-process work that needs a Core Animation commit while
   `CATransactionCoordinator` is holding for a GPU-synchronised resize (the same lesson IINA PR #6634 applied to mpv).

# Reverse engineering: Dia and Arc fullscreen

Builds inspected: Dia 1.61.0 (93049) patched by DiaTweaks 8952ec7 (no hardened runtime), Arc 1.177.0
(hardened, untouched). Both ship `ArcCore.framework` = Chromium 159.0.8154.59 (version string in the binary).
Methods: `otool -oV` Objective-C metadata, `strings`, LLDB attached to the running Dia (Developer Mode on), and
the probe tweak (`probe/FullscreenProbe.m`). No proprietary code is reproduced here.

## Dia — verified at runtime (LLDB, 2026-12-15)

Browser window: `Window.PlatformWindow` (`_TtC6Window14PlatformWindow`, direct `NSWindow` subclass), delegate
`Window.PlatformWindowController`. `collectionBehavior` 0, `animationBehavior` default, background
`windowBackgroundColor`.

Delegate responds to `windowWillEnterFullScreen:` but **not** to `customWindowsToEnterFullScreenForWindow:`,
`window:startCustomAnimationToEnterFullScreenWithDuration:` or `window:willUseFullScreenContentSize:` → AppKit's
default snapshot animation runs. (The selector strings exist in the binaries only as selector references and
protocol metadata, not as implementations.)

Web content hosting (windowed, one tab):

```
ContentPane.ContentPaneView
└ GesturalNavigationEventInterceptorView → NSView → ADK2.WebContentViewControllerBase.RootView
  └ WebContentsPaneHostView                      (ArcCore)
    ├ WebContentsHostView → WebContentsViewCocoa → RenderWidgetHostViewCocoa   (layer: background colour only)
    ├ PaneHostCompositorOverlayView              layer → CALayerHost(contextId = remote CAContext)
    └ PaneHostHistoryOverlayContainerView
```

The pixels of the page come from the GPU process through a **`CALayerHost`** inside
`PaneHostCompositorOverlayView`'s layer. The render server composites the remote context directly, so a
transform/mask applied to the host layer (or an ancestor) in the browser process moves *live* content without
reading or copying pixels.

Swift types involved in fullscreen (ObjC metadata, Dia main binary):
- `Fullscreen.FullscreenController` (`state`, `viewModel`, `delegate`, `announcer`, feature flags, telemetry)
- `Fullscreen.FullscreenViewModel` (`presenter`, `stateSubject`)
- `Window.PlatformWindowViewController`: `fullscreenContentPaneViewController`, `fullscreenPaneHostCoordinator`,
  `fullscreenMenuBarRevealHeight`
- `Window.PlatformWindow`: `nativeFullscreenTransitionCoordinator`, lazy `fullscreenTitlebarCoordinator`
- `ContentPane.PaneHostSlotCoordinator`, selectors `attachToPaneHostView:`, `detachFromPaneHostView:`,
  `createPaneHostView`, `rendersViaPaneHost`
- `ContentPane.CaptureView._fullscreenCaptureActive`, `Window.WindowController.fullscreenController`

**Confirmed by the probe trace below:** HTML fullscreen detaches the web contents from the windowed
pane host and attaches it to a separate fullscreen content pane, then calls `toggleFullScreen:`. The
reattach/resize leaves the new pane without a presented compositor frame for several display refreshes, and
AppKit's snapshot captures that state.

## Measured symptom (BENCHMARKS.md, stock Dia, local 60 fps clip, 5 runs)

Enter: last video frame at ~+50 ms, then 9–21 display updates (83–208 ms) in which the window, still at its
windowed size and with the sidebar gone, shows only the page's background colour (`#f4f4f2` here; dark/grey on
YouTube), then a hard cut to fullscreen at ~+200 ms. No zoom.
Exit: 600–683 ms of black (68–77 updates), then a hard cut back to the windowed layout.

## Arc — observed behaviour (no modification, no attach)

Same ArcCore. Measured: AppKit's default crossfade of window snapshots with the video frozen (~600 ms without new
frames), the fullscreen window then shows the page layout for ~250 ms before cutting to the video. Exit is a
snapshot animation of ~370 ms. On this local clip Arc does **not** zoom the live video.

## Probe trace (macOS 27.3) — verified

`probe/FullscreenProbe.m` logged view moves, frame changes, visibility updates, fullscreen notifications and, every
display refresh, each content view's layer tree. Enter, times from the `f` key press (run on 2026-12-15):

| +ms | Event |
|---|---|
| 12–30 | windowed `ContentPaneView`, `WebContentsPaneHostView`, `PaneHostCompositorOverlayView` removed; new ones built; the web contents view is re-parented at 0×0 |
| 32 | `-[Window.PlatformWindow toggleFullScreen:]` (called from a Combine sink in Dia) |
| 34–39 | new pane sized to the whole window (sidebar gone) |
| 77 | `NSWindowWillEnterFullScreenNotification` |
| 84–100 | panes resized to 1728×1084 inside the still-windowed window |
| 256 (313 with the visibility hold) | first `CALayerHost` attached to the new `PaneHostCompositorOverlayView` |
| 743 | `NSWindowDidEnterFullScreenNotification` |

Exit reuses the cached windowed pane host (same object) and re-attaches the web contents to it; its compositor draws
again only after ~600 ms.

- Visibility: `-[WebContentsViewCocoa updateWebContentsVisibility:]` receives 0 (visible) and 2 (hidden); Dia's swap
  sends Hidden twice. Swallowing those for 150 ms keeps the tab visible but does not make the new host appear sooner.
- `ADK.WebContentChromium` (`_TtC3ADK18WebContentChromium`) and `ADK.TablessWebContentsUIDelegate` implement
  `webContentsDidRequestEnterFullscreen:withDisplayId:requestingOrigin:` (`v40@0:8@16q24@32`) and
  `webContentsDidRequestExitFullscreen:` (`v24@0:8@16`).
- `CALayerHost` exposes `contextId` and `hostingToken` (`CAHostingToken`); a second host with both shows the same
  live content in any window of the process (tested in Dia's window and in a separate overlay window).
- ArcCore contains Chromium's `CATransactionCoordinator`; timing shows Core Animation commits from Dia's main thread
  arriving ~300 ms late after the pane swap even while the main thread is free.
- Main-thread sample during enter: Dia's request handling (layout, `addSubview` cascades, several DiaTweaks
  view hooks), large Core Animation commits, XPC replies, event handling and a SidebarAddressBar timer.

Failed attempt kept for the record: scanning every class with `class_getInstanceMethod` at launch ran some class's
`+initialize`, which threw and aborted Dia twice (2026-12-15 07:45); DiaTweaks' safe mode then disabled local tweaks
as designed. The scan was removed.

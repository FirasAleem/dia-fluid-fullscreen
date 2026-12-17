# Compatibility

| | Status |
|---|---|
| Dia 1.62.0 (93607), DiaTweaks 1.2.4 (8952ec7, local tweak ABI 2) | Tested (0.5) |
| Dia 1.62.1 (93741), DiaTweaks 1.2.6 + JaceThings/DiaTweaks#735 (7108fea) | Tested (0.5 split build), bench page with Keep Full Screen Preview on: 10/10 clean each way, 0 grey/black frames. Stress: 72 transitions clean. Bench page, local file and direct link with it off: rerun pending |
| Dia 1.61.0 (93049) | Tested (0.3–0.4) |
| Other Dia versions | Runtime-checked: needs `_TtC6Window14PlatformWindow`, `_TtC6Window24PlatformWindowController` (without its own custom fullscreen animation), `WebContentsPaneHostView`, `PaneHostCompositorOverlayView`, `_TtC3ADK18WebContentChromium` with the enter/exit fullscreen request selectors, and `CALayerHost`. Missing → marked unavailable, stock behaviour, reason in Console. |
| macOS 27.3 (26C62), Apple Silicon | Tested |
| macOS 27.2.1 | Root cause and stock baseline measured; tweak not tested |
| Built-in 120 Hz display, default scaling | Tested |
| Built-in display at 60 Hz | Tested (0.5 before its last three timing changes): 10/10 clean each way, 0 grey/black frames, the zoom never more than one 60 Hz frame between moves entering |
| External displays, other scaling | Not tested (no external display attached) |
| HTML5 video on a page (24/30/60/120 fps clips available) | 60 fps tested; 10-run rounds + 100-cycle stress (0.5) |
| A video URL opened on its own (a direct link to a video file), same origin | Tested with the bench clip served over http: held frame, 8/8 clean each way |
| Local files (`file://` video) | Tested: no held frame (the browser treats the file as cross-origin), 0 grey/black frames, 8/8 clean each way; enter stops the video ~300 ms during the Space change (stock: 125–200 ms plus grey/black frames) |
| YouTube (watch page, main-window tab, no ads shown) | 0.5: held frame in 16/16 transitions, waits for YouTube's own fullscreen layout (~90–120 ms); recorded and inspected frame by frame |
| Links opened in Dia's link-preview window | Not tested |
| Vimeo, non-video element fullscreen (`g` on the bench page), portrait/ultrawide clips | Not tested |
| Dia's auto Picture-in-Picture | Not tested with the tweak; a PiP window from another tab on screen makes the bench's frame detector unreliable, so rounds close their tabs |
| Reduce Motion | Falls back to stock by design; not separately measured |
| Split view, multiple windows, multiple Spaces, already-fullscreen window | Not tested; only the focused pane of the key window is armed, one transition at a time (others queue) |
| Leaving via green button / View menu / Cmd-Ctrl-F | Tested in the 100-cycle stress (20 cycles) |
| DRM content | Not tested; no capture is involved, mirrored layers keep their protection |
| Other DiaTweaks tweaks | Run together with Edge-to-Edge, Hide Toolbar, SidebarAddressBar and other tweaks during all tests |

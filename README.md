# Fluid Fullscreen for Dia

A [DiaTweaks](https://github.com/JaceThings/DiaTweaks) local tweak that gives Dia a live, continuous zoom when a video
(or any page element) enters or leaves native fullscreen, instead of the grey (enter) and black (exit) flashes.

![Frame by frame at 120 Hz: stock Dia shows 67 frames with no video when leaving fullscreen; with Fluid Fullscreen, none](docs/ribbons.svg)

**[See the comparison](https://firasaleem.github.io/dia-fluid-fullscreen/)**: both transitions replayed side by
side from the measured frames (or open `docs/index.html`). Not affiliated with The Browser Company.

Measured on macOS 27.3 with Dia 1.62.0, built-in display at 120 Hz (BENCHMARKS.md; 0.5, same Mac, same day):

| Bench page (video on a page, 10 runs) | Stock Dia 1.62 | With Fluid Fullscreen 0.5 |
|---|---|---|
| Enter: grey/black frames | 7–13 per run | **0** |
| Exit: black frames | 65–69 per run (~0.55 s) | **0** |
| Longest gap between new video frames, enter | 125–158 ms | **67–92 ms** |
| Longest gap between new video frames, exit | 533–667 ms | **83–117 ms** |
| Something moves after the key, enter / exit | 102–122 / 86–112 ms | 67–111 / 28–59 ms |

| Local file (`file://` video, playing runs) | Stock Dia 1.62 | With Fluid Fullscreen 0.5 |
|---|---|---|
| Grey/black frames, enter / exit | 7–12 / 64–67 per run | **0 / 0** |
| Longest gap between new video frames, enter | 125–200 ms | **308–317 ms (worse, see Limitations)** |
| Longest gap between new video frames, exit | 542–633 ms | **25–33 ms** |

YouTube (5 runs): a held frame in every transition, no grey/black frames, the screen never still for more than
33–133 ms. A video URL opened on its own over http (a direct link to a video file): 0 grey/black frames, 100–108 ms enter
and 83–92 ms exit without a new video frame.

The page never leaves its compositor: Dia's own fullscreen pane swap (the cause of both flashes) is not used. The video
keeps playing, zooms from its own rectangle in the page to the screen, and on exit shrinks back into its place while
the page grows in around it. How and why: DESIGN.md. Limits: below.

## Install

Requires DiaTweaks with Local Tweaks, Apple's developer tools (`xcode-select --install`), Dia 1.61 or 1.62.

```sh
git clone https://github.com/FirasAleem/dia-fluid-fullscreen
cd dia-fluid-fullscreen
scripts/package.sh                              # builds dist/FluidFullscreen.zip
diatweaks local add dist/FluidFullscreen.zip    # or Dia → Settings → Patches → App → Local Tweaks → Add Tweak…
```

Relaunch Dia. **Fluid Fullscreen** appears under **Settings → Patches → Window** with its own switch, on by default.

## Settings

| Key (`defaults write com.diapatches …`) | Default | Effect |
|---|---|---|
| `fluidFullscreen` (the switch) | on | Off = Dia's stock transition, immediately |
| `fluidFullscreenDuration` (float, s) | AppKit's (0.5 s) | Zoom duration, 0.1–2 s |
| `fluidFullscreenDiagnostics` (bool) | off | Log to `~/Library/Logs/FluidFullscreen/tweak.log` |
| `fluidFullscreenStockPanes` (bool) | off | Use Dia's own fullscreen (pane swap) while keeping the tweak installed |
| `fluidFullscreenNoHeldFrame` (bool) | off | Never ask the page for a held frame (the layout switch then shows, as in 0.4) |
| `fluidFullscreenMirrorToken` (bool) | off | Hand the page's hosting token to the mirror (0.4 behaviour; caused the click-to-play freeze) |

Keys starting `ff` are timing knobs for the bench and are not meant to be changed.

macOS **Reduce Motion** always gets Dia's stock transition.

## Limitations

- Enter and exit each take about 1 s end to end: the zoom (0.5 s) runs before (enter) or after (exit) macOS's own
  Space change, which cannot be shortened. The picture is final at the end of the zoom on enter.
- **Local files, enter:** the video stops for ~300 ms during the Space change. A `file://` video cannot give a held
  frame (the browser treats it as cross-origin), so the tweak pauses the overlay while the page redraws at the new
  size; stock Dia stops it for 125–200 ms and shows grey/black frames. Exit is fine. Fixing this is the next step.
- With a held frame the video shows one frame for ~70–110 ms around the layout switch; YouTube needs 100+ ms to lay
  itself out, and the frame stays until YouTube reports that it has.
- Cross-origin and DRM video (most embeds, Netflix-style players) get no held frame; the layout switch can show.
- Exit without a held frame can start with 1–2 wrong frames: the page's new layout and the overlay's matching position
  come from two processes with no way to commit them together.
- The video rectangle comes from a read-only script asking the page for the clicked or largest `<video>`; a
  non-video element zooms from the page area instead.
- Tested on one Mac (M1 Max, built-in display at 120 Hz and 60 Hz), macOS 27.3, Dia 1.62.0. See COMPATIBILITY.md.

## Remove

```sh
diatweaks off fluidFullscreen            # switch off, keep installed
diatweaks local remove FluidFullscreen   # move to the Trash
```

If Dia ever crashes at launch with a local tweak loaded, DiaTweaks turns local tweaks off on the next launch.

## What it does not do

No network access, no telemetry, no screen capture, no change to browser data. It runs a small script in the page on
clicks and key presses (and during transitions) to find the video. When a transition starts it asks the page to draw
its own video into a canvas, as any page script can; the browser refuses this for cross-origin and DRM video. The
frame is kept in memory for the transition only, never written or sent. Without one, on exit it holds the page's main
thread for 24 ms once and sets a temporary `window.__fluidFullscreenHeld` flag. Otherwise no effect on windows other than the one
entering or leaving fullscreen. While a page is fullscreen it hides that window's sidebar and lays the content area
over the whole window; both are restored on exit. Protected (DRM) content is mirrored
by the window server like any other layer and keeps its capture protection.

## Repository

| Path | |
|---|---|
| `tweak/FluidFullscreen/` | the tweak: `FluidFullscreen.m` (overview, settings, install), one file per stage, `FluidFullscreen.h` |
| `bench/` | test clips, page, `fscap` capture/analysis, round/stress scripts, `site-data.py` (the comparison page's data) |
| `docs/` | the comparison page (`index.html`, one file) and `ribbons.svg` |
| `refapp/` | FluidRef, the AppKit/AVFoundation architecture playground |
| `probe/` | the diagnostic tweak used to trace Dia (not shipped) |
| `results/` | raw captures of the 0.5 rounds, per-run CSV, summary |
| RESEARCH.md · REVERSE_ENGINEERING.md · BENCHMARKS.md · DESIGN.md · COMPATIBILITY.md · UPSTREAM.md | write-ups |

## License

MIT (LICENSE). The tweak compiles against DiaTweaks' headers on your Mac and contains no DiaTweaks or Dia code.

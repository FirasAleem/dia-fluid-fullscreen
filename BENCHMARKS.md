# Benchmarks

All numbers on this page were measured on this Mac with the tools in `bench/`. Nothing is estimated.

## Setup

- MacBookPro18,2 (M1 Max), built-in Liquid Retina XDR, 120 Hz ProMotion, 1728×1117 pt (3456×2234 px).
- macOS 27.3 (26C62) for every table below. (Early baselines on 27.2.1 are in `results/raw/*` without a build
  suffix and are not mixed in.)
- Dia 1.61.0 (93049) + DiaTweaks 8952ec7 (Edge-to-Edge, Hide Toolbar and others on, as in daily use),
  Arc 1.177.0, Safari 27.3, Chrome 159.0.8154.59, QuickTime Player, IINA 1.5.2. Arc and Dia: Chromium 159.0.8154.59.
- Clip: `bench/media/out/landscape-60.mp4`, 1920×1080, 60 fps, H.264, silent since 2026-12-17 (earlier rounds had a 440 Hz tone). Each frame carries a
  magenta border (geometry), a 16-bit barcode of the frame number (continuity), a frame counter, a timestamp, a
  sweeping bar and a rotating hand (motion), and corner checkerboards.
- Browsers show `bench/page/index.html` (file:// except Safari, which needs `http://127.0.0.1`); window placed at a
  fixed frame (1400×690 at 0,427 for the Dia comparison), playback started with a synthetic `p`, fullscreen with `f`,
  exit with Esc, 2.5 s apart.

## Method

`fscap` (ScreenCaptureKit) records the main display at up to 240 Hz of request; every *complete* `SCStream` frame is
one display update, stamped with its display time. Each frame is analysed in place: the clip's rectangle (magenta
border; height derived from the aspect ratio because player controls cover the bottom edge), the decoded frame
number, the screen-centre colour, and the fraction of pixels that changed. System audio is captured and RMS-gated in
5 ms windows (nothing to measure with the silent clips). `bench/analyze.py` turns a capture into, per transition:

| Metric | Meaning |
|---|---|
| Placeholder (hidden) frames / ms | Display updates between first response and settle in which the clip is not visible at all |
| Longest video stall | Longest wall-clock interval without a new decoded frame number (60 fps clip: ~17 ms is normal) |
| Response | Input to the first display update where the clip moved or vanished |
| Hitch ms/s | Apple's hitch-time ratio over the motion: time beyond one refresh period in intervals > 1.5 periods |
| Largest geometry jump | Largest single-update change of the rectangle as a fraction of the total travel (1.0 = a cut) |

Video frame rate and display refresh are kept separate: the 60 fps clip only changes every other 120 Hz refresh,
so the stall metric uses frame numbers and the pacing metric uses display updates.

Caveats, stated rather than hidden:
- ScreenCaptureKit delivers frames only when the screen changes; it is a software capture of the composited
  display, not a camera. No high-speed external recording was made.
- Two persistent system dialogs (a Dia crash report and Arc's local-network prompt) stayed on screen during the 27.3
  runs; the Dia comparison places the clip clear of them. Some FluidRef runs had other bench windows on screen.
- YouTube runs in Dia did not capture the native fullscreen state although the tweak's log shows complete
  enter/exit cycles; they are reported as **not validated**.
- Reference apps were measured 2–3 times each; Dia 10 times per configuration.

## Results (macOS 27.3)

| Implementation | Phase | n | Runs with placeholder | Hidden ms (median / max) | Longest video stall ms (median) | Response ms (median) | Hitch ms/s (median) | Largest geometry jump |
|---|---|---|---|---|---|---|---|---|
| **Dia stock** | enter | 10 | 10/10 | 275 / 558 | 360 | 143 | 223 | 0.0 |
| **Dia stock** | exit | 10 | 10/10 | 704 / 733 | 750 | 84 | 227 | – |
| Dia + Fluid Fullscreen 0.1 (pane swap kept) | enter | 10 | 0/10 | 0 / 0 | 617 | 123 | 164 | 0.1 |
| Dia + Fluid Fullscreen 0.1 (pane swap kept) | exit | 10 | 10/10 | 562 / 583 | 596 | 88 | 149 | – |
| **Dia + Fluid Fullscreen 0.3** | enter | 10 | **0/10** | **0 / 0** | **88** | 88 | 106 | 0.2 |
| **Dia + Fluid Fullscreen 0.3** | exit | 10 | **0/10** | **0 / 0** | **67** | 83 | 167 | 0.1 |
| Safari 27.3 | enter | 3 | 0/3 | 0 / 0 | 1055 | 180 | 72 | 0.9 |
| Safari 27.3 | exit | 3 | 0/3 | 0 / 0 | 492 | 81 | 19 | 0.4 |
| Arc 1.177 | enter | 3 | 0/3 | 0 / 0 | 792 | 79 | 190 | 0.2 |
| Arc 1.177 | exit | 3 | 0/3 | 0 / 0 | 217 | 31 | 0 | 1.0 |
| QuickTime Player | enter | 3 | 0/3 | 0 / 0 | 725 | 127 | 52 | 0.2 |
| QuickTime Player | exit | 3 | 0/3 | 0 / 0 | 575 | 104 | 75 | 0.3 |
| IINA 1.5.2 | enter | 3 | 0/3 | 0 / 0 | 592 | 122 | 157 | 0.3 |
| IINA 1.5.2 | exit | 3 | 0/3 | 0 / 0 | 1583 | 71 | 196 | 0.2 |
| FluidRef: AppKit default | enter | 3 | 2/3 | 46 / 62 | 371 | 221 | 200 | 1.3 |
| FluidRef: window frame (mpv/VLC style) | enter | 3 | 0/3 | 0 / 0 | **58** | 123 | 23 | 0.4 |
| FluidRef: window frame | exit | 3 | 0/3 | 0 / 0 | 183 | 53 | 22 | 0.5 |
| FluidRef: listed overlay + 1 pt nudge | enter | 2 | 0/2 | 0 / 0 | 430¹ | 213 | 104 | 0.3 |
| FluidRef: listed overlay, no nudge | enter | 2 | 0/2 | 0 / 0 | 589¹ | 212 | 134 | 0.9 |

¹ FluidRef's overlay uses a second `AVPlayerLayer`, which needs time to show its first frame; Dia's mirrors do not.

Generated table: `results/summary-26C62.md`; per-run CSV for the Dia comparison: `results/dia-A.csv`; raw captures:
`results/raw/*.json` (this repository keeps the 0.5 rounds' captures).

### Dia 1.62.1 with DiaTweaks 1.2.6 (2026-12-17)

Dia 1.62.1 (93741), DiaTweaks 1.2.6 plus JaceThings/DiaTweaks#735 built from source (7108fea), the split 0.5 build,
silent clips. Same method and gap definition as the 0.5 section below.

| Round | | Grey/black frames | Gap |
|---|---|---|---|
| Fluid Fullscreen, bench page (`s21`, 10 runs) | enter | **0** | 67–75 ms |
| | exit | **0** | 100–125 ms |
| Fluid Fullscreen, local file (`s21file`, 4 playing) | enter | **0** | 308–317 ms |
| | exit | **0** | 25–42 ms |
| Fluid Fullscreen, direct link over http (`s21doc`, 4 playing) | enter | **0** | 75–83 ms |
| | exit | **0** | 75–92 ms |
| Fluid Fullscreen, Keep Full Screen Preview on (`s21kfp`, 10 runs) | enter | **0** | 67–75 ms |
| | exit | **0** | 83–125 ms |
| Stock Dia 1.62.1, bench page (`stock21`, 10) | enter | 11–14 | 150–183 ms |
| | exit | 67–70 | 558–708 ms |
| Stock Dia 1.62.1, local file (`stock21file`, 3 playing) | enter | 6–9 | 133–150 ms |
| | exit | 68–70 | 550–567 ms |

Stock Dia 1.62.1 behaves like 1.62.0: the grey and black frames are still there. The tweak's numbers match 0.5 on
1.62.0, including the local-file enter pause (308–317 ms, the next fix in PLAN.md). Stress: 72 enter/exit
transitions through the tweak with no crash, watchdog or leftover window, then input stopped when Google Chrome came
to the front. A first try of the bench page, local file and direct link rounds ran with Dia's window already in macOS
fullscreen (Dia reopened it that way after an earlier run was stopped mid-transition), so a page's fullscreen was no
Space change and the tweak stepped aside. Those were discarded and rerun; `dia-round.sh` now takes the window out of
macOS fullscreen after relaunching Dia.

### Fluid Fullscreen 0.5 and stock Dia 1.62 (2026-12-16/17)

Dia 1.62.0 (93607), macOS 27.3, built-in display at 120 Hz unless noted. Rounds: `bench/dia-round.sh <label> <runs>`
(enter by `f`/double-click, exit by `f`/Esc, the page in a test tab closed afterwards). Final build: labels `fin2`
(bench page over http, 560 px video), `findoc2` (the 60 fps clip opened on its own over http, as a direct video link
opens), `finfile2` (the same clip as a `file://` URL), `ytc` (YouTube, Big Buck Bunny). Stock: the same rounds with
`STOCK=1` (tweak switched off), labels `stock1`, `stockfile1`.

"Gap" = longest time without a new frame code of the clip on screen in the 2 s after the press (frames without the
clip, or where its code can't be read, count as no new frame; the same as `analyze.py`'s stall), playing runs only;
`bench/site-data.py` computes it. Grey/black frames = `analyze.py` hidden frames.

| Page | | Stock: grey/black frames | 0.5: grey/black frames | Stock: gap | 0.5: gap |
|---|---|---|---|---|---|
| Bench page (10 runs) | enter | 7–13 | **0** | 125–158 ms | **67–92 ms** |
| | exit | 65–69 | **0** | 533–667 ms | **83–117 ms** |
| Local file (3–4 playing) | enter | 7–12 | **0** | 125–200 ms | 308–317 ms |
| | exit | 64–67 | **0** | 542–633 ms | **25–33 ms** |
| Video URL over http (4 playing) | enter | — | **0** | — | 100–108 ms |
| | exit | — | **0** | — | 83–92 ms |

Time from the press (0.5, `bench/latency.py` from the tweak's log and the capture): enter zoom starts 59 ms after the
key on the bench page (Dia receives a synthetic key ~45 ms after it is posted; the request follows ~5 ms later), exit
shrink 21 ms. A bare video page enters on a double-click, which Chromium reports ~130 ms after the second click (stock
responds after ~200 ms there). Held frame ready 86 ms (bench) and 115–141 ms (YouTube) after the key.

YouTube (`ytc`, 5 runs; runs 1–3 never started, the input guard refused them): held frame in every transition, the
page reported its new layout 102–159 ms (enter) and 16–117 ms (exit) after the frame was in; screen never still longer than 33–133 ms
(`bench/anypage.py`, which needs no clip). Recorded cycles were also checked frame by frame: no ghost of the old
layout, the sidebar dims under the backdrop, exit shrinks into place and crossfades into the page.

The local-file enter gap is the overlay's 300 ms pause during the Space change, kept so the page's redraw at the new
size never shows; with a held frame the pane takes its final size behind the frame instead and the pause is skipped.
`file://` video gives no held frame. Next step (DESIGN.md).

Earlier 0.5 rounds (one change at a time, same method): early pane size cut the bench page's gaps from 250–325 ms
(enter) and 117–175 ms (exit) to 58–67 and 75–108 ms (`fix5` → `fix7`); the held frame waiting for the page's own layout report instead of the host layer's size (which
updates at once) removed YouTube's ghosting; Dia's window hidden 150 ms before the Space change instead of at it
(`yta` vs `ytc`): not measurably different, one ~140 ms still frame on enter in each (8 and 5 runs).

60 Hz (`fin60`, display mode switched with `bench/hz`, restored to 120 Hz after; build before the last three timing
changes): 10/10 clean each way, 0 grey/black frames, gaps 67–117 ms (enter) and 83–117 ms (exit); the enter zoom
never more than one 60 Hz frame between moves, exit at most two.

Stress (`bench/stress.sh 100`, the build before the last three timing changes): 0 crashes, 80 enter/exit pairs through
the tweak, 32 requests queued behind a running transition and run after it, 0 watchdog; window back at its frame with
alpha 1, no leftover overlay.

Bench fixes found on the way: the page's title updates (4/s) cost Dia's main thread and were removed; a cached old
page (cache-busting query); press times stamped after the input guard (the first accessibility query takes ~45 ms);
the clip's frame code wraps every 30 s; play state alternates on bare video pages (a double-click is also a click), so
only playing runs count; a playing video in another Dia tab goes to Picture in Picture and confuses the detector, so
rounds close their tabs.

### Fluid Fullscreen 0.4

Same setup. Labels `dia-v4a-*` and `dia-v4b-*` (12 runs each; enter code identical, exit as described). Per-frame checks:
`bench/enterbad.py` (enter frames off the zoom's path: the page at its fullscreen layout at the page area, the old
layout scaled down, or a shrink), `bench/exitbad.py` (exit frames in the first 200 ms showing neither the fullscreen
video nor the shrink), `bench/starts.py` (every geometry change in the first 150 ms).

| | 0.3 (`dia-v3g`) | 0.4 |
|---|---|---|
| Enter continuous from the inline video rectangle | 0/10 (jump to the page area, 1080 px, in each) | **22/24** (else 1 frame) |
| Exit: wrong frames at the start | 10/10, ~122 ms each | 3/12 clean, average 19 ms (1–2 frames) |
| Enter / exit motion | page area → screen / 1:1 slide | video rect → screen / screen → video rect |

Stress (`bench/stress.sh 100`, 0.4): 0 crashes, no watchdog or fallback, window back at its frame with alpha 1 and
no leftover overlay.

Exit variants (wrong-frame time per exit, average; rounds vary by ±5 ms):

| Variant | Clean | Average |
|---|---|---|
| Answer waited 16 ms before the pose (`vr1`) | 2/4 | — |
| Pose applied straight from the answer, AppKit started at once (`vr11`, `vr13`) | 10/20 | 9 ms |
| Same, last round (`v4b`, final) | 3/12 | 19 ms |
| AppKit started after the pose, page updated by a 1 pt nudge, 24 ms hold (`vr19`) | 0/6 | 16 ms |
| Same, 12 ms hold (`vrh12`, `v4a`) | 2/20 | 13–15 ms |
| Same, no hold (`vrh0`) | 1/8 | 21 ms |



Per-run data `results/dia-v3g.csv` (labels `dia-v3g-26C62-*`), checked additionally with `bench/drops.py` (frames where
the video is drawn smaller again after first filling the screen on enter, or grows again on exit): 0 in all 20
transitions. Enter's final geometry is reached at 0.53 s median (end of the zoom); exit completes at 1.06 s (Space
change, then the 0.5 s slide). Audio: isolated 70–80 ms dips appear in some runs, as in stock and every reference app.

How the landing blip was removed (8–10 runs per step, same setup):

| Variant | Runs with a shrink-then-regrow on enter |
|---|---|
| Resize Dia's window at landing (after the Space change) | 4/8 – 6/8, 1–4 frames at rest |
| + mirror placed in the resize's transaction / on the layer's resize / live-resize signalling | 4/8 – 7/8 |
| Resize at the start of the Space slide | 3/6 (7–10 frames) |
| + window kept "visible" to Chromium while entering | 1/8 |
| + fullscreen frame matching AppKit's (1728×1084, was 1085: three resizes became one) | 1/8 |
| + mirror keeps its old scale until the 300 ms pause ends (final) | **0/10** |

Stress (`bench/stress.sh 100`: normal, rapid, Esc mid-enter, re-enter mid-exit, leave via the window first):
0 crashes, window back at its frame with alpha 1 and sidebar shown, no leftover overlay; 80 enter/exit pairs through
the tweak, 20 requests queued behind a running transition and run after it, 20 repeated enter requests ignored.

YouTube (Big Buck Bunny 60 fps, in a main-window tab, `f` key): live zoom in and out, no grey/black, page visible
throughout (contact sheets from `bench/sheet.sh`, not kept; not measurable by `analyze.py`, which needs the
bench clip's border).

### What the Dia numbers meant for 0.1

- **Enter**: the grey placeholder is gone in every run (stock: 10/10 runs, median 275 ms, up to 558 ms of a uniform
  grey `(199,199,197)` page area). With the tweak the page stays on screen, the zoom starts at the request, and the
  hitch ratio falls from 223 to 164 ms/s. The video does **not** advance during the Space slide (longest stall 617 ms
  median vs 360 ms stock): stock replaces the video with grey; the tweak shows its last frame instead.
- **Exit**: still black for a median 562 ms (stock 704 ms). See DESIGN.md: Dia destroys the fullscreen pane's
  compositor content before the transition, so there is nothing left to mirror.
- **Audio**: no audio gaps attributable to either configuration; isolated 60–80 ms dips occur in stock and tweak
  runs alike (system-level).
- **Stability**: 100 cycles (125 enter/exit pairs: normal, rapid, Esc during enter, re-enter during exit) with the
  tweak: no crash reports, window ended windowed at its frame, alpha 1, no leftover overlay window; 99 transitions
  through the tweak, one fell back to stock as designed (`bench/stress.sh`).

### What the references show on macOS 27.3

- No browser on this OS keeps the video live *and* moving during the enter Space slide. Safari's WebKit zoom is
  frozen on entry (video at its start rectangle with a stale frame, then a cut); only its exit is live.
- Arc's "smooth" impression on the local clip is AppKit's default crossfade of window snapshots (video frozen ~0.6 s),
  then the page, then a cut to the video.
- The only live enter measured was FluidRef's window-frame animation and the overlay with a per-frame size nudge,
  both in a process with no compositor synchronisation.

## Reproducing

```sh
bench/media/make-media.sh                       # clips
swiftc -O bench/fscap/main.swift -o build/fscap   # capture tool
refapp/build.sh                                  # FluidRef.app
bench/batch.sh 3 dia arc chrome qt iina ref:frame   # waits for 90 s of idle, then runs
python3 bench/analyze.py results/raw/<label>-*.json
bench/sheet.sh <label> 0.0 0.8                   # contact sheet of a recording
bench/stress.sh 100                              # stability cycles (Dia showing the bench page)
bench/dia-round.sh <label> 10                    # one round in Dia (PAGE=, KEY=, STOCK=1: see the script's header)
build/hz set 60; build/hz restore                # 60 Hz rounds (swiftc -O bench/hz/main.swift -o build/hz)
```

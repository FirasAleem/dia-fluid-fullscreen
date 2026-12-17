# Changelog

## Unreleased
- The tweak is a folder of files by stage (Panes, State, Overlay, Page, HeldFrame, Enter, Exit, Landing) with one
  shared header, as DiaTweaks' larger tweaks are; the code is unchanged (same unresolved symbols when built the way
  Dia builds local tweaks, every line kept).
- `.classes`: on a Dia without the six Dia classes it needs, DiaTweaks shows the tweak as unavailable instead of
  loading it.
- `.verify` for DiaTweaks' test mode: at rest, no overlay on screen, no Dia window left hidden, no page held at a
  size, no window laid out for fullscreen outside fullscreen.
- Settings icon tint brown, as the rest of the Window section.
- Builds as a DiaTweaks optional tweak: `scripts/build-tweaks --check` and `scripts/check-patches` pass (with the
  tweak added to DiaTweaks' bug form). Not yet run in Dia.

## 0.5.0 — 2026-12-17
- Held frame: the page draws its own video into a canvas and the overlay shows that frame exactly over the live video
  while the page switches layout, both ways; the browser refuses this for cross-origin and DRM video, which keep the
  uncovered switch. Decoded once, off the main thread.
- The pane takes its final size behind the held frame (fullscreen entering, windowed leaving), so the page lays itself
  out once; the overlay no longer pauses during the window's resize. The frame fades into the live video once the page
  itself reports that layout (YouTube needs 100+ ms; the old "drawn" signal fired after ~9 ms and showed its old page).
  Longest gap between new video frames on the bench page: enter 250–325 → 67–92 ms, exit 117–175 → 83–117 ms.
- Enter starts at once from the inline video and the held frame takes over on the same clock; zoom starts ~60 ms after
  the key (Dia sees a synthetic key ~45 ms after it is posted).
- Dia's window dims under the backdrop while the zoom runs instead of vanishing; it is hidden 150 ms before the Space
  change, once the backdrop is nearly black (hidden at the change itself, 3 of 16 YouTube enters stalled 150–190 ms;
  afterwards 1 of 5, ~130 ms: not clearly better).
- The pane is held at its fullscreen size from the window resize until landing: Dia lays its inset pane out at
  1723×1074 first, so the page redrew twice.
- The held frame fades two display frames after the page reports its new layout (was a fixed 25 ms).
- Exit without a held frame (local files) switches to a 1:1 pose at landing: a bare video page showed its video ~40%
  too small for a few frames there. Local-file enter no longer fades in from black (an implicit Core Animation fade on
  the mirror, added to a window already on screen).
- Known: a local file's video stops ~300 ms during the Space change on enter (no held frame for `file://`; longer than
  stock's 125–200 ms, which also shows grey/black frames).
- Freeze after clicking a playing video fixed: the mirror is made only when a transition starts and does not take the
  page's hosting token (`fluidFullscreenMirrorToken` restores the old behaviour).
- Dia 1.62: the inset, rounded pane (a 5 pt border round the page) fills the screen in fullscreen.
- No cost outside fullscreen: only a mouse-down in a Dia window or an unmodified `f` (Esc/`f` in fullscreen) with the
  page focused does anything, after the event has gone to the page; probe cached per video; hot-path hooks check one
  pointer.
- Bench: `fscap` stamps presses after its input guard and can double-click; analysis survives the clip looping;
  bare-video-page (a direct video link), local-file and YouTube rounds; `bench/anypage.py` (any page), `bench/live.py`
  (click to play), `bench/latency.py`, `bench/hz` (60 Hz switch); test tabs are closed after each round.

## 0.4.0 — 2026-12-15
- The zoom starts and ends at the video's own rectangle: the page is asked (read-only script, largest `<video>`) where
  its video is. The question goes out on the click or key press that leads to fullscreen, so the answer is in before
  the request; enter is continuous from the inline video in 22/24 runs (0.3: a jump to the page area in every run).
- Exit shrinks the live video from fullscreen into its place in the page, which grows in around it; the motion runs
  during the Space change. The 0.3 exit began with a jump from fullscreen to the small page (~120 ms of wrong frames);
  0.4 leaves ~1–2 frames at the start in most exits (median ~16 ms, 3/12 clean in the last round).
- The overlay window is made ahead (transparent) on the click or key press, so it is on screen in one frame.
- The black backdrop fades out on an ease-in-out curve after the Space change (it read as a cut).
- Bug report sent to The Browser Company through Dia's Help → Chat with Support.

## 0.3.0 — 2026-12-15
- No pane swap: the tweak answers HTML fullscreen requests itself; the page stays in its compositor, so neither enter
  nor exit shows a placeholder (0/10 each) and the video keeps playing.
- Zoom first, then the Space change; exit slides the page 1:1 (no shrink-then-regrow).
- Enter resizes early in the Space slide behind a paused overlay, keeps the page visible to Chromium, and uses
  AppKit's exact fullscreen frame: no landing blip in 10 runs, final picture at 0.53 s.
- Mid-transition requests queue; repeated enters are ignored; unfinished transitions restore the windowed layout.
- `bench/drops.py` (shrink/regrow detector), stress test also leaves via the window first.

## 0.1.0 — 2026-12-15
- Fluid Fullscreen local tweak: overlay window mirroring Dia's compositor hosts drives AppKit's custom fullscreen
  transition; no grey placeholder on enter, shorter black on exit; Reduce Motion and unknown builds keep stock.
- Benchmark tooling (test clips, page, fscap, analyze.py, batch/stress scripts), FluidRef playground, Dia probe.

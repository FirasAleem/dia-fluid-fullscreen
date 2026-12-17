# Plan and status

## Goal
Smooth, live native fullscreen enter/exit for HTML video in Dia, shipped as the DiaTweaks Local Tweak
"Fluid Fullscreen", chosen by measurement.

## Environment
MacBookPro18,2 (M1 Max), built-in XDR 120 Hz, 1728×1117 pt. macOS 27.3 (26C62) since 2026-12-15 07:00 (27.2.1 before).
Dia 1.62.0 (93607) since 2026-12-16 (1.61.0 before) + DiaTweaks 8952ec7; Arc 1.177.0; Chromium 159.0.8154.59 in both.

## Status (2026-12-17)
- [x] Tooling: clips, page, fscap, analyze, drops, batch, stress, FluidRef, probe, hz (60 Hz), anypage (any page)
- [x] Root cause (DESIGN.md): Dia's pane swap leaves the fullscreen/windowed pane without compositor output.
- [x] 0.3: no pane swap. 0.4: zoom from/to the video's own rectangle.
- [x] 0.5: held frame + final pane size early + uncover on the page's layout report. Dia 1.62, final build: 0 grey/black
      frames on bench page, local file, video URL and YouTube; exit gap 533–667 ms (stock) → 25–117 ms. 60 Hz and
      100-cycle stress clean (build before the last three timing changes). BENCHMARKS.md.
- [x] Bug report sent to The Browser Company 2026-12-15 (`reports/dia-fullscreen-report.md`, UPSTREAM.md).
- [ ] Not validated: Vimeo (low priority), link-preview windows, external displays, split view, multiple
      windows/Spaces, DRM, HDR, 24/30/120 fps and portrait clips.

## Next action
Local files, enter: the video stops 308–317 ms during the Space change (stock 125–200 ms plus grey/black frames). The
overlay pauses 300 ms (`hold` in `FFStartEnter`) so the page's redraw at the new size never shows; `file://` video gives
no held frame (tainted canvas), so the early pane size is skipped. A bare video page (MediaDocument) lays the video out
the same way at both sizes (fit to the viewport), so try the early pane size without a held frame for it — mirror
aspect-fit to the target, no pause — and measure with
`env KEY="dblclick:699,792>1650,300" CLICK="699 792" PLAY=none PAUSE=none TITLE=landscape-60 PAGE="file://$PWD/bench/media/out/landscape-60-long.mp4" bench/dia-round.sh <label> 8`
(gap check: `bench/site-data.py`'s `round_stats`). Needs the Mac idle (takes the screen, plays audio). Then a stress 100
on the final build.

## Operational notes
- Dia's window before a test session: put it back where it was (`build/fscap place company.thebrowser.dia x y w h`).
  Rounds close their own Dia test tabs.
- Diagnostics: `defaults write com.diapatches fluidFullscreenDiagnostics -bool YES` → `~/Library/Logs/FluidFullscreen/`.

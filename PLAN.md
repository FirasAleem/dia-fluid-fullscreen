# Plan and status

## Goal
Smooth, live native fullscreen enter/exit for HTML video in Dia, shipped as the DiaTweaks Local Tweak
"Fluid Fullscreen", chosen by measurement.

## Environment
MacBookPro18,2 (M1 Max), built-in XDR 120 Hz, 1728×1117 pt. macOS 27.3 (26C62) since 2026-12-15 07:00 (27.2.1 before).
Dia 1.62.1 (93741) since 2026-12-17 (1.62.0 from 2026-12-16, 1.61.0 before) + DiaTweaks 1.2.6 with
JaceThings/DiaTweaks#735, built from source (7108fea; 8952ec7 before); Arc 1.177.0; Chromium 159.0.8154.59 in both.

## Status (2026-12-17)
- [x] Tooling: clips, page, fscap, analyze, drops, batch, stress, FluidRef, probe, hz (60 Hz), anypage (any page)
- [x] Root cause (DESIGN.md): Dia's pane swap leaves the fullscreen/windowed pane without compositor output.
- [x] 0.3: no pane swap. 0.4: zoom from/to the video's own rectangle.
- [x] 0.5: held frame + final pane size early + uncover on the page's layout report. Dia 1.62, final build: 0 grey/black
      frames on bench page, local file, video URL and YouTube; exit gap 533–667 ms (stock) → 25–117 ms. 60 Hz and
      100-cycle stress clean (build before the last three timing changes). BENCHMARKS.md.
- [x] Split build (stage files, `.classes`, `.verify`) installed in Dia. Dia 1.62.1 + DiaTweaks 1.2.6: 0 grey/black
      frames on bench page, local file and direct link, with Keep Full Screen Preview off and on; 72-transition stress
      clean. Same gaps as 0.5. BENCHMARKS.md.
- [x] Public: `FirasAleem/dia-fluid-fullscreen`, page at https://firasaleem.github.io/dia-fluid-fullscreen/.
- [x] Bug report sent to The Browser Company 2026-12-15 (`reports/dia-fullscreen-report.md`, UPSTREAM.md).
- [ ] Not validated: Vimeo (low priority), link-preview windows, external displays, split view, multiple
      windows/Spaces, DRM, HDR, 24/30/120 fps and portrait clips.

## Roadmap: the best fullscreen on macOS

"Best" in numbers the bench already measures (`bench/dia-round.sh`, then `bench/site-data.py`'s `round_stats`):

| | 0.5 now | Target |
|---|---|---|
| Frames with no video on screen | 0 | 0 |
| Longest gap, entering: page / local file | 67–92 / 308–317 ms | two display frames (17 ms at 120 Hz) |
| Longest gap, leaving: page / local file | 83–117 / 25–33 ms | two display frames |
| YouTube: held frame waits for the page's layout | 102–159 ms | under 50 ms |
| First motion after Dia receives the key | ~15 ms | one display frame |
| End to end | ~1.1 s (0.5 s zoom, then the Space change) | ~0.5 s (step 3) |

1. **Next session** (the Mac idle for about an hour: rounds take the screen; they play no sound):
   - Local files without the pause. The overlay holds 300 ms (`hold` in `FFStartEnter`) because `file://` video gives
     no held frame. A bare video page fits the video to the viewport at both sizes, so give it the early pane size
     with the mirror aspect-fit and no hold. Run it with
     `env KEY="dblclick:699,792>1650,300" CLICK="699 792" PLAY=none PAUSE=none TITLE=landscape-60 PAGE="file://$PWD/bench/media/out/landscape-60-long.mp4" bench/dia-round.sh <label> 8`.
     Target: at least stock's 125–200 ms, ideally the page's ~75.
   - Held frame sooner. It is drawn at the video's own size (up to 2560 px, JPEG 0.92): 33–46 ms on the bench page,
     65–88 ms and 0.6–1.5 MB on YouTube. Entering, it is shown small; draw it at the size it is shown (≤1280 px,
     0.8) and keep full size for exit, where it starts at the screen's size.
   - Confirm the final build: stress 100 (the 1.62.1 run stopped at 72 when another app came to the front), tabs at
     the top as well as in the sidebar.
   - Done 2026-12-17: rounds on Dia 1.62.1 + DiaTweaks 1.2.6 (Keep Full Screen Preview off and on), split build
     installed.
2. **Live video through the layout switch.** The held frame is a still: the video stands still while Chromium waits for
   the page's first frame at the new size. Measure where the 70–110 ms goes (renderer layout and raster against the
   GPU process's wait for a frame at the new size) with the probe and a Chromium trace before choosing a fix. The
   lever already known: the earlier the held frame is ready, the earlier the pane can take its final size.
3. **Fullscreen without a Space change** (an option, off by default until measured): the window covers the screen
   and hides the menu bar and Dock (presentation options) in the current Space, as mpv and IINA offer. No Space
   slide, so the transition is the zoom alone. In FluidRef (the test app) this mode stalled its video 58 ms at most,
   against 371 ms for AppKit's own fullscreen, with no hidden frames (BENCHMARKS.md). Costs: no Space of its own in Mission Control, and swiping between Spaces passes it by.
4. **Every case.** External displays (other scale and refresh), Stage Manager, split view, several windows and
   Spaces, Peek windows, element fullscreen (`g` on the bench page), Vimeo and other cross-origin embeds (no held
   frame: try the early pane size when the iframe fills the viewport), DRM players (behaviour only, never capture),
   HDR video through the mirror, Picture in Picture.
   - The tests never play sound (it takes the AirPods from the user's other devices): silent clips, a muted page,
     and `dia-round.sh`/`stress.sh` refuse a clip with audio or YouTube. YouTube rounds need a way that plays no
     sound at all (a muted embed, or Dia started with audio output off) before they run again.
5. **Reduce Motion.** Today it gets Dia's stock transition, flashes included. A short crossfade has no motion and no
   flash.
6. **Release.**
   - Public repository (`FirasAleem/dia-fluid-fullscreen`, public with GitHub Pages since 2026-12-17):
     `scripts/export-public.sh` copies an allowlist and stops on anything personal. Still to do: a release zip, a CI
     compile check against DiaTweaks' headers, and a demo recording made on a clean test desktop.
   - DiaTweaks optional tweak (listed under Settings → Local Tweaks → Available, PR to `tweaks/`). Their rules
     (CONTRIBUTING.md): files of about 100 lines (a guideline: 93 of their 197 files are longer, none checks it);
     `.classes` listing the Dia classes it needs, so it turns itself off on a Dia without them; a `.verify`;
     `make check` and `make test`; works with tabs in the sidebar and at the top, and with every other tweak on and
     off; a before/after screen recording as proof; the PR template (What, Why, Proof, Tested on), under 250 words;
     Conventional Commits; no AI attribution (their PR check rejects `Co-authored-by:` lines naming an AI tool and
     "generated with/by" lines). A maintainer writes the wiki page and records the Settings preview (16:10,
     1120×700, 60 fps).
     Done: split by stage (85–320 lines a file), `.classes`, `.verify`, brown tint. In a clone of DiaTweaks at
     722a847 with the folder in `tweaks/`: `make`, `scripts/build-tweaks --check` and `scripts/check-patches` pass;
     the PR must also add "Fluid Fullscreen" under the Window tweaks in `.github/ISSUE_TEMPLATE/bug.yml` and commit
     the regenerated `tweaks/index.json`. Still to do: `make test` (it relaunches Dia in test mode) and the rest of
     `make check` (its AppKit tests open windows), both tab layouts, the recordings, the PR.
   - Every Dia release: rerun the 0.5 rounds and update COMPATIBILITY.md.

## Operational notes
- Dia's window before a test session: put it back where it was (`build/fscap place company.thebrowser.dia x y w h`).
  Rounds close their own Dia test tabs.
- Diagnostics: `defaults write com.diapatches fluidFullscreenDiagnostics -bool YES` → `~/Library/Logs/FluidFullscreen/`.

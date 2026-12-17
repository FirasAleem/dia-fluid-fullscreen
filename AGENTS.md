# Fluid Fullscreen

Native DiaTweaks Local Tweak that replaces Dia's grey/black HTML-fullscreen transition with a live, spatially
continuous animation. Context and status: `PLAN.md`. Findings: `RESEARCH.md`, `REVERSE_ENGINEERING.md`,
`BENCHMARKS.md`, `DESIGN.md`.

Map:
- `bench/` test media generator, test page, `fscap` (ScreenCaptureKit capture + per-frame analysis), `analyze.py`
- `refapp/` FluidRef, the standalone AppKit/AVFoundation architecture playground
- `probe/` diagnostic local tweak that logs Dia's fullscreen sequence (not shipped)
- `tweak/` the shipped local tweak

Invariants:
- Never send synthetic input unless the intended test app is frontmost (`FSCAP_APP` guard in fscap).
- Test in a real Dia only through a test tab the bench opens and closes; put windows back where they were.
- No protected-content capture, no DRM interference, no browser-data changes, no network access in the tweak.

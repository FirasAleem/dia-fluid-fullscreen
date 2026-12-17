#!/usr/bin/env python3
"""usage: bench/exitbad.py results/raw/<label>*.json — per exit, frames in the first 400 ms that are off the shrink's
path: the video not found (page shown instead), growing back after shrinking, or smaller than where it ends up."""
import json, sys
tot = []
for p in sys.argv[1:]:
    r = json.load(open(p)); t0 = r['presses'][1]
    S = [s for s in r['samples'] if t0 <= s['t'] < t0 + 1.5]
    end = next((s.get('w') or 0 for s in reversed(S) if s.get('visible')), 0)
    bad, prev = [], None
    for s in S:
        if s['t'] >= t0 + 0.4:
            break
        w = s.get('w') or 0
        if not s.get('visible') or (prev is not None and w > prev + 4) or w < end - 4:
            bad.append(s)
        if s.get('visible'):
            prev = w
    ms = (bad[-1]['t'] - bad[0]['t']) * 1000 + 8 if bad else 0
    tot.append(ms); print(f"{r['label']}\tbad_frames={len(bad)}\tbad_ms~{ms:.0f}")
print('clean', sum(1 for m in tot if m == 0), 'of', len(tot))

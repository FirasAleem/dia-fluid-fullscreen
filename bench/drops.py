#!/usr/bin/env python3
"""usage: bench/drops.py results/raw/<label>*.json — after the video first fills the screen on enter, count frames
where it is drawn much smaller again (a 'smaller then bigger' blip), and on exit frames where it grows back."""
import json, sys
for p in sys.argv[1:]:
    r = json.load(open(p)); S = [s for s in r['samples'] if s.get('visible')]
    exit_t = r['presses'][1] if len(r['presses']) > 1 else 1e9
    full = blips = grow = 0; prev = None
    for s in S:
        w = s.get('w') or 0
        if s['t'] < exit_t:
            if w > 1700: full = 1
            elif full and w < 0.9 * 1726: blips += 1
        elif prev is not None and prev < 1700 and w > prev + 4:
            grow += 1
        prev = w if s['t'] >= exit_t else None
    print(f"{r['label']}\tenter_blips={blips}\texit_regrowths={grow}")

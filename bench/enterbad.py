#!/usr/bin/env python3
"""usage: bench/enterbad.py results/raw/<label>*.json — per enter: display frames in the first 500 ms where the video is
not found, or whose video rect is off the zoom's path (the page area at 1080 wide when the inline video is smaller, the
old layout scaled down to ~590), i.e. not a continuous growth from the inline rectangle."""
import json, sys
clean = 0; n = 0
for p in sys.argv[1:]:
    r = json.load(open(p)); t0 = r['presses'][0]
    A = [s for s in r['samples'] if t0 <= s['t'] < t0 + 0.5]
    S = [s for s in A if s.get('visible')]
    w = [round(s.get('w') or 0) for s in S]
    X = [round(s.get('x') or 0) for s in S]
    # off the zoom's path: the page laid out fullscreen at the page area (the 0.3 jump), the old layout scaled down
    # (below the inline size), or a shrink
    T = [s['t'] for s in S]
    # ... or a jump forward: the zoom curve's steepest stretch covers ~7% of the way per 8.3 ms display frame, so more
    # than 12% of the way per frame is a jump
    span = max(1, 1726 - w[0]) if w else 1
    page = w and w[0] < 1000  # a video already as wide as the page (a bare video page) starts at the page area
    bad = len(A) - len(S) + page * sum(1 for x, ww in zip(X, w) if abs(ww - 1080) <= 3 and abs(x - 318) <= 3) + sum(1 for x in w if x < w[0] - 4) \
        + sum(1 for a, b in zip(w, w[1:]) if b < a - 4) \
        + sum(1 for a, b, ta, tb in zip(w, w[1:], T, T[1:]) if (b - a) / span > 0.12 * max(1, round((tb - ta) / 0.00833)))
    n += 1; clean += bad == 0
    print(f"{r['label']}\tbad={bad}")
print('clean', clean, 'of', n)

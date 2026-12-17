#!/usr/bin/env python3
"""usage: bench/starts.py results/raw/<label>*.json — first ~150 ms of each transition: every change of the video
rect (ms after the key press: width@x), to see whether motion starts from the video's own rectangle."""
import json, sys
for p in sys.argv[1:]:
    r = json.load(open(p))
    for k, ph in enumerate(('enter', 'exit')):
        t0 = r['presses'][k]; prev = None; ch = []
        for s in r['samples']:
            if not t0 <= s['t'] < t0 + float(__import__("os").environ.get("WIN","0.15")): continue
            key = (s.get('visible'), round(s.get('w') or 0), round(s.get('x') or 0))
            if key != prev: ch.append(f"{(s['t'] - t0) * 1000:.0f}:{key[1]}@{key[2]}")
            prev = key
        print(r['label'], ph, ' '.join(ch[:8]))

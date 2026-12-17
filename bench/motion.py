#!/usr/bin/env python3
"""usage: bench/motion.py results/raw/<label>*.json — per transition: geometry steps (display frames where the video
rect changed), the longest run of unchanged frames inside the motion (a freeze), and the motion's span in ms."""
import json, sys
for p in sys.argv[1:]:
    r = json.load(open(p)); P = r['presses'] + [1e9]
    for k, ph in enumerate(('enter', 'exit')):
        S = [s for s in r['samples'] if P[k] <= s['t'] < P[k + 1] and s.get('visible')]
        g = [(round(s.get('x') or 0), round(s.get('y') or 0), round(s.get('w') or 0)) for s in S]
        ch = [i for i in range(1, len(g)) if g[i] != g[i - 1]]
        if not ch: print(f"{r['label']}\t{ph}\tsteps=0"); continue
        a, b = ch[0], ch[-1]
        longest = max((S[j]['t'] - S[i]['t'] for i, j in zip(ch, ch[1:])), default=0) * 1000
        print(f"{r['label']}\t{ph}\tsteps={len(ch)}\tspan_ms={(S[b]['t'] - S[a - 1]['t']) * 1000:.0f}\tlongest_freeze_ms={longest:.0f}")

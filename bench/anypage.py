#!/usr/bin/env python3
"""Any page (no bench clip needed), per enter/exit: ms from the input to the first display frame that changes, and the
longest run of display frames inside the next 900 ms where nothing on screen changed (a visible hitch: no motion and
no video). A 60 fps video changes every other 120 Hz frame, so up to ~17 ms is normal while it plays.
usage: bench/anypage.py results/raw/<label>*.json"""
import json, sys

for path in sys.argv[1:]:
    r = json.load(open(path))
    P = r['presses'] + [1e9]
    for k, phase in enumerate(('enter', 'exit')[:len(r['presses'])]):
        S = [s for s in r['samples'] if P[k] <= s['t'] < min(P[k + 1], P[k] + 0.9)]
        moving = [s for s in S if s['changed'] > 0.02]
        if not moving:
            print(f"{r['label']}\t{phase}\tno change"); continue
        first = moving[0]['t'] - P[k]
        longest, since = 0.0, None
        for s in S:
            if s['t'] < moving[0]['t']:
                continue
            if s['changed'] < 0.001:
                since = since if since is not None else prev
                longest = max(longest, s['t'] - since)
            else:
                since = None
            prev = s['t']
        print(f"{r['label']}\t{phase}\tfirst_change_ms={first * 1e3:.0f}\tlongest_still_ms={longest * 1e3:.0f}")

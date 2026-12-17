#!/usr/bin/env python3
"""Click to play must not freeze: the capture starts paused and a click on the video plays it. Over the last 1.5 s of
each capture, the longest time the video's frame number did not advance (60 fps clip: ~17-33 ms is normal; a freeze
shows as hundreds of ms or the whole window). Exits 1 if any is 200 ms or more.
usage: bench/live.py results/raw/<label>.json ..."""
import json, sys

worst_all = 0.0
for path in sys.argv[1:]:
    samples = json.load(open(path))['samples']
    end = samples[-1]['t']
    codes = [(s['t'], s['code']) for s in samples if s['t'] >= end - 1.5 and s['visible'] and s['code'] >= 0]
    worst, since, last = 0.0, None, None
    for t, c in codes:
        if c != last:
            if since is not None:
                worst = max(worst, t - since)
            since, last = t, c
    worst = max(worst, codes[-1][0] - since) if codes else 1.5
    worst_all = max(worst_all, worst)
    print(f'{path.rsplit("/", 1)[-1]}: {len(set(c for _, c in codes))} distinct frames in the last 1.5 s, longest stall {worst * 1e3:.0f} ms')
sys.exit(0 if worst_all < 0.2 else 1)

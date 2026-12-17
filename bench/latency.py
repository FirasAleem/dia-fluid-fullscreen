#!/usr/bin/env python3
"""Where the time goes after each key press: the tweak's log events, in ms after the press, median over trials.
usage: bench/latency.py <tag>   (reads results/raw/dia-<tag>-*.json and results/probe/tweak-<tag>.log)"""
import glob, json, re, statistics, sys

tag = sys.argv[1]
events = []
for line in open(f'results/probe/tweak-{tag}.log'):
    t, _, m = line.partition(' ')
    if re.match(r'^[0-9.]+$', t):
        events.append((float(t), m.strip()))

STEPS = {'enter': [('asked ahead', r'^asking ahead'), ('request', r'^request '), ('zoom starts', r'^zooming'),
                   ('held frame in', r'held frame (ready|refused)'), ('held frame takes over', r'taking over'),
                   ('AppKit', r'AppKit enter started')],
         'exit': [('request', r'^exit \('), ('shrink starts', r'shrinking ahead|shrinking the video|sliding the page'),
                  ('held frame in', r'held frame (ready|refused)'), ('AppKit', r'AppKit exit started'),
                  ('inline layout takes over', r'shrinking the video|sliding the page')]}
rows = {k: {name: [] for name, _ in v} for k, v in STEPS.items()}
for path in sorted(p for p in glob.glob(f'results/raw/dia-{tag}-*.json') if '-live-' not in p):
    r = json.load(open(path))
    for kind, press in zip(('enter', 'exit'), r['presses'][:2]):
        t0 = r['t0Mach'] + press
        for name, pattern in STEPS[kind]:
            hit = next((t for t, m in events if t0 - 0.01 <= t < t0 + 0.6 and re.search(pattern, m)), None)
            if hit is not None:
                rows[kind][name].append((hit - t0) * 1e3)
for kind, steps in rows.items():
    print(kind)
    for name, v in steps.items():
        if v:
            print(f'  {name:24s} {statistics.median(v):6.1f} ms  (n={len(v)}, {min(v):.0f}-{max(v):.0f})')

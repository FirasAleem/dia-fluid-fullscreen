#!/usr/bin/env python3
"""Writes the comparison page's data (inline in docs/index.html) from the raw captures in results/raw.

  bench/site-data.py            # stock1/fin2 (bench page) and stockfile1/finfile2 (local file)

Per round: every run's longest gap between new video frames and its grey/black frame count, for enter and exit.
Per pair: one representative run (median exit gap) replayed frame by frame: the clip's rectangle, whether it was
visible, its frame number and the colour at the centre of the screen.
"""
import glob, json, os, statistics, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PAIRS = {'page': ('stock1', 'fin2'), 'file': ('stockfile1', 'finfile2')}


def runs(label):
    paths = glob.glob(f'{ROOT}/results/raw/dia-{label}-26C62-*.json')
    return sorted(paths, key=lambda p: int(p.rsplit('-', 1)[1][:-5]))


def playing(samples):
    codes = {s['code'] for s in samples if -0.3 < s['t'] < 0 and s['code'] is not None and s['code'] >= 0}
    return len(codes) >= 3


def gap(samples, t0, t1):
    """Longest time without a new frame number on screen in [t0, t1) (frames without the clip count as no new frame)."""
    last, since, best = None, t0, 0.0
    for s in samples:
        if not t0 <= s['t'] < t1:
            continue
        if s['code'] is not None and s['code'] >= 0 and s['code'] != last:
            best, since, last = max(best, s['t'] - since), s['t'], s['code']
    return max(best, t1 - since) if last is not None else t1 - t0


def ended(samples, t):
    """The clip ran out by t + 2 s (a bare video page does not loop): its frame number stays at the last frame, 1799,
    to the end of the capture. (1799 also shows every 30 s while the clip plays: the 3 min clip is the 30 s one six
    times.)"""
    valid = [s for s in samples if s['code'] is not None and s['code'] >= 0]
    stuck = None
    for s in reversed(valid):
        if s['code'] != 1799:
            break
        stuck = s['t']
    return stuck is not None and valid[-1]['t'] - stuck > 0.5 and stuck < t + 2.0


def hidden(paths):
    out = subprocess.run([sys.executable, f'{ROOT}/bench/analyze.py', *paths], capture_output=True, text=True).stdout
    rows = {}
    for line in out.splitlines()[1:]:
        f = line.split('\t')
        if f[6] != '-':  # '-': analyze.py found no clip in that transition
            rows[(f[0], f[1])] = int(f[6])
    return rows


def round_stats(label):
    paths = runs(label)
    hid = hidden(paths)
    out = []
    for p in paths:
        r = json.load(open(p))
        S, P = r['samples'], r['presses']
        if not playing(S):
            continue
        name = os.path.basename(p)[:-5]
        end = S[-1]['t']
        row = {'run': name.rsplit('-', 1)[1]}
        for i, phase in enumerate(('enter', 'exit')):
            if i >= len(P) or ended(S, P[i]):
                continue
            stop = min(P[i + 1] if i + 1 < len(P) else end, P[i] + 2.0)
            row[phase] = {'gap': round(gap(S, P[i], stop) * 1e3), 'hidden': hid.get((name, phase), 0)}
        out.append(row)
    return out


def replay(label, stats):
    exits = [r for r in stats if 'exit' in r and 'enter' in r]
    pick = sorted(exits, key=lambda r: r['exit']['gap'])[len(exits) // 2]['run']
    r = json.load(open(f'{ROOT}/results/raw/dia-{label}-26C62-{pick}.json'))
    W, H = r['captureSize']
    frames = []
    for s in r['samples']:
        if s['t'] < -0.25:
            continue
        c = '%02x%02x%02x' % tuple(s['center'])
        if s['visible'] and s['w'] > 0:
            frames.append([round(s['t'], 4), round(s['x'] / W, 4), round(s['y'] / H, 4), round(s['w'] / W, 4),
                           round(s['h'] / H, 4), s['code'] if s['code'] is not None else -1, c])
        else:
            frames.append([round(s['t'], 4), 0, 0, 0, 0, -1, c])
    return {'label': f'dia-{label}-26C62-{pick}', 'presses': [round(p, 4) for p in r['presses']],
            'screen': [W, H], 'hz': r['refreshHz'], 'frames': frames}


def kinds(frames):
    """Per captured frame: 'new' (a new frame number), 'same' (none, or unreadable) or 'none' (no clip on screen)."""
    out, last = [], None
    for f in frames:
        if f[3] <= 0:
            out.append('none')
        elif f[5] >= 0 and f[5] != last:
            out.append('new')
            last = f[5]
        else:
            out.append('same')
    return out


def ribbon_svg(pair):
    """docs/ribbons.svg: a static version of the page's frame ribbons for the README (GitHub runs no scripts)."""
    W, L, cell_h, frm, to = 880, 150, 26, -0.1, 1.4
    span, x = to - frm, lambda t: L + (t - frm) / span * (W - L - 16)
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} 318" font-family="-apple-system, system-ui, sans-serif">',
           '<title>Frame by frame at 120 Hz: stock Dia 1.62 versus Fluid Fullscreen, leaving and entering fullscreen</title>',
           f'<rect width="{W}" height="318" rx="16" fill="#0a0b10"/>',
           '<defs><pattern id="h" width="5" height="5" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">'
           '<rect width="5" height="5" fill="#16181f"/><rect width="2" height="5" fill="#6b7080"/></pattern></defs>']
    y = 24
    for phase, title in (('exit', 'Leaving fullscreen'), ('enter', 'Entering fullscreen')):
        out.append(f'<text x="20" y="{y + 12}" fill="#f2f3f7" font-size="15" font-weight="600">{title}</text>')
        out.append(f'<text x="{W - 16}" y="{y + 12}" fill="#a3a8b8" font-size="12" text-anchor="end">one cell per display frame, key pressed at the white line</text>')
        y += 24
        for side, name, color in (('stock', 'Dia 1.62', '#a3a8b8'), ('fluid', 'Fluid Fullscreen', '#ff5ce1')):
            r = pair[side]['replay']
            P = r['presses'][0 if phase == 'enter' else 1]
            F, K = r['frames'], kinds(r['frames'])
            out.append(f'<text x="20" y="{y + 18}" fill="{color}" font-size="13">{name}</text>')
            out.append(f'<rect x="{L}" y="{y}" width="{W - L - 16}" height="{cell_h}" rx="5" fill="#1b1e29"/>')
            for i, f in enumerate(F):
                if not P + frm <= f[0] < P + to:
                    continue
                a = x(f[0] - P)
                b = x((F[i + 1][0] if i + 1 < len(F) else f[0] + 1 / 120) - P)
                w = max(0.6, min(b, W - 16) - a - 0.5)
                if K[i] == 'new':
                    out.append(f'<rect x="{a:.1f}" y="{y + 3}" width="{w:.1f}" height="{cell_h - 6}" fill="#33e6ff"/>')
                elif K[i] == 'same':
                    out.append(f'<rect x="{a:.1f}" y="{y + cell_h * 0.55:.1f}" width="{w:.1f}" height="{cell_h * 0.45 - 3:.1f}" fill="#ffcc1a"/>')
                else:
                    out.append(f'<rect x="{a:.1f}" y="{y}" width="{w + 0.5:.1f}" height="{cell_h}" fill="url(#h)"/>')
            out.append(f'<rect x="{x(0):.1f}" y="{y - 3}" width="1.5" height="{cell_h + 6}" fill="#f2f3f7"/>')
            y += cell_h + 10
        y += 22
    legend = [('#33e6ff', 'new video frame'), ('#ffcc1a', 'no new frame'), ('url(#h)', 'no video on screen (grey/black placeholder)')]
    lx = L
    for fill, label in legend:
        out.append(f'<rect x="{lx}" y="{y - 10}" width="12" height="12" rx="2" fill="{fill}"/><text x="{lx + 18}" y="{y}" fill="#a3a8b8" font-size="12">{label}</text>')
        lx += 30 + len(label) * 6.6
    out.append('</svg>')
    h = y + 18
    out[0] = out[0].replace('0 0 880 318', f'0 0 {W} {h}')
    out[2] = out[2].replace('height="318"', f'height="{h}"')
    open(f'{ROOT}/docs/ribbons.svg', 'w').write('\n'.join(out) + '\n')


def main():
    data = {'generated': 'bench/site-data.py', 'pairs': {}}
    for key, (stock, fluid) in PAIRS.items():
        st, fl = round_stats(stock), round_stats(fluid)
        data['pairs'][key] = {'stock': {'round': stock, 'runs': st, 'replay': replay(stock, st)},
                              'fluid': {'round': fluid, 'runs': fl, 'replay': replay(fluid, fl)}}
        for side, rows in (('stock', st), ('fluid', fl)):
            for ph in ('enter', 'exit'):
                g = [r[ph]['gap'] for r in rows if ph in r]
                print(f'{key:4} {side:5} {ph:5} runs={len(g)} gap median={statistics.median(g)} '
                      f'range={min(g)}-{max(g)} hidden={sum(r[ph]["hidden"] for r in rows if ph in r)}')
    ribbon_svg(data['pairs']['page'])
    # The page carries its data inline (one file that works from disk, GitHub Pages or anywhere).
    page = f'{ROOT}/docs/index.html'
    html = open(page).read()
    start = html.index('<script id="ff-data">') + len('<script id="ff-data">')
    end = html.index('</script>', start)
    blob = json.dumps(data, separators=(',', ':')).replace('</', '<\\/')
    open(page, 'w').write(html[:start] + 'window.FF_DATA = ' + blob + ';' + html[end:])


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Summarise fscap captures. usage: analyze.py results/raw/*.json [--csv out.csv]

One capture holds an enter (first key press) and an exit (second press). For each transition:
  response_ms   first display update whose clip rectangle moved, or where the clip vanished
  settle_ms     last update before the rectangle reached its final value (end of motion)
  hidden_ms     time the clip was not visible at all between response and settle (placeholder)
  hidden_frames display updates in that state; center_rgb is what was shown instead
  stall_ms      longest wall-clock time the decoded frame number did not advance (60 fps clip: ~17 ms normal)
  stale         updates showing an older frame number than one already shown (snapshot of a past frame)
  p50/p95/max_ms display-update intervals during the motion; hitch = intervals > 1.5 refresh periods
  hitch_ms_per_s Apple's hitch-time ratio over the motion
  max_jump      largest single-update change of the rectangle as a fraction of total travel (snap detector)
  audio_gap_ms  total audio below 20% of median level during the transition
"""
import json, sys, statistics, csv
LOOP = 1800  # frames in the 30 s, 60 fps bench clip


ASPECT = [9 / 16]


def rect(s):
    # Top, left and right edges only: player controls fade over the bottom border, so the height is
    # derived from the clip's aspect ratio instead of measured.
    return (s["x"], s["y"], s["w"], s["w"] * ASPECT[0])


def diff(a, b):
    return max(abs(x - y) for x, y in zip(a, b))


def transition(rep, start, end):
    hz = rep["refreshHz"]
    period = 1.0 / hz
    ss = [s for s in rep["samples"] if start - 0.5 <= s["t"] < end]
    before = [s for s in ss if s["t"] < start and s["visible"]]
    after = [s for s in ss if s["t"] >= start]
    if not before or not after:
        return None
    r0 = rect(before[-1])
    pre_codes = {s["code"] for s in before if s["code"] >= 0}
    playing = len(pre_codes) > 3
    tail = [s for s in after if s["visible"]][-5:]
    if not tail:
        return None
    r1 = rect(tail[-1])
    tol = 3
    resp = next((s for s in after if not s["visible"] or diff(rect(s), r0) > tol), None)
    if resp is None:
        return {"response_ms": None}
    last_off = None
    for s in after:
        if not s["visible"] or diff(rect(s), r1) > tol:
            last_off = s
    settle = last_off["t"] if last_off else resp["t"]
    motion = [s for s in after if resp["t"] <= s["t"] <= settle + period * 1.5]
    hidden = [s for s in motion if not s["visible"]]
    hidden_ms = 0.0
    for a, b in zip(motion, motion[1:]):
        if not a["visible"]:
            hidden_ms += b["t"] - a["t"]
    # Frame-number continuity across the whole transition window.
    # A crossfade between two frames can decode to nonsense; keep only codes near the pre-press frame number.
    last5 = sorted([s["code"] for s in before if s["code"] >= 0][-5:])
    base = last5[len(last5) // 2] if last5 else None  # the clip just before the press (max() kept a pre-wrap number)
    # The 60 fps clip's frame number runs 0..1799 and wraps every 30 s: compare it as the nearest value to the base.
    near = lambda c: c if base is None else c + LOOP * round((base - c) / LOOP)
    plausible = lambda c: c >= 0 and (base is None or abs(near(c) - base) <= 300)
    codes = [(s["t"], near(s["code"])) for s in after if s["visible"] and plausible(s["code"]) and s["t"] <= settle + 0.3]
    stall, stale, best = 0.0, 0, -1
    last_change_t, last_code = (codes[0] if codes else (resp["t"], -1))
    if codes:
        last_change_t = start
    for t, c in codes:
        if c < best and best - c < 30000:
            stale += 1
        best = max(best, c)
        if c != last_code:
            stall = max(stall, t - last_change_t)
            last_change_t, last_code = t, c
    stall = max(stall, (settle + 0.3 if codes else settle) - last_change_t) if codes else (settle - start)
    iv = [b["t"] - a["t"] for a, b in zip(motion, motion[1:])]
    travel = max(diff(r0, r1), 1)
    jumps = [diff(rect(a), rect(b)) / travel for a, b in zip(motion, motion[1:]) if a["visible"] and b["visible"]]
    dur = max(settle - resp["t"], period)
    hitch = sum(max(0.0, i - period) for i in iv if i > 1.5 * period)
    gaps = [g for g in rep["audioGaps"] if start <= g[0] < end]
    centers = [tuple(s["center"]) for s in hidden]
    return {
        "playing": playing,
        "response_ms": (resp["t"] - start) * 1e3,
        "settle_ms": (settle - start) * 1e3,
        "motion_ms": dur * 1e3,
        "hidden_ms": hidden_ms * 1e3,
        "hidden_frames": len(hidden),
        "center_rgb": statistics.mode(centers) if centers else None,
        "stall_ms": stall * 1e3,
        "stale": stale,
        "updates": len(motion),
        "p50_ms": statistics.median(iv) * 1e3 if iv else None,
        "p95_ms": sorted(iv)[int(len(iv) * 0.95)] * 1e3 if iv else None,
        "max_ms": max(iv) * 1e3 if iv else None,
        "hitches": sum(1 for i in iv if i > 1.5 * period),
        "hitch_ms_per_s": hitch / dur * 1e3,
        "max_jump": max(jumps) if jumps else None,
        "audio_gap_ms": sum(g[1] for g in gaps) * 1e3,
        "from": [round(v) for v in r0],
        "to": [round(v) for v in r1],
    }


def main(paths, out_csv=None):
    rows = []
    for p in paths:
        rep = json.load(open(p))
        c = rep.get("clip", [1920, 1080]); ASPECT[0] = c[1] / c[0]
        pr = rep["presses"] + [rep["samples"][-1]["t"] + 1e-3]
        for i, name in enumerate(["enter", "exit"][: len(rep["presses"])]):
            m = transition(rep, pr[i], pr[i + 1])
            if m:
                rows.append({"label": rep["label"], "phase": name, **m})
    keys = ["playing", "response_ms", "settle_ms", "hidden_ms", "hidden_frames", "stall_ms", "stale", "p95_ms", "max_ms",
            "hitches", "hitch_ms_per_s", "max_jump", "audio_gap_ms"]
    fmt = lambda v: "-" if v is None else (f"{v:.1f}" if isinstance(v, float) else str(v))
    print("label\tphase\t" + "\t".join(keys) + "\tcenter_rgb\tfrom->to")
    for r in rows:
        print(f"{r['label']}\t{r['phase']}\t" + "\t".join(fmt(r.get(k)) for k in keys)
              + f"\t{r.get('center_rgb')}\t{r.get('from')}->{r.get('to')}")
    if out_csv:
        with open(out_csv, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=["label", "phase"] + keys + ["motion_ms", "updates", "p50_ms", "center_rgb", "from", "to"],
                               extrasaction="ignore")
            w.writeheader(); w.writerows(rows)
    return rows


if __name__ == "__main__":
    a = sys.argv[1:]
    out = None
    if "--csv" in a:
        i = a.index("--csv"); out = a[i + 1]; del a[i:i + 2]
    main(a, out)

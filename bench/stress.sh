#!/bin/zsh
# usage: bench/stress.sh <cycles>   enter/exit cycles against Dia's bench tab: normal, rapid and interrupted
# (Esc during the enter transition, f again during the exit). Afterwards checks for crash reports, a window left in
# fullscreen or invisible, and leftover overlay windows. Dia must be showing bench/page and be frontmost.
set -uo pipefail
cd "${0:A:h}/.."
# Never play sound: a Mac that plays audio takes the user's AirPods from their other devices. Every clip must be
# silent (bench/media/make-media.sh), and no YouTube (a watch page can't be muted from outside).
for f in bench/media/out/*.mp4; do
  [[ -n $(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$f") ]] && { echo "refusing: $f has an audio track; rebuild it with bench/media/make-media.sh"; exit 1; }
done
export FSCAP_APP=company.thebrowser.dia FSCAP_TITLE="bench "   # input only while the bench tab is the focused one
N=${1:-100}
crashes_before=$(ls ~/Library/Logs/DiagnosticReports/Dia-*.ips 2>/dev/null | wc -l)
for i in $(seq 1 $N); do
  case $(( i % 5 )) in
    4) build/fscap key f; sleep 1.6; build/fscap key cmd+ctrl+f; sleep 1.8 ;;           # window leaves first
    0) build/fscap key f; sleep 1.6; build/fscap key esc; sleep 1.6 ;;                  # normal
    1) build/fscap key f; sleep 0.9; build/fscap key esc; sleep 0.9 ;;                  # rapid
    2) build/fscap key f; sleep 0.25; build/fscap key esc; sleep 1.6 ;;                 # Esc mid-enter
    3) build/fscap key f; sleep 1.6; build/fscap key esc; sleep 0.25; build/fscap key f; sleep 1.6; build/fscap key esc; sleep 1.6 ;;  # re-enter mid-exit
  esac || { echo "input refused at cycle $i"; break; }
done
sleep 2
crashes_after=$(ls ~/Library/Logs/DiagnosticReports/Dia-*.ips 2>/dev/null | wc -l)
echo "cycles=$N new_crash_reports=$(( crashes_after - crashes_before ))"
log=~/Library/Logs/FluidFullscreen/tweak.log
echo "tweak log: $(grep -c 'teardown (entered)' $log) entered, $(grep -c 'teardown (exited)' $log) exited, $(grep -c 'watchdog' $log) watchdog, $(grep -c 'cancel' $log) cancelled, $(grep -c 'queued' $log) queued"
pgrep -x Dia >/dev/null && echo "Dia running" || echo "Dia NOT running"
osascript -e 'tell application "System Events" to tell process "Dia" to get {value of attribute "AXFullScreen" of window 1, position of window 1, size of window 1}'
osascript -e 'tell application "System Events" to tell process "Dia" to get name of window 1'
# Dia's main window only (a full-screen capture would record whatever else is on the desktop).
wid=$(swift -e 'import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
if let w = list.first(where: { $0[kCGWindowOwnerName as String] as? String == "Dia" && $0[kCGWindowLayer as String] as? Int == 0 }) { print(w[kCGWindowNumber as String]!) }' 2>/dev/null)
[[ -n $wid ]] && screencapture -x -o -t jpg -l "$wid" results/stress-end.jpg 2>/dev/null
# On-screen windows owned by Dia: the overlay is borderless with no title; none should remain.
swift -e 'import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerName as String] as? String) == "Dia" {
  let b = w[kCGWindowBounds as String] as! [String: Any]
  print("window layer=\(w[kCGWindowLayer as String]!) alpha=\(w[kCGWindowAlpha as String]!) name=\(w[kCGWindowName as String] ?? "") bounds=\(b)")
}' 2>/dev/null

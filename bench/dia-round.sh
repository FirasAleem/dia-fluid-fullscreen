#!/bin/zsh
# usage: bench/dia-round.sh <tag> <runs>   waits for 90 s of idle, relaunches Dia (to load the current tweak build),
# opens the bench page and runs enter/exit captures labelled dia-<tag>-<build>-<n>, with the tweak's log on.
# Another page: PAGE=<url> TITLE=<text in its tab title> KEY=<fscap key, e.g. dblclick:x,y> CLICK="x y" (a focus click
# that must not land on the video) PLAY=none. The click-to-play check runs only on the bench page. STOCK=1: tweak off.
set -uo pipefail
cd "${0:A:h}/.."
# Never play sound: a Mac that plays audio takes the user's AirPods from their other devices. Every clip must be
# silent (bench/media/make-media.sh), and no YouTube (a watch page can't be muted from outside).
for f in bench/media/out/*.mp4; do
  [[ -n $(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$f") ]] && { echo "refusing: $f has an audio track; rebuild it with bench/media/make-media.sh"; exit 1; }
done
[[ ${PAGE:-} == *yt.html* || ${PAGE:-} == *youtube* ]] && { echo "refusing: YouTube plays sound"; exit 1; }
# the bench page over http (a file:// page's video counts as cross-origin, so canvas reads are refused)
curl -s -o /dev/null http://127.0.0.1:8765/page/index.html || (cd bench && nohup python3 -m http.server 8765 --bind 127.0.0.1 >/dev/null 2>&1 &); sleep 0.5
TAG=$1 RUNS=${2:-5}
idle() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {printf "%d", $NF/1e9; exit}'; }
while ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes' || (( $(idle) < ${IDLE:-90} )); do sleep 10; done
pgrep caffeinate >/dev/null || (nohup caffeinate -d -i >/dev/null 2>&1 &)
defaults write com.diapatches fluidFullscreenDiagnostics -bool YES
osascript -e 'tell application id "company.thebrowser.dia" to quit' 2>/dev/null
for i in $(seq 1 40); do pgrep -x Dia >/dev/null || break; sleep 0.5; done; sleep 1
"$HOME/Library/Application Support/DiaPatches/bin/diatweaks" $([[ -n ${STOCK:-} ]] && echo off || echo on) fluidFullscreen >/dev/null 2>&1   # the build under test (STOCK=1: Dia's own)
open -b company.thebrowser.dia; sleep 14
# Dia reopens a window that quit in macOS fullscreen as fullscreen; a page's fullscreen is then no Space change at all.
[[ $(osascript -e 'tell application "System Events" to tell process "Dia" to get value of attribute "AXFullScreen" of window 1' 2>/dev/null) == true ]] &&
  { echo "Dia's window was in macOS fullscreen: taking it out"; osascript -e 'tell application "System Events" to tell process "Dia" to set value of attribute "AXFullScreen" of window 1 to false'; sleep 3; }
open -a Dia "${PAGE:-file://$PWD/bench/page/http.html}"; sleep 4
export FSCAP_APP=company.thebrowser.dia FSCAP_TITLE="${TITLE:-bench }"   # input only while the test tab is the focused one
bench/isolate.sh hide Dia; open -b company.thebrowser.dia; sleep 1
: > ~/Library/Logs/FluidFullscreen/tweak.log
for n in $(seq 1 $RUNS); do
  # one recording per round (first run), for a look at the frames; the measurements need none
  MOVIE=$( (( n == 1 )) && echo 1 ) CLICK="${CLICK:-1200 1000}" PLACE="0 427 1400 690" bench/trial.sh company.thebrowser.dia dia-$TAG-$(sw_vers -buildVersion)-$n landscape-60 2>&1 | tail -1
done
# Click to play (no fullscreen) must not freeze: the video starts paused and a click on it plays it mid-capture.
dims=$(ffprobe -v error -select_streams v -show_entries stream=width,height -of csv=s=x:p=0 bench/media/out/landscape-60.mp4)
[[ -z ${PAGE:-} ]] && for n in 1 2 3; do
  build/fscap key k; sleep 1
  build/fscap run --key x --then x --pre 0.3 --gap 0.2 --post 2.5 --clip $dims --label dia-$TAG-live-$n --json results/raw/dia-$TAG-live-$n.json &
  sleep 0.6; build/fscap click 646 677; wait
done
[[ ${PAUSE:-k} != none ]] && build/fscap key ${PAUSE:-k}
build/fscap key cmd+w   # close the test tab (refused unless it is the focused one)
cp ~/Library/Logs/FluidFullscreen/tweak.log results/probe/tweak-$TAG.log 2>/dev/null
R=(results/raw/dia-$TAG-$(sw_vers -buildVersion)-*.json(n))
[[ -z ${PAGE:-} ]] && echo "== click to play (must not freeze)" && bench/live.py results/raw/dia-$TAG-live-*.json
echo "== wrong frames"; bench/enterbad.py $R | tail -1; bench/exitbad.py $R | tail -1
echo "== motion (longest still frame inside the zoom, ms)"; bench/motion.py $R | awk -F'\t' '{split($5,a,"="); m[$2]=m[$2]" "a[2]} END{for(k in m) print k":"m[k]}'
echo "== where the time goes"; bench/latency.py $TAG
echo "== video hold (ms, runs that were playing)"; python3 bench/analyze.py $R | awk -F'\t' 'NR>1 && $3=="True"{s[$2]=s[$2]" "int($8)} END{for(k in s) print k":"s[k]}'
# FRAMES=<dir>: keep three stills of the recorded run (zoom, fullscreen, exit) before the recording goes
[[ -n ${FRAMES:-} ]] && for t in 1.0 2.4 4.6; do ffmpeg -hide_banner -loglevel error -y -ss $t -i results/movies/dia-$TAG-$(sw_vers -buildVersion)-1.mov -frames:v 1 -vf scale=1400:-1 $FRAMES/$TAG-$t.jpg; done
rm -f results/movies/dia-$TAG-*.mov

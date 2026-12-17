#!/bin/zsh
# usage: bench/batch.sh <runs> <target…>   e.g. bench/batch.sh 5 dia arc safari chrome ref:transform qt iina mpv
# Waits until the user has left the Mac idle for IDLE seconds (default 90), then runs <runs> enter/exit
# captures per target. Labels: <target>-<os build>-<n>. Every key goes through fscap's frontmost guard.
set -uo pipefail
cd "${0:A:h}/.."
RUNS=$1; shift
BUILD=$(sw_vers -buildVersion)
PAGE="file://$PWD/bench/page/index.html"
CLIP=${CLIP:-landscape-60}
idle() { ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {printf "%d", $NF/1e9; exit}'; }
locked() { ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; }
wait_idle() {
  while locked || (( $(idle) < ${IDLE:-90} )); do sleep 10; done
}
run() { # target bundle n
  MOVIE=${MOVIE:-1} bench/trial.sh $2 $1${TAG:-}-$BUILD-$3 $CLIP || echo "trial $1 $3 failed"
}
for target in "$@"; do
  wait_idle
  case $target in
    dia)    open -a Dia "$PAGE?v=$CLIP&w=800"; sleep 3
            for n in $(seq $RUNS); do CLICK="1300 900" run dia company.thebrowser.dia $n; done ;;
    arc)    open -a Arc "$PAGE?v=$CLIP&w=800"; sleep 4
            for n in $(seq $RUNS); do CLICK="1300 900" run arc company.thebrowser.Browser $n; done ;;
    safari) open -a Safari "$PAGE?v=$CLIP&w=800"; sleep 3
            for n in $(seq $RUNS); do CLICK="1300 900" run safari com.apple.Safari $n; done ;;
    chrome) pgrep -f "prof-chrome" >/dev/null || open -na "Google Chrome" --args --user-data-dir="${TMPDIR:-/tmp}/fluid-prof-chrome" --no-first-run --no-default-browser-check "$PAGE?v=$CLIP&w=800"; sleep 4
            for n in $(seq $RUNS); do CLICK="1300 900" run chrome com.google.Chrome $n; done ;;
    ref:*)  mode=${target#ref:}
            open -n build/FluidRef.app --args $mode --clip $PWD/bench/media/out/$CLIP.mp4 ${=REFARGS:-}; sleep 2
            for n in $(seq $RUNS); do run ref-$mode${REFTAG:-} dev.fluidfullscreen.refapp $n; done
            FSCAP_APP=dev.fluidfullscreen.refapp build/fscap key q ;;
    qt)     open -a "QuickTime Player" bench/media/out/$CLIP.mp4; sleep 3
            for n in $(seq $RUNS); do PLACE="160 120 960 560" PLAY=space PAUSE=space KEY=cmd+ctrl+f EXIT=cmd+ctrl+f run qt com.apple.QuickTimePlayerX $n; done ;;
    iina)   open -a IINA bench/media/out/$CLIP.mp4; sleep 3
            for n in $(seq $RUNS); do PLACE="160 120 960 540" PLAY=none PAUSE=none KEY=cmd+ctrl+f EXIT=cmd+ctrl+f run iina com.colliderli.iina $n; done ;;
    *)      echo "unknown target $target" ;;
  esac
done
echo "batch done"

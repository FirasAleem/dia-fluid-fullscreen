#!/bin/zsh
# usage: bench/trial.sh <bundle-id> <label> [clip] [extra fscap args…]
# Activates the app (which must already show bench/page with the clip loaded), places its window, starts
# playback, then records enter (f) and exit (esc) in one capture. Input is refused unless the app is in front.
set -euo pipefail
cd "${0:A:h}/.."
APP=$1 LABEL=$2 CLIP=${3:-landscape-60}; shift 3 || shift $#
export FSCAP_APP=$APP
open -b $APP
for i in {1..30}; do
  [[ $(osascript -e 'tell application "System Events" to get bundle identifier of first process whose frontmost is true') == $APP ]] && break
  sleep 0.2
done
build/fscap place $APP ${=PLACE:-160 120 1400 860}
sleep 0.8
[[ -n ${CLICK:-} ]] && build/fscap click ${=CLICK} && sleep 0.3
[[ ${PLAY:-p} != none ]] && build/fscap key ${PLAY:-p} && sleep 1.2
mkdir -p results/raw results/movies
dims=$(ffprobe -v error -select_streams v -show_entries stream=width,height -of csv=s=x:p=0 bench/media/out/$CLIP.mp4)
build/fscap run --key ${KEY:-f} --then ${EXIT:-esc} --gap ${GAP:-2.5} --post ${POST:-2.0} --clip $dims \
  --label $LABEL --json results/raw/$LABEL.json ${=MOVIE:+--movie results/movies/$LABEL.mov} "$@"
[[ ${PAUSE:-k} != none ]] && build/fscap key ${PAUSE:-k} || true   # pause again

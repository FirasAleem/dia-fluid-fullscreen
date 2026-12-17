#!/bin/zsh
# usage: bench/sheet.sh <label> <from-s> <to-s> [cols]   contact sheet of results/movies/<label>.mov, times
# relative to the first key press (as in the JSON), every captured frame, written to results/sheets/.
set -euo pipefail
cd "${0:A:h}/.."
L=$1 A=$2 B=$3 C=${4:-8}
off=$(python3 -c "import json;print(json.load(open('results/raw/$L.json'))['samples'][0]['t'])")
a=$(python3 -c "print(max(0,$A-($off)))"); b=$(python3 -c "print($B-($off))")
mkdir -p results/sheets
n=$(ffprobe -v error -count_frames -select_streams v -read_intervals "$a%$b" -show_entries stream=nb_read_frames -of csv=p=0 results/movies/$L.mov)
rows=$(( (n + C - 1) / C ))
ffmpeg -hide_banner -loglevel error -y -ss $a -to $b -i results/movies/$L.mov \
  -vf "scale=432:-1,drawbox=c=red@0:t=0,tile=${C}x${rows}:padding=4:color=white" -frames:v 1 -fps_mode passthrough \
  results/sheets/$L-$A-$B.jpg
echo results/sheets/$L-$A-$B.jpg

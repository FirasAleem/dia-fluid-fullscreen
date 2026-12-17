#!/bin/zsh
# Builds the benchmark clips into bench/media/out/. Re-run to regenerate; outputs are git-ignored.
# The clips are silent (no audio track): a Mac that plays sound takes the user's AirPods from their other devices.
set -euo pipefail
cd "${0:A:h}"
mkdir -p out
swiftc -O gen.swift -o out/gen
SECS=${SECS:-30}
make_clip() { # name w h fps
  local name=$1 w=$2 h=$3 fps=$4
  [[ -f out/$name.mp4 ]] && return
  ./out/gen $w $h $fps $SECS |
    ffmpeg -hide_banner -loglevel error -y -f rawvideo -pix_fmt bgra -s ${w}x$h -r $fps -i - \
      -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p -g $fps -an \
      -movflags +faststart out/$name.mp4
  echo "built $name"
}
make_clip landscape-24 1920 1080 24
make_clip landscape-30 1920 1080 30
make_clip landscape-60 1920 1080 60
make_clip landscape-120 1920 1080 120
make_clip portrait-30 1080 1920 30
make_clip square-30 1080 1080 30
make_clip ultrawide-30 2560 1080 30
# 3 min of the 60 fps clip for the bare-video-page and local-file rounds (a bare video page does not loop)
[[ -f out/landscape-60-long.mp4 ]] || ffmpeg -hide_banner -loglevel error -y -stream_loop 5 -i out/landscape-60.mp4 -c copy -movflags +faststart out/landscape-60-long.mp4

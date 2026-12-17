#!/bin/zsh
# usage: bench/isolate.sh hide [keep-app] | show   hides the apps that can show the magenta-bordered clip (bench pages,
# players) except the app under test; `show` makes them visible again.
# Only visibility changes; nothing is closed.
for app in Dia Arc Safari "Google Chrome" "QuickTime Player" IINA FluidRef; do
  [[ $app == ${2:-} ]] && continue
  osascript -e "tell application \"System Events\" to if exists process \"$app\" then set visible of process \"$app\" to $([[ $1 == hide ]] && echo false || echo true)" 2>/dev/null
done

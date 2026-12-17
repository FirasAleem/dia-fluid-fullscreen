#!/bin/zsh
# Builds dist/FluidFullscreen.zip: the tweak folder, as `diatweaks local add` and Settings → Add Tweak… expect.
set -euo pipefail
cd "${0:A:h}/.."
rm -f dist/FluidFullscreen.zip
mkdir -p dist
(cd tweak && zip -qr ../dist/FluidFullscreen.zip FluidFullscreen -x '*.DS_Store')
unzip -l dist/FluidFullscreen.zip

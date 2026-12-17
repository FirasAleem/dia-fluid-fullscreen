#!/bin/zsh
# Copies what the public repository ships into its checkout (default ../dia-fluid-fullscreen). An allowlist: a file
# not named here never goes public. Older raw captures, local logs, recordings and screenshots stay in this repo.
#   scripts/export-public.sh [dest]
set -euo pipefail
cd "${0:A:h}/.."
dest=${1:-../dia-fluid-fullscreen}
[[ -d $dest/.git ]] || { echo "no git checkout at $dest" >&2; exit 1; }

files=(AGENTS.md CLAUDE.md LICENSE README.md CHANGELOG.md PLAN.md BENCHMARKS.md COMPATIBILITY.md DESIGN.md RESEARCH.md
       REVERSE_ENGINEERING.md UPSTREAM.md .gitignore results/summary-26C62.md results/*.csv results/*.tsv)
dirs=(bench docs probe refapp reports scripts tests tweak)
raw=(fin2 findoc2 finfile2 ytc yta fin60 fix5 fix7 stock1 stockfile1)   # the 0.5 rounds BENCHMARKS.md cites

for d in $dirs; do rsync -a --delete --delete-excluded --exclude .DS_Store --exclude '.impeccable/' --exclude '__pycache__/' --exclude 'media/out/' "$d/" "$dest/$d/"; done
rsync -a --relative $files "$dest/"
mkdir -p "$dest/results/raw"
rsync -a --delete --include '*/' $(for t in $raw; do echo --include "dia-$t-26C62-*.json"; done) --exclude '*' results/raw/ "$dest/results/raw/"

# Nothing personal may leave: stop on anything that looks like it.
if grep -rIl -i -E 'gmail|@icloud|/Users/[a-z]|scratchpad|claude-501' "$dest" --exclude-dir=.git --exclude=export-public.sh; then
    echo "export stopped: the files above look personal" >&2; exit 1
fi
if find "$dest" -path "$dest/.git" -prune -o \( -iname '*.jpg' -o -iname '*.png' -o -iname '*.mov' -o -iname '*.mp4' -o -iname '*.heic' \) -print | grep .; then
    echo "export stopped: screenshots or recordings above" >&2; exit 1
fi
echo "exported to $dest"

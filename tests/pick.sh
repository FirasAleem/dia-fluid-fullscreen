#!/bin/sh
# Checks the page-side video picker (FFPickJS) in headless Chrome: which video or embed a click picks.
# usage: tests/pick.sh   (needs Google Chrome; uses a throwaway profile)
cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
python3 - "$tmp/run.html" <<'PY' || exit 1
import json, re, sys
s = open('tweak/FluidFullscreen/FluidFullscreen.m').read()
i = s.index('static NSString *FFPickJS')
body = s[s.index('stringWithFormat:@"const P=', i) + len('stringWithFormat:@'):s.index('", p];', i) + 1]
js = ''.join(re.findall(r'"((?:[^"\\]|\\.)*)"', body)).replace('%@', 'P0') + "return t?(t.id||t.tagName):null;"
open(sys.argv[1], 'w').write(open('tests/pick.html').read().replace('SCRIPT', json.dumps(js)))
PY
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --user-data-dir="$tmp/profile" \
    --window-size=1200,900 --dump-dom "file://$tmp/run.html" 2>/dev/null |
    python3 -c "import sys,re,html; d=sys.stdin.read(); m=re.search(r'data-out=\"([^\"]*)\"',d); print(html.unescape(m.group(1)) if m else 'no result'); sys.exit(0 if '<title>PASS</title>' in d else 1)"

#!/bin/bash
# Records demo videos of the editor page: each scenario in
# scripts/demo/scenarios becomes build/demo/NAME.mp4 and NAME.gif, with its
# frames kept in build/demo/frames/NAME for checking.
#
#   scripts/demo/record.sh agent-highlights [more...]
#   THEME=dark scripts/demo/record.sh agent-highlights
#
# The page is the one bundled in build/iamdee.app, rebuilt first (APP= to
# record another build as it is), run in headless Chrome (CHROME= for another binary) rather than in
# the app's window, which macOS will not let a script record. Needs bun, and
# ImageMagick for the GIF.
set -euo pipefail
cd "$(dirname "$0")/../.."

(( $# > 0 )) || { echo "usage: $0 SCENARIO..." >&2; exit 1; }
if [[ -n "${APP:-}" ]]; then
  app="$APP"
else
  scripts/build.sh
  app="build/iamdee.app"
fi
out="build/demo"
mkdir -p "$out"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The page loads its code from the app's iamdee: scheme; served over http
# here, it loads the same files by relative URL.
stage="$work/page"
cp -R "$app/Contents/Resources/web" "$stage"
sed -i '' 's#iamdee://app/#./#g' "$stage"/*.js
cp scripts/demo/demo.html "$stage/demo.html"

for name in "$@"; do
  scenario="scripts/demo/scenarios/$name.ts"
  [[ -f "$scenario" ]] || { echo "No scenario at $scenario" >&2; exit 1; }
  echo "==> Recording $name"
  frames="$out/frames/$name"
  rm -rf "$frames"
  bun scripts/demo/drive.ts "$scenario" "$stage" "$frames"
  swift scripts/demo/encode.swift "$frames" "$out/$name.mp4"
  # The GIF at 1x, each frame's delay in hundredths of a second.
  args=()
  while IFS=$'\t' read -r file ms; do
    args+=(-delay "$(( ms < 20 ? 2 : (ms + 5) / 10 ))" "$frames/$file")
  done < <(bun -e "for (const f of await Bun.file('$frames/frames.json').json()) console.log(f.file + '\t' + f.ms)")
  magick "${args[@]}" -resize 50% -loop 0 -layers Optimize "$out/$name.gif"
  echo "==> $out/$name.mp4, $out/$name.gif"
done

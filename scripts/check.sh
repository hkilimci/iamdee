#!/bin/bash
# Runs every check: the editor's type check and unit tests, the Swift core's
# tests, then the built app against the real WebKit page (round trip,
# normalization, and the document self-test).
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> Editor type check and unit tests"
(cd web && bun run --silent typecheck && bun test)

echo "==> Core unit tests"
swift test --quiet

[[ -x build/iamdee.app/Contents/MacOS/iamdee ]] || scripts/build.sh
bin=build/iamdee.app/Contents/MacOS/iamdee
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cp web/test/sample.md "$tmp/sample.md"

echo "==> Untouched documents round-trip byte for byte"
# Also in UTF-16, and with CRLF and mixed line endings.
iconv -f UTF-8 -t UTF-16 web/test/sample.md > "$tmp/utf16.md"
awk '{ printf "%s\r\n", $0 }' web/test/sample.md > "$tmp/crlf.md"
awk '{ printf "%s%s", $0, (NR % 3 ? "\r\n" : "\n") }' web/test/sample.md > "$tmp/mixed.md"
for file in sample utf16 crlf mixed; do
  "$bin" --roundtrip "$tmp/$file.md" > "$tmp/roundtrip.md"
  cmp "$tmp/$file.md" "$tmp/roundtrip.md"
done

echo "==> Serialization is stable"
"$bin" --normalize "$tmp/sample.md" > "$tmp/once.md"
"$bin" --normalize "$tmp/once.md" > "$tmp/twice.md"
cmp "$tmp/once.md" "$tmp/twice.md"

echo "==> Document self-test"
"$bin" --selftest "$tmp/sample.md"

echo "==> All checks passed"

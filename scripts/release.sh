#!/bin/bash
# Publishes the version in Resources/Info.plist: runs every check, builds a
# universal app, tags it, attaches the zipped app to a GitHub release, and
# updates the cask when HOMEBREW_TAP is set.
#
#   scripts/release.sh                 publish
#   DRY_RUN=1 scripts/release.sh       build and write the cask, publish nothing
#   HOMEBREW_TAP=owner/homebrew-tap  update that tap after publishing
#   NOTES=notes.md scripts/release.sh  release notes from a file
#   DEMOS="a b" scripts/release.sh     record scripts/demo/scenarios/{a,b}.ts
#                                      from the release build and attach them
#
# The app is signed ad hoc, not with a Developer ID, so the cask removes the
# quarantine flag after installing; otherwise Gatekeeper refuses to open it.
set -euo pipefail
cd "$(dirname "$0")/.."

repo="hkilimci/iamdee"
tap="${HOMEBREW_TAP:-}"
version="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)"
tag="v$version"
out="build/release"
zip="$out/iamdee-$version.zip"
publish() { [[ -z "${DRY_RUN:-}" ]]; }

if publish; then
  [[ "$(git branch --show-current)" == main ]] || { echo "Release from main." >&2; exit 1; }
  [[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first." >&2; exit 1; }
  if git rev-parse -q --verify "refs/tags/$tag" >/dev/null || git ls-remote --exit-code --tags origin "$tag" >/dev/null; then
    echo "$tag already exists. Bump CFBundleShortVersionString in Resources/Info.plist." >&2
    exit 1
  fi
fi

echo "==> Releasing iamdee $version"
make check

rm -rf "$out"
OUT="$out" UNIVERSAL=1 scripts/build.sh
for cpu in arm64 x86_64; do
  lipo "$out/iamdee.app/Contents/MacOS/iamdee" -verify_arch "$cpu"
  lipo "$out/iamdee.app/Contents/PlugIns/IamdeeQuickLook.appex/Contents/MacOS/IamdeeQuickLook" -verify_arch "$cpu"
done

echo "==> Smoke-testing the release build"
sample="$(mktemp -d)/sample.md"
cp web/test/sample.md "$sample"
"$out/iamdee.app/Contents/MacOS/iamdee" --roundtrip "$sample" | cmp - "$sample"

demos=()
if [[ -n "${DEMOS:-}" ]]; then
  # Recorded before anything is published, so a broken demo stops the release.
  read -ra names <<< "$DEMOS"
  APP="$out/iamdee.app" scripts/demo/record.sh "${names[@]}"
  for name in "${names[@]}"; do demos+=("build/demo/$name.mp4" "build/demo/$name.gif"); done
else
  echo "==> No DEMOS given: releasing without demo videos"
fi

ditto -c -k --keepParent "$out/iamdee.app" "$zip"
sha="$(shasum -a 256 "$zip" | cut -d' ' -f1)"
echo "==> $zip ($sha)"

cask="$out/iamdee.rb"
cat > "$cask" <<EOF
cask "iamdee" do
  version "$version"
  sha256 "$sha"

  url "https://github.com/$repo/releases/download/v#{version}/iamdee-#{version}.zip"
  name "iamdee"
  desc "WYSIWYG markdown editor that saves plain markdown"
  homepage "https://github.com/hkilimci/iamdee"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "iamdee.app"

  # Signed ad hoc rather than with a Developer ID, so Gatekeeper would refuse
  # to open the downloaded app.
  postflight_steps do
    run "/usr/bin/xattr",
        args:           ["-dr", "com.apple.quarantine", "{{appdir}}/iamdee.app"],
        writable_paths: ["iamdee.app"],
        writable_base:  :appdir
  end

  zap trash: [
    "~/Library/Caches/com.hkilimci.iamdee",
    "~/Library/Preferences/com.hkilimci.iamdee.plist",
    "~/Library/Saved Application State/com.hkilimci.iamdee.savedState",
    "~/Library/WebKit/com.hkilimci.iamdee",
  ]
end
EOF

if ! publish; then
  echo "==> Dry run: built $zip and $cask${demos[*]:+, recorded ${demos[*]}}, published nothing"
  exit 0
fi

echo "==> Tagging $tag"
git tag -a "$tag" -m "iamdee $version"
git push origin main "$tag"

echo "==> Creating the GitHub release"
notes=(--generate-notes)
[[ -n "${NOTES:-}" ]] && notes=(--notes-file "$NOTES")
gh release create "$tag" "$zip" ${demos[@]+"${demos[@]}"} --repo "$repo" --title "iamdee $version" --verify-tag "${notes[@]}"

if [[ -n "$tap" ]]; then
  echo "==> Updating the cask in $tap"
  checkout="$(mktemp -d)/tap"
  gh repo clone "$tap" "$checkout" -- --quiet --depth 1
  mkdir -p "$checkout/Casks"
  cp "$cask" "$checkout/Casks/iamdee.rb"
  git -C "$checkout" add Casks/iamdee.rb
  git -C "$checkout" commit --quiet -m "iamdee $version"
  git -C "$checkout" push --quiet
fi

echo "==> Released iamdee $version"

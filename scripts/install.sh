#!/bin/bash
# Installs iamdee into ~/Applications and registers it with Launch Services,
# so `open -a iamdee FILE` finds it.
set -euo pipefail
cd "$(dirname "$0")/.."

dest="${DEST:-$HOME/Applications}"
[[ -d build/iamdee.app ]] || scripts/build.sh

mkdir -p "$dest"
rm -rf "$dest/iamdee.app"
cp -R build/iamdee.app "$dest/iamdee.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest/iamdee.app"
echo "==> Installed $dest/iamdee.app"

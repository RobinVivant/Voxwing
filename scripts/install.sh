#!/bin/bash
# Install only an already verified build. Keep the previous app for rollback.
set -euo pipefail
cd "$(dirname "$0")/.."
target="${VOXWING_APPLICATIONS:-/Applications}"
[[ -d "$target" && -w "$target" ]] || { echo "Set VOXWING_APPLICATIONS to a writable Applications directory." >&2; exit 1; }
[[ -d dist/Voxwing.app ]] || scripts/build.sh
scripts/verify-bundle.sh dist/Voxwing.app
dest="$target/Voxwing.app"
if [[ -e "$dest" || "${VOXWING_NO_OPEN:-0}" != 1 ]] && pgrep -x Voxwing >/dev/null; then
    echo "Finish any recording and quit Voxwing before replacing it." >&2
    exit 1
fi
if [[ -e "$dest" || -L "$dest" ]]; then
    [[ ! -L "$dest" && "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" == com.robinvivant.Voxwing ]] || {
        echo "The target is not a Voxwing app. Leaving it unchanged." >&2; exit 1
    }
fi
temp="$(mktemp -d "$target/.voxwing-install.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
ditto dist/Voxwing.app "$temp/Voxwing.app"
scripts/verify-bundle.sh "$temp/Voxwing.app"
if [[ -d "$dest" ]]; then
    backup="$(mktemp -d "$PWD/.build/previous.XXXXXXXX")/Voxwing.app"
    mv "$dest" "$backup"
    echo "Previous app saved in $backup"
fi
if ! mv "$temp/Voxwing.app" "$dest"; then
    if [[ -n "${backup:-}" && ! -e "$dest" ]]; then mv "$backup" "$dest"; fi
    exit 1
fi
codesign --verify --deep --strict "$dest"
echo "Installed $dest"
if [[ "${VOXWING_NO_OPEN:-0}" != 1 ]]; then
    env -i HOME="$HOME" USER="$USER" LOGNAME="$LOGNAME" PATH=/usr/bin:/bin /usr/bin/open -a "$dest"
fi

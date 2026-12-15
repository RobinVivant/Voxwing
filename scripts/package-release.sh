#!/bin/bash
# Finish a notarized Developer ID archive locally. Publishing is a separate step.
set -euo pipefail
[[ $# == 1 && -d "$1" && ( "$1" == *.xcarchive || "$1" == */Voxwing.app || "$1" == Voxwing.app ) ]] || {
    echo 'Usage: scripts/package-release.sh path/to/Voxwing.xcarchive or path/to/notarized/Voxwing.app' >&2
    exit 1
}
source_path="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/.."
command -v dmgbuild >/dev/null || { echo "Install dmgbuild in a virtual environment." >&2; exit 1; }
mkdir -p .build dist
stage="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

# Export the specific submission from this archive. A pending or rejected
# submission fails here, before creating any distribution files.
if [[ "$source_path" == *.xcarchive ]]; then
    xcodebuild -exportNotarizedApp -archivePath "$source_path" -exportPath "$stage/export" -allowProvisioningUpdates
    source_path="$stage/export/Voxwing.app"
fi
app="$stage/Voxwing.app"
ditto --noextattr --norsrc "$source_path" "$app"
chmod -R u+rwX,go+rX,go-w "$app"
for target in "$app" "$app/Contents/MacOS/voxwing-mcp"; do
    codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$target"
done
scripts/verify-bundle.sh "$app"
xcrun stapler validate "$app"
syspolicy_check distribution "$app"
spctl --assess --type execute "$app"

version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Invalid release version.' >&2; exit 1; }
destination="$PWD/dist/release-$version"
[[ ! -e "$destination" && ! -L "$destination" ]] || { echo "Already exists: $destination" >&2; exit 1; }
name="Voxwing-$version-macOS-arm64"
out="$stage/files"
mkdir "$out"
ditto -c -k --noextattr --norsrc --keepParent "$app" "$out/$name.zip"
VOXWING_RELEASE_APP="$app" dmgbuild -s scripts/dmg-settings.py Voxwing "$out/$name.dmg"
hdiutil verify "$out/$name.dmg"

# Read the actual artifacts back before producing checksums. Mount read-only.
ditto -x -k "$out/$name.zip" "$stage/unpacked"
check_copy() {
    diff -qr "$app" "$1"
    codesign --verify --deep --strict "$1"
    xcrun stapler validate "$1"
    spctl --assess --type execute "$1"
}
check_copy "$stage/unpacked/Voxwing.app"
mount="$stage/mount"
hdiutil attach -nobrowse -readonly -mountpoint "$mount" "$out/$name.dmg"
trap 'hdiutil detach "$mount" && rm -rf "$stage"' EXIT
[[ "$(readlink "$mount/Applications")" == /Applications ]]
check_copy "$mount/Voxwing.app"
hdiutil detach "$mount"
trap 'rm -rf "$stage"' EXIT
(cd "$out" && shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)
mv "$out" "$destination"
echo "Verified release files in $destination"

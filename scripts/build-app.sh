#!/bin/bash
# Builds build/Orbit.app with the menu bar app inside it.
# Signing is ad-hoc by default and never touches your keychain. To use a certificate, which keeps
# Full Disk Access across rebuilds: ORBIT_SIGN_IDENTITY="Apple Development: ..." scripts/build-app.sh
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
identity="${ORBIT_SIGN_IDENTITY:--}"
jobs="${ORBIT_JOBS:-4}"
work="$(mktemp -d "${TMPDIR:-/tmp}/orbit-build.XXXXXX")"
trap 'rm -rf "$work"' EXIT

echo "Building"
for product in Orbit OrbitMenu; do
  swift build --package-path "$root/App" -c release -j "$jobs" --product "$product"
done
bin="$(swift build --package-path "$root/App" -c release --show-bin-path)"

echo "Drawing the icon"
swiftc -O "$root/scripts/make-icon.swift" -o "$work/make-icon"
"$work/make-icon" "$work/Orbit.iconset"
iconutil --convert icns --output "$work/Orbit.icns" "$work/Orbit.iconset"

echo "Assembling"
app="$work/Orbit.app"
menu="$app/Contents/Library/LoginItems/OrbitMenu.app"
assemble() { # bundle, executable
  mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
  cp "$bin/$2" "$1/Contents/MacOS/$2"
  strip -x "$1/Contents/MacOS/$2"
  cp "$root/App/Resources/$2-Info.plist" "$1/Contents/Info.plist"
  cp "$work/Orbit.icns" "$1/Contents/Resources/Orbit.icns"
  printf 'APPL????' > "$1/Contents/PkgInfo"
  plutil -lint -s "$1/Contents/Info.plist"
}
assemble "$app" Orbit
assemble "$menu" OrbitMenu
xattr -cr "$app"

echo "Signing"
# From the inside out, because the outer signature covers the inner app.
# The hardened runtime is on in every build, so that a test build behaves like a released one. It blocks
# control of other apps unless the entitlement allows it; Orbit needs that for Finder.
# ORBIT_TIMESTAMP=1 asks Apple's server for a signed time, which notarization requires.
stamp="--timestamp=none"
if [[ "${ORBIT_TIMESTAMP:-}" == 1 ]]; then stamp="--timestamp"; fi
codesign --force --sign "$identity" --options runtime "$stamp" "$menu"
codesign --force --sign "$identity" --options runtime "$stamp" \
  --entitlements "$root/App/Resources/Orbit.entitlements" "$app"
codesign --verify --deep --strict "$app"

# Replace the previous build only after everything above worked.
mkdir -p "$root/build"
rm -rf "$root/build/Orbit.app"
ditto "$app" "$root/build/Orbit.app"
codesign --verify --deep --strict "$root/build/Orbit.app"
echo "Ready: $root/build/Orbit.app"

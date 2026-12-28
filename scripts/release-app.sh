#!/bin/bash
# Makes build/Orbit-<version>.zip for a GitHub release: builds, signs, notarizes and checks the app.
# Needs a Developer ID certificate, and a login saved once in your keychain with your own hands:
#   xcrun notarytool store-credentials orbit-notary
# Then: ORBIT_SIGN_IDENTITY="..." scripts/release-app.sh
# The app is uploaded to Apple for the check. Nothing is published.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
profile="${ORBIT_NOTARY_PROFILE:-orbit-notary}"
if [[ -z "${ORBIT_SIGN_IDENTITY:-}" || "$ORBIT_SIGN_IDENTITY" == "-" ]]; then
  echo "Set ORBIT_SIGN_IDENTITY to a Developer ID Application certificate." >&2; exit 1
fi
if ! xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1; then
  echo "Apple did not accept the saved login \"$profile\", or there is none. To save it, run:" >&2
  echo "  xcrun notarytool store-credentials $profile" >&2; exit 1
fi

ORBIT_TIMESTAMP=1 "$root/scripts/build-app.sh"
app="$root/build/Orbit.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
zip="$root/build/Orbit-$version.zip"
work="$(mktemp -d "${TMPDIR:-/tmp}/orbit-release.XXXXXX")"
trap 'rm -rf "$work"' EXIT

echo "Sending to Apple, which can take some minutes"
ditto -c -k --keepParent "$app" "$work/upload.zip"
xcrun notarytool submit "$work/upload.zip" --keychain-profile "$profile" --wait | tee "$work/result.txt"
if ! grep -q "status: Accepted" "$work/result.txt"; then
  echo "Apple did not accept the app. For the reasons, run:" >&2
  echo "  xcrun notarytool log <id shown above> --keychain-profile $profile" >&2; exit 1
fi

echo "Attaching the ticket and checking"
xcrun stapler staple "$app"
ditto -c -k --keepParent "$app" "$work/release.zip"
# Check what people get: unpack the finished zip and ask macOS about that copy.
mkdir "$work/check"
ditto -x -k "$work/release.zip" "$work/check"
codesign --verify --deep --strict "$work/check/Orbit.app"
xcrun stapler validate "$work/check/Orbit.app"
spctl --assess --type execute --verbose=2 "$work/check/Orbit.app"
mv -f "$work/release.zip" "$zip"
echo "Ready: $zip"
shasum -a 256 "$zip"

#!/bin/sh
# Build Swissroll.app into ./build
set -eu
cd "$(dirname "$0")/.."

SIGNING_IDENTITY="${SWISSROLL_SIGNING_IDENTITY:-Swissroll Development}"
if [ -z "${SWISSROLL_SIGNING_IDENTITY:-}" ] && ! /usr/bin/security find-certificate -c "$SIGNING_IDENTITY" >/dev/null 2>&1; then
    echo "Run ./scripts/setup-signing.sh once before building, or set SWISSROLL_SIGNING_IDENTITY." >&2
    exit 1
fi
if [ "$SIGNING_IDENTITY" = "-" ]; then
    echo "Use a certificate identity; ad-hoc signing loses permissions when the code changes." >&2
    exit 1
fi

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Swissroll"

mkdir -p build
STAGING=$(mktemp -d build/.Swissroll-build.XXXXXX)
trap 'rm -rf "$STAGING"' EXIT HUP INT TERM
APP="$STAGING/Swissroll.app"
mkdir -p "$APP/Contents/MacOS"
mkdir -p "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Swissroll"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$APP"
codesign --verify --strict --all-architectures "$APP"
# Keep the last signed build intact while Keychain authorization is pending.
if [ -d build/Swissroll.app ]; then
    mv build/Swissroll.app "$STAGING/Previous.app"
fi
if ! mv "$APP" build/Swissroll.app; then
    if [ -d "$STAGING/Previous.app" ]; then
        mv "$STAGING/Previous.app" build/Swissroll.app
    fi
    exit 1
fi
echo "Built build/Swissroll.app"

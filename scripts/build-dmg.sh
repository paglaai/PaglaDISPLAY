#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

PROJECT="${PROJECT:-PaglaDISPLAY.xcodeproj}"
SCHEME="${SCHEME:-PaglaDISPLAY}"
CONFIGURATION="${CONFIGURATION:-Release}"
ENTITLEMENTS="${ENTITLEMENTS:-$ROOT_DIR/App/PaglaDISPLAY.entitlements}"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"

if [[ ! -f "$ENTITLEMENTS" ]]; then
    echo "error: entitlements file not found at $ENTITLEMENTS" >&2
    exit 1
fi

VERSION="${VERSION:-$(
    xcodebuild \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -configuration "$CONFIGURATION" \
        -destination 'generic/platform=macOS' \
        -showBuildSettings 2>/dev/null \
    | awk -F ' = ' '/^[[:space:]]*MARKETING_VERSION = /{print $2; exit}' \
    | tr -d '[:space:]'
)}"
VERSION="${VERSION:-0.4.1}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pagladisplay-dmg.XXXXXX")"
cleanup() {
    if [[ -n "${WORK_DIR:-}" && -d "$WORK_DIR" ]]; then
        rm -rf "$WORK_DIR"
    fi
}
trap cleanup EXIT

DERIVED_DATA="$WORK_DIR/DerivedData"
STAGING_DIR="$WORK_DIR/staging"
BUILT_APP="$DERIVED_DATA/Build/Products/${CONFIGURATION}/PaglaDISPLAY.app"
STAGED_APP="$STAGING_DIR/PaglaDISPLAY.app"
DMG_PATH="$DIST_DIR/PaglaDISPLAY-${VERSION}.dmg"
SHA_PATH="${DMG_PATH}.sha256"

echo "Building PaglaDISPLAY ${VERSION} (${CONFIGURATION}, Universal arm64 + x86_64)..."
xcodebuild \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$DERIVED_DATA" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO \
    build

if [[ ! -d "$BUILT_APP" ]]; then
    echo "error: built app not found at $BUILT_APP" >&2
    exit 1
fi

echo "Binary architectures: $(lipo -archs "$BUILT_APP/Contents/MacOS/PaglaDISPLAY")"

mkdir -p "$STAGING_DIR" "$DIST_DIR"
ditto "$BUILT_APP" "$STAGED_APP"
xattr -cr "$STAGED_APP" 2>/dev/null || true

DEVELOPER_ID_APPLICATION="${DEVELOPER_ID_APPLICATION:-}"
if [[ -n "$DEVELOPER_ID_APPLICATION" ]]; then
    echo "Signing app with Developer ID: $DEVELOPER_ID_APPLICATION"
    codesign \
        --force \
        --deep \
        --options runtime \
        --timestamp \
        --entitlements "$ENTITLEMENTS" \
        --sign "$DEVELOPER_ID_APPLICATION" \
        "$STAGED_APP"
else
    echo "Signing app with ad-hoc signature"
    codesign \
        --force \
        --deep \
        --entitlements "$ENTITLEMENTS" \
        --sign - \
        "$STAGED_APP"
fi

echo "Verifying app signature..."
codesign --verify --deep --strict --verbose=2 "$STAGED_APP"

ln -s /Applications "$STAGING_DIR/Applications"

echo "Creating UDZO disk image at $DMG_PATH..."
hdiutil create \
    -volname "PaglaDISPLAY" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -noanyowners \
    "$DMG_PATH"

echo "Verifying disk image..."
hdiutil verify "$DMG_PATH"

if [[ -n "$DEVELOPER_ID_APPLICATION" ]]; then
    if [[ -n "${APPLE_NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
        echo "Signing DMG and submitting for notarization (keychain profile)..."
        codesign --force --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$DMG_PATH"
        codesign --verify --strict --verbose=2 "$DMG_PATH"
        xcrun notarytool submit "$DMG_PATH" \
            --keychain-profile "$APPLE_NOTARY_KEYCHAIN_PROFILE" \
            --wait
        xcrun stapler staple "$DMG_PATH"
    elif [[ -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER_ID:-}" && -n "${APPLE_API_KEY_PATH:-}" ]]; then
        echo "Signing DMG and submitting for notarization (App Store Connect API key)..."
        codesign --force --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$DMG_PATH"
        codesign --verify --strict --verbose=2 "$DMG_PATH"
        xcrun notarytool submit "$DMG_PATH" \
            --key "$APPLE_API_KEY_PATH" \
            --key-id "$APPLE_API_KEY_ID" \
            --issuer "$APPLE_API_ISSUER_ID" \
            --wait
        xcrun stapler staple "$DMG_PATH"
    else
        echo "Signing DMG with Developer ID (skipping notarization; notary credentials not set)..."
        codesign --force --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$DMG_PATH"
        codesign --verify --strict --verbose=2 "$DMG_PATH"
    fi
fi

(
    cd "$DIST_DIR"
    shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$SHA_PATH")"
)

echo "Done:"
echo "  DMG:    $DMG_PATH"
echo "  SHA256: $SHA_PATH"
cat "$SHA_PATH"

#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=Scripts/signing-common.sh
source "$SCRIPT_DIR/signing-common.sh"

CONFIG="release"
INSTALL=false

for arg in "$@"; do
    case "$arg" in
        release|debug)
            CONFIG="$arg"
            ;;
        --install)
            INSTALL=true
            ;;
        *)
            echo "Usage: $0 [release|debug] [--install]" >&2
            exit 1
            ;;
    esac
done

cd "$ROOT_DIR"

echo "==> Building Jump ($CONFIG)..."
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/Jump"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

if [[ "$CONFIG" == "release" ]]; then
    APP_NAME="Jump.app"
    PLIST_SRC="$ROOT_DIR/Resources/Info.plist.release"
    BUNDLE_ID="com.ksn.jump"
else
    APP_NAME="Jump Dev.app"
    PLIST_SRC="$ROOT_DIR/Resources/Info.plist.dev"
    BUNDLE_ID="com.ksn.jump.dev"
fi

APP_DIR="$ROOT_DIR/build/$APP_NAME"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

ICONSET_DIR="$ROOT_DIR/build/AppIcon.iconset"
ICON_BUNDLE="$ROOT_DIR/build/AppIcon.icon"
echo "==> Generating app icon (.iconset + Icon Composer bundle)..."
rm -rf "$ICONSET_DIR" "$ICON_BUNDLE"
swift "$ROOT_DIR/Scripts/gen-icon.swift" "$ICONSET_DIR" "$ICON_BUNDLE"

if [[ ! -d "$ICON_BUNDLE" ]]; then
    echo "Error: Icon Composer bundle missing at $ICON_BUNDLE" >&2
    exit 1
fi

echo "==> Compiling AppIcon.icon with actool..."
PARTIAL_PLIST="$ROOT_DIR/build/AppIcon-partial.plist"
xcrun actool --compile "$APP_DIR/Contents/Resources" \
    --platform macosx \
    --minimum-deployment-target 26.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$PARTIAL_PLIST" \
    --errors --warnings \
    "$ICON_BUNDLE"

if [[ ! -f "$APP_DIR/Contents/Resources/Assets.car" ]]; then
    echo "Error: actool did not produce Assets.car" >&2
    exit 1
fi

# Legacy .icns fallback inside the bundle (actool usually emits AppIcon.icns alongside Assets.car).
if [[ ! -f "$APP_DIR/Contents/Resources/AppIcon.icns" && -d "$ICONSET_DIR" ]]; then
    iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/Jump"
cp "$PLIST_SRC" "$APP_DIR/Contents/Info.plist"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

SIGN_IDENTITY="$(jump_resolve_sign_identity)"
if [[ -n "$SIGN_IDENTITY" ]]; then
    echo "==> Signing $APP_NAME with '$SIGN_IDENTITY'..."
    if [[ "$SIGN_IDENTITY" == "$JUMP_LOCAL_CERT_NAME" ]]; then
        codesign --force --deep --sign "$SIGN_IDENTITY" \
            -r="designated => identifier \"$BUNDLE_ID\" and certificate leaf[subject.CN] = \"$JUMP_LOCAL_CERT_NAME\"" \
            "$APP_DIR"
    else
        codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"
    fi
else
    echo "==> Warning: No code signing identity found. Signing ad-hoc (Keychain may re-prompt on rebuild)." >&2
    codesign --force --deep --sign - "$APP_DIR"
fi

codesign --verify --strict "$APP_DIR"
echo "==> Built and signed: $APP_DIR"

if [[ "$INSTALL" == true ]]; then
    INSTALL_PATH="/Applications/$APP_NAME"
    echo "==> Installing to $INSTALL_PATH..."
    pkill -TERM -f "$INSTALL_PATH/Contents/MacOS/Jump" 2>/dev/null || true
    sleep 1
    rm -rf "$INSTALL_PATH"
    cp -R "$APP_DIR" "$INSTALL_PATH"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALL_PATH"
    open "$INSTALL_PATH"
    echo "==> Installed and launched: $INSTALL_PATH"
fi

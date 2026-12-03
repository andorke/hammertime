#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

CONFIG="release"
DEV=0
INSTALL=1
INSTALL_EXPLICIT=0
OUT_DIR="$REPO_ROOT/dist"
USE_XCODEBUILD="${HAMMERTIME_USE_XCODEBUILD:-auto}"
INSTALL_DIR="${HAMMERTIME_INSTALL_DIR:-/Applications}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug)
            CONFIG="debug"
            shift
            ;;
        --release)
            CONFIG="release"
            shift
            ;;
        --dev)
            DEV=1
            shift
            ;;
        --no-install)
            INSTALL=0
            INSTALL_EXPLICIT=1
            shift
            ;;
        --install)
            INSTALL=1
            INSTALL_EXPLICIT=1
            shift
            ;;
        --xcodebuild)
            USE_XCODEBUILD=1
            shift
            ;;
        --out)
            if [[ $# -lt 2 ]]; then
                echo "error: --out requires a directory argument" >&2
                exit 1
            fi
            OUT_DIR="$2"
            shift 2
            ;;
        --install-dir)
            [[ $# -ge 2 ]] || { echo "error: --install-dir requires a directory" >&2; exit 1; }
            INSTALL_DIR="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $(basename "$0") [--debug|--release] [--dev] [--install|--no-install] [--xcodebuild] [--out <dir>] [--install-dir <dir>]"
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if [[ "$DEV" -eq 1 && "$INSTALL_EXPLICIT" -eq 0 ]]; then
    INSTALL=0
fi

cd "$REPO_ROOT"

if [[ "$USE_XCODEBUILD" == "1" ]]; then
    if ! xcodebuild -version >/dev/null 2>&1; then
        echo "error: --xcodebuild requested, but full Xcode is not available" >&2
        exit 1
    fi
    BUILD_TOOL="xcodebuild"
elif [[ "$USE_XCODEBUILD" == "0" ]]; then
    BUILD_TOOL="swift"
else
    if xcodebuild -version >/dev/null 2>&1; then
        BUILD_TOOL="xcodebuild"
    else
        BUILD_TOOL="swift"
        echo "note: full Xcode not found; falling back to swift build (resource bundles may not resolve on other Macs)"
    fi
fi

if [[ "$BUILD_TOOL" == "xcodebuild" ]]; then
    if [[ "$CONFIG" == "debug" ]]; then
        XCODE_CONFIG="Debug"
    else
        XCODE_CONFIG="Release"
    fi
    DERIVED_DATA_DIR="$REPO_ROOT/.build/xcode-derived-data"
    ARCH="$(uname -m)"
    DESTINATION="platform=macOS,arch=$ARCH"

    xcodebuild \
        -scheme HammertimeApp \
        -configuration "$XCODE_CONFIG" \
        -destination "$DESTINATION" \
        -derivedDataPath "$DERIVED_DATA_DIR" \
        CODE_SIGNING_ALLOWED=NO \
        build

    xcodebuild \
        -scheme hammer \
        -configuration "$XCODE_CONFIG" \
        -destination "$DESTINATION" \
        -derivedDataPath "$DERIVED_DATA_DIR" \
        CODE_SIGNING_ALLOWED=NO \
        build

    BIN_DIR="$DERIVED_DATA_DIR/Build/Products/$XCODE_CONFIG"
else
    swift build -c "$CONFIG" --disable-sandbox
    BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path --disable-sandbox)"
fi

if [[ "$DEV" -eq 1 ]]; then
    APP_NAME="Hammertime-Dev.app"
else
    APP_NAME="Hammertime.app"
fi

mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
FINAL_BUNDLE="$OUT_DIR/$APP_NAME"
STAGING_DIR="$(mktemp -d "$OUT_DIR/.hammertime-build.XXXXXX")"
APP_BUNDLE="$STAGING_DIR/$APP_NAME"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/HammertimeApp" "$MACOS_DIR/HammertimeApp"
cp "$BIN_DIR/hammer" "$MACOS_DIR/hammer"
cp "$REPO_ROOT/Packaging/Info.plist" "$CONTENTS_DIR/Info.plist"
BUILD_NUMBER="${HAMMERTIME_BUILD_NUMBER:-$(date -u +%Y%m%d%H%M%S)}"
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || { echo "error: build number must be numeric" >&2; exit 1; }
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$CONTENTS_DIR/Info.plist"
if [[ -n "${HAMMERTIME_VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $HAMMERTIME_VERSION" "$CONTENTS_DIR/Info.plist"
fi
if [[ "$DEV" -eq 1 ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier dev.hammertime.app.dev" "$CONTENTS_DIR/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Hammertime Dev" "$CONTENTS_DIR/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName Hammertime Dev" "$CONTENTS_DIR/Info.plist"
fi
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
    cp -R "$bundle" "$RESOURCES_DIR/"
done
shopt -u nullglob

RUNTIME_DIR="$REPO_ROOT/.build/terminal-runtime-stock/runtime"
if [[ ! -x "$RUNTIME_DIR/bin/tmux" ]]; then
    "$SCRIPT_DIR/build-terminal-runtime.sh" "$REPO_ROOT/.build/terminal-runtime-stock"
fi
[[ "$("$RUNTIME_DIR/bin/tmux" -V)" == "tmux 3.8" ]] || { echo "error: unexpected terminal runtime" >&2; exit 1; }
codesign --verify --strict "$RUNTIME_DIR/bin/tmux"
ditto "$RUNTIME_DIR" "$RESOURCES_DIR/TerminalRuntime"

if [[ ! -d "$RESOURCES_DIR/Hammertime_HammertimeApp.bundle" ]]; then
    echo "error: expected resource bundle Hammertime_HammertimeApp.bundle not found in $RESOURCES_DIR" >&2
    exit 1
fi

ICON_SVG="$REPO_ROOT/Packaging/AppIcon.svg"
ICON_PNG="$REPO_ROOT/Packaging/AppIcon.png"
ICON_ICNS="$REPO_ROOT/Packaging/AppIcon.icns"

if [[ -f "$ICON_SVG" ]] && [[ ! -f "$ICON_PNG" || "$ICON_SVG" -nt "$ICON_PNG" || ! -f "$ICON_ICNS" || "$ICON_SVG" -nt "$ICON_ICNS" ]]; then
    "$SCRIPT_DIR/make-icns.sh" "$ICON_SVG" "$ICON_ICNS"
elif [[ -f "$ICON_PNG" ]] && [[ ! -f "$ICON_ICNS" || "$ICON_PNG" -nt "$ICON_ICNS" ]]; then
    "$SCRIPT_DIR/make-icns.sh" "$ICON_PNG" "$ICON_ICNS"
fi

if [[ -f "$ICON_ICNS" ]]; then
    cp "$ICON_ICNS" "$RESOURCES_DIR/AppIcon.icns"
else
    /usr/libexec/PlistBuddy -c "Delete :CFBundleIconFile" "$CONTENTS_DIR/Info.plist" >/dev/null 2>&1 || true
    echo "note: no app icon found; place Packaging/AppIcon.svg, Packaging/AppIcon.png, or Packaging/AppIcon.icns and rebuild to include an icon"
fi

chmod -R u+w "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE"
SIGN_IDENTITY="${HAMMERTIME_SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$MACOS_DIR/HammertimeApp" "$MACOS_DIR/hammer"
    codesign --force --sign - "$APP_BUNDLE"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$RESOURCES_DIR/TerminalRuntime/lib/libjemalloc.2.dylib"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$RESOURCES_DIR/TerminalRuntime/bin/tmux"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$MACOS_DIR/hammer" "$MACOS_DIR/HammertimeApp"
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"
set +e
"$MACOS_DIR/hammer" bundle-in-use "$FINAL_BUNDLE"
IN_USE=$?
set -e
if [[ "$IN_USE" -eq 0 ]]; then
    "$MACOS_DIR/hammer" update --bundle "$APP_BUNDLE" --target "$FINAL_BUNDLE" --store "$REPO_ROOT/.build/bundle-output-state"
    APP_BUNDLE="$FINAL_BUNDLE"
elif [[ "$IN_USE" -eq 1 ]]; then
    echo "Output app is running; prepared candidate: $APP_BUNDLE"
else
    echo "error: cannot determine whether output app is running; candidate preserved: $APP_BUNDLE" >&2
    exit 1
fi
echo "Built $APP_BUNDLE"

if [[ "$INSTALL" -eq 1 ]]; then
    mkdir -p "$INSTALL_DIR"
    "$APP_BUNDLE/Contents/MacOS/hammer" update --bundle "$APP_BUNDLE" --target "$INSTALL_DIR/$APP_NAME"
fi

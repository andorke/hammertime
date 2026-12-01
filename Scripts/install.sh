#!/usr/bin/env bash
set -euo pipefail

REPO="andorke/hammertime"
INSTALL_DIR="${HAMMERTIME_INSTALL_DIR:-}"
VERSION="${HAMMERTIME_VERSION:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version)
            if [[ $# -lt 2 ]]; then
                echo "error: --version requires a value (e.g. 0.4.3)" >&2
                exit 1
            fi
            VERSION="${2#v}"
            shift 2
            ;;
        --dir)
            if [[ $# -lt 2 ]]; then
                echo "error: --dir requires a directory path" >&2
                exit 1
            fi
            INSTALL_DIR="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: install.sh [--version <version>] [--dir <install-dir>]"
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: Hammertime requires macOS" >&2
    exit 1
fi

if [[ "$(uname -m)" != "arm64" ]]; then
    echo "error: Hammertime requires Apple Silicon (arm64)" >&2
    exit 1
fi

MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [[ -n "$MACOS_MAJOR" && "$MACOS_MAJOR" -lt 15 ]]; then
    echo "error: Hammertime requires macOS 15.0 or later (found $(sw_vers -productVersion))" >&2
    exit 1
fi

if [[ -z "$VERSION" ]]; then
    echo "Checking latest Hammertime release..."
    TAG="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
        | head -n 1)"
    if [[ -z "$TAG" ]]; then
        echo "error: failed to resolve latest release tag from GitHub" >&2
        exit 1
    fi
    VERSION="${TAG#v}"
else
    TAG="v${VERSION}"
fi

ARCHIVE="Hammertime-${VERSION}-arm64.zip"
BASE_URL="https://github.com/${REPO}/releases/download/${TAG}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "Downloading ${ARCHIVE}..."
curl -fL --progress-bar "${BASE_URL}/${ARCHIVE}" -o "${TMP_DIR}/${ARCHIVE}"
curl -fsSL "${BASE_URL}/${ARCHIVE}.sha256" -o "${TMP_DIR}/${ARCHIVE}.sha256"

echo "Verifying SHA-256 checksum..."
(cd "$TMP_DIR" && shasum -a 256 -c "${ARCHIVE}.sha256")

echo "Extracting Hammertime.app..."
ditto -x -k "${TMP_DIR}/${ARCHIVE}" "${TMP_DIR}/extracted"

APP_SRC="${TMP_DIR}/extracted/Hammertime.app"
if [[ ! -d "$APP_SRC" ]]; then
    echo "error: Hammertime.app not found inside archive" >&2
    exit 1
fi

if [[ -z "$INSTALL_DIR" ]]; then
    if [[ -w "/Applications" && ( ! -e "/Applications/Hammertime.app" || -w "/Applications/Hammertime.app" ) ]]; then
        INSTALL_DIR="/Applications"
    else
        INSTALL_DIR="${HOME}/Applications"
    fi
fi

TARGET_APP="${INSTALL_DIR}/Hammertime.app"
mkdir -p "$INSTALL_DIR"

rm -rf "$TARGET_APP"
ditto "$APP_SRC" "$TARGET_APP"
xattr -cr "$TARGET_APP" 2>/dev/null || true

echo "Installed Hammertime ${VERSION} to ${TARGET_APP}"
echo "Launch with: open \"${TARGET_APP}\""

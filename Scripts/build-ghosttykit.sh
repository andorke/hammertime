#!/usr/bin/env bash
set -euo pipefail

# Placeholder script to build Vendor/GhosttyKit.xcframework from Ghostty source.
# Requires:
#   - Xcode.app (with xcodebuild and macOS SDK)
#   - zig (matching the version pinned by the target Ghostty commit)
#   - A local Ghostty checkout (e.g. Vendor/ghostty or GHOSTTY_SRC)

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GHOSTTY_SRC="${GHOSTTY_SRC:-$ROOT_DIR/Vendor/ghostty}"
OUTPUT_DIR="$ROOT_DIR/Vendor"
XCFRAMEWORK_OUT="$OUTPUT_DIR/GhosttyKit.xcframework"

echo "Hammertime GhosttyKit build helper"
echo "  Expected source: $GHOSTTY_SRC"
echo "  Expected output: $XCFRAMEWORK_OUT"
echo ""

missing=0
if ! command -v zig >/dev/null 2>&1; then
  echo "Missing prerequisite: zig"
  missing=1
fi
if ! command -v xcodebuild >/dev/null 2>&1 || [ ! -d "/Applications/Xcode.app" ]; then
  echo "Missing prerequisite: Xcode.app (xcodebuild)"
  missing=1
fi

if [ "$missing" -ne 0 ]; then
  cat <<'EOF'

Cannot build GhosttyKit.xcframework yet. Once Xcode.app and zig are installed:

1. Clone or place Ghostty source at Vendor/ghostty (or set GHOSTTY_SRC):
     git clone https://github.com/ghostty-org/ghostty Vendor/ghostty

2. Build GhosttyKit.xcframework from inside the Ghostty source tree:
     cd "$GHOSTTY_SRC"
     zig build -Dapp-runtime=none -Demit-xcframework=true -Dxcframework-target=native -Doptimize=ReleaseFast

3. Copy the generated macos/GhosttyKit.xcframework into Vendor/GhosttyKit.xcframework
   and verify ghostty.h + GhosttyResources are bundled for GHOSTTY_RESOURCES_DIR.
EOF
  exit 1
fi

if [ ! -d "$GHOSTTY_SRC" ]; then
  echo "Ghostty source directory not found at: $GHOSTTY_SRC"
  echo "Set GHOSTTY_SRC or place a checkout at Vendor/ghostty before running."
  exit 1
fi

echo "Building GhosttyKit.xcframework..."
mkdir -p "$OUTPUT_DIR"
(
  cd "$GHOSTTY_SRC"
  zig build -Dapp-runtime=none -Demit-xcframework=true -Dxcframework-target=native -Doptimize=ReleaseFast
)

if [ -d "$GHOSTTY_SRC/macos/GhosttyKit.xcframework" ]; then
  rm -rf "$XCFRAMEWORK_OUT"
  cp -R "$GHOSTTY_SRC/macos/GhosttyKit.xcframework" "$XCFRAMEWORK_OUT"
  echo "Created $XCFRAMEWORK_OUT"
else
  echo "Build finished, check $GHOSTTY_SRC/zig-out or macos/ for GhosttyKit.xcframework."
  exit 1
fi

#!/usr/bin/env bash
# Installs an already available app. No network access or download commands.
set -euo pipefail
bundle=""
install_dir="${HAMMERTIME_INSTALL_DIR:-/Applications}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --bundle) [[ $# -ge 2 ]] || exit 1; bundle="$2"; shift 2 ;;
        --dir) [[ $# -ge 2 ]] || exit 1; install_dir="$2"; shift 2 ;;
        -h|--help) echo "Usage: install.sh --bundle <local.app> [--dir <install-dir>]"; exit 0 ;;
        *) echo "error: unknown argument: $1" >&2; exit 1 ;;
    esac
done
[[ -d "$bundle" && -x "$bundle/Contents/MacOS/hammer" ]] || { echo "error: provide a local Hammertime app with --bundle" >&2; exit 1; }
mkdir -p "$install_dir"
bundle="$(cd "$bundle" && pwd)"
install_dir="$(cd "$install_dir" && pwd)"
identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist")"
case "$identifier" in
    dev.hammertime.app) app_name="Hammertime.app" ;;
    dev.hammertime.app.dev) app_name="Hammertime-Dev.app" ;;
    *) echo "error: unsupported app identifier" >&2; exit 1 ;;
esac
exec "$bundle/Contents/MacOS/hammer" update --bundle "$bundle" --target "$install_dir/$app_name"

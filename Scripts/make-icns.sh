#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DEFAULT_INPUT="$REPO_ROOT/Packaging/AppIcon.svg"
if [[ ! -f "$DEFAULT_INPUT" ]]; then
    DEFAULT_INPUT="$REPO_ROOT/Packaging/AppIcon.png"
fi

INPUT_PATH="${1:-$DEFAULT_INPUT}"
OUTPUT_ICNS="${2:-$REPO_ROOT/Packaging/AppIcon.icns}"
OUTPUT_PNG="${3:-}"

if [[ ! -f "$INPUT_PATH" ]]; then
    echo "error: input image not found: $INPUT_PATH" >&2
    exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

INPUT_LOWER="$(printf '%s' "$INPUT_PATH" | tr '[:upper:]' '[:lower:]')"
if [[ "$INPUT_LOWER" == *.svg ]]; then
    if [[ -z "$OUTPUT_PNG" ]]; then
        OUTPUT_PNG="${INPUT_PATH%.*}.png"
    fi
    mkdir -p "$(dirname "$OUTPUT_PNG")"

    RASTER_SWIFT="$TMP_DIR/rasterize_svg.swift"
    cat > "$RASTER_SWIFT" <<'SWIFT'
import AppKit
import Foundation
import WebKit

final class SVGRasterizer: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    let outputURL: URL
    let size: Int
    var exitCode: Int32 = 1

    init(svgHTML: String, outputURL: URL, size: Int) {
        self.outputURL = outputURL
        self.size = size
        let config = WKWebViewConfiguration()
        self.webView = WKWebView(frame: NSRect(x: 0, y: 0, width: size, height: size), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
        self.webView.setValue(false, forKey: "drawsBackground")
        self.webView.loadHTMLString(svgHTML, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(x: 0, y: 0, width: size, height: size)
        snapConfig.snapshotWidth = NSNumber(value: size)

        webView.takeSnapshot(with: snapConfig) { image, error in
            defer {
                NSApp.stop(nil)
                exit(self.exitCode)
            }
            guard let image, error == nil else {
                fputs("error: WKWebView snapshot failed: \(error?.localizedDescription ?? "unknown")\n", stderr)
                return
            }
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: self.size,
                pixelsHigh: self.size,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else {
                fputs("error: failed to allocate RGBA bitmap\n", stderr)
                return
            }
            rep.size = NSSize(width: self.size, height: self.size)
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                ctx.imageInterpolation = .high
                NSColor.clear.setFill()
                NSRect(x: 0, y: 0, width: self.size, height: self.size).fill()
                image.draw(
                    in: NSRect(x: 0, y: 0, width: self.size, height: self.size),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1.0
                )
            }
            NSGraphicsContext.restoreGraphicsState()

            let srgbRep = rep.converting(to: .sRGB, renderingIntent: .default) ?? rep
            guard let pngData = srgbRep.representation(using: .png, properties: [:]) else {
                fputs("error: failed to encode PNG\n", stderr)
                return
            }
            do {
                try pngData.write(to: self.outputURL, options: .atomic)
                self.exitCode = 0
            } catch {
                fputs("error: failed to write PNG: \(error.localizedDescription)\n", stderr)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fputs("error: WKWebView navigation failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: rasterize_svg.swift <input.svg> <output.png>\n", stderr)
    exit(1)
}

let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])
let svgBody = try String(contentsOf: inputURL, encoding: .utf8)
let html = """
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  html, body {
    margin: 0;
    padding: 0;
    width: 1024px;
    height: 1024px;
    background: transparent !important;
    overflow: hidden;
  }
  svg {
    display: block;
    width: 1024px;
    height: 1024px;
  }
</style>
</head>
<body>\(svgBody)</body>
</html>
"""

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let rasterizer = SVGRasterizer(svgHTML: html, outputURL: outputURL, size: 1024)
withExtendedLifetime(rasterizer) {
    app.run()
}
SWIFT

    swift "$RASTER_SWIFT" "$INPUT_PATH" "$OUTPUT_PNG"

    PIXEL_W="$(sips -g pixelWidth "$OUTPUT_PNG" | awk '/pixelWidth:/{print $2}')"
    PIXEL_H="$(sips -g pixelHeight "$OUTPUT_PNG" | awk '/pixelHeight:/{print $2}')"
    HAS_ALPHA="$(sips -g hasAlpha "$OUTPUT_PNG" | awk '/hasAlpha:/{print $2}')"
    if [[ "$PIXEL_W" != "1024" || "$PIXEL_H" != "1024" || "$HAS_ALPHA" != "yes" ]]; then
        echo "error: rasterized PNG must be 1024x1024 RGBA (got ${PIXEL_W}x${PIXEL_H}, hasAlpha=${HAS_ALPHA})" >&2
        exit 1
    fi

    INPUT_IMAGE="$OUTPUT_PNG"
    echo "Rasterized $INPUT_PATH -> $OUTPUT_PNG (1024x1024 sRGB RGBA)"
else
    INPUT_IMAGE="$INPUT_PATH"
fi

ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
mkdir -p "$(dirname "$OUTPUT_ICNS")"

sizes=(
    "16:icon_16x16.png"
    "32:icon_16x16@2x.png"
    "32:icon_32x32.png"
    "64:icon_32x32@2x.png"
    "128:icon_128x128.png"
    "256:icon_128x128@2x.png"
    "256:icon_256x256.png"
    "512:icon_256x256@2x.png"
    "512:icon_512x512.png"
    "1024:icon_512x512@2x.png"
)

for entry in "${sizes[@]}"; do
    px="${entry%%:*}"
    filename="${entry#*:}"
    sips -s format png -z "$px" "$px" "$INPUT_IMAGE" --out "$ICONSET_DIR/$filename" >/dev/null
done

iconutil -c icns "$ICONSET_DIR" -o "$OUTPUT_ICNS"
echo "Generated $OUTPUT_ICNS"

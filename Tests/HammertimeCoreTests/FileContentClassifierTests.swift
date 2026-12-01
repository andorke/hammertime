import Foundation
import Testing
@testable import HammertimeCore

@Suite("FileContentClassifier")
struct FileContentClassifierTests {
    @Test("Recognizes supported image extensions case-insensitively")
    func imageExtensions() {
        for ext in ["png", "PNG", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif", "heic", "heif", "ico", "icns"] {
            let url = URL(fileURLWithPath: "/tmp/asset.\(ext)")
            #expect(FileContentClassifier.classify(url: url) == .image)
            #expect(FileContentClassifier.classifyFile(at: url) == .image)
        }
    }

    @Test("Recognizes known binary extensions")
    func binaryExtensions() {
        for ext in ["pdf", "PDF", "zip", "dylib", "woff2", "mp4", "sqlite3", "exe", "wasm", "car"] {
            let url = URL(fileURLWithPath: "/tmp/blob.\(ext)")
            #expect(FileContentClassifier.classify(url: url) == .binary)
            #expect(FileContentClassifier.classifyFile(at: url) == .binary)
        }
    }

    @Test("Treats SVG as editable text")
    func svgIsText() {
        let url = URL(fileURLWithPath: "/tmp/icon.svg")
        let svgData = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8)
        #expect(FileContentClassifier.classify(url: url, sampleBytes: svgData) == .text)
    }

    @Test("Treats empty files as text")
    func emptyFileIsText() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hammertime-empty-\(UUID().uuidString)")
        try Data().write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        #expect(FileContentClassifier.classify(url: tmp, sampleBytes: Data()) == .text)
        #expect(FileContentClassifier.classifyFile(at: tmp) == .text)
    }

    @Test("Classifies files containing NUL bytes as binary")
    func nulBytesAreBinary() throws {
        let bytes = Data([0x48, 0x65, 0x6C, 0x00, 0x6F])
        let extless = URL(fileURLWithPath: "/tmp/noext")
        let datURL = FileManager.default.temporaryDirectory.appendingPathComponent("hammertime-nul-\(UUID().uuidString).dat")
        try bytes.write(to: datURL)
        defer { try? FileManager.default.removeItem(at: datURL) }

        #expect(FileContentClassifier.classify(url: extless, sampleBytes: bytes) == .binary)
        #expect(FileContentClassifier.classifyFile(at: datURL) == .binary)
    }

    @Test("Classifies invalid UTF-8 bytes as binary")
    func invalidUTF8IsBinary() throws {
        let invalid = Data([0xFF, 0xFE, 0x80, 0x81, 0xC3, 0x28])
        let extless = URL(fileURLWithPath: "/tmp/noext")
        let txtURL = FileManager.default.temporaryDirectory.appendingPathComponent("hammertime-badutf8-\(UUID().uuidString).txt")
        try invalid.write(to: txtURL)
        defer { try? FileManager.default.removeItem(at: txtURL) }

        #expect(FileContentClassifier.classify(url: extless, sampleBytes: invalid) == .binary)
        #expect(FileContentClassifier.classifyFile(at: txtURL) == .binary)
    }

    @Test("Classifies valid UTF-8 text including Cyrillic and emoji as text")
    func validUTF8Text() throws {
        let text = "Привет, мир! 🎉 Swift + Hammertime\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hammertime-utf8-\(UUID().uuidString).txt")
        try Data(text.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(FileContentClassifier.classify(url: url, sampleBytes: Data(text.utf8)) == .text)
        #expect(FileContentClassifier.classifyFile(at: url) == .text)
    }

    @Test("Handles multi-byte UTF-8 character split across 8192-byte sample boundary")
    func truncatedMultibyteUTF8AtBoundary() throws {
        let limit = FileContentClassifier.sampleByteLimit

        // 2-byte Cyrillic character ('Ж' = D0 96) split at byte 8192 (1 byte in sample)
        var cyrillicContent = Data(repeating: 0x61, count: limit - 1)
        cyrillicContent.append(contentsOf: "Жизнь".utf8)
        let cyrillicURL = FileManager.default.temporaryDirectory.appendingPathComponent("hammertime-cyr-\(UUID().uuidString).txt")
        try cyrillicContent.write(to: cyrillicURL)
        defer { try? FileManager.default.removeItem(at: cyrillicURL) }
        #expect(FileContentClassifier.classifyFile(at: cyrillicURL) == .text)

        // 4-byte emoji ('🎉' = F0 9F 8E 89) split at byte 8192 (1, 2, and 3 bytes in sample)
        for prefixBytes in 1...3 {
            var emojiContent = Data(repeating: 0x61, count: limit - prefixBytes)
            emojiContent.append(contentsOf: "🎉hello".utf8)
            let sample = emojiContent.prefix(limit)
            let url = URL(fileURLWithPath: "/tmp/emoji-\(prefixBytes).txt")
            #expect(FileContentClassifier.classify(url: url, sampleBytes: Data(sample)) == .text)
        }
    }

    @Test("Classifies Data slice with non-zero startIndex splitting multi-byte UTF-8 as text")
    func dataSliceWithNonZeroStartIndexSplittingMultibyteUTF8() {
        let limit = FileContentClassifier.sampleByteLimit
        let offset = 16

        // 2-byte Cyrillic character ('Ж' = D0 96) split at end of slice with startIndex == 16
        var cyrillicBuffer = Data(repeating: 0x61, count: offset + limit - 1)
        cyrillicBuffer.append(contentsOf: "Жизнь".utf8)
        let cyrillicSlice = cyrillicBuffer[offset..<(offset + limit)]
        #expect(cyrillicSlice.startIndex == offset)
        #expect(FileContentClassifier.classify(url: URL(fileURLWithPath: "/tmp/slice-cyr.txt"), sampleBytes: cyrillicSlice) == .text)

        // 4-byte emoji ('🎉' = F0 9F 8E 89) split at 1, 2, and 3 bytes inside a non-zero-based slice
        for prefixBytes in 1...3 {
            var emojiBuffer = Data(repeating: 0x61, count: offset + limit - prefixBytes)
            emojiBuffer.append(contentsOf: "🎉hello".utf8)
            let emojiSlice = emojiBuffer[offset..<(offset + limit)]
            #expect(emojiSlice.startIndex == offset)
            #expect(FileContentClassifier.classify(url: URL(fileURLWithPath: "/tmp/slice-emoji-\(prefixBytes).txt"), sampleBytes: emojiSlice) == .text)
        }
    }
}

import AppKit
import HammertimeCore
import Testing
@testable import HammertimeApp

@Suite("EditorUpdateCheckpoint", .serialized)
@MainActor
struct EditorUpdateCheckpointTests {
    @Test("Two dirty editors restore text, selection and scroll without writing files; changed disk shows conflict")
    func restoreDirtyEditors() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("ht-editor-update-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for index in 0..<2 {
            let file = root.appendingPathComponent("file\(index).txt")
            try "original\n".write(to: file, atomically: true, encoding: .utf8)
            var tab = MainTabItem(fileURL: file, kind: .file())
            let editor = EditorDocumentViewController(tabID: tab.id, fileURL: file)
            editor.configure(tab: tab) { "original\n" }
            let text = "несохранённый \(index) 🦊\n" + String(repeating: "строка\n", count: 100)
            editor.replaceTextPreservingCursor(text, markDirty: true)
            var snapshot = try #require(editor.captureUpdateBuffer(isDirty: true))
            snapshot.selectionLocation = 3
            snapshot.selectionLength = 6
            snapshot.scrollY = 160
            if index == 1 { try "changed by agent".write(to: file, atomically: true, encoding: .utf8) }
            let disk = try String(contentsOf: file, encoding: .utf8)
            let restored = EditorDocumentViewController(tabID: tab.id, fileURL: file)
            let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 400),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = restored
            window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
            window.orderBack(nil)
            defer { window.close() }
            tab.isDirty = true
            restored.configure(tab: tab) { disk }
            var dirty: Bool?
            restored.onMarkDirty = { dirty = $0 }
            #expect(restored.restoreUpdateBuffer(snapshot, diskText: disk) == (index == 1))
            #expect(restored.currentText() == text)
            #expect(dirty == true)
            let after = try #require(restored.captureUpdateBuffer(isDirty: true))
            #expect(after.selectionLocation == 3)
            #expect(after.selectionLength == 6)
            #expect(abs(after.scrollY - snapshot.scrollY) < 1)
            #expect(after.baseFingerprint == snapshot.baseFingerprint)
            #expect(try String(contentsOf: file, encoding: .utf8) == disk)
        }
    }
}

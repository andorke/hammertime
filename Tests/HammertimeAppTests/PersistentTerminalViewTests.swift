import AppKit
import GhosttyTerminal
import HammertimeCore
import Testing
@testable import HammertimeApp

@Suite("PersistentTerminalView", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["HAMMERTIME_TEST_RUNTIME"] != nil))
@MainActor
struct PersistentTerminalViewTests {
    @Test("Actual Split and Swarm decks keep both workspaces and two nested splits alive")
    func stageDeck() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("ht-deck-\(UUID())")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let runtime = try await PersistentTerminalRuntimeStore(baseDirectory: base).install(
            backendDirectory: URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HAMMERTIME_TEST_RUNTIME"])),
            helperURL: repo.appendingPathComponent(".build/debug/hammer"),
            ghosttyDirectory: try #require(GhosttyRuntimeResources.directoryURL),
            terminfoDirectory: try #require(GhosttyRuntimeResources.terminfoDirectoryURL))
        let terminals = PersistentTerminalController(baseDirectory: base, runtime: runtime)
        let service = PersistentTerminalService(store: terminals.store, runtime: runtime)
        let owner = try terminals.owner
        let first = UUID(), second = UUID(), third = UUID()
        let tree = TerminalSplitNode.split(axis: .vertical, ratio: 0.4, first: .leaf(sessionID: first),
            second: .split(axis: .horizontal, ratio: 0.6, first: .leaf(sessionID: second), second: .leaf(sessionID: third)))
        var workspace = WorkspaceContext(rootURL: base, name: "one")
        let tab = workspace.openTerminal(TerminalSession(id: first, workingDirectory: base, splitRoot: tree))
        var other = WorkspaceContext(rootURL: base, name: "two")
        let otherTab = other.openTerminal(TerminalSession(workingDirectory: base))
        let state = DeckState(AppWorkspaceState(workspaces: [workspace, other], stageLayoutMode: .swarm,
                                               primarySplitTerminalID: tab.id, secondarySplitTerminalID: otherTab.id))
        let area = MainAreaViewController(persistentTerminals: terminals)
        area.onTerminalLeafSnapshotChanged = { tabID, leafID, snapshot in
            for index in state.value.workspaces.indices {
                state.value.workspaces[index].updateTerminalSession(tabID: tabID) { $0.leafSnapshots[leafID] = snapshot }
            }
        }
        let deck = TerminalStageDeckViewController(mainAreaController: area)
        let window = NSWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 1200, height: 800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = deck
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        func update() {
            deck.update(appState: state.value, configs: [:], agents: [], gitStatuses: [:], diffCache: [:],
                terminalEnvProvider: { _, _ in ["HOME": base.path, "ZDOTDIR": base.path] }, fileContentProvider: { _, _ in nil })
            deck.view.layoutSubtreeIfNeeded()
        }
        do {
            update()
            try await waitUntil {
                deck.view.layoutSubtreeIfNeeded()
                let refs = state.value.allTerminalWorks().flatMap { $0.session.persistentReferences.values }
                guard refs.count == 4 else { return false }
                for ref in refs where try await !service.isAttached(ref, owner: owner) { return false }
                return true
            }
            let refs = state.value.allTerminalWorks().flatMap { $0.session.persistentReferences.values }
            var before: [UUID: TerminalProcessIdentity] = [:]
            for ref in refs { before[ref.leafID] = try await service.metadata(ref).shell }
            for mode in [MainStageLayoutMode.terminal, .split, .swarm, .terminal] {
                state.value.stageLayoutMode = mode
                for workspaceID in [other.id, workspace.id] {
                    state.value.selectWorkspace(id: workspaceID)
                    update()
                    for ref in refs { #expect(try await service.metadata(ref).shell == before[ref.leafID]) }
                    if mode != .terminal {
                        func checkSlot(_ view: NSView) {
                            if let surface = view as? HammertimeTerminalSurfaceView {
                                #expect(surface.bounds.width > 40 && surface.bounds.height > 40)
                            }
                            if let terminal = view as? TerminalTabContentView,
                               let slot = terminal.superview?.superview {
                                #expect(abs(terminal.frame.height - (slot.bounds.height - 29)) < 1)
                            }
                            for child in view.subviews { checkSlot(child) }
                        }
                        checkSlot(deck.view)
                    }
                }
            }
            area.tearDownAll()
            try await terminals.terminate()
            for process in before.values { #expect(process.status == .gone) }
        } catch {
            func inspect(_ view: NSView) {
                print("deck frame", String(describing: type(of: view)), view.frame)
                if let terminal = view as? HammertimeTerminalSurfaceView {
                    print("deck terminal", terminal.frame, "surface", terminal.attachedSurface != nil,
                          terminal.attachedSurface?.readViewportRow(0) ?? "", terminal.attachedSurface?.readViewportRow(1) ?? "")
                }
                for child in view.subviews { inspect(child) }
            }
            inspect(deck.view)
            print("deck records", (try? terminals.store.allRecords().map { "\($0.reference.leafID): \($0.state), client=\(String(describing: $0.client?.pid))" }) ?? [])
            print("deck configuration", String(describing: TerminalControllerPool.shared.controller.lastConfigurationIssue))
            area.tearDownAll()
            try? await terminals.terminate()
            window.close()
            throw error
        }
        window.close()
        try fm.removeItem(at: base)
    }

    @Test("Offscreen Ghostty splits survive reparenting and view recreation; close affects only its leaf")
    func reparentAndReconnect() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("ht-ui-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let backend = try #require(ProcessInfo.processInfo.environment["HAMMERTIME_TEST_RUNTIME"])
        let runtime = try await PersistentTerminalRuntimeStore(baseDirectory: base).install(
            backendDirectory: URL(fileURLWithPath: backend), helperURL: repo.appendingPathComponent(".build/debug/hammer"),
            ghosttyDirectory: try #require(GhosttyRuntimeResources.directoryURL),
            terminfoDirectory: try #require(GhosttyRuntimeResources.terminfoDirectoryURL))
        let terminals = PersistentTerminalController(baseDirectory: base, runtime: runtime)
        let service = PersistentTerminalService(store: terminals.store, runtime: runtime)
        let owner = try terminals.owner
        let ghostty = TerminalController(configuration: .default, theme: TerminalTheme())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = NSView(frame: window.contentView!.bounds)
        window.contentView = root
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        let first = UUID(), second = UUID(), third = UUID()
        let tab = UUID(), otherTab = UUID(), workspace = UUID(), otherWorkspace = UUID()
        let tree = TerminalSplitNode.split(axis: .vertical, ratio: 0.4, first: .leaf(sessionID: first), second: .leaf(sessionID: second))
        let state = ViewState(session: TerminalSession(id: first, workingDirectory: base, splitRoot: tree))
        let other = ViewState(session: TerminalSession(id: third, workingDirectory: base))
        var views: [TerminalTabContentView] = []
        func mount(_ state: ViewState, tabID: UUID, workspaceID: UUID) -> TerminalTabContentView {
            let view = TerminalTabContentView(tabID: tabID, controller: ghostty, persistentTerminals: terminals)
            view.frame = root.bounds
            view.onLeafSnapshotChanged = { _, leafID, snapshot in state.session.leafSnapshots[leafID] = snapshot }
            root.addSubview(view)
            view.update(session: state.session, workspaceID: workspaceID, repositoryRoot: base,
                        isActive: false, envVars: ["HOME": base.path, "ZDOTDIR": base.path])
            view.layoutSubtreeIfNeeded()
            views.append(view)
            return view
        }
        do {
            let view = mount(state, tabID: tab, workspaceID: workspace)
            _ = mount(other, tabID: otherTab, workspaceID: otherWorkspace)
            try await waitUntil {
                root.layoutSubtreeIfNeeded()
                let refs = Array(state.session.persistentReferences.values) + Array(other.session.persistentReferences.values)
                guard refs.count == 3 else { return false }
                for ref in refs where try await !service.isAttached(ref, owner: owner) { return false }
                return true
            }
            let refs = Array(state.session.persistentReferences.values) + Array(other.session.persistentReferences.values)
            var before: [UUID: TerminalProcessIdentity] = [:]
            for ref in refs { before[ref.leafID] = try await service.metadata(ref).shell }

            // The deck uses the same NSView when moving between terminal/Split/Swarm.
            let deck = NSView(frame: root.bounds)
            root.addSubview(deck)
            view.removeFromSuperview()
            deck.addSubview(view)
            view.setSurfaceActive(false)
            view.removeFromSuperview()
            root.addSubview(view)
            for ref in refs { #expect(try await service.metadata(ref).shell == before[ref.leafID]) }

            // Project switching destroys views. Reopening must attach, never spawn.
            for old in views { old.tearDown(); old.removeFromSuperview() }
            views.removeAll()
            try await waitUntil {
                for ref in refs where try await service.isAttached(ref, owner: owner) { return false }
                return true
            }
            _ = mount(state, tabID: tab, workspaceID: workspace)
            _ = mount(other, tabID: otherTab, workspaceID: otherWorkspace)
            try await waitUntil {
                root.layoutSubtreeIfNeeded()
                for ref in refs where try await !service.isAttached(ref, owner: owner) { return false }
                return true
            }
            for ref in refs { #expect(try await service.metadata(ref).shell == before[ref.leafID]) }
            #expect(state.session.splitRoot == tree)

            try await terminals.terminate(tabIDs: [tab], leafID: second)
            #expect(before[second]?.status == .gone)
            #expect(before[first]?.status == .alive)
            #expect(before[third]?.status == .alive)
            for old in views { old.tearDown(); old.removeFromSuperview() }
            try await terminals.terminate()
            for identity in before.values { #expect(identity.status == .gone) }
        } catch {
            func describe(_ view: NSView, depth: Int = 0) {
                print(String(repeating: " ", count: depth), String(describing: type(of: view)), view.frame,
                      (view as? NSTextField)?.stringValue ?? "")
                if let terminal = view as? HammertimeTerminalSurfaceView, let surface = terminal.attachedSurface {
                    for row in 0..<4 { print("terminal row", row, surface.readViewportRow(UInt32(row)) ?? "") }
                }
                for child in view.subviews { describe(child, depth: depth + 1) }
            }
            describe(root)
            print("Ghostty configuration:", String(describing: ghostty.lastConfigurationIssue))
            let records = try? terminals.store.allRecords()
            print("Attachment state:", records?.map { "\($0.reference.leafID): \($0.state), client=\(String(describing: $0.client?.pid))" } ?? [])
            for view in views { view.tearDown(); view.removeFromSuperview() }
            try? await terminals.terminate()
            window.close()
            throw error
        }
        window.close()
        try fm.removeItem(at: base)
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while try await !condition() {
            guard ContinuousClock.now < deadline else { throw PersistentTerminalError.unavailable("Timed out waiting for real Ghostty attachment") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

@MainActor
private final class ViewState {
    var session: TerminalSession
    init(session: TerminalSession) { self.session = session }
}

@MainActor
private final class DeckState {
    var value: AppWorkspaceState
    init(_ value: AppWorkspaceState) { self.value = value }
}

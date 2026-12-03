import Darwin
import Foundation

public struct PersistentTerminalRuntime: Equatable, Sendable {
    public let id: String
    public let directory: URL
    public var executableURL: URL { directory.appendingPathComponent("bin/tmux") }
    public var helperURL: URL { directory.appendingPathComponent("bin/hammer") }
    public var configurationURL: URL { directory.appendingPathComponent("tmux.conf") }
    public var environment: [String: String] {
        ["GHOSTTY_RESOURCES_DIR": directory.appendingPathComponent("Ghostty").path,
         "TERMINFO": directory.appendingPathComponent("terminfo").path]
    }

    public init(id: String, directory: URL) {
        self.id = id
        self.directory = directory
    }

    func validate() throws {
        guard PersistentTerminalReference.isValidRuntimeID(id) else { throw PersistentTerminalError.invalidReference }
        for url in [directory, directory.appendingPathComponent("bin"), executableURL, configurationURL] {
            var info = stat()
            let expectedType = (url == directory || url == directory.appendingPathComponent("bin")) ? S_IFDIR : S_IFREG
            guard lstat(url.path, &info) == 0, info.st_uid == geteuid(),
                  (info.st_mode & S_IFMT) == expectedType, (info.st_mode & 0o022) == 0,
                  url != configurationURL || info.st_size <= 65_536 else {
                throw PersistentTerminalError.incompatible("Runtime \(id) отсутствует или недоступен: \(url.lastPathComponent)")
            }
        }
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw PersistentTerminalError.incompatible("Не поддерживается конфигурация runtime \(id).")
        }
    }

    /// Only stock tmux options and bindings. No user config, prefix, or keyboard copy-mode interception.
    public static let configuration = """
    set -g status off
    set -g prefix None
    set -g prefix2 None
    unbind -a
    set -s escape-time 0
    set -s extended-keys on
    set -s extended-keys-format csi-u
    set -g mouse on
    set -g history-limit 10000
    set -g remain-on-exit on
    set -g update-environment "*"
    set -g set-titles on
    set -g set-titles-string "#{pane_title}"
    set -s set-clipboard on
    set -as terminal-features ",xterm-ghostty:RGB:extkeys:hyperlinks:clipboard"
    unbind -a -T copy-mode
    unbind -a -T copy-mode-vi
    bind -T copy-mode Any send-keys -X cancel \\; send-keys
    bind -T copy-mode-vi Any send-keys -X cancel \\; send-keys
    bind -T copy-mode WheelUpPane send-keys -X -N 5 scroll-up
    bind -T copy-mode-vi WheelUpPane send-keys -X -N 5 scroll-up
    bind -T copy-mode WheelDownPane send-keys -X -N 5 scroll-down
    bind -T copy-mode-vi WheelDownPane send-keys -X -N 5 scroll-down
    bind -T copy-mode MouseDown1Pane select-pane
    bind -T copy-mode-vi MouseDown1Pane select-pane
    bind -T copy-mode MouseDrag1Pane select-pane \\; send-keys -X begin-selection
    bind -T copy-mode-vi MouseDrag1Pane select-pane \\; send-keys -X begin-selection
    bind -T copy-mode MouseDragEnd1Pane send-keys -X copy-selection-and-cancel
    bind -T copy-mode-vi MouseDragEnd1Pane send-keys -X copy-selection-and-cancel
    bind -T copy-mode DoubleClick1Pane select-pane \\; send-keys -X select-word \\; send-keys -X copy-selection-and-cancel
    bind -T copy-mode-vi DoubleClick1Pane select-pane \\; send-keys -X select-word \\; send-keys -X copy-selection-and-cancel
    bind -T copy-mode TripleClick1Pane select-pane \\; send-keys -X select-line \\; send-keys -X copy-selection-and-cancel
    bind -T copy-mode-vi TripleClick1Pane select-pane \\; send-keys -X select-line \\; send-keys -X copy-selection-and-cancel
    """ + "\n"
}

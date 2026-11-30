import Foundation

public struct GitCommandLogEntry: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let workingDirectory: URL
    public let arguments: [String]
    public let stdout: String
    public let stderr: String
    public let exitCode: Int32
    public let hint: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        workingDirectory: URL,
        arguments: [String],
        stdout: String,
        stderr: String,
        exitCode: Int32,
        hint: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.workingDirectory = workingDirectory
        self.arguments = arguments
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
        self.hint = hint
    }

    public var commandLine: String {
        "git " + arguments.joined(separator: " ")
    }
}

public enum GitErrorDiagnostics {
    public static func hint(stderr: String, stdout: String = "") -> String? {
        let combined = (stderr + "\n" + stdout).lowercased()

        if combined.contains("host key verification failed") {
            return "SSH host key is not trusted yet. Connect once via SSH in Terminal to verify and add the host key."
        }

        let sshAuthIndicators = [
            "permission denied (publickey)",
            "ssh_askpass",
            "enter passphrase",
            "sign_and_send_pubkey",
            "load key",
        ]
        if sshAuthIndicators.contains(where: { combined.contains($0) }) {
            return "SSH authentication failed (your key may require a passphrase or isn't loaded in ssh-agent). Run `ssh-add --apple-use-keychain` in Terminal and retry."
        }

        if combined.contains("could not read from remote repository"),
           combined.contains("ssh") || combined.contains("publickey") || combined.contains("authentication") {
            return "SSH authentication failed (your key may require a passphrase or isn't loaded in ssh-agent). Run `ssh-add --apple-use-keychain` in Terminal and retry."
        }

        if combined.contains("terminal prompts disabled") || combined.contains("could not read username") {
            return "Git credentials could not be prompted in non-interactive mode. Configure a credential helper (e.g. osxkeychain) or run the command in Terminal."
        }

        return nil
    }
}

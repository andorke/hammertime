import Darwin
import Foundation

/// Bounded, noninteractive control commands; never owns a terminal or its payload.
enum TerminalControlCommand {
    struct Output: Sendable {
        var stdout: String
        var stderr: String
        var exitCode: Int32
    }

    static func run(executable: URL, arguments: [String], environment: [String: String]? = nil,
                    timeout: TimeInterval = 4, outputLimit: Int = 131_072) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try execute(executable: executable, arguments: arguments, environment: environment,
                                timeout: timeout, outputLimit: outputLimit)
                })
            }
        }
    }

    private static func execute(executable: URL, arguments: [String], environment: [String: String]?,
                                timeout: TimeInterval, outputLimit: Int) throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let pipes = [stdout, stderr]
        defer {
            for pipe in pipes {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
        }
        for pipe in pipes {
            let fd = pipe.fileHandleForReading.fileDescriptor
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != -1 else {
                throw PersistentTerminalError.io("Не удалось настроить канал runtime.")
            }
        }
        try process.run()
        for pipe in pipes { try pipe.fileHandleForWriting.close() }
        let identity = TerminalProcessIdentity.read(pid: process.processIdentifier)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var output = [Data(), Data()]
        var open = [true, true]
        var buffer = [UInt8](repeating: 0, count: 8192)
        do {
            while process.isRunning || open.contains(true) {
                guard ProcessInfo.processInfo.systemUptime < deadline else {
                    throw PersistentTerminalError.unavailable("Runtime не ответил вовремя.")
                }
                for index in pipes.indices where open[index] {
                    let fd = pipes[index].fileHandleForReading.fileDescriptor
                    let count = Darwin.read(fd, &buffer, buffer.count)
                    if count > 0 {
                        guard output[0].count + output[1].count + count <= outputLimit else {
                            throw PersistentTerminalError.unavailable("Превышен размер ответа runtime.")
                        }
                        output[index].append(contentsOf: buffer.prefix(count))
                    } else if count == 0 {
                        open[index] = false
                    } else if errno != EAGAIN && errno != EINTR {
                        throw PersistentTerminalError.io("Не удалось прочитать ответ runtime.")
                    }
                }
                var descriptors = pipes.indices.map {
                    pollfd(fd: open[$0] ? pipes[$0].fileHandleForReading.fileDescriptor : -1,
                           events: Int16(POLLIN | POLLHUP), revents: 0)
                }
                if open.contains(true) { _ = poll(&descriptors, nfds_t(descriptors.count), 10) }
                else if process.isRunning { usleep(1_000) }
            }
        } catch {
            // Kill only our short-lived CLI child, never a backend/session process group.
            if process.isRunning, identity?.status == .alive { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            throw error
        }
        process.waitUntilExit()
        return Output(stdout: String(decoding: output[0], as: UTF8.self),
                      stderr: String(decoding: output[1], as: UTF8.self), exitCode: process.terminationStatus)
    }
}

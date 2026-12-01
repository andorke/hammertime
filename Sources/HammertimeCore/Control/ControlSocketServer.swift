import Darwin
import Foundation

public enum ControlSocketError: Error, LocalizedError, Sendable {
    case pathTooLong(String)
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(Int32)
    case writeFailed(Int32)
    case readFailed(Int32)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .pathTooLong(let path):
            return "Unix socket path exceeds sun_path limit: \(path)"
        case .socketCreationFailed(let code):
            return "Failed to create Unix socket (errno \(code))"
        case .bindFailed(let code):
            return "Failed to bind Unix socket (errno \(code))"
        case .listenFailed(let code):
            return "Failed to listen on Unix socket (errno \(code))"
        case .connectFailed(let code):
            return "Failed to connect to Unix socket (errno \(code))"
        case .writeFailed(let code):
            return "Failed to write to Unix socket (errno \(code))"
        case .readFailed(let code):
            return "Failed to read from Unix socket (errno \(code))"
        case .invalidResponse:
            return "Invalid response from control server"
        }
    }
}

public final class ControlSocketServer: @unchecked Sendable {
    public let socketURL: URL
    public let symlinkURL: URL?
    public let maxConcurrentConnections: Int

    private static let ioQueueKey = DispatchSpecificKey<UInt8>()
    private let handler: @Sendable (ControlRequest) async -> ControlResponse
    private let acceptQueue = DispatchQueue(label: "com.hammertime.control.accept", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "com.hammertime.control.io", qos: .userInitiated, attributes: .concurrent)
    private let connectionSemaphore: DispatchSemaphore
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var isRunning = false
    private var _onBeforeWriteResponse: (@Sendable () -> Void)?

    var onBeforeWriteResponse: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onBeforeWriteResponse
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _onBeforeWriteResponse = newValue
        }
    }

    static var isOnIOQueue: Bool {
        DispatchQueue.getSpecific(key: ioQueueKey) == 1
    }

    public init(
        socketURL: URL = ControlSocketPath.socketURL(),
        symlinkURL: URL? = ControlSocketPath.symlinkURL(),
        maxConcurrentConnections: Int = 16,
        handler: @escaping @Sendable (ControlRequest) async -> ControlResponse
    ) {
        self.socketURL = socketURL.standardizedFileURL
        self.symlinkURL = symlinkURL?.standardizedFileURL
        self.maxConcurrentConnections = max(1, maxConcurrentConnections)
        self.connectionSemaphore = DispatchSemaphore(value: self.maxConcurrentConnections)
        self.handler = handler
        self.ioQueue.setSpecific(key: Self.ioQueueKey, value: 1)
    }

    deinit {
        stop()
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isRunning else { return }

        let parentDir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        chmod(parentDir.path, 0o700)

        let path = socketURL.path
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < maxPathLen else {
            throw ControlSocketError.pathTooLong(path)
        }

        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ControlSocketError.socketCreationFailed(errno)
        }

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        withUnsafeMutablePointer(to: &addr.sun_path) { sunPathPtr in
            sunPathPtr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cStr in
                for (index, byte) in pathBytes.enumerated() {
                    cStr[index] = CChar(bitPattern: byte)
                }
                cStr[pathBytes.count] = 0
            }
        }

        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw ControlSocketError.bindFailed(err)
        }

        chmod(path, 0o600)

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            unlink(path)
            throw ControlSocketError.listenFailed(err)
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        if let symlinkURL {
            let linkPath = symlinkURL.path
            let linkDir = symlinkURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: linkDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            chmod(linkDir.path, 0o700)
            unlink(linkPath)
            _ = Darwin.symlink(path, linkPath)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }

        listenFD = fd
        readSource = source
        isRunning = true
        source.resume()
    }

    public func stop() {
        lock.lock()
        let wasRunning = isRunning
        let source = readSource
        isRunning = false
        readSource = nil
        listenFD = -1
        lock.unlock()

        guard wasRunning else { return }
        source?.cancel()

        let path = socketURL.path
        unlink(path)

        if let symlinkURL {
            let linkPath = symlinkURL.path
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath),
               dest == path {
                unlink(linkPath)
            }
        }
    }

    private func acceptPendingConnections() {
        lock.lock()
        let fd = listenFD
        lock.unlock()
        guard fd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var clientAddrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(fd, sockPtr, &clientAddrLen)
                }
            }
            if clientFD < 0 {
                if errno == EWOULDBLOCK || errno == EAGAIN {
                    break
                }
                break
            }

            guard Self.isAuthorizedPeer(clientFD) else {
                Darwin.close(clientFD)
                continue
            }

            enqueueAcceptedClient(clientFD)
        }
    }

    func enqueueAcceptedClient(_ clientFD: Int32) {
        let clientFlags = fcntl(clientFD, F_GETFL, 0)
        if clientFlags >= 0, (clientFlags & O_NONBLOCK) != 0 {
            _ = fcntl(clientFD, F_SETFL, clientFlags & ~O_NONBLOCK)
        }

        var one: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        Self.setSocketTimeout(clientFD, seconds: 2.0)

        connectionSemaphore.wait()
        let handler = self.handler
        let ioQueue = self.ioQueue
        let semaphore = self.connectionSemaphore
        let beforeWrite = self.onBeforeWriteResponse
        ioQueue.async {
            Self.handleClientConnection(
                clientFD,
                handler: handler,
                ioQueue: ioQueue,
                semaphore: semaphore,
                onBeforeWriteResponse: beforeWrite
            )
        }
    }

    private static func handleClientConnection(
        _ clientFD: Int32,
        handler: @escaping @Sendable (ControlRequest) async -> ControlResponse,
        ioQueue: DispatchQueue,
        semaphore: DispatchSemaphore,
        onBeforeWriteResponse: (@Sendable () -> Void)?
    ) {
        guard let lineData = readLine(from: clientFD, maxBytes: 65_536) else {
            onBeforeWriteResponse?()
            writeResponse(.failure("empty or unreadable request"), to: clientFD)
            Darwin.close(clientFD)
            semaphore.signal()
            return
        }

        let request: ControlRequest
        do {
            request = try JSONDecoder().decode(ControlRequest.self, from: lineData)
        } catch {
            onBeforeWriteResponse?()
            writeResponse(.failure("invalid request: \(error.localizedDescription)"), to: clientFD)
            Darwin.close(clientFD)
            semaphore.signal()
            return
        }

        Task {
            let response = await handler(request)
            ioQueue.async {
                onBeforeWriteResponse?()
                writeResponse(response, to: clientFD)
                Darwin.close(clientFD)
                semaphore.signal()
            }
        }
    }

    private static func readLine(from fd: Int32, maxBytes: Int) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)

        while buffer.count < maxBytes {
            let n = Darwin.read(fd, &chunk, min(chunk.count, maxBytes - buffer.count))
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 {
                break
            }
            if let newlineIdx = chunk[0..<n].firstIndex(of: UInt8(ascii: "\n")) {
                buffer.append(contentsOf: chunk[0..<newlineIdx])
                return buffer
            }
            buffer.append(contentsOf: chunk[0..<n])
        }

        return buffer.isEmpty ? nil : buffer
    }

    private static func writeResponse(_ response: ControlResponse, to fd: Int32) {
        guard var data = try? JSONEncoder().encode(response) else { return }
        data.append(UInt8(ascii: "\n"))
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < data.count {
                let written = Darwin.write(fd, base.advanced(by: totalSent), data.count - totalSent)
                if written < 0 {
                    if errno == EINTR { continue }
                    return
                }
                if written == 0 {
                    return
                }
                totalSent += written
            }
        }
    }

    static func isAuthorizedPeer(_ fd: Int32, expectedUID: uid_t = geteuid()) -> Bool {
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0 else {
            return false
        }
        return peerUID == expectedUID
    }

    static func setSocketTimeout(_ fd: Int32, seconds: Double) {
        let secs = Int(seconds)
        let usecs = Int32((seconds - Double(secs)) * 1_000_000)
        var tv = timeval(tv_sec: secs, tv_usec: usecs)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }
}

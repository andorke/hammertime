import Darwin
import Foundation

public enum ControlSocketClient {
    public static func send(
        _ request: ControlRequest,
        socketPath: String,
        timeoutSeconds: Double = 1.0,
        expectedOwner: TerminalProcessIdentity? = nil
    ) throws -> ControlResponse {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < maxPathLen else {
            throw ControlSocketError.pathTooLong(socketPath)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ControlSocketError.socketCreationFailed(errno)
        }
        defer { Darwin.close(fd) }

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        ControlSocketServer.setSocketTimeout(fd, seconds: timeoutSeconds)

        withUnsafeMutablePointer(to: &addr.sun_path) { sunPathPtr in
            sunPathPtr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cStr in
                for (index, byte) in pathBytes.enumerated() {
                    cStr[index] = CChar(bitPattern: byte)
                }
                cStr[pathBytes.count] = 0
            }
        }

        let addrLen = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + pathBytes.count + 1)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard connectResult == 0 else {
            throw ControlSocketError.connectFailed(errno)
        }
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
            throw ControlSocketError.connectFailed(EPERM)
        }
        if let expectedOwner {
            var peerPID: pid_t = 0
            var size = socklen_t(MemoryLayout<pid_t>.size)
            guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &size) == 0,
                  TerminalProcessIdentity.read(pid: peerPID) == expectedOwner else {
                throw ControlSocketError.connectFailed(EPERM)
            }
        }

        var payload = try JSONEncoder().encode(request)
        payload.append(UInt8(ascii: "\n"))

        try payload.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalSent = 0
            while totalSent < payload.count {
                let written = Darwin.write(fd, base.advanced(by: totalSent), payload.count - totalSent)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw ControlSocketError.writeFailed(errno)
                }
                if written == 0 {
                    throw ControlSocketError.writeFailed(EPIPE)
                }
                totalSent += written
            }
        }

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while responseData.count < 65_536 {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw ControlSocketError.readFailed(errno)
            }
            if n == 0 {
                break
            }
            if let newlineIdx = chunk[0..<n].firstIndex(of: UInt8(ascii: "\n")) {
                responseData.append(contentsOf: chunk[0..<newlineIdx])
                break
            }
            responseData.append(contentsOf: chunk[0..<n])
        }

        guard !responseData.isEmpty,
              let decoded = try? JSONDecoder().decode(ControlResponse.self, from: responseData) else {
            throw ControlSocketError.invalidResponse
        }
        return decoded
    }
}

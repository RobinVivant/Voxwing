import Darwin
import Foundation

/// Newline-delimited JSON over one AF_UNIX connection per operation. All
/// descriptors are nonblocking, so a trickle of bytes cannot extend a deadline.
enum AgentSocket {
    static let directory = Product.supportDirectory.appending(path: "Agent", directoryHint: .isDirectory)
    static let requestLimit = 16 * 1024
    static let responseLimit = 512 * 1024

    static func path(in directory: URL) -> String {
        directory.appending(path: "agent.sock").path
    }

    static func make() throws -> Int32 {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw AgentFailure.unavailable }
        do {
            try configure(socket)
            return socket
        } catch {
            close(socket)
            throw error
        }
    }

    static func configure(_ fd: Int32) throws {
        var flag: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
            fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag))) == 0
        else { throw AgentFailure.unavailable }
    }

    static func sameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid()
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path), !path.utf8.contains(0) else {
            throw AgentFailure.unsafeSocket
        }
        let count = MemoryLayout<sockaddr_un>.size
        address.sun_len = UInt8(count)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(count)) }
        }
    }

    static func inspect(_ path: String, type: mode_t, permissions: mode_t) throws -> ino_t {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw AgentFailure.unavailable }
        guard info.st_uid == geteuid(), info.st_mode & S_IFMT == type, info.st_mode & 0o777 == permissions else {
            throw AgentFailure.unsafeSocket
        }
        return info.st_ino
    }

    static func connect(_ fd: Int32, directory: URL) throws {
        let path = path(in: directory)
        _ = try inspect(directory.path, type: S_IFDIR, permissions: 0o700)
        _ = try inspect(path, type: S_IFSOCK, permissions: 0o600)
        let result = try withAddress(path) { Darwin.connect(fd, $0, $1) }
        if result != 0 {
            guard errno == EINPROGRESS else { throw AgentFailure.unavailable }
            try wait(fd, for: POLLOUT, until: .now() + .seconds(2))
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0, socketError == 0 else {
                throw AgentFailure.unavailable
            }
        }
        guard sameUser(fd) else { throw AgentFailure.unsafeSocket }
    }

    static func read(_ fd: Int32, limit: Int, seconds: Int) throws -> Data {
        let deadline = DispatchTime.now() + .seconds(seconds)
        var buffer = [UInt8](repeating: 0, count: 8192)
        var data = Data()
        while true {
            try wait(fd, for: POLLIN, until: deadline)
            let count = recv(fd, &buffer, buffer.count, 0)
            if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard count > 0 else { throw AgentFailure.unavailable }
            let part = buffer.prefix(count).prefix { $0 != 10 }
            guard data.count + part.count <= limit else { throw AgentFailure.tooLarge }
            data.append(contentsOf: part)
            if part.count < count { return data }
        }
    }

    static func write(_ fd: Int32, _ data: Data) throws {
        let deadline = DispatchTime.now() + .seconds(3)
        var frame = data
        frame.append(10)
        try frame.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { throw AgentFailure.invalid }
            var written = 0
            while written < bytes.count {
                try wait(fd, for: POLLOUT, until: deadline)
                let count = send(fd, start.advanced(by: written), bytes.count - written, 0)
                if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard count > 0 else { throw AgentFailure.unavailable }
                written += count
            }
        }
    }

    private static func wait(_ fd: Int32, for event: Int32, until deadline: DispatchTime) throws {
        var descriptor = pollfd(fd: fd, events: Int16(event), revents: 0)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { throw AgentFailure.timeout }
            let remaining = (deadline.uptimeNanoseconds - now) / 1_000_000
            let ready = poll(&descriptor, 1, Int32(max(1, remaining)))
            if ready < 0 && errno == EINTR { continue }
            guard ready != 0 else { throw AgentFailure.timeout }
            guard ready > 0, descriptor.revents & Int16(event) != 0 else { throw AgentFailure.unavailable }
            return
        }
    }
}

/// The executable only needs this client. It never opens the vault or keychain.
public struct AgentClient: Sendable {
    private let directory: URL

    public init() { self.directory = AgentSocket.directory }
    init(directory: URL) { self.directory = directory }

    public func call(_ request: AgentQuery) throws -> Data {
        try request.validate()
        let fd = try AgentSocket.make()
        defer { close(fd) }
        try AgentSocket.connect(fd, directory: directory)
        let data = try JSONEncoder().encode(request)
        guard data.count <= AgentSocket.requestLimit else { throw AgentFailure.tooLarge }
        try AgentSocket.write(fd, data)
        let result = try AgentSocket.read(fd, limit: AgentSocket.responseLimit, seconds: 8)
        guard let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any] else {
            throw AgentFailure.failed
        }
        if let message = object["error"] as? String { throw AgentFailure(rawValue: message) ?? .failed }
        return result
    }
}

import Darwin
import Foundation

/// Enabled and stopped by the app. No independent background service, access
/// token, persistent search index or cached meeting snapshot survives stop().
@MainActor
public final class AgentBridgeServer {
    public typealias Meetings = @MainActor @Sendable () -> [Meeting]

    private let directory: URL
    private var provider: Meetings?
    private var source: DispatchSourceRead?
    private var socketInode: ino_t?
    private var clients: [Int32: Task<Void, Never>] = [:]
    private var recent: [ContinuousClock.Instant] = []

    public init() { directory = AgentSocket.directory }
    init(directory: URL) { self.directory = directory }
    isolated deinit { stop() }

    public var isRunning: Bool { source != nil }

    public func start(meetings: @escaping Meetings) throws {
        if isRunning {
            provider = meetings
            return
        }
        let path = AgentSocket.path(in: directory)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = try AgentSocket.inspect(directory.path, type: S_IFDIR, permissions: 0o700)
        try removeStaleEndpoint(path)
        let fd = try AgentSocket.make()
        do {
            let code = try AgentSocket.withAddress(path) { Darwin.bind(fd, $0, $1) }
            guard code == 0 else { throw AgentFailure.unavailable }
            guard chmod(path, 0o600) == 0 else { throw AgentFailure.unsafeSocket }
            socketInode = try AgentSocket.inspect(path, type: S_IFSOCK, permissions: 0o600)
            guard listen(fd, 8) == 0 else { throw AgentFailure.unavailable }
        } catch {
            close(fd)
            removeBoundEndpoint()
            throw error
        }

        let listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        listener.setCancelHandler { close(fd) }
        listener.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.acceptPending(fd) }
        }
        source = listener
        provider = meetings
        listener.resume()
    }

    public func stop() {
        provider = nil
        source?.cancel()
        source = nil
        removeBoundEndpoint()
        disconnectClients()
        recent.removeAll()
    }

    public func disconnectClients() {
        for (fd, task) in clients {
            task.cancel()
            // Interrupt an in-progress read/write. Only the peer task closes
            // this descriptor, so it cannot be reused under a pending syscall.
            shutdown(fd, SHUT_RDWR)
        }
    }

    private func removeBoundEndpoint() {
        guard let inode = socketInode else { return }
        socketInode = nil
        let path = AgentSocket.path(in: directory)
        if (try? AgentSocket.inspect(path, type: S_IFSOCK, permissions: 0o600)) == inode {
            unlink(path)
        }
    }

    private func removeStaleEndpoint(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return }
            throw AgentFailure.unsafeSocket
        }
        let inode = try AgentSocket.inspect(path, type: S_IFSOCK, permissions: 0o600)
        let probe = try AgentSocket.make()
        defer { close(probe) }
        let status = try AgentSocket.withAddress(path) { Darwin.connect(probe, $0, $1) }
        guard status != 0, errno == ECONNREFUSED else { throw AgentFailure.alreadyRunning }
        guard try AgentSocket.inspect(path, type: S_IFSOCK, permissions: 0o600) == inode, unlink(path) == 0 else {
            throw AgentFailure.unsafeSocket
        }
    }

    private func acceptPending(_ listener: Int32) {
        guard source?.handle == UInt(listener) else { return }
        // Keep a flood of local connections from monopolizing the main actor.
        for _ in 0..<8 {
            let fd = Darwin.accept(listener, nil, nil)
            guard fd >= 0 else { return }
            guard AgentSocket.sameUser(fd), (try? AgentSocket.configure(fd)) != nil, clients.count < 4 else {
                close(fd)
                continue
            }
            let now = ContinuousClock.now
            recent.removeAll { $0.duration(to: now) >= .seconds(10) }
            let throttled = recent.count >= 40
            if !throttled { recent.append(now) }
            clients[fd] = Task { [weak self] in
                defer {
                    self?.clients.removeValue(forKey: fd)
                    close(fd)
                }
                let response: Data
                do {
                    if throttled { throw AgentFailure.busy }
                    let data = try await Self.io { try AgentSocket.read(fd, limit: AgentSocket.requestLimit, seconds: 2) }
                    try Task.checkCancellation()
                    guard let query = try? JSONDecoder().decode(AgentQuery.self, from: data) else {
                        throw AgentFailure.invalid
                    }
                    try query.validate()
                    guard let shared = self?.provider?().filter(\.agentReadable) else { return }
                    let result = try await Self.evaluate(query, meetings: shared)
                    try Task.checkCancellation()
                    guard let current = self?.provider?().filter(\.agentReadable), current == shared else {
                        throw AgentFailure.changed
                    }
                    response = result
                } catch {
                    let failure = error as? AgentFailure ?? .failed
                    response = Data("{\"error\":\"\(failure.rawValue)\"}".utf8)
                }
                guard !Task.isCancelled, self?.isRunning == true else { return }
                try? await Self.io { try AgentSocket.write(fd, response) }
            }
        }
    }

    @concurrent
    private static func evaluate(_ query: AgentQuery, meetings: [Meeting]) async throws -> Data {
        try Task.checkCancellation()
        return try AgentDataset.evaluate(query, meetings: meetings)
    }

    // Polling an idle local socket must not block either the main actor or
    // Swift's cooperative thread pool. Four peers bound the outstanding calls.
    private static func io<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(with: Result(catching: operation)) }
        }
    }
}

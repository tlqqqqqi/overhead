import Darwin
import Foundation

/// What the server hands the module, on the main actor.
enum AgentServerEvent: Sendable {
    case message(HookMessage)
    /// A waiting request's bridge hung up before an answer.
    case closed(String)
}

/// Where hook messages come from and where answers go. The real one is a Unix socket; tests
/// of the module use a fake.
@MainActor
protocol AgentServing: AnyObject {
    func start(_ handler: @escaping @MainActor @Sendable (AgentServerEvent) -> Void) throws
    func stop()
    /// Sends the user's decision to the request's bridge and hangs up.
    func answer(_ id: String, _ decision: AgentSessions.Decision)
    /// Hangs up on a request with no decision: the agent's terminal prompt takes over.
    func dismiss(_ id: String)
}

enum AgentServerError: Error {
    case cannotListen(String)
}

/// The Unix socket the bridge script talks to: mode 0600 in a
/// 0700 directory, every peer's uid checked, one message per connection. A permission request
/// keeps its connection open until it is answered, dismissed or the bridge hangs up; the reply
/// is `<request id> allow|deny` and nothing else is ever written.
@MainActor
final class AgentSocketServer: AgentServing {
    /// `~/Library/Application Support/Overhead`, shared with the status line wrapper.
    nonisolated static var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Overhead", isDirectory: true)
    }

    nonisolated static var defaultPath: String { supportDirectory.appendingPathComponent("agents.sock").path }

    private let path: String
    private let peerAllowed: @Sendable (uid_t) -> Bool
    private var io: SocketIO?

    init(path: String = AgentSocketServer.defaultPath, peerAllowed: @escaping @Sendable (uid_t) -> Bool = { $0 == getuid() }) {
        self.path = path
        self.peerAllowed = peerAllowed
    }

    func start(_ handler: @escaping @MainActor @Sendable (AgentServerEvent) -> Void) throws {
        guard io == nil else { return }
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        guard let (fd, identity) = UnixSocket.listen(path: path) else { throw AgentServerError.cannotListen(path) }
        let io = SocketIO(fd: fd, path: path, identity: identity, peerAllowed: peerAllowed) { event in
            DispatchQueue.main.async { MainActor.assumeIsolated { handler(event) } }
        }
        io.resume()
        self.io = io
    }

    func stop() {
        io?.stop()
        io = nil
    }

    func answer(_ id: String, _ decision: AgentSessions.Decision) { io?.finish(id, reply: decision.rawValue) }

    func dismiss(_ id: String) { io?.finish(id, reply: nil) }
}

/// The socket's state, touched only on its own serial queue.
///
/// The bridge's `nc` half-closes its side once it has sent the line, so end-of-file on read
/// does not mean the bridge left. A waiting request is watched through its peer's pid instead
/// (`LOCAL_PEERPID`), checked every second: when that process is gone, so is the request.
private final class SocketIO: @unchecked Sendable {
    private final class Connection {
        let fd: Int32
        let peerPID: pid_t
        var source: DispatchSourceRead?
        var buffer = Data()
        var requestId: String?
        /// The harness that sent the waiting request; only it may cancel the request.
        var agent: AgentKind?
        var isRead = false
        var isDropped = false
        var isSourceDone = false
        init(fd: Int32, peerPID: pid_t) {
            self.fd = fd
            self.peerPID = peerPID
        }
    }

    static let probeInterval: DispatchTimeInterval = .seconds(1)

    private let queue = DispatchQueue(label: "overhead.agents.socket")
    private let listenFD: Int32
    private let path: String
    /// The socket file this server bound; another instance may since have bound its own there.
    private let identity: UnixSocket.Identity
    private let peerAllowed: @Sendable (uid_t) -> Bool
    private let deliver: @Sendable (AgentServerEvent) -> Void
    private var listener: DispatchSourceRead?
    private var probe: DispatchSourceTimer?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private var pending: [String: Connection] = [:]

    init(
        fd: Int32, path: String, identity: UnixSocket.Identity,
        peerAllowed: @escaping @Sendable (uid_t) -> Bool, deliver: @escaping @Sendable (AgentServerEvent) -> Void
    ) {
        listenFD = fd
        self.path = path
        self.identity = identity
        self.peerAllowed = peerAllowed
        self.deliver = deliver
    }

    func resume() {
        queue.sync {
            let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
            source.setEventHandler { [unowned self] in acceptAll() }
            let fd = listenFD
            source.setCancelHandler { close(fd) }
            listener = source
            source.resume()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.probeInterval, repeating: Self.probeInterval)
            timer.setEventHandler { [unowned self] in probePending() }
            probe = timer
            timer.resume()
        }
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            probe?.cancel()
            probe = nil
            for connection in connections.values { drop(connection) }
            pending.removeAll()
            if UnixSocket.identity(of: path) == identity { unlink(path) }
        }
    }

    func finish(_ id: String, reply: String?) {
        queue.async { [self] in
            guard let connection = pending.removeValue(forKey: id) else { return }
            if let reply {
                let line = "\(id) \(reply)\n"
                _ = line.withCString { write(connection.fd, $0, strlen($0)) }
            }
            drop(connection)
        }
    }

    private func acceptAll() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { return }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(fd, &uid, &gid) == 0, peerAllowed(uid) else {
                close(fd)
                continue
            }
            UnixSocket.prepare(fd)
            let connection = Connection(fd: fd, peerPID: UnixSocket.peerPID(fd))
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [unowned self, unowned connection] in readable(connection) }
            source.setCancelHandler { [connection] in
                connection.isSourceDone = true
                if connection.isDropped { close(connection.fd) }
            }
            connection.source = source
            connections[ObjectIdentifier(connection)] = connection
            source.resume()
        }
    }

    private func readable(_ connection: Connection) {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let count = read(connection.fd, &chunk, chunk.count)
        if count > 0 {
            guard !connection.isRead else { return }
            connection.buffer.append(chunk, count: count)
            if let newline = connection.buffer.firstIndex(of: 10) {
                connection.isRead = true
                handle(connection.buffer[connection.buffer.startIndex..<newline], on: connection)
            } else if connection.buffer.count > HookMessage.maxLineBytes {
                drop(connection)
            }
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
            // Our plugins never half-close: their end-of-file means the request was let go.
            let fromPlugin = connection.agent == .omp || connection.agent == .opencode
            if connection.isRead, connection.requestId != nil, count == 0, !fromPlugin {
                // The bridge's half-close: stop reading, keep waiting for the answer.
                connection.source?.cancel()
            } else {
                hangUp(connection)
            }
        }
    }

    private func handle(_ line: Data, on connection: Connection) {
        if let cancel = HookMessage.decodeCancel(Data(line)) {
            // A plugin's request was answered in the harness first: drop its question.
            drop(connection)
            if let waiting = pending[cancel.requestId], waiting.agent == cancel.agent { hangUp(waiting) }
            return
        }
        guard let message = HookMessage.decode(Data(line)) else {
            drop(connection)
            return
        }
        switch message.mode {
        case .event:
            drop(connection)
        case .permission:
            guard pending[message.requestId] == nil else {
                drop(connection)
                return
            }
            connection.requestId = message.requestId
            connection.agent = message.agent
            pending[message.requestId] = connection
        }
        deliver(.message(message))
    }

    private func probePending() {
        for connection in pending.values where connection.peerPID > 0 {
            if kill(connection.peerPID, 0) != 0, errno == ESRCH { hangUp(connection) }
        }
    }

    /// The bridge left: a waiting request is reported closed.
    private func hangUp(_ connection: Connection) {
        if let id = connection.requestId, pending[id] === connection {
            pending.removeValue(forKey: id)
            deliver(.closed(id))
        }
        drop(connection)
    }

    private func drop(_ connection: Connection) {
        guard !connection.isDropped else { return }
        connection.isDropped = true
        connections.removeValue(forKey: ObjectIdentifier(connection))
        if connection.isSourceDone {
            close(connection.fd)
        } else {
            // The cancel handler closes the descriptor.
            connection.source?.cancel()
        }
    }
}

/// Small POSIX helpers for the agents' Unix socket.
enum UnixSocket {
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }

    @discardableResult
    static func bind(_ fd: Int32, path: String) -> Bool {
        guard var address = address(path) else { return false }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    /// A socket file's device and inode.
    struct Identity: Equatable, Sendable {
        var device: dev_t
        var inode: ino_t
    }

    static func identity(of path: String) -> Identity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Identity(device: info.st_dev, inode: info.st_ino)
    }

    /// A listening, non-blocking socket at `path` with mode 0600, and the identity of the file
    /// it bound; a stale file there is removed.
    static func listen(path: String) -> (Int32, Identity)? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        unlink(path)
        guard bind(fd, path: path), let identity = identity(of: path), chmod(path, 0o600) == 0,
              Darwin.listen(fd, 16) == 0
        else {
            close(fd)
            return nil
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        return (fd, identity)
    }

    /// The connected peer's process id, or 0 when unknown.
    static func peerPID(_ fd: Int32) -> pid_t {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 ? pid : 0
    }

    /// Non-blocking, and a hung-up peer is an error rather than a SIGPIPE.
    static func prepare(_ fd: Int32) {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }
}

import Darwin
import Foundation

public final class LocalServer {
    public typealias Handler = @MainActor @Sendable (Request) async -> Response

    private let root: URL
    private let lock: Int32
    private var listener: Int32 = -1
    public var path: String { root.appendingPathComponent("api.sock").path }

    public init(root: URL) throws {
        self.root = root
        try Journal.privateDirectory(root)
        let fd = open(root.appendingPathComponent("server.lock").path, O_CLOEXEC | O_RDWR | O_NOFOLLOW | O_CREAT, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if fd >= 0 { close(fd) }
            throw Failure(409, "already_running", "Ripcord is already running or the socket lock is unavailable.")
        }
        lock = fd
    }

    deinit {
        if listener >= 0 {
            shutdown(listener, SHUT_RDWR)
            close(listener)
            unlink(path)
        }
        close(lock)
    }

    public func start(handler: @escaping Handler) throws {
        guard listener == -1 else { throw Failure(409, "already_running", "Already listening.") }
        let unavailable = Failure(500, "socket", "Cannot create Ripcord’s local socket.")
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw unavailable }
        var success = false
        defer { if !success { close(fd) } }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_un()
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw unavailable }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { dest in
            bytes.withUnsafeBytes { src in dest.copyMemory(from: src) }
        }
        var fileInfo = stat()
        if lstat(path, &fileInfo) == 0 {
            guard fileInfo.st_uid == getuid(), (fileInfo.st_mode & S_IFMT) == S_IFSOCK,
                  unlink(path) == 0 else { throw unavailable }
        }
        let bound = withUnsafePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else { throw unavailable }
        success = true
        listener = fd
        DispatchQueue(label: "app.ripcord.accept", qos: .userInitiated).async {
            let slots = DispatchSemaphore(value: 8)
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    break
                }
                var uid: uid_t = 0, gid: gid_t = 0
                guard getpeereid(client, &uid, &gid) == 0, uid == getuid(),
                      slots.wait(timeout: .now()) == .success else {
                    close(client)
                    continue
                }
                _ = fcntl(client, F_SETFD, FD_CLOEXEC)
                Task.detached(priority: .userInitiated) {
                    defer { close(client); slots.signal() }
                    var reply: Response
                    do {
                        let request = try Self.readRequest(client)
                        reply = await handler(request)
                    } catch {
                        reply = .error(error)
                    }
                    Self.sendReply(client, reply.wire)
                }
            }
        }
    }

    private static func readRequest(_ fd: Int32) throws -> Request {
        var yes: Int32 = 1
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while ContinuousClock.now < deadline {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { break }
            data.append(contentsOf: buffer.prefix(count))
            if let result = try Request.parse(data) { return result }
        }
        throw Failure(400, "incomplete", "The local request was incomplete.")
    }

    private static func sendReply(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, base.advanced(by: offset), buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                offset += n
            }
        }
    }
}

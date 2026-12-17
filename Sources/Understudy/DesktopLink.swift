import Darwin
import Foundation
import Security

/// One local command and one reply per connection. No credentials on disk or in argv.
@MainActor
final class DesktopLink {
    private var listener: DispatchSourceRead?
    private enum Failure: Error { case unavailable }
    private nonisolated static let limit = 4096

    deinit { listener?.cancel() }

    /// Call only after Storage has acquired its exclusive writer lock.
    func start(handler: @escaping @MainActor (String) async -> String) throws {
        guard listener == nil else { return }
        let fd = try Self.openSocket(server: true)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .utility))
        let capacity = DispatchSemaphore(value: 4)
        source.setCancelHandler { close(fd) }
        source.setEventHandler {
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            guard capacity.wait(timeout: .now()) == .success else { close(peer); return }
            Task.detached(priority: .utility) {
                defer { close(peer); capacity.signal() }
                var ready: UInt8 = 1
                guard (try? Self.authenticate(peer)) != nil, send(peer, &ready, 1, MSG_DONTWAIT) == 1,
                      let command = try? Self.receive(peer, seconds: 5) else { return }
                let job = Task { @MainActor in await handler(command) }
                let timer = Task {
                    try await Task.sleep(for: .seconds(85))
                    job.cancel()
                }
                defer { timer.cancel() }
                let reply = await job.value
                if !job.isCancelled { try? Self.transmit(reply, peer) }
            }
        }
        listener = source
        source.resume()
    }

    /// Synchronous entry point for the installed command-line client only.
    nonisolated static func request(_ command: String) throws -> String {
        let fd = try openSocket(server: false)
        defer { close(fd) }
        // Wait for accept before asking the kernel for the peer's identity.
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var ready: UInt8 = 0
        guard poll(&descriptor, 1, 5000) > 0, recv(fd, &ready, 1, MSG_DONTWAIT) == 1,
              ready == 1 else { throw Failure.unavailable }
        try authenticate(fd)
        try transmit(command, fd)
        return try receive(fd, seconds: 90)
    }

    private nonisolated static func openSocket(server: Bool) throws -> Int32 {
        let folder = URL.applicationSupportDirectory.appending(path: "Understudy", directoryHint: .isDirectory)
        let path = folder.appending(path: "desktop.sock").path
        var info = stat()
        var address = sockaddr_un()
        guard lstat(folder.path, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 == 0o700,
              path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        if server {
            if lstat(path, &info) == 0 {
                guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFSOCK,
                      unlink(path) == 0 else { throw Failure.unavailable }
            } else if errno != ENOENT { throw Failure.unavailable }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.unavailable }
        let length = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
                server ? bind(fd, addr, length) : connect(fd, addr, length)
            }
        }
        guard result == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              !server || (chmod(path, 0o600) == 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0 && listen(fd, 4) == 0)
        else { close(fd); throw Failure.unavailable }
        return fd
    }

    // Use the kernel's audit token, not a claimed PID or app name. The code
    // directory hash changes on every rebuild, including ad hoc signatures.
    private nonisolated static func authenticate(_ fd: Int32) throws {
        var uid = uid_t(), gid = gid_t(), token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        var peer: SecCode?, me: SecCode?
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout.size(ofValue: token) else { throw Failure.unavailable }
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: token) { Data($0) }]
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &peer) == errSecSuccess,
              SecCodeCopySelf([], &me) == errSecSuccess, let peer, let me,
              SecCodeCheckValidity(peer, [], nil) == errSecSuccess,
              try hash(peer) == hash(me) else { throw Failure.unavailable }
    }

    private nonisolated static func hash(_ code: SecCode) throws -> Data {
        var binary: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &binary) == errSecSuccess, let binary,
              SecCodeCopySigningInformation(binary, [], &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
              !hash.isEmpty else { throw Failure.unavailable }
        return hash
    }

    private nonisolated static func transmit(_ string: String, _ fd: Int32) throws {
        // A partial write cannot be mistaken for a shorter, valid command.
        var bytes = Data(string.utf8)
        guard !bytes.isEmpty, bytes.count <= limit, !bytes.contains(0) else { throw Failure.unavailable }
        bytes.append(0)
        guard bytes.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }) == bytes.count,
              shutdown(fd, SHUT_WR) == 0 else { throw Failure.unavailable }
    }

    private nonisolated static func receive(_ fd: Int32, seconds: Int) throws -> String {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var bytes = [UInt8](repeating: 0, count: limit + 2)
        var count = 0
        let deadline = ProcessInfo.processInfo.systemUptime + Double(seconds)
        while count <= limit + 1 {
            let wait = Int32((deadline - ProcessInfo.processInfo.systemUptime) * 1000)
            guard wait > 0, poll(&descriptor, 1, wait) > 0 else { throw Failure.unavailable }
            let n = bytes.withUnsafeMutableBytes {
                recv(fd, $0.baseAddress!.advanced(by: count), $0.count - count, MSG_DONTWAIT)
            }
            if n == 0, count > 1, bytes[count - 1] == 0, !bytes.prefix(count - 1).contains(0),
               let text = String(bytes: bytes.prefix(count - 1), encoding: .utf8) { return text }
            guard n > 0 else { throw Failure.unavailable }
            count += n
        }
        throw Failure.unavailable
    }
}

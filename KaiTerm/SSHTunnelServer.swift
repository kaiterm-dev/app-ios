import Darwin

import Foundation

import LibSSH2

/// Serves a local port forward or SOCKS5 proxy over one SSH session. One thread owns every libssh2 call (the session is not thread-safe):
/// it opens a direct-tcpip channel for each accepted client and copies bytes both ways. Clients are accepted, and a SOCKS client's
/// destination read, on their own threads, which hand the connected socket over.
final class SSHTunnelServer: @unchecked Sendable {
    let port: Int
    /// Called once, off the main thread, when the SSH connection stops answering.
    var onDisconnect: (() -> Void)?
    private let bridge: SSHProxyBridge
    private let listener: Int32
    private let target: (String, Int)?
    private let lock = NSLock()
    private var stopped = false
    private var waiting = [(client: Int32, host: String, port: Int)]()
    private let group = DispatchGroup()

    private final class Connection {
        let client: Int32
        let channel: OpaquePointer
        var toChannel = [UInt8](), toClient = [UInt8]()
        var clientClosed = false
        init(client: Int32, channel: OpaquePointer) { self.client = client; self.channel = channel }
    }

    init(bridge: SSHProxyBridge, bindHost: String, bindPort: Int, target: (String, Int)?) throws {
        self.bridge = bridge
        self.target = target
        var hints = addrinfo(ai_flags: AI_PASSIVE, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var results: UnsafeMutablePointer<addrinfo>?
        let host = bindHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard getaddrinfo(host == "*" ? nil : host, String(bindPort), &hints, &results) == 0, let first = results else { throw SSHError("Could not resolve the bind address \(bindHost).") }
        defer { freeaddrinfo(first) }
        let address = first.pointee
        let candidate = Darwin.socket(address.ai_family, address.ai_socktype, address.ai_protocol)
        guard candidate >= 0 else { throw SSHError("Could not create the tunnel listener.") }
        var reuse: Int32 = 1
        setsockopt(candidate, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        guard Darwin.bind(candidate, address.ai_addr, address.ai_addrlen) == 0, Darwin.listen(candidate, 64) == 0 else {
            Darwin.close(candidate); throw SSHError("Could not listen on \(bindHost):\(bindPort). The port may be in use.")
        }
        let descriptor = candidate
        var storage = sockaddr_storage(), length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        _ = withUnsafeMutablePointer(to: &storage) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        port = withUnsafePointer(to: &storage) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                generic.pointee.sa_family == sa_family_t(AF_INET6)
                    ? pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { Int(UInt16(bigEndian: $0.pointee.sin6_port)) }
                    : pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { Int(UInt16(bigEndian: $0.pointee.sin_port)) }
            }
        }
        listener = descriptor
        group.enter(); DispatchQueue(label: "dev.kaiterm.tunnel.accept").async { [self] in accept(); group.leave() }
        group.enter(); DispatchQueue(label: "dev.kaiterm.tunnel.pump").async { [self] in pump(); group.leave() }
    }

    func close() {
        let first = lock.withLock { () -> Bool in defer { stopped = true }; return !stopped }
        guard first else { return }
        Darwin.shutdown(listener, SHUT_RDWR); Darwin.close(listener)
        group.wait()
        lock.withLock { waiting.forEach { Darwin.close($0.client) }; waiting = [] }
        bridge.close()
        libssh2_exit()
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func accept() {
        while !isStopped {
            let client = Darwin.accept(listener, nil, nil)
            if client < 0 { if isStopped { return }; continue }
            DispatchQueue.global().async { [self] in
                var timeout = timeval(tv_sec: 10, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                guard let destination = target ?? Self.socksDestination(client) else { Darwin.close(client); return }
                var none = timeval(tv_sec: 0, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
                lock.withLock { waiting.append((client, destination.0, destination.1)) }
            }
        }
    }

    /// SOCKS5 without authentication, CONNECT only: the destination the client asks for, or nil after refusing it.
    private static func socksDestination(_ client: Int32) -> (String, Int)? {
        func read(_ count: Int) -> [UInt8]? {
            var bytes = [UInt8](repeating: 0, count: count), got = 0
            while got < count {
                let n = bytes.withUnsafeMutableBytes { Darwin.recv(client, $0.baseAddress!.advanced(by: got), count - got, 0) }
                if n <= 0 { return nil }; got += n
            }
            return bytes
        }
        func write(_ bytes: [UInt8]) { _ = bytes.withUnsafeBytes { Darwin.send(client, $0.baseAddress, $0.count, MSG_NOSIGNAL) } }
        guard let greeting = read(2), greeting[0] == 5, let methods = read(Int(greeting[1])) else { return nil }
        guard methods.contains(0) else { write([5, 0xFF]); return nil }
        write([5, 0])
        guard let head = read(4), head[0] == 5 else { return nil }
        let host: String
        switch head[3] {
        case 1: guard let a = read(4) else { return nil }; host = a.map(String.init).joined(separator: ".")
        case 3: guard let n = read(1), let name = read(Int(n[0])) else { return nil }; host = String(decoding: name, as: UTF8.self)
        case 4:
            guard let a = read(16) else { return nil }
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            host = a.withUnsafeBytes { inet_ntop(AF_INET6, $0.baseAddress, &buffer, socklen_t(buffer.count)) != nil ? String(cString: buffer) : "" }
        default: write(socksReply(8)); return nil
        }
        guard let portBytes = read(2) else { return nil }
        guard head[1] == 1 else { write(socksReply(7)); return nil }
        return (host, Int(portBytes[0]) << 8 | Int(portBytes[1]))
    }

    private static func socksReply(_ code: UInt8) -> [UInt8] { [5, code, 0, 1, 0, 0, 0, 0, 0, 0] }

    private func pump() {
        let session = bridge.session
        libssh2_session_set_blocking(session, 0)
        libssh2_keepalive_config(session, 0, 30)
        var connections = [Connection]()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        func finish(_ connection: Connection) {
            libssh2_channel_close(connection.channel)
            libssh2_channel_free(connection.channel)
            Darwin.shutdown(connection.client, SHUT_RDWR); Darwin.close(connection.client)
        }
        defer {
            connections.forEach(finish)
        }
        while !isStopped {
            let incoming = lock.withLock { () -> [(client: Int32, host: String, port: Int)] in defer { waiting = [] }; return waiting }
            for entry in incoming {
                var channel: OpaquePointer?
                let deadline = Date().addingTimeInterval(10)
                repeat {
                    channel = entry.host.withCString { libssh2_channel_direct_tcpip_ex(session, $0, Int32(entry.port), "127.0.0.1", 0) }
                    if channel == nil && libssh2_session_last_errno(session) == LIBSSH2_ERROR_EAGAIN { Thread.sleep(forTimeInterval: 0.002) } else { break }
                } while Date() < deadline && !isStopped
                if target == nil { _ = Self.socksReply(channel == nil ? 5 : 0).withUnsafeBytes { Darwin.send(entry.client, $0.baseAddress, $0.count, MSG_NOSIGNAL) } }
                guard let channel else { Darwin.close(entry.client); continue }
                connections.append(Connection(client: entry.client, channel: channel))
            }
            connections.removeAll { connection in
                var done = false
                if !connection.clientClosed && connection.toChannel.isEmpty {
                    let count = buffer.withUnsafeMutableBytes { Darwin.recv(connection.client, $0.baseAddress, $0.count, MSG_DONTWAIT) }
                    if count > 0 { connection.toChannel = Array(buffer.prefix(count)) }
                    else if count == 0 { connection.clientClosed = true; libssh2_channel_send_eof(connection.channel) }
                }
                if !connection.toChannel.isEmpty {
                    let count = connection.toChannel.withUnsafeBytes { libssh2_channel_write_ex(connection.channel, 0, $0.baseAddress, $0.count) }
                    if count > 0 { connection.toChannel.removeFirst(count) } else if count != LIBSSH2_ERROR_EAGAIN { done = true }
                }
                if connection.toClient.isEmpty {
                    let count = buffer.withUnsafeMutableBytes { libssh2_channel_read_ex(connection.channel, 0, $0.baseAddress, $0.count) }
                    if count > 0 { connection.toClient = Array(buffer.prefix(count)) }
                    else if count != LIBSSH2_ERROR_EAGAIN && (count < 0 || libssh2_channel_eof(connection.channel) == 1) { done = true }
                }
                if !connection.toClient.isEmpty {
                    let count = connection.toClient.withUnsafeBytes { Darwin.send(connection.client, $0.baseAddress, $0.count, MSG_DONTWAIT | MSG_NOSIGNAL) }
                    if count > 0 { connection.toClient.removeFirst(count) } else if errno != EAGAIN && errno != EWOULDBLOCK { done = true }
                }
                if done { finish(connection) }
                return done
            }
            var untilNext: Int32 = 0
            let alive = libssh2_keepalive_send(session, &untilNext)
            if alive != 0 && alive != LIBSSH2_ERROR_EAGAIN { onDisconnect?(); return }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }
}

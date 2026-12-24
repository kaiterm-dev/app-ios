import Darwin
import Foundation

private final class HostProbeResults: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [String?]

    init(count: Int) {
        errors = Array(repeating: nil, count: count)
    }

    func set(_ error: String?, at index: Int) {
        lock.lock()
        errors[index] = error
        lock.unlock()
    }

    func snapshot() -> [String?] {
        lock.lock()
        defer { lock.unlock() }
        return errors
    }
}

func resolveProbedHost(hosts: [String], port: Int, enabled: Bool, timeoutSeconds: Int, proxy: Bool = false) throws -> String {
    guard let first = hosts.first else { throw HostProbeError("This connection has no host.") }
    guard enabled, timeoutSeconds > 0 else { return first }

    let results = HostProbeResults(count: hosts.count)
    let group = DispatchGroup()
    for (index, host) in hosts.enumerated() {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            results.set(probeTcpPort(host: host, port: port, timeoutSeconds: timeoutSeconds), at: index)
            group.leave()
        }
    }
    group.wait()

    let errors = results.snapshot()
    if let index = errors.firstIndex(where: { $0 == nil }) { return hosts[index] }
    let target = proxy ? "proxy host" : "host"
    throw HostProbeError("Could not connect to any \(target): " + zip(hosts, errors).map { pair in "\(pair.0): \(pair.1 ?? "unknown error")" }.joined(separator: "; "))
}

func resolveHostAddress(_ host: String) -> String {
    var hints = addrinfo(ai_flags: AI_ADDRCONFIG, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
    var results: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &results) == 0, let first = results else { return host }
    defer { freeaddrinfo(first) }
    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { return host }
    return String(cString: buffer)
}

private func probeTcpPort(host: String, port: Int, timeoutSeconds: Int) -> String? {
    var hints = addrinfo(ai_flags: AI_ADDRCONFIG, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
    var results: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, String(port), &hints, &results) == 0, let first = results else {
        return "Could not resolve \(host)"
    }
    defer { freeaddrinfo(first) }

    var current: UnsafeMutablePointer<addrinfo>? = first
    while let address = current?.pointee {
        let descriptor = Darwin.socket(address.ai_family, address.ai_socktype, address.ai_protocol)
        if descriptor >= 0 {
            defer { Darwin.close(descriptor) }
            let flags = fcntl(descriptor, F_GETFL, 0)
            _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
            if Darwin.connect(descriptor, address.ai_addr, address.ai_addrlen) == 0 { return nil }
            if errno == EINPROGRESS {
                var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                if Darwin.poll(&pollDescriptor, 1, Int32(timeoutSeconds * 1_000)) > 0 {
                    var socketError: Int32 = 0
                    var length = socklen_t(MemoryLayout<Int32>.size)
                    if getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0, socketError == 0 { return nil }
                }
            }
        }
        current = address.ai_next
    }
    return "Could not connect to \(host):\(port)"
}

private struct HostProbeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

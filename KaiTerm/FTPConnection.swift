import Darwin
import Foundation
import KaiTermShared

final class FTPConnection: @unchecked Sendable {
    private let worker = DispatchQueue(label: "dev.kaiterm.ftp")
    private let configuration: FTPRuntimeConfiguration
    private let control: FTPChannel
    private let verifyCertificate: (String) -> Bool
    private(set) var controlSecured = false
    private var dataProtected = false
    /// Only a protected control connection *and* protected data connections count as encrypted.
    var encrypted: Bool { controlSecured && dataProtected }
    private var closed = false
    private let stateLock = NSLock()
    private var cancelledTransfers = Set<UUID>()
    private var cancelAll = false
    private var desynced = false
    private var tlsHost = ""

    private init(configuration: FTPRuntimeConfiguration, control: FTPChannel, verifyCertificate: @escaping (String) -> Bool) { self.configuration = configuration; self.control = control; self.verifyCertificate = verifyCertificate }

    /// `verifyCertificate(host, port, fingerprint, resolve)` is asked once for an unknown certificate; the connection waits for `resolve`.
    static func connect(_ configuration: FTPRuntimeConfiguration, verifyCertificate: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void, completion: @escaping (Result<FTPConnection, Error>) -> Void) {
        DispatchQueue(label: "dev.kaiterm.ftp.connect").async {
            var channel: FTPChannel?
            do {
                let host = try resolveProbedHost(hosts: configuration.hosts, port: configuration.port, enabled: configuration.probeConnectionPort, timeoutSeconds: configuration.probeTimeoutSeconds)
                let opened = FTPChannel(descriptor: try openSocket(host: host, port: configuration.port, timeout: configuration.timeoutSeconds))
                channel = opened
                let port = configuration.port
                let connection = FTPConnection(configuration: configuration, control: opened, verifyCertificate: { fingerprint in
                    FTPConnection.trust(configuration, host: host, port: port, fingerprint: fingerprint, ask: verifyCertificate)
                })
                try connection.expect(connection.readReply(), command: "connect")
                try connection.negotiateTLS(host: host)
                try connection.send("USER \(configuration.username)")
                let user = try connection.readReply()
                if user.code == 331 { try connection.send("PASS \(configuration.password)"); try connection.expect(connection.readReply(), command: "login") }
                else { try connection.expect(user, command: "login") }
                if connection.controlSecured { try connection.protectDataConnections() }
                DispatchQueue.main.async { completion(.success(connection)) }
            } catch { channel?.close(); DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    /// The certificate decision is the shared host key policy (ask, accept-new, strict, off) applied to the pinned fingerprint.
    private static func trust(_ configuration: FTPRuntimeConfiguration, host: String, port: Int, fingerprint: String, ask: (String, Int, String, @escaping (Bool) -> Void) -> Void) -> Bool {
        let key = "ftps:\(host)"
        let saved = SSHHostTrustStore.shared.fingerprint(host: key, port: port)
        switch WorkspaceBridgeFactory.shared.hostKeyDecision(saved: saved, presented: fingerprint, checking: configuration.hostKeyChecking) {
        case "accept": return true
        case "acceptAndRemember": SSHHostTrustStore.shared.trust(fingerprint, host: key, port: port); return true
        case "refuse": return false
        default: break
        }
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var accepted = false
        ask(host, port, fingerprint) { accepted = $0; answer.signal() }
        answer.wait()
        if accepted { SSHHostTrustStore.shared.trust(fingerprint, host: key, port: port) }
        return accepted
    }

    /// Explicit FTPS: AUTH TLS, then the control connection continues inside TLS. Skipped when the server declines and TLS is optional.
    private func negotiateTLS(host: String) throws {
        guard configuration.tls != "off" else { return }
        try send("AUTH TLS")
        let reply = try readReply()
        guard (200...299).contains(reply.code) else {
            if configuration.tls == "required" { throw FTPError("The FTP server does not support TLS (\(reply.code)).") }
            return
        }
        try control.startTLS(peerID: "\(host):\(configuration.port)", verify: verifyCertificate)
        controlSecured = true
        tlsHost = host
    }

    /// After login: PBSZ 0 and PROT P so file data and listings are encrypted too.
    private func protectDataConnections() throws {
        try send("PBSZ 0")
        let sized = try readReply()
        try send("PROT P")
        let protect = try readReply()
        if (200...299).contains(sized.code) && (200...299).contains(protect.code) { dataProtected = true; return }
        if configuration.tls == "required" { throw FTPError("The FTP server would not encrypt data connections (\(protect.code)).") }
    }

    func rename(from: String, to: String, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                try send("RNFR \(from)")
                let ready = try readReply()
                if ready.code != 350 { throw FTPError("FTP RNFR failed with \(ready.code): \(ready.message)") }
                try send("RNTO \(to)")
                try expect(readReply(), command: "RNTO")
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func setPermissions(path: String, mode: Int, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                try send("SITE CHMOD \(String(mode & 0o7777, radix: 8)) \(path)")
                try expect(readReply(), command: "SITE CHMOD")
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func list(path: String, completion: @escaping (Result<[RemoteFileEntry], Error>) -> Void) {
        worker.async { [self] in
            do {
                try binaryMode()
                var bytes = [UInt8]()
                try withDataConnection(command: "LIST \(path.isEmpty ? "." : path)", verb: "LIST") { data in
                    var buffer = [UInt8](repeating: 0, count: 16_384)
                    while true {
                        let count = data.read(&buffer, buffer.count)
                        if count <= 0 { break }
                        bytes += buffer.prefix(count)
                    }
                }
                let entries = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \Character.isNewline).compactMap { parseList(String($0), parent: path) }.sorted { $0.directory != $1.directory ? $0.directory : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                DispatchQueue.main.async { completion(.success(entries)) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func makeDirectory(path: String, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                try send("MKD \(path)")
                try expect(readReply(), command: "MKD")
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func remove(path: String, directory: Bool, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                let command = directory ? "RMD" : "DELE"
                try send("\(command) \(path)")
                try expect(readReply(), command: command)
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func download(remotePath: String, to localURL: URL, id: UUID, progress: @escaping (Int64) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                try binaryMode()
                FileManager.default.createFile(atPath: localURL.path, contents: nil)
                let file = try FileHandle(forWritingTo: localURL)
                defer { try? file.close() }
                var total: Int64 = 0
                var sinceReport: Int64 = 0
                try withDataConnection(command: "RETR \(remotePath)", verb: "RETR") { data in
                    var buffer = [UInt8](repeating: 0, count: 32_768)
                    while true {
                        if self.isCancelled(id) { throw FTPError("Transfer cancelled.") }
                        let count = data.read(&buffer, buffer.count)
                        if count == 0 { break }
                        guard count > 0 else { throw FTPError("Could not read \(remotePath).") }
                        try file.write(contentsOf: Data(buffer.prefix(count)))
                        total += Int64(count); sinceReport += Int64(count)
                        if sinceReport >= 262_144 {
                            sinceReport = 0
                            let sent = total
                            DispatchQueue.main.async { progress(sent) }
                        }
                    }
                }
                let final = total
                DispatchQueue.main.async { progress(final) }
                DispatchQueue.main.async { completion(.success(())) }
            } catch {
                try? FileManager.default.removeItem(at: localURL)
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func upload(localURL: URL, to remotePath: String, id: UUID, progress: @escaping (Int64) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                try binaryMode()
                let file = try FileHandle(forReadingFrom: localURL)
                defer { try? file.close() }
                var total: Int64 = 0
                var sinceReport: Int64 = 0
                try withDataConnection(command: "STOR \(remotePath)", verb: "STOR") { data in
                    while true {
                        if self.isCancelled(id) { throw FTPError("Transfer cancelled.") }
                        guard let chunk = try file.read(upToCount: 32_768), !chunk.isEmpty else { break }
                        var offset = 0
                        while offset < chunk.count {
                            if self.isCancelled(id) { throw FTPError("Transfer cancelled.") }
                            let sent = chunk.withUnsafeBytes { raw -> Int in
                                data.write(raw.baseAddress!.advanced(by: offset), chunk.count - offset)
                            }
                            guard sent > 0 else { throw FTPError("Could not write \(remotePath).") }
                            offset += sent
                        }
                        total += Int64(chunk.count); sinceReport += Int64(chunk.count)
                        if sinceReport >= 262_144 {
                            sinceReport = 0
                            let sentTotal = total
                            DispatchQueue.main.async { progress(sentTotal) }
                        }
                    }
                }
                let final = total
                DispatchQueue.main.async { progress(final) }
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func cancel(_ id: UUID) {
        stateLock.withLock { _ = cancelledTransfers.insert(id) }
    }

    private func isCancelled(_ id: UUID) -> Bool {
        stateLock.withLock { cancelAll || cancelledTransfers.contains(id) }
    }

    func close() {
        stateLock.withLock { cancelAll = true }
        worker.async { [self] in guard !closed else { return }; closed = true; try? send("QUIT"); control.close() }
    }

    private func binaryMode() throws {
        try send("TYPE I")
        try expect(readReply(), command: "TYPE")
    }

    /// Runs `command` over a fresh data connection (passive or active per `FTPProtocolSettings`) and
    /// hands the connected file descriptor to `body`. The data socket is always closed *before* the
    /// final control-connection reply is read: LIST/RETR work either way since the server closes
    /// first, but STOR would deadlock against the read timeout if the reply were read while still
    /// open, since the server doesn't send its completion reply until the client closes the data
    /// connection. Any error here (including a cancelled transfer) marks the connection `desynced`,
    /// since a pending, unread reply would otherwise silently corrupt the next command's parsing.
    private func withDataConnection(command: String, verb: String, body: (FTPChannel) throws -> Void) throws {
        guard !desynced else { throw FTPError("The FTP connection was lost. Reopen the connection.") }
        let listener = configuration.active && !configuration.passive
            ? try ActiveFTPListener(control: control.descriptor, timeout: configuration.timeoutSeconds) : nil
        defer { listener?.close() }
        do {
            let data: FTPChannel
            if let listener {
                try send(listener.command)
                try expect(readReply(), command: listener.command.components(separatedBy: " ").first ?? "PORT")
                try send(command)
                let start = try readReply(); if !(100...199).contains(start.code) { try expect(start, command: verb) }
                data = FTPChannel(descriptor: try listener.accept())
            } else {
                try send("PASV")
                let passive = try readReply()
                try expect(passive, command: "PASV")
                let values = try passiveAddress(passive.message)
                data = FTPChannel(descriptor: try FTPConnection.openSocket(host: values.0, port: values.1, timeout: configuration.timeoutSeconds))
                try send(command)
                let start = try readReply(); if !(100...199).contains(start.code) { try expect(start, command: verb) }
            }
            var open = true
            defer { if open { data.close() } }
            if dataProtected { try data.startTLS(peerID: "\(tlsHost):\(configuration.port)", verify: verifyCertificate) }
            try body(data)
            data.close()
            open = false
            try expect(readReply(), command: "\(verb) completion")
        } catch {
            desynced = true
            throw error
        }
    }

    private func send(_ command: String) throws {
        guard !desynced else { throw FTPError("The FTP connection was lost. Reopen the connection.") }
        if configuration.trace || configuration.verbose { NSLog("KaiTerm FTP send host=%@ command=%@", configuration.host, command.components(separatedBy: " ").first ?? "") }
        let value = Array("\(command)\r\n".utf8); var sent = 0
        while sent < value.count {
            let count = value.withUnsafeBytes { control.write($0.baseAddress!.advanced(by: sent), $0.count - sent) }
            guard count > 0 else { throw FTPError("FTP control connection closed.") }; sent += count
        }
    }
    private func readReply() throws -> (code: Int, message: String) {
        let first = try readLine(); guard let code = Int(first.prefix(3)) else { throw FTPError("Invalid FTP reply: \(first)") }
        var lines = [first]
        if first.count > 3, first[first.index(first.startIndex, offsetBy: 3)] == "-" { repeat { lines.append(try readLine()) } while !lines.last!.hasPrefix("\(code) ") }
        if configuration.trace || configuration.verbose { NSLog("KaiTerm FTP reply host=%@ code=%d", configuration.host, code) }
        return (code, lines.joined(separator: "\n"))
    }
    private func readLine() throws -> String { var bytes = [UInt8](); var byte: UInt8 = 0; while true { let count = control.read(&byte, 1); guard count == 1 else { throw FTPError("FTP control connection closed.") }; if byte == 10 { return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines) }; if byte != 13 { bytes.append(byte) } } }
    private func expect(_ reply: (code: Int, message: String), command: String) throws { if !(200...399).contains(reply.code) { throw FTPError("FTP \(command) failed with \(reply.code): \(reply.message)") } }
    private func passiveAddress(_ message: String) throws -> (String, Int) { let numbers = message.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }; guard numbers.count >= 6 else { throw FTPError("FTP server did not return a passive address.") }; let v = Array(numbers.suffix(6)); return ("\(v[0]).\(v[1]).\(v[2]).\(v[3])", v[4] * 256 + v[5]) }

    private static func openSocket(host: String, port: Int, timeout: Int) throws -> Int32 {
        var hints = addrinfo(ai_flags: AI_ADDRCONFIG, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil), results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &results) == 0, let first = results else { throw FTPError("Could not resolve \(host).") }; defer { freeaddrinfo(first) }
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let address = current?.pointee { let fd = Darwin.socket(address.ai_family, address.ai_socktype, address.ai_protocol); if fd >= 0 { var seconds = timeval(tv_sec: timeout, tv_usec: 0); setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &seconds, socklen_t(MemoryLayout<timeval>.size)); if Darwin.connect(fd, address.ai_addr, address.ai_addrlen) == 0 { return fd }; Darwin.close(fd) }; current = address.ai_next }
        throw FTPError("Could not connect to \(host):\(port).")
    }

    private func parseList(_ line: String, parent: String) -> RemoteFileEntry? { let parts = line.split(maxSplits: 8, whereSeparator: \Character.isWhitespace); guard parts.count >= 9 else { return nil }; let name = String(parts[8]).components(separatedBy: " -> ").first ?? ""; guard name != "." && name != ".." else { return nil }; let directory = parts[0].first == "d"; let base = parent.isEmpty || parent == "." || parent == "/" ? "" : parent.trimmingCharacters(in: CharacterSet(charactersIn: "/")); return RemoteFileEntry(name: name, path: "/\(base.isEmpty ? "" : "\(base)/")\(name)", directory: directory, size: Int64(parts[4]) ?? 0, permissions: String(parts[0])) }
}

private final class ActiveFTPListener {
    let command: String
    private let descriptor: Int32
    private let timeoutMilliseconds: Int32

    init(control: Int32, timeout: Int) throws {
        var address = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        guard withUnsafeMutablePointer(to: &address, { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(control, $0, &length) }
        }) == 0 else { throw FTPError("Could not determine the local FTP address.") }

        let listenerDescriptor = Darwin.socket(Int32(address.ss_family), SOCK_STREAM, IPPROTO_TCP)
        guard listenerDescriptor >= 0 else { throw FTPError("Could not create the active FTP listener.") }
        var reuse: Int32 = 1
        setsockopt(listenerDescriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        if Int32(address.ss_family) == AF_INET {
            withUnsafeMutablePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_port = 0 } }
        } else if Int32(address.ss_family) == AF_INET6 {
            withUnsafeMutablePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_port = 0 } }
        } else {
            Darwin.close(listenerDescriptor)
            throw FTPError("Active FTP requires an IPv4 or IPv6 connection.")
        }

        guard withUnsafePointer(to: &address, { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listenerDescriptor, $0, length) }
        }) == 0, Darwin.listen(listenerDescriptor, 1) == 0 else {
            Darwin.close(listenerDescriptor)
            throw FTPError("Could not start the active FTP listener.")
        }

        length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        guard withUnsafeMutablePointer(to: &address, { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(listenerDescriptor, $0, &length) }
        }) == 0 else {
            Darwin.close(listenerDescriptor)
            throw FTPError("Could not read the active FTP listener address.")
        }

        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard withUnsafePointer(to: &address, { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo($0, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
        }) == 0 else {
            Darwin.close(listenerDescriptor)
            throw FTPError("Could not format the active FTP listener address.")
        }
        let numericHost = String(cString: host).components(separatedBy: "%").first ?? ""
        let port: UInt16
        if Int32(address.ss_family) == AF_INET {
            port = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) } }
            command = "PORT \(numericHost.replacingOccurrences(of: ".", with: ",")),\(port / 256),\(port % 256)"
        } else {
            port = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin6_port) } }
            command = "EPRT |2|\(numericHost)|\(port)|"
        }
        descriptor = listenerDescriptor
        timeoutMilliseconds = Int32(max(1, timeout) * 1_000)
    }

    func accept() throws -> Int32 {
        var pending = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&pending, 1, timeoutMilliseconds) > 0 else { throw FTPError("Timed out waiting for the active FTP data connection.") }
        let data = Darwin.accept(descriptor, nil, nil)
        guard data >= 0 else { throw FTPError("Could not accept the active FTP data connection.") }
        var timeout = timeval(tv_sec: Int(timeoutMilliseconds / 1_000), tv_usec: 0)
        setsockopt(data, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        return data
    }

    func close() { Darwin.close(descriptor) }
}

private struct FTPError: LocalizedError { let message: String; init(_ message: String) { self.message = message }; var errorDescription: String? { message } }

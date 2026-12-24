import Darwin

import Foundation
import LibSSH2

final class DatabaseSSHForward: @unchecked Sendable {
    let port: Int
    private let bridge: SSHProxyBridge
    private let listener: Int32
    private let lock = NSLock()
    private var client: Int32 = -1
    private var stopped = false

    init(bridge: SSHProxyBridge) throws {
        self.bridge = bridge
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        listener = descriptor
        guard descriptor >= 0 else { throw SSHError("Could not create the database SSH listener.") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(descriptor, 1) == 0 else { Darwin.close(descriptor); throw SSHError("Could not bind the database SSH listener.") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }) == 0 else {
            Darwin.close(descriptor); throw SSHError("Could not read the database SSH listener port.")
        }
        port = Int(UInt16(bigEndian: address.sin_port))
        DispatchQueue(label: "dev.kaiterm.mysql.forward").async { [self] in
            let accepted = Darwin.accept(listener, nil, nil)
            guard accepted >= 0, !lock.withLock({ stopped }) else { if accepted >= 0 { Darwin.close(accepted) }; return }
            lock.withLock { client = accepted }
            relay(from: accepted, to: bridge.targetDescriptor)
        }
    }

    func close() {
        let descriptor = lock.withLock { () -> Int32 in
            guard !stopped else { return -2 }
            stopped = true; let value = client; client = -1; return value
        }
        guard descriptor != -2 else { return }
        Darwin.shutdown(listener, SHUT_RDWR); Darwin.close(listener)
        if descriptor >= 0 { Darwin.shutdown(descriptor, SHUT_RDWR); Darwin.close(descriptor) }
        bridge.close()
        libssh2_exit()
    }

    private func relay(from client: Int32, to target: Int32) {
        let group = DispatchGroup()
        func copy(_ source: Int32, _ destination: Int32) {
            group.enter(); DispatchQueue.global().async {
                var buffer = [UInt8](repeating: 0, count: 32_768)
                while !self.lock.withLock({ self.stopped }) {
                    let count = buffer.withUnsafeMutableBytes { Darwin.recv(source, $0.baseAddress, $0.count, 0) }
                    if count <= 0 { break }
                    var offset = 0
                    while offset < count {
                        let written = buffer.withUnsafeBytes { Darwin.send(destination, $0.baseAddress?.advanced(by: offset), count - offset, 0) }
                        if written <= 0 { break }; offset += written
                    }
                    if offset < count { break }
                }
                Darwin.shutdown(destination, SHUT_WR); group.leave()
            }
        }
        copy(client, target); copy(target, client); group.wait()
    }
}

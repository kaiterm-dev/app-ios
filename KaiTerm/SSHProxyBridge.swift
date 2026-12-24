import Darwin

import Foundation

import LibSSH2

final class SSHProxyBridge: @unchecked Sendable {
    let socketDescriptor: Int32
    let session: OpaquePointer
    var channel: OpaquePointer?
    private(set) var targetDescriptor: Int32 = -1
    private var pumpDescriptor: Int32 = -1
    private let stateLock = NSLock()
    private var stopping = false
    private var started = false
    private let group = DispatchGroup()
    private let parent: SSHProxyBridge?

    init(socketDescriptor: Int32, session: OpaquePointer, parent: SSHProxyBridge? = nil) {
        self.socketDescriptor = socketDescriptor
        self.session = session
        self.parent = parent
    }

    func start() throws {
        var descriptors = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else { throw SSHError("Could not create the proxy jump transport.") }
        targetDescriptor = descriptors[0]
        pumpDescriptor = descriptors[1]
        libssh2_session_set_blocking(session, 0)
        let flags = fcntl(pumpDescriptor, F_GETFL, 0)
        _ = fcntl(pumpDescriptor, F_SETFL, flags | O_NONBLOCK)
        started = true
        group.enter()
        DispatchQueue(label: "dev.kaiterm.ssh.proxy").async { [self] in
            pump()
            group.leave()
        }
    }

    func close() {
        stateLock.withLock { stopping = true }
        if pumpDescriptor >= 0 { Darwin.shutdown(pumpDescriptor, SHUT_RDWR) }
        if started { group.wait(); started = false }
        if let channel {
            libssh2_channel_send_eof(channel)
            libssh2_channel_close(channel)
            libssh2_channel_free(channel)
            self.channel = nil
        }
        libssh2_session_disconnect_ex(session, SSH_DISCONNECT_BY_APPLICATION, "KaiTerm proxy disconnected", "")
        libssh2_session_free(session)
        if targetDescriptor >= 0 { Darwin.close(targetDescriptor); targetDescriptor = -1 }
        if pumpDescriptor >= 0 { Darwin.close(pumpDescriptor); pumpDescriptor = -1 }
        if let parent { parent.close() } else { Darwin.close(socketDescriptor) }
    }

    private func pump() {
        guard let channel else { return }
        var socketToChannel = [UInt8](), channelToSocket = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while !stateLock.withLock({ stopping }) {
            if socketToChannel.isEmpty {
                let count = buffer.withUnsafeMutableBytes { Darwin.recv(pumpDescriptor, $0.baseAddress, $0.count, MSG_DONTWAIT) }
                if count > 0 { socketToChannel = Array(buffer.prefix(count)) }
                else if count == 0 { break }
            }
            if !socketToChannel.isEmpty {
                let count = socketToChannel.withUnsafeBytes { libssh2_channel_write_ex(channel, 0, $0.baseAddress, $0.count) }
                if count > 0 { socketToChannel.removeFirst(count) }
                else if count != LIBSSH2_ERROR_EAGAIN { break }
            }
            if channelToSocket.isEmpty {
                let count = buffer.withUnsafeMutableBytes { libssh2_channel_read_ex(channel, 0, $0.baseAddress, $0.count) }
                if count > 0 { channelToSocket = Array(buffer.prefix(count)) }
                else if count == 0 ? libssh2_channel_eof(channel) != 0 : count != LIBSSH2_ERROR_EAGAIN { break }
            }
            if !channelToSocket.isEmpty {
                let count = channelToSocket.withUnsafeBytes { Darwin.send(pumpDescriptor, $0.baseAddress, $0.count, MSG_DONTWAIT | MSG_NOSIGNAL) }
                if count > 0 { channelToSocket.removeFirst(count) }
                else if errno != EAGAIN && errno != EWOULDBLOCK { break }
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
        // The session on the other end of the socket pair only learns that the link is gone once its end is shut down.
        Darwin.shutdown(pumpDescriptor, SHUT_RDWR)
    }
}

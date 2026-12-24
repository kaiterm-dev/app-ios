import CommonCrypto
import Darwin
import Foundation
import Security

/// A socket, optionally upgraded to TLS (explicit FTPS, RFC 4217). The server's certificate is pinned the way an SSH host key is:
/// `verify` gets its SHA-256 fingerprint ("SHA256:<base64>", the same text Android and the desktop use) and decides whether to trust it.
/// Data connections reuse the control connection's TLS session (same peer ID), which servers such as vsftpd insist on.
/// ponytail: SecureTransport is deprecated and speaks TLS 1.2 at most; Network.framework cannot resume a session across sockets.
final class FTPChannel {
    let descriptor: Int32
    private var context: SSLContext?

    init(descriptor: Int32) { self.descriptor = descriptor }

    var secured: Bool { context != nil }

    func startTLS(peerID: String, verify: (String) -> Bool) throws {
        guard let ssl = SSLCreateContext(nil, .clientSide, .streamType) else { throw FTPChannelError("Could not start TLS.") }
        context = ssl
        SSLSetIOFuncs(ssl, { connection, data, length in
            Unmanaged<FTPChannel>.fromOpaque(connection).takeUnretainedValue().receive(data, length)
        }, { connection, data, length in
            Unmanaged<FTPChannel>.fromOpaque(connection).takeUnretainedValue().transmit(data, length)
        })
        SSLSetConnection(ssl, Unmanaged.passUnretained(self).toOpaque())
        SSLSetProtocolVersionMin(ssl, .tlsProtocol12)
        SSLSetSessionOption(ssl, .breakOnServerAuth, true)
        let id = Array(peerID.utf8)
        SSLSetPeerID(ssl, id, id.count)
        while true {
            let status = SSLHandshake(ssl)
            if status == errSecSuccess { return }
            if status == errSSLPeerAuthCompleted {
                var trust: SecTrust?
                guard SSLCopyPeerTrust(ssl, &trust) == errSecSuccess, let trust,
                      let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { throw FTPChannelError("The server sent no certificate.") }
                var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
                let der = SecCertificateCopyData(leaf) as Data
                _ = der.withUnsafeBytes { CC_SHA256($0.baseAddress, CC_LONG(der.count), &digest) }
                let fingerprint = "SHA256:" + Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
                guard verify(fingerprint) else { throw FTPChannelError("The server's certificate was not trusted.") }
                continue
            }
            if status == errSSLWouldBlock { continue }
            throw FTPChannelError("TLS handshake failed (\(status)).")
        }
    }

    /// Bytes read, 0 at end of stream, -1 on error.
    func read(_ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        guard let context else { return Darwin.recv(descriptor, buffer, count, 0) }
        var processed = 0
        while true {
            let status = SSLRead(context, buffer, count, &processed)
            if processed > 0 { return processed }
            if status == errSSLClosedGraceful || status == errSSLClosedNoNotify { return 0 }
            if status != errSSLWouldBlock { return -1 }
        }
    }

    func write(_ buffer: UnsafeRawPointer, _ count: Int) -> Int {
        guard let context else { return Darwin.send(descriptor, buffer, count, MSG_NOSIGNAL) }
        var processed = 0
        var status = SSLWrite(context, buffer, count, &processed)
        while status == errSSLWouldBlock && processed == 0 { status = SSLWrite(context, buffer, count, &processed) }
        return processed > 0 ? processed : -1
    }

    func close() {
        if let context { SSLClose(context) }
        context = nil
        Darwin.close(descriptor)
    }

    private func receive(_ data: UnsafeMutableRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
        let wanted = length.pointee
        var got = 0
        while got < wanted {
            let count = Darwin.recv(descriptor, data.advanced(by: got), wanted - got, 0)
            if count > 0 { got += count; continue }
            length.pointee = got
            if count == 0 { return errSSLClosedGraceful }
            if errno == EAGAIN || errno == EWOULDBLOCK { return got > 0 ? errSSLWouldBlock : errSSLClosedAbort }
            return errSSLClosedAbort
        }
        return errSecSuccess
    }

    private func transmit(_ data: UnsafeRawPointer, _ length: UnsafeMutablePointer<Int>) -> OSStatus {
        let wanted = length.pointee
        var sent = 0
        while sent < wanted {
            let count = Darwin.send(descriptor, data.advanced(by: sent), wanted - sent, MSG_NOSIGNAL)
            if count > 0 { sent += count; continue }
            length.pointee = sent
            return errSSLClosedAbort
        }
        return errSecSuccess
    }
}

struct FTPChannelError: LocalizedError { let message: String; init(_ message: String) { self.message = message }; var errorDescription: String? { message } }

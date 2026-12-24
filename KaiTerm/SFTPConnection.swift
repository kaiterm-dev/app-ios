import Darwin

import Foundation

import LibSSH2

final class SFTPConnection: @unchecked Sendable {
    private let worker = DispatchQueue(label: "dev.kaiterm.sftp")
    private let socketDescriptor: Int32
    private let session: OpaquePointer
    private let sftp: OpaquePointer
    private let proxy: SSHProxyBridge?
    private var closed = false
    private let stateLock = NSLock()
    private var cancelledTransfers = Set<UUID>()
    private var cancelAll = false

    init(socketDescriptor: Int32, session: OpaquePointer, sftp: OpaquePointer, proxy: SSHProxyBridge?) {
        self.socketDescriptor = socketDescriptor; self.session = session; self.sftp = sftp; self.proxy = proxy
    }

    func list(path: String, completion: @escaping (Result<[RemoteFileEntry], Error>) -> Void) {
        worker.async { [self] in
            do {
                guard !closed else { throw SSHError("The SFTP connection is closed.") }
                let remotePath = path.isEmpty ? "." : path
                guard let directory = remotePath.withCString({ libssh2_sftp_open_ex(sftp, $0, UInt32(remotePath.utf8.count), 0, 0, LIBSSH2_SFTP_OPENDIR) }) else { throw SSHError("Could not open SFTP directory \(remotePath).") }
                defer { libssh2_sftp_close_handle(directory) }
                var entries = [RemoteFileEntry](), name = [CChar](repeating: 0, count: 4096), long = [CChar](repeating: 0, count: 4096)
                while true {
                    var attributes = LIBSSH2_SFTP_ATTRIBUTES()
                    let count = libssh2_sftp_readdir_ex(directory, &name, name.count, &long, long.count, &attributes)
                    if count <= 0 { break }
                    let entryName = String(decoding: name.prefix(Int(count)).map(UInt8.init(bitPattern:)), as: UTF8.self)
                    if entryName == "." || entryName == ".." { continue }
                    let directoryEntry = attributes.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0 && attributes.permissions & UInt(LIBSSH2_SFTP_S_IFMT) == UInt(LIBSSH2_SFTP_S_IFDIR)
                    let parent = remotePath.hasSuffix("/") ? String(remotePath.dropLast()) : remotePath
                    let joined = remotePath == "." || remotePath == "/" ? "/\(entryName)" : "\(parent)/\(entryName)"
                    entries.append(RemoteFileEntry(name: entryName, path: joined, directory: directoryEntry,
                        size: attributes.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE) != 0 ? Int64(attributes.filesize) : 0,
                        permissions: attributes.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0 ? String(attributes.permissions, radix: 8) : ""))
                }
                entries.sort { $0.directory != $1.directory ? $0.directory : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                DispatchQueue.main.async { completion(.success(entries)) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func makeDirectory(path: String, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                guard !closed else { throw SSHError("The SFTP connection is closed.") }
                let result = path.withCString { libssh2_sftp_mkdir_ex(sftp, $0, UInt32(path.utf8.count), 0o755) }
                guard result == 0 else { throw sftpError("Could not create the folder.") }
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func remove(path: String, directory: Bool, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                guard !closed else { throw SSHError("The SFTP connection is closed.") }
                let result = path.withCString { pointer in
                    directory
                        ? libssh2_sftp_rmdir_ex(sftp, pointer, UInt32(path.utf8.count))
                        : libssh2_sftp_unlink_ex(sftp, pointer, UInt32(path.utf8.count))
                }
                guard result == 0 else { throw sftpError(directory ? "Could not delete the folder." : "Could not delete the file.") }
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func rename(from: String, to: String, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                guard !closed else { throw SSHError("The SFTP connection is closed.") }
                let result = from.withCString { source in
                    to.withCString { target in
                        libssh2_sftp_rename_ex(sftp, source, UInt32(from.utf8.count), target, UInt32(to.utf8.count),
                                               Int(LIBSSH2_SFTP_RENAME_OVERWRITE | LIBSSH2_SFTP_RENAME_ATOMIC | LIBSSH2_SFTP_RENAME_NATIVE))
                    }
                }
                guard result == 0 else { throw sftpError("Could not rename \(from).") }
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func setPermissions(path: String, mode: Int, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                guard !closed else { throw SSHError("The SFTP connection is closed.") }
                var attributes = LIBSSH2_SFTP_ATTRIBUTES()
                attributes.flags = UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS)
                attributes.permissions = UInt(mode & 0o7777)
                let result = path.withCString { libssh2_sftp_stat_ex(sftp, $0, UInt32(path.utf8.count), LIBSSH2_SFTP_SETSTAT, &attributes) }
                guard result == 0 else { throw sftpError("Could not change permissions of \(path).") }
                DispatchQueue.main.async { completion(.success(())) }
            } catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func download(remotePath: String, to localURL: URL, id: UUID, progress: @escaping (Int64) -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [self] in
            do {
                guard !closed else { throw SSHError("The SFTP connection is closed.") }
                guard let handle = remotePath.withCString({
                    libssh2_sftp_open_ex(sftp, $0, UInt32(remotePath.utf8.count), UInt(LIBSSH2_FXF_READ), 0, LIBSSH2_SFTP_OPENFILE)
                }) else { throw sftpError("Could not open \(remotePath).") }
                defer { libssh2_sftp_close_handle(handle) }

                FileManager.default.createFile(atPath: localURL.path, contents: nil)
                let file = try FileHandle(forWritingTo: localURL)
                defer { try? file.close() }

                var buffer = [UInt8](repeating: 0, count: 32_768)
                var total: Int64 = 0
                var sinceReport: Int64 = 0
                while true {
                    if isCancelled(id) { throw SSHError("Transfer cancelled.") }
                    let count = buffer.withUnsafeMutableBytes { rawBuffer in
                        libssh2_sftp_read(handle, rawBuffer.baseAddress, rawBuffer.count)
                    }
                    if count == 0 { break }
                    guard count > 0 else { throw sftpError("Could not read \(remotePath).") }
                    try file.write(contentsOf: Data(buffer.prefix(count)))
                    total += Int64(count); sinceReport += Int64(count)
                    if sinceReport >= 262_144 {
                        sinceReport = 0
                        let sent = total
                        DispatchQueue.main.async { progress(sent) }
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
                guard !closed else { throw SSHError("The SFTP connection is closed.") }
                guard let handle = remotePath.withCString({
                    libssh2_sftp_open_ex(sftp, $0, UInt32(remotePath.utf8.count),
                        UInt(LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT | LIBSSH2_FXF_TRUNC), 0o644, LIBSSH2_SFTP_OPENFILE)
                }) else { throw sftpError("Could not create \(remotePath).") }
                defer { libssh2_sftp_close_handle(handle) }

                let file = try FileHandle(forReadingFrom: localURL)
                defer { try? file.close() }

                var total: Int64 = 0
                var sinceReport: Int64 = 0
                while true {
                    if isCancelled(id) { throw SSHError("Transfer cancelled.") }
                    guard let chunk = try file.read(upToCount: 32_768), !chunk.isEmpty else { break }
                    // libssh2_sftp_write routinely returns fewer bytes than requested; the
                    // caller must resend the remainder, so this inner loop is required.
                    var offset = 0
                    while offset < chunk.count {
                        if isCancelled(id) { throw SSHError("Transfer cancelled.") }
                        let written = chunk.withUnsafeBytes { raw -> Int in
                            let base = raw.baseAddress!.advanced(by: offset)
                            return libssh2_sftp_write(handle, base, chunk.count - offset)
                        }
                        guard written > 0 else { throw sftpError("Could not write \(remotePath).") }
                        offset += written
                    }
                    total += Int64(chunk.count); sinceReport += Int64(chunk.count)
                    if sinceReport >= 262_144 {
                        sinceReport = 0
                        let sent = total
                        DispatchQueue.main.async { progress(sent) }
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

    private func sftpError(_ fallback: String) -> SSHError {
        switch libssh2_sftp_last_error(sftp) {
        case 2: return SSHError("\(fallback) The path does not exist.")
        case 3: return SSHError("\(fallback) Permission denied.")
        case 11: return SSHError("\(fallback) A file with that name already exists.")
        case 18: return SSHError("\(fallback) The directory is not empty.")
        default: return SSHError(fallback)
        }
    }

    func close() {
        // Set synchronously so an in-flight transfer's cancellation check sees it on its next
        // chunk rather than running to completion while teardown waits behind it in the queue.
        stateLock.withLock { cancelAll = true }
        worker.async { [self] in
            guard !closed else { return }; closed = true
            libssh2_sftp_shutdown(sftp)
            libssh2_session_disconnect_ex(session, SSH_DISCONNECT_BY_APPLICATION, "KaiTerm disconnected", "")
            libssh2_session_free(session)
            if proxy == nil { Darwin.close(socketDescriptor) }
            proxy?.close()
            libssh2_exit()
        }
    }
}

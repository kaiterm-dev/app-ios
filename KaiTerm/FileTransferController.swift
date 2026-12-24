import Combine
import Foundation

struct RemoteFileEntry: Identifiable {
    var id: String { "\(path):\(directory)" }
    let name: String
    let path: String
    let directory: Bool
    let size: Int64
    let permissions: String
}

/// Common shape both `SFTPConnection` and `FTPConnection` already implement, so the controller
/// can treat either protocol uniformly.
protocol RemoteFileSession: AnyObject {
    func list(path: String, completion: @escaping (Result<[RemoteFileEntry], Error>) -> Void)
    func makeDirectory(path: String, completion: @escaping (Result<Void, Error>) -> Void)
    func remove(path: String, directory: Bool, completion: @escaping (Result<Void, Error>) -> Void)
    func download(remotePath: String, to localURL: URL, id: UUID, progress: @escaping (Int64) -> Void, completion: @escaping (Result<Void, Error>) -> Void)
    func upload(localURL: URL, to remotePath: String, id: UUID, progress: @escaping (Int64) -> Void, completion: @escaping (Result<Void, Error>) -> Void)
    func rename(from: String, to: String, completion: @escaping (Result<Void, Error>) -> Void)
    func setPermissions(path: String, mode: Int, completion: @escaping (Result<Void, Error>) -> Void)
    func cancel(_ id: UUID)
    func close()
}

extension SFTPConnection: RemoteFileSession {}
extension FTPConnection: RemoteFileSession {}

struct FileTransferJob: Identifiable {
    let id = UUID()
    let name: String
    let upload: Bool
    let total: Int64
    var transferred: Int64 = 0
    var running = true
    var failureMessage: String?
    var fraction: Double { total > 0 ? min(1, Double(transferred) / Double(total)) : 0 }
}

enum FileTransferTarget {
    case remote(RemoteFileEntry)
    case local(LocalFileEntry)

    var name: String {
        switch self {
        case .remote(let entry): return entry.name
        case .local(let entry): return entry.name
        }
    }

    var directory: Bool {
        switch self {
        case .remote(let entry): return entry.directory
        case .local(let entry): return entry.directory
        }
    }
}

func remotePathJoin(_ parent: String, _ name: String) -> String {
    let base = parent.isEmpty || parent == "." || parent == "/" ? "" : parent.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return "/\(base.isEmpty ? "" : "\(base)/")\(name)"
}

func remoteParentPath(_ value: String) -> String {
    let clean = value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard clean.contains("/") else { return "/" }
    return "/" + clean.split(separator: "/").dropLast().joined(separator: "/")
}

private struct FileTransferOpenError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class FileTransferController: ObservableObject {
    enum Pane { case local, remote }

    @Published private(set) var active = false
    @Published private(set) var title = "Files"
    @Published var pane: Pane = .remote

    @Published private(set) var remotePath = "."
    @Published private(set) var remoteEntries = [RemoteFileEntry]()
    @Published private(set) var remoteLoading = false
    @Published private(set) var remoteError = ""

    @Published private(set) var localEntries = [LocalFileEntry]()
    @Published private(set) var localError = ""

    @Published private(set) var transfers = [FileTransferJob]()

    @Published var hostKeyPrompt: String?
    @Published var creatingFolder = false
    @Published var newFolderName = ""
    @Published var choosingFolder = false
    @Published var deleteTarget: FileTransferTarget?
    @Published var renameTarget: RemoteFileEntry?
    @Published var renameText = ""
    @Published var permissionsTarget: RemoteFileEntry?
    @Published var permissionsText = ""
    @Published var notice = ""

    private var remote: RemoteFileSession?
    private let local = LocalFileSession()
    private var hostResolver: ((Bool) -> Void)?
    private var pendingTrust: (String, Int, String)?

    init() {
        restoreLocalAccess()
    }

    private func restoreLocalAccess() {
        if let bookmark = LocalFolderBookmark.restore() {
            local.open(bookmark, securityScoped: true)
        } else {
            local.openDocuments()
        }
        loadLocal()
    }

    var canGoUpRemote: Bool { remotePath != "." && remotePath != "/" }
    var canGoUpLocal: Bool { local.canGoUp }
    var pathLabel: String {
        switch pane {
        case .remote: return remotePath == "." ? "Remote home" : remotePath
        case .local: return local.currentName
        }
    }

    func open(_ item: [String: Any], settings: SettingsViewModel, connection: ConnectionController) throws {
        restoreLocalAccess()
        let name = item.string("name")
        title = name.isEmpty ? item.string("type").uppercased() : name
        switch item.string("type") {
        case "sftp":
            let configuration = try settings.resolveSFTP(item)
            let checksum = unsupportedOptionsChecksum(configuration.warningConfiguration)
            let warnings = settings.hasAcknowledgedOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum) ? [] : configuration.warnings
            connection.confirmUnsupportedOptions(warnings, remember: { settings.acknowledgeOptionsWarning(connectionUUID: item.string("uuid"), checksum: checksum) }) { [weak self] in self?.connectSFTP(configuration) }
        case "ftp":
            connectFTP(try settings.resolveFTP(item))
        default:
            throw FileTransferOpenError(message: "This is not a file transfer connection.")
        }
    }

    func connectSFTP(_ configuration: SSHRuntimeConfiguration) {
        active = true; remoteLoading = true; remoteError = ""; remoteEntries = []; remotePath = "."
        SSHSession().connectSFTP(configuration: configuration, verifyHostKey: { [weak self] host, port, fingerprint, resolve in
            guard let self else { resolve(false); return }
            let trusted = SSHHostTrustStore.shared.fingerprint(host: host, port: port)
            switch configuration.hostKeyDecision(host: host, port: port, fingerprint: fingerprint) {
            case .accept: resolve(true); return
            case .acceptAndRemember: SSHHostTrustStore.shared.trust(fingerprint, host: host, port: port); resolve(true); return
            case .refuse: resolve(false); return
            case .ask: break
            }
            self.pendingTrust = (host, port, fingerprint); self.hostResolver = resolve
            self.hostKeyPrompt = "\(host):\(port)\n\(trusted == nil ? fingerprint : "WARNING: host key changed\nOld: \(trusted!)\nNew: \(fingerprint)")"
        }, completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let session): remote = session; loadRemote()
            case .failure(let error): failRemote(error)
            }
        })
    }

    func connectFTP(_ configuration: FTPRuntimeConfiguration) {
        active = true; remoteLoading = true; remoteError = ""; remoteEntries = []; remotePath = "."
        FTPConnection.connect(configuration, verifyCertificate: { [weak self] host, port, fingerprint, resolve in
            DispatchQueue.main.async {
                guard let self else { resolve(false); return }
                // The FTP connection remembers an accepted certificate itself, so there is nothing to store here.
                self.pendingTrust = nil; self.hostResolver = resolve
                self.hostKeyPrompt = "\(host):\(port) (FTPS certificate)\n\(fingerprint)"
            }
        }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let session):
                remote = session; loadRemote()
                if !session.encrypted { notice = "Warning: this connection is not encrypted." }
            case .failure(let error): failRemote(error)
            }
        }
    }

    func loadRemote(_ nextPath: String? = nil) {
        if let nextPath { remotePath = nextPath }
        guard let remote else { return }
        remoteLoading = true; remoteError = ""
        remote.list(path: remotePath) { [weak self] result in
            guard let self else { return }
            remoteLoading = false
            switch result {
            case .success(let entries): remoteEntries = entries
            case .failure(let error): remoteError = error.localizedDescription
            }
        }
    }

    func remoteParent() { loadRemote(remoteParentPath(remotePath)) }

    func loadLocal() {
        switch local.list() {
        case .success(let entries):
            localEntries = entries; localError = ""
        case .failure(let error):
            guard local.securityScoped else { localError = error.localizedDescription; return }
            // The bookmarked folder is no longer reachable (deleted, provider signed out, revoked
            // grant) - fall back to Documents rather than leaving the pane permanently wedged.
            LocalFolderBookmark.clear()
            local.openDocuments()
            switch local.list() {
            case .success(let entries): localEntries = entries; localError = ""
            case .failure(let fallbackError): localError = fallbackError.localizedDescription
            }
        }
    }

    func openLocal(_ entry: LocalFileEntry) {
        guard entry.directory else { return }
        local.open(entry.url)
        loadLocal()
    }

    func localParent() {
        local.goUp()
        loadLocal()
    }

    func openLocalFolder(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            LocalFolderBookmark.save(url)
            local.open(url, securityScoped: true)
            loadLocal()
        case .failure(let error):
            notice = error.localizedDescription
        }
    }

    func createFolder(_ name: String) {
        guard !name.isEmpty else { return }
        switch pane {
        case .remote:
            guard let remote else { return }
            remote.makeDirectory(path: remotePathJoin(remotePath, name)) { [weak self] result in
                switch result {
                case .success: self?.loadRemote()
                case .failure(let error): self?.remoteError = error.localizedDescription
                }
            }
        case .local:
            switch local.createDirectory(named: name) {
            case .success: loadLocal()
            case .failure(let error): localError = error.localizedDescription
            }
        }
    }

    func beginRename(_ entry: RemoteFileEntry) { renameText = entry.name; renameTarget = entry }

    func confirmRename() {
        guard let entry = renameTarget else { return }
        let name = renameText.trimmingCharacters(in: .whitespaces)
        renameTarget = nil
        guard !name.isEmpty, name != entry.name else { return }
        remote?.rename(from: entry.path, to: name.hasPrefix("/") ? name : remotePathJoin(remoteParentPath(entry.path), name)) { [weak self] result in
            switch result {
            case .success: self?.loadRemote()
            case .failure(let error): self?.remoteError = error.localizedDescription
            }
        }
    }

    func beginPermissions(_ entry: RemoteFileEntry) {
        let digits = entry.permissions.filter(\.isNumber)
        permissionsText = digits.isEmpty ? "" : String(digits.suffix(3))
        permissionsTarget = entry
    }

    func confirmPermissions() {
        guard let entry = permissionsTarget else { return }
        permissionsTarget = nil
        guard let mode = Int(permissionsText, radix: 8), mode >= 0, mode <= 0o7777 else { notice = "Enter permissions as octal digits, such as 644."; return }
        remote?.setPermissions(path: entry.path, mode: mode) { [weak self] result in
            switch result {
            case .success: self?.loadRemote()
            case .failure(let error): self?.remoteError = error.localizedDescription
            }
        }
    }

    func requestDelete(_ target: FileTransferTarget) {
        deleteTarget = target
    }

    func confirmDelete() {
        guard let target = deleteTarget else { return }
        deleteTarget = nil
        switch target {
        case .remote(let entry):
            remote?.remove(path: entry.path, directory: entry.directory) { [weak self] result in
                switch result {
                case .success: self?.loadRemote()
                case .failure(let error): self?.remoteError = error.localizedDescription
                }
            }
        case .local(let entry):
            switch local.remove(entry) {
            case .success: loadLocal()
            case .failure(let error): localError = error.localizedDescription
            }
        }
    }

    func download(_ entry: RemoteFileEntry) {
        guard let remote else { return }
        let destination = local.destination(for: entry.name)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            notice = "Could not create \(destination.lastPathComponent)."
            return
        }
        let job = FileTransferJob(name: entry.name, upload: false, total: entry.size)
        transfers.append(job)
        let id = job.id
        remote.download(remotePath: entry.path, to: destination, id: id, progress: { [weak self] transferred in
            self?.updateJob(id) { $0.transferred = transferred }
        }, completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success: updateJob(id) { $0.running = false }; loadLocal()
            case .failure(let error): updateJob(id) { $0.running = false; $0.failureMessage = error.localizedDescription }
            }
        })
    }

    func upload(_ entry: LocalFileEntry) {
        guard let remote else { return }
        do {
            try local.prepareForReading(entry.url)
        } catch {
            notice = error.localizedDescription
            return
        }
        let targetPath = remotePathJoin(remotePath, entry.name)
        let job = FileTransferJob(name: entry.name, upload: true, total: entry.size)
        transfers.append(job)
        let id = job.id
        remote.upload(localURL: entry.url, to: targetPath, id: id, progress: { [weak self] transferred in
            self?.updateJob(id) { $0.transferred = transferred }
        }, completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success: updateJob(id) { $0.running = false }; loadRemote()
            case .failure(let error): updateJob(id) { $0.running = false; $0.failureMessage = error.localizedDescription }
            }
        })
    }

    func cancel(_ job: FileTransferJob) {
        remote?.cancel(job.id)
    }

    func clearFinishedTransfers() {
        transfers.removeAll { !$0.running }
    }

    private func updateJob(_ id: UUID, _ update: (inout FileTransferJob) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        update(&transfers[index])
    }

    func resolveHostKey(_ accepted: Bool) {
        if accepted, let trust = pendingTrust { SSHHostTrustStore.shared.trust(trust.2, host: trust.0, port: trust.1) }
        hostKeyPrompt = nil; pendingTrust = nil
        let resolver = hostResolver; hostResolver = nil; resolver?(accepted)
    }

    func close() {
        active = false
        remoteLoading = false
        remoteEntries = []
        transfers.forEach { remote?.cancel($0.id) }
        transfers = []
        remote?.close()
        remote = nil
        hostResolver?(false); hostResolver = nil
        local.close()
    }

    private func failRemote(_ error: Error) {
        remoteLoading = false
        remoteError = error.localizedDescription
    }
}

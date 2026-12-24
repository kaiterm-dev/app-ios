import Foundation
import SwiftUI
import UniformTypeIdentifiers
import Combine
import Network

@MainActor
final class SyncViewModel: ObservableObject {
    @Published var state = SyncState()
    @Published var backupToExport: SyncFile?
    @Published var csvToExport: SyncFile?
    private let repository = SyncRepository()
    private var passkeyTask: Task<Void, Never>?
    private let networkMonitor = NWPathMonitor()
    private var conflictObserver: NSObjectProtocol?

    var clusterCount: Int { repository.store.loadDocument()?.array("clusters")?.count ?? 0 }

    init() {
        state = snapshot()
        conflictObserver = NotificationCenter.default.addObserver(forName: .kaiTermSyncConflict, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.state.conflictPending = true }
        }
        networkMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in self?.checkRemoteUpdates() }
        }
        networkMonitor.start(queue: DispatchQueue(label: "dev.kaiterm.sync-network"))
        if repository.signedIn, repository.hasPassphrase {
            Task { await run("Cloud settings are up to date.") { let result = try await self.repository.checkRemoteUpdates(); if result.conflict { throw SyncError.message("Cloud settings changed on another device. Choose Download or Upload before saving again.") } } }
        }
    }

    func setEmail(_ value: String) { state.email = value }
    func refreshSession() {
        guard repository.signedIn else { return }
        Task {
            _ = try? await repository.refreshInfo()
            state = snapshot()
        }
    }
    func startEmailLogin() { Task { await run("Verification code sent.") { try await self.repository.startEmail(self.state.email); self.state.verificationSent = true } } }
    func cancelEmailLogin() { state.verificationSent = false; state.message = ""; state.isError = false }
    func verifyEmail(_ code: String) { Task { await run("Signed in.") { _ = try await self.repository.verifyEmail(self.state.email, code: code) } } }
    func loginWithRecoveryCode(_ code: String) { Task { await run("Signed in. That recovery code has now been used.") { _ = try await self.repository.loginWithRecoveryCode(self.state.email, code: code) } } }

    func beginPasskey(enrollment: Bool = false, replace: Bool = false, openURL: OpenURLAction) {
        passkeyTask?.cancel()
        passkeyTask = Task {
            setBusy()
            do {
                let started = try await (enrollment ? repository.startPasskeyEnrollment(replace: replace) : repository.startPasskeyLogin())
                guard let url = URL(string: started.string("browser_url")) else { throw SyncError.message("The account server returned an invalid passkey URL.") }
                state.message = enrollment ? "Complete the passkey prompt in your browser." : "Approve the passkey in your browser, then enter the code it shows here."
                state.passkeyPending = !enrollment
                openURL(url)
                _ = try await repository.pollPasskey(flowID: started.string("flow_id"), token: started.string("poll_token"), enrollment: enrollment)
                _ = try? await repository.refreshInfo()
                state = snapshot(message: "Passkey \(enrollment ? "updated" : "sign-in complete").")
            } catch { show(error) }
            state.busy = false
            state.passkeyPending = false
        }
    }
    func enterPasskeyCode(_ code: String) { repository.enterPasskeyCode(code) }
    func download(_ passphrase: String) { Task { await run("Cloud settings downloaded.") { try await self.repository.download(passphrase) } } }
    func savePassphrase(_ passphrase: String) {
        Task {
            setBusy()
            do {
                try await repository.savePassphrase(passphrase)
                state.hasStoredPassphrase = true
                let repository = repository
                let result = try await Task.detached(priority: .userInitiated) {
                    try await repository.syncAfterLocalSave()
                }.value
                state = snapshot(message: result.conflict ? "Sync passphrase saved, but cloud settings changed on another device. Choose Download or Upload." : "Sync passphrase saved and cloud settings are up to date.")
                state.isError = result.conflict
            } catch {
                state = snapshot(message: error.localizedDescription)
                state.isError = true
            }
            state.busy = false
        }
    }
    func syncNow() { Task { await run("Cloud settings are up to date.") { let result = try await self.repository.syncAfterLocalSave(); if result.conflict { self.state.conflictPending = true; throw SyncError.message("Cloud settings changed on another device. Choose Download or Upload before saving again.") } } } }
    func upload(_ passphrase: String) { Task { await run("Local settings uploaded.") { _ = try await self.repository.uploadRetained(passphrase, force: true) } } }
    func refresh() { Task { await run("Account refreshed.") { _ = try await self.repository.refreshInfo() } } }
    func checkRemoteUpdates() {
        guard repository.signedIn, repository.hasPassphrase, !state.busy else { return }
        Task {
            do {
                let result = try await repository.checkRemoteUpdates()
                if result.conflict {
                    state.message = "Cloud settings changed on another device. Choose Download or Upload before saving again."
                    state.isError = true
                    state.conflictPending = true
                } else if result.reason == "downloaded_remote_changes" {
                    state = snapshot(message: "Cloud settings downloaded.")
                }
            } catch {
                state.message = "Cloud sync check failed: \(error.localizedDescription)"
                state.isError = true
            }
        }
    }
    func logout() { Task { setBusy(); await repository.logout(); state = snapshot(message: "Signed out.") } }

    func resolveConflict(downloadCloud: Bool) {
        guard state.conflictPending, !state.resolvingConflict else { return }
        state.resolvingConflict = true
        Task {
            do {
                if downloadCloud { try await repository.download("") }
                else { _ = try await repository.uploadRetained(force: true) }
                state = snapshot(message: downloadCloud ? "Cloud settings downloaded." : "Current settings uploaded.")
            } catch {
                state.message = "Could not resolve cloud sync conflict: \(error.localizedDescription)"
                state.isError = true
                state.resolvingConflict = false
            }
        }
    }

    func prepareBackup(password: String) {
        Task { await run("Backup is ready to save.") { self.backupToExport = SyncFile(data: try self.repository.exportBackup(password: password)) } }
    }
    func prepareConnectionsCSV() { Task { await run("Connections CSV is ready to save.") { self.csvToExport = SyncFile(data: try self.repository.exportConnectionsCSV()) } } }
    func restore(_ data: Data, password: String) {
        Task { await run("") { let result = try self.repository.restoreBackup(data, password: password); self.state.message = "Backup restored locally with \(result.connections) \(result.connections == 1 ? "connection" : "connections") and \(result.clusters) \(result.clusters == 1 ? "cluster" : "clusters"). Cloud settings were not changed." } }
    }
    func importCSV(_ data: Data) {
        Task { await run("") {
            guard data.count <= 10 * 1024 * 1024, let text = String(data: data, encoding: .utf8) else { throw SyncError.message("Could not read the selected CSV file.") }
            let result = try self.repository.importCSV(text)
            let skipped = result.skippedReasons.isEmpty ? "" : " Skipped \(result.skippedReasons.count) \(result.skippedReasons.count == 1 ? "row" : "rows"): \(result.skippedReasons.prefix(3).joined(separator: "; "))."
            self.state.message = "Imported \(result.connections) \(result.connections == 1 ? "connection" : "connections") and \(result.secrets) \(result.secrets == 1 ? "secret" : "secrets").\(skipped) Cloud settings were not changed."
        } }
    }
    func reportSaved(_ message: String) { state.message = message; state.isError = false; backupToExport = nil; csvToExport = nil }
    func report(_ error: Error) { show(error) }

    private func run(_ success: String, action: @escaping () async throws -> Void) async {
        setBusy()
        do {
            try await action()
            let current = state
            var refreshed = snapshot(message: current.message.isEmpty ? success : current.message)
            refreshed.email = refreshed.signedIn ? "" : current.email
            refreshed.verificationSent = !refreshed.signedIn && current.verificationSent
            state = refreshed
        } catch { show(error) }
        state.busy = false
    }
    private func setBusy() { state.busy = true; state.message = ""; state.isError = false }
    private func show(_ error: Error) { state.busy = false; state.message = error.localizedDescription; state.isError = true }
    private func snapshot(message: String = "") -> SyncState {
        let document = repository.store.loadDocument(), config = document?.object("config"), user = repository.store.user
        return SyncState(signedIn: repository.signedIn, userLabel: user?.string("email") ?? "",
                         hasPasskey: user?.bool("has_passkey") ?? false, recoveryCodeCount: user?.int("recovery_code_count") ?? 0,
                         message: message, revision: repository.store.revision, updatedAt: repository.store.updatedAt,
                         connectionCount: document?.array("connections")?.count ?? 0, configFieldCount: config?.count ?? 0,
                         hasRetainedDocument: document != nil, hasStoredPassphrase: repository.hasPassphrase)
    }
}

struct SyncFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText, .plainText] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

import Foundation
import KaiTermShared

/// iOS's face of cloud sync, backups and CSV: the Kotlin sync engine every platform shares, with this app's storage, crypto and
/// networking plugged in (see SyncStore.swift). All the sync rules (conflicts, revisions, session refresh, limits) live there.
final class SyncRepository: @unchecked Sendable {
    let store = SyncStore()
    private var bridge: SyncBridge { SyncBridgeFactory.shared }

    var signedIn: Bool { bridge.signedIn }
    var hasPassphrase: Bool { bridge.hasPassphrase }

    func startEmail(_ email: String) async throws { try await bridge.startEmail(email: email) }
    func verifyEmail(_ email: String, code: String) async throws -> [String: Any] { try object(await bridge.verifyEmail(email: email, code: code)) }
    func loginWithRecoveryCode(_ email: String, code: String) async throws -> [String: Any] { try object(await bridge.loginWithRecoveryCode(email: email, recoveryCode: code)) }
    func startPasskeyLogin() async throws -> [String: Any] { try object(await bridge.startPasskeyLogin()) }
    func startPasskeyEnrollment(replace: Bool) async throws -> [String: Any] { try object(await bridge.startPasskeyEnrollment(replace: replace)) }
    func pollPasskey(flowID: String, token: String, enrollment: Bool) async throws -> [String: Any] { try object(await bridge.pollPasskey(flowId: flowID, pollToken: token, enrollment: enrollment)) }
    func enterPasskeyCode(_ code: String) { bridge.enterPasskeyCode(code: code) }
    func refreshInfo() async throws -> [String: Any] { try object(await bridge.refreshInfo()) }
    func savePassphrase(_ passphrase: String) async throws { try await bridge.savePassphrase(passphrase: passphrase) }
    func logout() async { try? await bridge.logout() }

    /// Replaces the local settings with the cloud copy.
    func download(_ passphrase: String) async throws {
        _ = try await bridge.download(passphrase: passphrase, localDocumentJson: store.loadDocumentJSON(), save: save)
        NotificationCenter.default.post(name: .kaiTermCloudDownloaded, object: nil)
    }

    func uploadRetained(_ passphrase: String = "", force: Bool = false) async throws -> SyncUpload {
        guard let document = store.loadDocumentJSON() else { throw SyncError.message("Download cloud settings on this device before uploading. This protects unknown settings.") }
        return try await apply(bridge.upload(documentJson: document, passphrase: passphrase, force: force))
    }

    func checkRemoteUpdates() async throws -> SyncUpload {
        guard let document = store.loadDocumentJSON() else { return SyncUpload(skipped: true, reason: "not_configured") }
        return try await apply(bridge.sync(documentJson: document, uploadLocal: false, save: save))
    }

    func syncAfterLocalSave() async throws -> SyncUpload {
        guard let document = store.loadDocumentJSON() else { return SyncUpload(skipped: true, reason: "not_configured") }
        return try await apply(bridge.sync(documentJson: document, uploadLocal: true, save: save))
    }

    func exportBackup(password: String) throws -> Data {
        guard let document = store.loadDocumentJSON() else { throw SyncError.message("There are no local settings to back up yet.") }
        return Data(try bridge.exportBackup(documentJson: document, password: password).utf8)
    }

    func exportConnectionsCSV() throws -> Data {
        guard let document = store.loadDocumentJSON() else { throw SyncError.message("There are no local settings to export yet.") }
        return Data(try bridge.exportConnectionsCsv(documentJson: document).utf8)
    }

    func restoreBackup(_ data: Data, password: String) throws -> LocalRestoreResult {
        let restored = try bridge.restoreBackup(text: String(decoding: data, as: UTF8.self), password: password, localDocumentJson: store.loadDocumentJSON())
        try store.saveDocument(object(restored))
        guard let saved = store.loadDocument() else { throw SyncError.message("The restored backup could not be read from local storage.") }
        return LocalRestoreResult(connections: saved.array("connections")?.count ?? 0, clusters: saved.array("clusters")?.count ?? 0)
    }

    func importCSV(_ text: String) throws -> CsvImportResult {
        let document = store.loadDocumentJSON() ?? "{\"config\":{},\"connections\":[]}"
        let result = try object(bridge.importConnectionsCsv(documentJson: document, csv: text))
        guard let merged = result.object("document") else { throw SyncError.message("The imported connections could not be stored.") }
        try store.saveDocument(merged)
        return CsvImportResult(connections: result.int("imported") ?? 0, secrets: result.int("secrets") ?? 0, skippedReasons: result["skippedReasons"] as? [String] ?? [])
    }

    /// Stores a document the sync engine downloaded. The engine records the new cloud revision only when this succeeds.
    private func save(_ json: String) -> KotlinBoolean {
        KotlinBoolean(bool: (try? store.saveDocument(object(json))) != nil)
    }

    /// Turns a sync outcome from the engine into what the app reports, announcing a downloaded document and raising a conflict.
    private func apply(_ outcomeJSON: String) throws -> SyncUpload {
        let outcome = try object(outcomeJSON)
        switch outcome.string("kind") {
        case "uploaded": return SyncUpload(revision: outcome.int("revision"))
        case "downloaded":
            NotificationCenter.default.post(name: .kaiTermCloudDownloaded, object: nil)
            return SyncUpload(revision: outcome.int("revision"), skipped: true, reason: "downloaded_remote_changes")
        case "conflict":
            NotificationCenter.default.post(name: .kaiTermSyncConflict, object: nil)
            return SyncUpload(revision: store.revision, skipped: true, conflict: true, reason: outcome.string("reason"))
        default: return SyncUpload(revision: outcome.int("revision"), skipped: true, reason: outcome.string("reason").isEmpty ? "current" : outcome.string("reason"))
        }
    }

    private func object(_ json: String) throws -> [String: Any] {
        guard let data = json.data(using: .utf8), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SyncError.message("The sync result could not be read.")
        }
        return object
    }
}

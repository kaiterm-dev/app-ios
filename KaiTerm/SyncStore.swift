import CryptoKit
import Foundation
import KaiTermShared
import Security
import UIKit

final class SyncStore: @unchecked Sendable {
    private let defaults = UserDefaults.standard
    private let fileURL: URL
    private let service = "dev.kaiterm.KaiTerm.sync"

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent("KaiTerm", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("settings.json")
        if !FileManager.default.fileExists(atPath: fileURL.path) { try? saveDocument(Self.defaultDocument) }
    }

    var accessToken: String? { get { keychain("access_token") } set { setKeychain("access_token", newValue) } }
    var refreshToken: String? { get { keychain("refresh_token") } set { setKeychain("refresh_token", newValue) } }
    var passphrase: String? { get { keychain("sync_passphrase") } set { setKeychain("sync_passphrase", newValue) } }
    var syncBaseline: String? { get { keychain("sync_baseline") } set { setKeychain("sync_baseline", newValue) } }
    var user: [String: Any]? {
        get { defaults.data(forKey: "sync_user").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
        set { defaults.set(newValue.flatMap { try? JSONSerialization.data(withJSONObject: $0) }, forKey: "sync_user") }
    }
    var revision: Int? { get { optionalInt("sync_revision") } set { setOptionalInt("sync_revision", newValue) } }
    var lastSyncedRevision: Int? { get { optionalInt("sync_last_revision") } set { setOptionalInt("sync_last_revision", newValue) } }
    var lastSyncedHash: String? { get { defaults.string(forKey: "sync_last_hash") } set { defaults.set(newValue, forKey: "sync_last_hash") } }
    var lastSavedHash: String? { get { defaults.string(forKey: "sync_saved_hash") } set { defaults.set(newValue, forKey: "sync_saved_hash") } }
    var lastSyncError: String? { get { defaults.string(forKey: "sync_last_error") } set { defaults.set(newValue, forKey: "sync_last_error") } }
    var dirtySinceRevision: Int? { get { optionalInt("sync_dirty_revision") } set { setOptionalInt("sync_dirty_revision", newValue) } }
    var updatedAt: String? { get { defaults.string(forKey: "sync_updated_at") } set { defaults.set(newValue, forKey: "sync_updated_at") } }
    var recentConnectionUUIDs: [String] {
        get { defaults.stringArray(forKey: "recent_connection_uuids") ?? [] }
        set {
            let unique = newValue.reduce(into: [String]()) { values, uuid in
                if !values.contains(uuid) { values.append(uuid) }
            }
            defaults.set(Array(unique.prefix(5)), forKey: "recent_connection_uuids")
        }
    }

    func acknowledgedOptionsWarning(connectionUUID: String) -> String? {
        defaults.string(forKey: "ack_ssh_options_warning_\(connectionUUID)")
    }

    func acknowledgeOptionsWarning(connectionUUID: String, checksum: String) {
        defaults.set(checksum, forKey: "ack_ssh_options_warning_\(connectionUUID)")
    }

    func saveSession(_ result: [String: Any]) {
        accessToken = result.string("access_token")
        refreshToken = result.string("refresh_token")
        if let user = result.object("user") { self.user = user }
    }

    func loadDocument() -> [String: Any]? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func saveDocument(_ document: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        try data.write(to: fileURL, options: .atomic)
        // The shared sync engine decides whether this save left changes to send.
        if let text = String(data: data, encoding: .utf8) { try? SyncBridgeFactory.shared.markLocalChange(documentJson: text) }
        NotificationCenter.default.post(name: .kaiTermWorkspaceChanged, object: nil)
    }

    func loadDocumentJSON() -> String? {
        loadDocument().flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) }
    }

    func encryptLocalSecret(_ value: String) throws -> [String: Any] {
        let key = try localKey()
        let sealed = try AES.GCM.seal(Data(value.utf8), using: SymmetricKey(data: key))
        return ["__kaiterm_local_secret": true, "version": 1, "backend": "ios-keychain",
                "iv": Data(sealed.nonce).base64EncodedString(), "tag": sealed.tag.base64EncodedString(), "data": sealed.ciphertext.base64EncodedString()]
    }

    func decryptLocalSecret(_ value: [String: Any]) throws -> String {
        guard value.bool("__kaiterm_local_secret"), value.int("version") == 1,
              let iv = Data(base64Encoded: value.string("iv")), let tag = Data(base64Encoded: value.string("tag")),
              let data = Data(base64Encoded: value.string("data")) else { throw SyncError.message("Unsupported local secret format.") }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: data, tag: tag)
        return String(decoding: try AES.GCM.open(box, using: SymmetricKey(data: localKey())), as: UTF8.self)
    }

    func clearSession() {
        accessToken = nil; refreshToken = nil; passphrase = nil; syncBaseline = nil; user = nil
        revision = nil; updatedAt = nil; lastSyncedRevision = nil; lastSyncedHash = nil; lastSavedHash = nil; dirtySinceRevision = nil; lastSyncError = nil
    }

    private func localKey() throws -> Data {
        var query = baseQuery("local_secret_key"); query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let lookup = SecItemCopyMatching(query as CFDictionary, &result)
        if lookup == errSecSuccess, let existing = result as? Data { return existing }
        // Only a missing key is created. After any other failure a new key would make every saved secret unreadable.
        guard lookup == errSecItemNotFound else { throw SyncError.message("Could not read the local encryption key.") }
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw SyncError.message("Could not create the local encryption key.") }
        setKeychainData("local_secret_key", key)
        guard keychainData("local_secret_key") == key else { throw SyncError.message("Could not store the local encryption key.") }
        return key
    }

    private func keychain(_ key: String) -> String? { keychainData(key).flatMap { String(data: $0, encoding: .utf8) } }
    private func setKeychain(_ key: String, _ value: String?) { setKeychainData(key, value.map { Data($0.utf8) }) }
    private func keychainData(_ key: String) -> Data? {
        var query = baseQuery(key); query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?; guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }
    private func setKeychainData(_ key: String, _ value: Data?) {
        let query = baseQuery(key)
        SecItemDelete(query as CFDictionary)
        guard let value else { return }
        var item = query; item[kSecValueData as String] = value; item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
    private func baseQuery(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }
    private func optionalInt(_ key: String) -> Int? { defaults.object(forKey: key) == nil ? nil : defaults.integer(forKey: key) }
    private func setOptionalInt(_ key: String, _ value: Int?) { value == nil ? defaults.removeObject(forKey: key) : defaults.set(value, forKey: key) }

    /// The shared default settings (the same document every platform starts from). Read without WorkspaceBridgeFactory.shared:
    /// that creates a SyncStore, whose first run comes back here while the factory is still being initialised.
    private static var defaultDocument: [String: Any] {
        WorkspaceBridgeKt.defaultDocumentJson().data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? ["config": [String: Any](), "connections": [Any]()]
    }
}

/// The store as the shared sync engine's session: tokens and the passphrase live in the Keychain, the rest in UserDefaults.
final class SyncStoreStorage: NSObject, SyncStorage {
    private let store: SyncStore
    init(_ store: SyncStore) { self.store = store }

    func load() -> String {
        var values: [String: Any] = [:]
        if let token = store.accessToken, !token.isEmpty { values["access_token"] = token }
        if let token = store.refreshToken, !token.isEmpty { values["refresh_token"] = token }
        if let passphrase = store.passphrase, !passphrase.isEmpty { values["encrypted_passphrase"] = passphrase }
        if let baseline = store.syncBaseline { values["sync_baseline"] = baseline }
        if let user = store.user { values["user"] = user }
        if let revision = store.revision { values["last_revision"] = revision }
        if let revision = store.lastSyncedRevision { values["last_synced_revision"] = revision }
        if let hash = store.lastSyncedHash, !hash.isEmpty { values["last_synced_hash"] = hash }
        if let hash = store.lastSavedHash, !hash.isEmpty { values["last_saved_hash"] = hash }
        if let revision = store.dirtySinceRevision { values["dirty_since_revision"] = revision }
        if let updated = store.updatedAt { values["updated_at"] = updated }
        if let error = store.lastSyncError, !error.isEmpty { values["last_auto_sync_error"] = error }
        return (try? JSONSerialization.data(withJSONObject: values)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    func update(valuesJson: String) {
        guard let data = valuesJson.data(using: .utf8), let values = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        for (key, raw) in values {
            let value: Any? = raw is NSNull ? nil : raw
            switch key {
            case "access_token": store.accessToken = value as? String
            case "refresh_token": store.refreshToken = value as? String
            case "encrypted_passphrase": store.passphrase = value as? String
            case "sync_baseline": store.syncBaseline = value as? String
            case "user": store.user = value as? [String: Any]
            case "last_revision": store.revision = value as? Int
            case "last_synced_revision": store.lastSyncedRevision = value as? Int
            case "last_synced_hash": store.lastSyncedHash = value as? String
            case "last_saved_hash": store.lastSavedHash = value as? String
            case "dirty_since_revision": store.dirtySinceRevision = value as? Int
            case "updated_at": store.updatedAt = value as? String
            case "last_auto_sync_error": store.lastSyncError = value as? String
            default: break
            }
        }
    }

    func clear() { store.clearSession() }
    func protect(value: String, field: String) -> String { value }
    func unprotect(stored: String?, field: String) -> String { stored ?? "" }
}

/// The device's local secret encryption (a Keychain key) for the shared sync codecs.
final class SyncStoreSecrets: NSObject, LocalSecrets {
    private let store: SyncStore
    init(_ store: SyncStore) { self.store = store }

    func encrypt(value: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: try store.encryptLocalSecret(value))
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    func decrypt(secretJson: String) throws -> String {
        guard let data = secretJson.data(using: .utf8), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SyncError.message("Unsupported local secret format.")
        }
        return try store.decryptLocalSecret(object)
    }
}

/// Account server requests over URLSession, as the shared sync engine's transport.
final class URLSessionAccountTransport: NSObject, AccountTextTransport, @unchecked Sendable {
    private let baseURL = URL(string: "https://api.kaiterm.dev")!

    func request(action: String, body: String, token: String?) async throws -> String {
        var payload = (body.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        payload["action"] = action
        var request = URLRequest(url: baseURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let parsed = try? JSONSerialization.jsonObject(with: data)
        let envelope: [String: Any] = ["status": status, "body": parsed ?? NSNull()]
        return String(data: try JSONSerialization.data(withJSONObject: envelope), encoding: .utf8) ?? "{}"
    }
}

/// One shared sync engine for the whole app, so session refreshes are serialised wherever sync is used.
enum SyncBridgeFactory {
    /// The blank connections CSV (the shared template).
    static var csvTemplate: String { WorkspaceBridgeFactory.shared.csvTemplate }

    static let shared = SyncBridge(
        storage: SyncStoreStorage(SyncStore()), secrets: SyncStoreSecrets(SyncStore()), crypto: AppleCryptoPlatform(),
        transport: URLSessionAccountTransport(), deviceName: "KaiTerm iOS \(UIDevice.current.model)",
        nowMillis: { KotlinLong(value: Int64(Date().timeIntervalSince1970 * 1000)) }
    )
}

/// The shared workspace logic (connection resolution, validation, limits, search...) with this app's secret storage plugged in.
enum WorkspaceBridgeFactory {
    static let shared = WorkspaceBridge(secrets: SyncStoreSecrets(SyncStore()), crypto: AppleCryptoPlatform(), passphrase: { SyncStore().passphrase })
}

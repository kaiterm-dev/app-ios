import Foundation

extension Notification.Name {
    static let kaiTermWorkspaceChanged = Notification.Name("KaiTermWorkspaceChanged")
    static let kaiTermSyncConflict = Notification.Name("KaiTermSyncConflict")
    static let kaiTermCloudDownloaded = Notification.Name("KaiTermCloudDownloaded")
}

struct SyncState {
    var signedIn = false
    var email = ""
    var userLabel = ""
    var hasPasskey = false
    var recoveryCodeCount = 0
    var verificationSent = false
    var passkeyPending = false
    var busy = false
    var message = ""
    var isError = false
    var revision: Int?
    var updatedAt: String?
    var connectionCount = 0
    var configFieldCount = 0
    var hasRetainedDocument = false
    var hasStoredPassphrase = false
    var conflictPending = false
    var resolvingConflict = false
}

struct SyncUpload {
    var revision: Int?
    var skipped = false
    var conflict = false
    var reason = "uploaded"
}

struct LocalRestoreResult {
    let connections: Int
    let clusters: Int
}

struct CsvImportResult {
    let connections: Int
    let secrets: Int
    let skippedReasons: [String]
}

enum SyncError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): message
        }
    }
}

var connectionsCSVTemplate: String { SyncBridgeFactory.csvTemplate }

extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String { self[key] as? String ?? "" }
    func int(_ key: String) -> Int? { self[key] as? Int }
    func bool(_ key: String) -> Bool { self[key] as? Bool ?? false }
    func object(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func array(_ key: String) -> [Any]? { self[key] as? [Any] }
}

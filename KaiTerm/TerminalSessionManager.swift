import Combine
import Foundation
import UIKit

func sshEndpointSubtitle(_ connection: [String: Any]) -> String {
    let user = connection.string("auth_user")
    let host = connection.string("host")
    let port = connection["port"] as? Int ?? 22
    return "\(user.isEmpty ? "" : "\(user)@")\(host):\(port)"
}

struct ManagedTerminalSession: Identifiable {
    let id: String
    let session: any ManagedTerminalIO
    let name: String
    let subtitle: String
    let connection: [String: Any]?
    let aiConfiguration: [String: Any]?
    let clusterUUID: String?
    let clusterName: String?
    let clusterPrefersSplit: Bool
}

enum ManagedTerminalStatus: Equatable {
    case waiting
    case connecting
    case ready
    case disconnected
    case failed(String)
}

@MainActor
final class TerminalSessionManager: ObservableObject {
    static let shared = TerminalSessionManager()
    private init() {}

    @Published private(set) var sessions: [ManagedTerminalSession] = []
    @Published private(set) var statuses: [String: ManagedTerminalStatus] = [:]
    @Published private(set) var titles: [String: String] = [:]
    private var disconnectedSessions: [ManagedTerminalSession] = []
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    @discardableResult
    func register(session: any ManagedTerminalIO, name: String, subtitle: String, connection: [String: Any]?, aiConfiguration: [String: Any]?, settings: SettingsViewModel? = nil, clusterUUID: String? = nil, clusterName: String? = nil, clusterPrefersSplit: Bool = false, status: ManagedTerminalStatus = .ready) -> String {
        let id = UUID().uuidString
        let managed = ManagedTerminalSession(id: id, session: session, name: name, subtitle: subtitle, connection: connection, aiConfiguration: aiConfiguration, clusterUUID: clusterUUID, clusterName: clusterName, clusterPrefersSplit: clusterPrefersSplit)
        if let session = session as? SSHSession, let settings, let connectionUUID = connection?.string("uuid"), !connectionUUID.isEmpty {
            session.retainsHistoryOnReconnect = { [weak settings] in settings?.bool("retain_terminal_history_on_reconnect") ?? false }
            session.setReconnectConfigurationProvider { [weak settings] in
                guard let settings else { throw SyncError.message("The connection settings could not be loaded.") }
                settings.reload()
                guard let connection = settings.connections.first(where: { $0.string("uuid") == connectionUUID }) else {
                    throw SyncError.message("The saved connection could not be loaded.")
                }
                return try settings.resolveSSH(connection)
            }
        }
        session.onDisconnected = { [weak self, weak settings] in
            guard let self else { return }
            if settings?.text("on_disconnect_behavior", "wait_for_key") == "exit" {
                self.close(id)
            } else {
                self.retainDisconnected(id)
                self.mark(id, .disconnected)
            }
        }
        session.onReconnected = { [weak self] in self?.restoreConnected(id); self?.mark(id, .ready) }
        sessions.append(managed)
        statuses[id] = status
        beginBackgroundTimeIfNeeded()
        return id
    }

    func session(for id: String) -> ManagedTerminalSession? {
        sessions.first { $0.id == id } ?? disconnectedSessions.first { $0.id == id }
    }

    func sessions(clusterUUID: String) -> [ManagedTerminalSession] {
        sessions.filter { $0.clusterUUID == clusterUUID }
    }

    func status(for id: String) -> ManagedTerminalStatus {
        statuses[id] ?? .ready
    }

    func probeSessions() {
        for managed in sessions { (managed.session as? SSHSession)?.probeConnection() }
    }

    func setTitle(_ id: String, _ title: String) {
        titles[id] = title.isEmpty ? nil : title
    }

    func mark(_ id: String, _ status: ManagedTerminalStatus) {
        statuses[id] = status
    }

    func close(_ id: String) {
        guard let session = session(for: id)?.session else { remove(id); return }
        session.terminatePersistentSession()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            session.disconnect()
            self?.remove(id)
        }
    }

    func background(_ id: String) {
        guard let session = session(for: id)?.session, session.hasPersistentSession else { return }
        session.disconnect()
        remove(id)
    }

    private func remove(_ id: String) {
        sessions.removeAll { $0.id == id }
        disconnectedSessions.removeAll { $0.id == id }
        statuses.removeValue(forKey: id)
        titles.removeValue(forKey: id)
        if sessions.isEmpty { endBackgroundTime() }
    }

    private func retainDisconnected(_ id: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        disconnectedSessions.append(sessions.remove(at: index))
        if sessions.isEmpty { endBackgroundTime() }
    }

    private func restoreConnected(_ id: String) {
        guard let index = disconnectedSessions.firstIndex(where: { $0.id == id }) else { return }
        sessions.append(disconnectedSessions.remove(at: index))
        beginBackgroundTimeIfNeeded()
    }

    private func beginBackgroundTimeIfNeeded() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Open terminal connections") { [weak self] in
            self?.endBackgroundTime()
        }
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

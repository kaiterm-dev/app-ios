import Combine
import Foundation
import KaiTermShared
import UIKit

/// Runs the saved local (-L) and SOCKS (-D) tunnels while the app is open, over the same SSH connection rules as a terminal.
/// Remote (-R) tunnels need the server to listen, which only the desktop app does.
@MainActor
final class TunnelManager: ObservableObject {
    static let shared = TunnelManager()

    @Published private(set) var endpoints: [String: String] = [:]
    @Published private(set) var starting: Set<String> = []
    @Published var hostKeyPrompt: String?
    @Published var errorMessage = ""

    private var servers: [String: SSHTunnelServer] = [:]
    private var hostResolver: ((Bool) -> Void)?

    func start(_ tunnel: [String: Any], settings: SettingsViewModel) {
        let uuid = tunnel.string("uuid")
        guard !uuid.isEmpty, servers[uuid] == nil, !starting.contains(uuid) else { return }
        let type = tunnel.string("type").isEmpty ? "local" : tunnel.string("type")
        do {
            if let problem = settings.validateAutomation(kind: "tunnels", row: tunnel) { throw SyncError.message(problem) }
            guard type != "remote" else { throw SyncError.message("Remote (-R) tunnels run in the desktop app.") }
            guard let connection = settings.objects("connections").first(where: { $0.string("uuid") == tunnel.string("connection_uuid") && ($0.string("type").isEmpty || $0.string("type") == "ssh") }) else {
                throw SyncError.message("Choose an SSH connection for this tunnel.")
            }
            let configuration = try settings.resolveSSH(connection, includeStartupActions: false)
            let bind = tunnel.string("bind_host").isEmpty ? "127.0.0.1" : tunnel.string("bind_host")
            let listen = (tunnel["listen_port"] as? NSNumber)?.intValue ?? 0
            let target: (String, Int)? = type == "dynamic" ? nil : (tunnel.string("target_host"), (tunnel["target_port"] as? NSNumber)?.intValue ?? 0)
            let verify = hostKeyVerifier(configuration)
            starting.insert(uuid)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try SSHSession().startTunnel(configuration: configuration, bindHost: bind, bindPort: listen, target: target, verifyHostKey: verify) }
                DispatchQueue.main.async { self.finishStart(uuid: uuid, tunnel: tunnel, type: type, bind: bind, settings: settings, result: result) }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func stop(_ uuid: String) {
        guard let server = servers.removeValue(forKey: uuid) else { return }
        endpoints[uuid] = nil
        DispatchQueue.global().async { server.close() }
    }

    func resolveHostKey(_ accepted: Bool) {
        hostKeyPrompt = nil
        let resolver = hostResolver; hostResolver = nil; resolver?(accepted)
    }

    private func finishStart(uuid: String, tunnel: [String: Any], type: String, bind: String, settings: SettingsViewModel, result: Result<SSHTunnelServer, Error>) {
        starting.remove(uuid)
        switch result {
        case .failure(let error): errorMessage = error.localizedDescription
        case .success(let server):
            servers[uuid] = server
            endpoints[uuid] = type == "dynamic" ? "socks5://\(bind):\(server.port)" : "\(bind):\(server.port)"
            server.onDisconnect = { [weak self] in DispatchQueue.main.async { self?.stop(uuid) } }
            let url = tunnel.string("open_url")
            if !url.isEmpty, let link = URL(string: url.replacingOccurrences(of: "{port}", with: String(server.port))), ["http", "https"].contains(link.scheme?.lowercased()) {
                UIApplication.shared.open(link)
            }
        }
    }

    private func hostKeyVerifier(_ configuration: SSHRuntimeConfiguration) -> (String, Int, String, @escaping (Bool) -> Void) -> Void {
        { [weak self] host, port, fingerprint, resolve in
            DispatchQueue.main.async {
                guard let self else { resolve(false); return }
                let trusted = SSHHostTrustStore.shared.fingerprint(host: host, port: port)
                switch configuration.hostKeyDecision(host: host, port: port, fingerprint: fingerprint) {
                case .accept: resolve(true); return
                case .acceptAndRemember: SSHHostTrustStore.shared.trust(fingerprint, host: host, port: port); resolve(true); return
                case .refuse: resolve(false); return
                case .ask: break
                }
                self.hostKeyPrompt = "\(host):\(port)\n\(trusted == nil ? fingerprint : "WARNING: host key changed\nOld: \(trusted!)\nNew: \(fingerprint)")"
                self.hostResolver = { accepted in
                    if accepted { SSHHostTrustStore.shared.trust(fingerprint, host: host, port: port) }
                    resolve(accepted)
                }
            }
        }
    }
}

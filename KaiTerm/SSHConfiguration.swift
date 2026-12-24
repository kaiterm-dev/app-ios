import Foundation
import KaiTermShared

struct SSHRuntimeConfiguration {
    let host: String
    let hosts: [String]
    let port: Int
    let username: String
    let password: String
    let privateKey: String
    let keyPassphrase: String
    let timeoutSeconds: Int
    let compression: Bool
    let forceSelectedAuthentication: Bool
    let keepaliveSeconds: Int
    let strictHostKeyChecking: String
    let methodPreferences: [Int32: String]
    let startupActions: [SSHStartupAction]
    let commandStaggerSeconds: TimeInterval
    let persistence: String
    let persistenceName: String
    let probeConnectionPort: Bool
    let probeTimeoutSeconds: Int
    let proxyJump: SSHProxyConfiguration?
    let warnings: [String]
    let warningConfiguration: [String]
}

struct SSHStartupAction {
    let name: String
    let commands: [SSHActionCommand]
}

enum SSHActionCommandMode: String {
    case text, hidden, password
    /// The shared action engine's name for this mode.
    var shared: ActionCommandMode { switch self { case .text: .text; case .hidden: .hidden; case .password: .password } }
}

struct SSHActionCommand {
    let command: String
    let mode: SSHActionCommandMode

    static func parse(_ value: Any?) -> [SSHActionCommand] {
        (value as? [Any] ?? []).compactMap { item in
            guard let item = item as? [String: Any], let command = item["command"] as? String else { return nil }
            return SSHActionCommand(command: command, mode: SSHActionCommandMode(rawValue: item["mode"] as? String ?? "text") ?? .text)
        }
    }
}

struct SSHProxyConfiguration {
    let host: String
    let hosts: [String]
    let port: Int
    let username: String
    let password: String
    let privateKey: String
    let keyPassphrase: String
    let timeoutSeconds: Int
    let compression: Bool
    let forceSelectedAuthentication: Bool
    let strictHostKeyChecking: String
    let methodPreferences: [Int32: String]
}

struct FTPRuntimeConfiguration {
    let host: String
    let hosts: [String]
    let port: Int
    let username: String
    let password: String
    let active: Bool
    let passive: Bool
    let trace: Bool
    let verbose: Bool
    let timeoutSeconds: Int
    let tls: String
    let hostKeyChecking: String
    let probeConnectionPort: Bool
    let probeTimeoutSeconds: Int
}

final class SSHHostTrustStore {
    static let shared = SSHHostTrustStore()
    private let defaults = UserDefaults.standard
    private let key = "ssh_trusted_host_fingerprints"

    func fingerprint(host: String, port: Int) -> String? { values()["\(host.lowercased()):\(port)"] }
    func trust(_ fingerprint: String, host: String, port: Int) { var next = values(); next["\(host.lowercased()):\(port)"] = fingerprint; defaults.set(next, forKey: key) }
    private func values() -> [String: String] { defaults.dictionary(forKey: key) as? [String: String] ?? [:] }
}

/// What to do with a host key; the decision itself is the shared library's (HostKeyChecking and decideHostKey).
enum HostKeyAction {
    case accept, acceptAndRemember, refuse, ask
}

extension SSHRuntimeConfiguration {
    /// The checking mode for `host:port`: the jump host's own when that is the host being verified, otherwise the target's.
    func hostKeyPolicy(host: String, port: Int) -> String {
        if let proxy = proxyJump, proxy.port == port, proxy.host == host || proxy.hosts.contains(host) { return proxy.strictHostKeyChecking }
        return strictHostKeyChecking
    }

    func hostKeyDecision(host: String, port: Int, fingerprint: String) -> HostKeyAction {
        let saved = SSHHostTrustStore.shared.fingerprint(host: host, port: port)
        switch WorkspaceBridgeFactory.shared.hostKeyDecision(saved: saved, presented: fingerprint, checking: hostKeyPolicy(host: host, port: port)) {
        case "accept": return .accept
        case "acceptAndRemember": return .acceptAndRemember
        case "refuse": return .refuse
        default: return .ask
        }
    }
}

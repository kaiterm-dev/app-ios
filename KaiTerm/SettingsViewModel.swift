import Foundation
import KaiTermShared
import SwiftUI
import Combine

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published private(set) var config: [String: Any] = [:] {
        didSet { HistoryHiding.shared.enabled = config["hide_commands_from_history"] as? Bool ?? true }
    }
    @Published private(set) var connections: [[String: Any]] = []
    @Published private(set) var clusters: [[String: Any]] = []
    @Published var errorMessage: String?

    private let store: SyncStore
    private let syncRepository = SyncRepository()
    private var syncTask: Task<Void, Never>?
    private var workspaceObserver: NSObjectProtocol?

    convenience init() {
        self.init(store: SyncStore())
    }

    init(store: SyncStore) {
        self.store = store
        reload()
        workspaceObserver = NotificationCenter.default.addObserver(forName: .kaiTermWorkspaceChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.reload() }
        }
    }

    func reload() {
        let document = store.loadDocument() ?? [:]
        config = document["config"] as? [String: Any] ?? [:]
        connections = document["connections"] as? [[String: Any]] ?? []
        clusters = document["clusters"] as? [[String: Any]] ?? []
    }

    func text(_ key: String, _ fallback: String = "") -> String { config[key] as? String ?? fallback }
    func bool(_ key: String, _ fallback: Bool = false) -> Bool { config[key] as? Bool ?? fallback }
    func number(_ key: String, _ fallback: Double = 0) -> Double {
        (config[key] as? NSNumber)?.doubleValue ?? fallback
    }
    func strings(_ key: String) -> [String] { config[key] as? [String] ?? [] }
    func objects(_ key: String) -> [[String: Any]] { config[key] as? [[String: Any]] ?? [] }

    var accentColor: Color {
        let value = text("accent_color", "#58a6ff").trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard value.count == 6, let rgb = UInt64(value, radix: 16) else { return KaiTermPalette.accent }
        return Color(
            red: Double((rgb >> 16) & 0xff) / 255,
            green: Double((rgb >> 8) & 0xff) / 255,
            blue: Double(rgb & 0xff) / 255
        )
    }

    func recentConnections(limit: Int = 5) -> [[String: Any]] {
        let tagged = connections.map { item -> [String: Any] in var copy = item; copy["_recent_kind"] = "connection"; return copy } +
            clusters.map { item -> [String: Any] in var copy = item; copy["_recent_kind"] = "cluster"; return copy }
        let byUUID = Dictionary(uniqueKeysWithValues: tagged.map { ($0.string("uuid"), $0) })
        return store.recentConnectionUUIDs.compactMap { byUUID[$0] }.prefix(limit).map { $0 }
    }

    func markConnectionUsed(_ uuid: String) {
        guard !uuid.isEmpty else { return }
        store.recentConnectionUUIDs = [uuid] + store.recentConnectionUUIDs.filter { $0 != uuid }
        objectWillChange.send()
    }
    func markClusterUsed(_ uuid: String) { markConnectionUsed(uuid) }

    func startupActionPlan(for connection: [String: Any]) -> (remote: [SSHStartupAction], skippedLocal: Int) {
        let actions = (objects("ssh_actions") + (connection["ssh_actions"] as? [[String: Any]] ?? []))
            .reduce(into: [String: [String: Any]]()) { $0[$1.string("uuid")] = $1 }
        let selectedIDs = connection["ssh_after_connection"] as? [String] ?? []
        let selected = selectedIDs.compactMap { actions[$0] }
        return (
            selected.filter { $0.string("execution") != "local" }.compactMap { action in
                resolveActionCommands(SSHActionCommand.parse(action["commands"]), for: connection).map { SSHStartupAction(name: action.string("name"), commands: $0) }
            },
            selected.count { $0.string("execution") == "local" }
        )
    }

    func binding(_ key: String, default fallback: String = "") -> Binding<String> {
        Binding(get: { self.text(key, fallback) }, set: { self.save(key, $0) })
    }

    func binding(_ key: String, default fallback: Bool = false) -> Binding<Bool> {
        Binding(get: { self.bool(key, fallback) }, set: { self.save(key, $0) })
    }

    func numberBinding(_ key: String, default fallback: Int) -> Binding<String> {
        Binding(get: { String(Int(self.number(key, Double(fallback)))) }, set: { value in
            if let number = Int(value) { self.save(key, number) }
        })
    }

    func shortcutBinding(_ id: String, default fallback: String) -> Binding<String> {
        Binding(get: {
            let shortcuts = self.config["keyboard_shortcuts"] as? [String: Any] ?? [:]
            return shortcuts[id] as? String ?? fallback
        }, set: { value in
            var shortcuts = self.config["keyboard_shortcuts"] as? [String: Any] ?? [:]
            shortcuts[id] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            self.save("keyboard_shortcuts", shortcuts)
        })
    }

    func save(_ key: String, _ value: Any) { _ = save([key: value]) }

    @discardableResult func save(_ values: [String: Any]) -> Bool {
        do {
            var document = store.loadDocument() ?? [:]
            var next = document["config"] as? [String: Any] ?? [:]
            values.forEach { next[$0.key] = $0.value }
            document["config"] = next
            try saveDocument(document)
            config = next
            errorMessage = nil
            scheduleSync()
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    @discardableResult func saveObjects(_ key: String, _ values: [[String: Any]]) -> Bool { save([key: values]) }

    func saveSecret(_ draft: [String: Any], password: String, privateKey: String, passphrase: String) -> Bool {
        do {
            var value = draft
            let uuid = (value["uuid"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
            let type = value["type"] as? String ?? "password"
            let label = (value["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { throw SyncError.message("Enter a name for the secret.") }
            value["uuid"] = uuid
            value["label"] = label
            let existing = objects("encrypted_entities").first { $0["uuid"] as? String == uuid }
            if (value["slug"] as? String ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                let used = objects("encrypted_entities").filter { $0["uuid"] as? String != uuid }.map { $0.string("slug") }
                value["slug"] = workspace.secretSlug(label: label, usedSlugsJson: jsonText(used))
            }
            func secured(_ entered: String, _ field: String) throws -> Any {
                if !entered.isEmpty { return try store.encryptLocalSecret(entered) }
                return existing?[field] ?? NSNull()
            }
            value["password"] = try secured(password, "password")
            value["private_key"] = try secured(privateKey, "private_key")
            value["key_passphrase"] = try secured(passphrase, "key_passphrase")
            if type == "password" && password.isEmpty && existing?["password"] == nil { throw SyncError.message("Enter the password.") }
            if type == "login_password" && (value["user"] as? String ?? "").isEmpty { throw SyncError.message("Enter the username.") }
            if type == "login_key" && privateKey.isEmpty && existing?["private_key"] == nil && (value["public_key"] as? String ?? "").isEmpty { throw SyncError.message("Enter a private or public key.") }
            var values = objects("encrypted_entities")
            if let index = values.firstIndex(where: { $0["uuid"] as? String == uuid }) { values[index] = value } else { values.append(value) }
            if let problem = try workspace.validateSecretRows(secretsJson: jsonText(values)) { throw SyncError.message(problem) }
            return saveObjects("encrypted_entities", values)
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func deleteObject(_ key: String, id: String) {
        saveObjects(key, objects(key).filter { $0["uuid"] as? String != id })
    }

    func saveConnection(_ draft: [String: Any], password: String, privateKey: String = "", keyPassphrase: String = "") -> Bool {
        do {
            var document = store.loadDocument() ?? [:]
            var value = draft
            let uuid = value["uuid"] as? String ?? UUID().uuidString
            let existing = connections.first { $0["uuid"] as? String == uuid }
            value["uuid"] = uuid
            let secretFields = [("auth_password", password), ("auth_private_key", privateKey), ("auth_key_passphrase", keyPassphrase)]
            if !value.string("identity_uuid").isEmpty {
                secretFields.forEach { value[$0.0] = NSNull() }
            } else {
                for (field, entered) in secretFields {
                    if !entered.isEmpty { value[field] = try store.encryptLocalSecret(entered) }
                    else { value[field] = existing?[field] ?? value[field] ?? NSNull() }
                }
            }
            var values = connections
            if let index = values.firstIndex(where: { $0["uuid"] as? String == uuid }) { values[index] = value }
            else { values.append(value) }
            document["connections"] = values
            try saveDocument(document)
            connections = values
            errorMessage = nil
            scheduleSync()
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func saveCluster(_ draft: [String: Any]) -> Bool {
        do {
            var document = store.loadDocument() ?? [:]
            var value = draft
            let uuid = value["uuid"] as? String ?? UUID().uuidString
            value["uuid"] = uuid
            var values = clusters
            if let index = values.firstIndex(where: { $0["uuid"] as? String == uuid }) { values[index] = value }
            else { values.append(value) }
            document["clusters"] = values
            try saveDocument(document)
            clusters = values
            errorMessage = nil
            scheduleSync()
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func deleteConnection(_ uuid: String) { saveWorkspaceRows("connections", excluding: uuid) }
    func deleteCluster(_ uuid: String) { saveWorkspaceRows("clusters", excluding: uuid) }

    func aiAPIKey(for configuration: [String: Any]) throws -> String {
        return try secretText(configuration["api_key"])
    }

    /// The models the configuration's provider offers, using [enteredAPIKey] or else the saved key.
    func aiModels(for configuration: [String: Any], enteredAPIKey: String) async throws -> [String] {
        let provider = (configuration["provider"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "openai"
        let key = enteredAPIKey.isEmpty ? try aiAPIKey(for: configuration) : enteredAPIKey
        let models = try AiBridge.shared.modelsRequest(provider: provider, apiKey: key, accountId: configuration["account_id"] as? String ?? "")
        guard let url = URL(string: models.url) else { throw SyncError.message("The \(models.providerName) address is invalid.") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        models.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) }
        catch { throw SyncError.message("Could not load \(models.providerName) models: \(error.localizedDescription)") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        guard (200...299).contains(status) else {
            throw SyncError.message(AiBridge.shared.responseError(body: text, fallback: "\(models.providerName) model request failed with status \(status)."))
        }
        return AiBridge.shared.parseModels(provider: provider, bodyJson: text)
    }

    func saveAIMemory(connectionUUID: String, text: String) -> Bool {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, let index = connections.firstIndex(where: { $0.string("uuid") == connectionUUID }) else { return false }
        var connection = connections[index]
        var memories = connection["ai_memories"] as? [[String: Any]] ?? []
        memories.removeAll { $0.string("text").localizedCaseInsensitiveCompare(normalized) == .orderedSame }
        memories.append(["uuid": UUID().uuidString, "text": String(normalized.prefix(500))])
        connection["ai_memories"] = Array(memories.suffix(25))
        return saveConnection(connection, password: "")
    }

    @discardableResult
    func acknowledgeOptionsWarning(connectionUUID: String, checksum: String) -> Bool {
        guard connections.contains(where: { $0.string("uuid") == connectionUUID }) else { return false }
        store.acknowledgeOptionsWarning(connectionUUID: connectionUUID, checksum: checksum)
        return true
    }

    func hasAcknowledgedOptionsWarning(connectionUUID: String, checksum: String) -> Bool {
        store.acknowledgedOptionsWarning(connectionUUID: connectionUUID) == checksum
    }

    func password(for connection: [String: Any]) throws -> String {
        try secretText(connection["auth_password"])
    }

    // MARK: Connections
    // The shared library resolves a saved connection (settings, secrets, proxy jump, failover, Standard limits); this only maps the
    // result into the runtime structures the iOS clients take.

    private var workspace: WorkspaceBridge { WorkspaceBridgeFactory.shared }

    private func jsonText(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// The saved document with the shared defaults filled in, as the shared runbook engine reads it.
    func workspaceDocumentJSON() -> String { (try? workspace.withDefaults(documentJson: documentJSON())) ?? documentJSON() }

    private func documentJSON() -> String { store.loadDocumentJSON() ?? "{\"config\":{},\"connections\":[]}" }

    private func resolved(_ connection: [String: Any]) throws -> ResolvedConnection {
        try workspace.resolveConnection(documentJson: documentJSON(), connectionJson: jsonText(connection))
    }

    private func rows(_ json: String) -> [[String: Any]] {
        json.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
    }

    /// The SSH connections a runbook runs on, in the shared order (folder, then name).
    func runbookTargets(_ runbook: [String: Any]) -> [[String: Any]] {
        rows((try? workspace.runbookTargets(runbookJson: jsonText(runbook), connectionsJson: jsonText(connections))) ?? "[]")
    }

    /// The connections a cluster opens, in the shared order.
    func clusterMembers(_ cluster: [String: Any]) -> [[String: Any]] {
        rows((try? workspace.clusterMembers(clusterJson: jsonText(cluster), connectionsJson: jsonText(connections))) ?? "[]")
    }

    func connectionMatches(_ connection: [String: Any], _ query: String) -> Bool { (try? workspace.connectionMatches(connectionJson: jsonText(connection), query: query)) ?? true }
    func clusterMatches(_ cluster: [String: Any], _ query: String) -> Bool { (try? workspace.clusterMatches(clusterJson: jsonText(cluster), connectionsJson: jsonText(connections), query: query)) ?? true }


    /// The pause between connections and between commands, in seconds (the shared stagger setting).
    var staggerSeconds: Double { Double((try? workspace.staggerMillisFor(configJson: jsonText(config))) ?? 0) / 1000 }


    /// What is wrong with an action, tunnel or runbook row (kind is `actions`, `tunnels` or `runbooks`), or nil.
    func validateAutomation(kind: String, row: [String: Any]) -> String? {
        (try? workspace.validateAutomation(kind: kind, rowsJson: jsonText([row]))).flatMap { $0 }
    }

    func resolveSSH(_ connection: [String: Any], includeStartupActions: Bool = true) throws -> SSHRuntimeConfiguration {
        guard ["", "ssh"].contains(connection.string("type")) else { throw SyncError.message("This is not an SSH terminal connection.") }
        let result = try resolved(connection)
        guard let params = result.terminalParams else { throw SyncError.message("This is not an SSH terminal connection.") }
        return try runtime(connection: connection, host: params.host, hosts: params.hosts, port: Int(params.port), username: params.username,
                           authentication: params.authentication, settings: params.protocolSettings, probe: params.probeConnectionPort,
                           probeTimeout: Int(params.probeTimeoutSeconds), result: result, includeStartupActions: includeStartupActions)
    }

    func resolveSFTP(_ connection: [String: Any]) throws -> SSHRuntimeConfiguration {
        guard connection.string("type") == "sftp" else { throw SyncError.message("This is not an SFTP connection.") }
        let result = try resolved(connection)
        guard let params = result.fileTransferParams, let authentication = params.authentication else { throw SyncError.message("This is not an SFTP connection.") }
        return try runtime(connection: connection, host: params.host, hosts: params.hosts, port: Int(params.port), username: params.username,
                           authentication: authentication, settings: params.sshProtocolSettings, probe: params.probeConnectionPort,
                           probeTimeout: Int(params.probeTimeoutSeconds), result: result, includeStartupActions: false)
    }

    func resolveFTP(_ connection: [String: Any]) throws -> FTPRuntimeConfiguration {
        guard connection.string("type") == "ftp" else { throw SyncError.message("This is not an FTP connection.") }
        let result = try resolved(connection)
        guard let params = result.fileTransferParams else { throw SyncError.message("This is not an FTP connection.") }
        return FTPRuntimeConfiguration(host: params.host, hosts: params.hosts, port: Int(params.port), username: params.username, password: params.password ?? "",
            active: params.ftpSettings.active, passive: params.ftpSettings.passive, trace: params.ftpSettings.trace, verbose: params.ftpSettings.verbose,
            timeoutSeconds: Int(params.ftpSettings.timeoutSeconds), tls: params.ftpSettings.tls, hostKeyChecking: params.ftpSettings.hostKeyChecking, probeConnectionPort: params.probeConnectionPort, probeTimeoutSeconds: Int(params.probeTimeoutSeconds))
    }

    func resolveDatabase(_ connection: [String: Any]) throws -> DatabaseRuntimeConfiguration {
        guard connection.string("type") == "mysql" else { throw SyncError.message("This is not a MySQL connection.") }
        let result = try resolved(connection)
        guard let params = result.databaseParams else { throw SyncError.message("This is not a MySQL connection.") }
        guard !params.host.contains(where: { "/?&=#()".contains($0) || $0.isWhitespace }) else { throw SyncError.message("Enter a valid database host and port.") }
        var sshConfiguration: SSHRuntimeConfiguration?
        if let ssh = params.ssh {
            sshConfiguration = try runtime(connection: [:], host: ssh.host, hosts: ssh.hosts, port: Int(ssh.port), username: ssh.username, authentication: ssh.authentication,
                                           settings: ssh.protocolSettings, probe: ssh.probeConnectionPort, probeTimeout: Int(ssh.probeTimeoutSeconds), result: result, includeStartupActions: false)
        }
        return DatabaseRuntimeConfiguration(host: params.host, port: Int(params.port), username: params.username, password: params.password,
            database: params.database, tlsMode: params.tlsMode, certificate: params.certificate ?? "", timeoutSeconds: Int(params.timeoutSeconds),
            actions: objects("sql_actions") + (connection["sql_actions"] as? [[String: Any]] ?? []), sshConfiguration: sshConfiguration)
    }

    private struct Credentials { var password = "", privateKey = "", passphrase = "" }

    private func credentials(_ authentication: SshAuthentication?) throws -> Credentials {
        if let password = authentication as? SshAuthentication.Password { return Credentials(password: password.value) }
        if let key = authentication as? SshAuthentication.PublicKey { return Credentials(privateKey: key.privateKey, passphrase: key.passphrase ?? "") }
        throw SyncError.message("SSH agent identities are not available on iOS.")
    }

    // What the libssh2 options (keepalive, algorithms, timeout, compression) mean to this app's SSH client.
    private struct OptionEffects { var timeout: Int?; var compression: Bool?; var keepalive: Int?; var preferences: [Int32: String] = [:] }

    private func effects(of options: [SshOption]) -> OptionEffects {
        var result = OptionEffects()
        for option in options {
            switch option.name.lowercased().filter({ $0.isLetter || $0.isNumber }) {
            case "cipherscs", "ciphersctos": result.preferences[2] = option.value
            case "cipherssc", "cipherstoc": result.preferences[3] = option.value
            case "keyexchange": result.preferences[0] = option.value
            case "hostkeys": result.preferences[1] = option.value
            case "hmaccs", "hmacctos": result.preferences[4] = option.value
            case "hmacsc", "hmactoc": result.preferences[5] = option.value
            case "timeout": result.timeout = Int(option.value)
            case "compression": result.compression = ["yes", "true", "1", "on"].contains(option.value.lowercased())
            case "serveraliveinterval": result.keepalive = Int(option.value)
            default: break
            }
        }
        return result
    }

    private func runtime(connection: [String: Any], host: String, hosts: [String], port: Int, username: String, authentication: SshAuthentication?,
                         settings: SshProtocolSettings, probe: Bool, probeTimeout: Int, result: ResolvedConnection, includeStartupActions: Bool) throws -> SSHRuntimeConfiguration {
        let login = try credentials(authentication)
        let options = effects(of: settings.sshOptions)
        var proxyJump: SSHProxyConfiguration?
        if let jump = settings.proxyJump {
            let hopLogin = try credentials(jump.authentication)
            let hopOptions = effects(of: jump.protocolSettings.sshOptions)
            proxyJump = SSHProxyConfiguration(
                host: jump.host, hosts: jump.hosts, port: Int(jump.port), username: jump.username,
                password: hopLogin.password, privateKey: hopLogin.privateKey, keyPassphrase: hopLogin.passphrase,
                timeoutSeconds: hopOptions.timeout ?? Int(jump.protocolSettings.timeoutSeconds), compression: hopOptions.compression ?? jump.protocolSettings.compression,
                forceSelectedAuthentication: jump.protocolSettings.forceSelectedAuthentication,
                strictHostKeyChecking: jump.protocolSettings.hostKeyChecking, methodPreferences: hopOptions.preferences
            )
        }
        let startupActions = includeStartupActions && text("mobile_after_connection_actions", "ask") == "run_remote"
            ? startupActionPlan(for: connection).remote
            : []
        let persistence = ["tmux", "screen"].contains(settings.persistence) ? settings.persistence : "none"
        let persistenceName = persistence == "none" ? "" : workspace.persistenceSessionName(connectionUuid: connection.string("uuid"), slot: UUID().uuidString)
        return SSHRuntimeConfiguration(host: host, hosts: hosts, port: port, username: username, password: login.password, privateKey: login.privateKey, keyPassphrase: login.passphrase,
            timeoutSeconds: options.timeout ?? Int(settings.timeoutSeconds), compression: options.compression ?? settings.compression,
            forceSelectedAuthentication: settings.forceSelectedAuthentication,
            keepaliveSeconds: max(0, options.keepalive ?? 30), strictHostKeyChecking: settings.hostKeyChecking, methodPreferences: options.preferences,
            startupActions: startupActions, commandStaggerSeconds: staggerSeconds,
            persistence: persistence, persistenceName: persistenceName, probeConnectionPort: probe, probeTimeoutSeconds: probeTimeout,
            proxyJump: proxyJump, warnings: result.warnings, warningConfiguration: result.warningConfiguration)
    }

    private func secretText(_ value: Any?) throws -> String {
        guard let value else { return "" }
        if let encrypted = value as? [String: Any] { return try store.decryptLocalSecret(encrypted) }
        return value as? String ?? ""
    }

    /// [commands] with `{name}`, `{host}`... variables and `{password slug}` placeholders filled in by the shared library, so an action
    /// types the same text on every platform. Returns nil (and shows the problem, such as an unknown secret slug) when it can't.
    /// Only call where the commands are about to run, never where they are only previewed (that would leak a secret into a list).
    func resolveActionCommands(_ commands: [SSHActionCommand], for connection: [String: Any]? = nil, resolvedHost: String = "") -> [SSHActionCommand]? {
        do {
            let expanded = try workspace.expandCommands(documentJson: documentJSON(), connectionJson: jsonText(connection ?? [:]),
                                                        resolvedHost: resolvedHost.isEmpty ? "{host_rslv}" : resolvedHost, commands: commands.map { ActionCommand(command: $0.command, mode: $0.mode.shared) })
            return expanded.map { SSHActionCommand(command: $0.command, mode: SSHActionCommandMode(rawValue: $0.mode.value) ?? .text) }
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    private func saveDocument(_ document: [String: Any]) throws {
        try store.saveDocument(document)
    }

    private func saveWorkspaceRows(_ key: String, excluding uuid: String) {
        do {
            var document = store.loadDocument() ?? [:]
            let values = (document[key] as? [[String: Any]] ?? []).filter { $0["uuid"] as? String != uuid }
            document[key] = values
            try saveDocument(document)
            reload()
            errorMessage = nil
            scheduleSync()
        } catch { errorMessage = error.localizedDescription }
    }

    private func scheduleSync() {
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            do {
                let result = try await syncRepository.syncAfterLocalSave()
                if result.conflict {
                    errorMessage = "Cloud settings changed on another device. Choose which configuration should win."
                    NotificationCenter.default.post(name: .kaiTermSyncConflict, object: nil)
                }
                if result.reason == "downloaded_remote_changes" { reload() }
            } catch { errorMessage = "Saved locally. Cloud sync failed: \(error.localizedDescription)" }
        }
    }
}

private extension Array where Element: Hashable {
    func uniqueValues() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

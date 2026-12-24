import SwiftUI
import UniformTypeIdentifiers
import KaiTermShared

struct ConnectionFormScreen: View {
    @ObservedObject var connection: ConnectionController
    @ObservedObject var settings: SettingsViewModel
    let existing: [String: Any]?

    @Environment(\.dismiss) private var dismiss
    @State private var draft: [String: Any]
    @State private var panel = "general"
    @State private var password = ""
    @State private var privateKey = ""
    @State private var keyPassphrase = ""
    @State private var error = ""
    @State private var activeSessionID: String?

    init(connection: ConnectionController, settings: SettingsViewModel, existing: [String: Any]? = nil) {
        self.connection = connection
        self.settings = settings
        self.existing = existing
        _draft = State(initialValue: defaultConnection().merging(existing ?? [:]) { _, saved in saved })
    }

    var body: some View {
        Group {
            if let activeSessionID, let managed = TerminalSessionManager.shared.session(for: activeSessionID) {
                TerminalScreen(sessionID: activeSessionID, session: managed.session, aiConfiguration: managed.aiConfiguration, connection: managed.connection, settings: settings)
            } else {
                Form {
                    Section {
                        Picker("Panel", selection: $panel) {
                            Text("General").tag("general")
                            Text("Connection").tag("connection")
                            Text("Startup").tag("startup")
                            Text("Actions").tag("actions")
                        }
                        .pickerStyle(.segmented)
                    }
                    if !error.isEmpty || settings.errorMessage != nil {
                        Section { Text(error.isEmpty ? settings.errorMessage ?? "" : error).foregroundStyle(.red) }
                    }
                    switch panel {
                    case "connection": connectionPanel
                    case "startup": startupPanel
                    case "actions": actionsPanel
                    default: generalPanel
                    }
                    Section {
                        Button("Save connection") { save(connectAfterSaving: false) }.frame(maxWidth: .infinity)
                        if type == "ssh" || type == "mysql" {
                            Button { save(connectAfterSaving: true) } label: {
                                HStack { Spacer(); if connection.isConnecting { ProgressView() } else { Text("Save and connect").fontWeight(.semibold) }; Spacer() }
                            }
                            .disabled(connection.isConnecting)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(KaiTermPalette.background)
                .keyboardDoneToolbar()
            }
        }
        .navigationTitle(existing == nil ? "New Connection" : "Edit Connection")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var generalPanel: some View {
        Section("General") {
            LabeledContent("Name") { TextField("Required", text: textBinding("name")).multilineTextAlignment(.trailing) }
            Picker("Type", selection: typeBinding) { Text("SSH").tag("ssh"); Text("SFTP").tag("sftp"); Text("FTP").tag("ftp"); Text("MySQL / MariaDB").tag("mysql") }
            LabeledContent("Folder") { TextField("Optional", text: textBinding("folder")).multilineTextAlignment(.trailing).textInputAutocapitalization(.never) }
            if type == "ssh" {
                VStack(alignment: .leading, spacing: 6) {
                    Text("AI context").font(.subheadline)
                    TextField("Optional context", text: textBinding("ai_context"), axis: .vertical).lineLimit(3...8)
                }
            }
        }
        Section("Credentials") {
            Picker("Saved secret", selection: nullableTextBinding("identity_uuid")) {
                Text("Enter credentials here").tag("")
                ForEach(settings.objects("encrypted_entities"), id: \.workspaceID) { secret in
                    Text(secret.string("label").isEmpty ? "Unnamed secret" : secret.string("label")).tag(secret.string("uuid"))
                }
            }
            if draft.string("identity_uuid").isEmpty {
                LabeledContent("Username") { TextField("Username", text: textBinding("auth_user")).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled() }
                LabeledContent("Password") { SecureField(existing == nil ? "Password" : "Saved password", text: $password).multilineTextAlignment(.trailing) }
                if type != "ftp" && type != "mysql" {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Private key").font(.subheadline)
                        TextField(existing == nil ? "Private key" : "Saved private key", text: $privateKey, axis: .vertical).lineLimit(3...10)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    LabeledContent("Key passphrase") { SecureField(existing == nil ? "Key passphrase" : "Saved key passphrase", text: $keyPassphrase).multilineTextAlignment(.trailing) }
                }
            }
        }
    }

    @ViewBuilder private var connectionPanel: some View {
        Section("Endpoint") {
            LabeledContent("Host") { TextField("Hostname or address", text: textBinding("host")).multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL) }
            LabeledContent("Port") { TextField("Port", text: intTextBinding("port", fallback: type == "ftp" ? 21 : type == "mysql" ? 3306 : 22)).multilineTextAlignment(.trailing).keyboardType(.numberPad) }
            if type == "mysql" {
                LabeledContent("Default database") { TextField("Optional", text: textBinding("database_name")).multilineTextAlignment(.trailing) }
                Picker("Route", selection: textBinding("database_route", fallback: "direct")) { Text("Direct").tag("direct"); Text("Via SSH").tag("ssh") }
                if draft.string("database_route") == "ssh" {
                    Picker("SSH connection", selection: nullableTextBinding("database_ssh_profile")) {
                        Text("Select a connection").tag("")
                        ForEach(proxyConnections, id: \.workspaceID) { Text($0.string("name").isEmpty ? $0.string("host") : $0.string("name")).tag($0.string("uuid")) }
                    }
                }
                Picker("TLS", selection: textBinding("database_tls_mode", fallback: "verify")) {
                    Text("Disabled").tag("disabled"); Text("Enabled, trust everything").tag("trust"); Text("Enabled, verify certificate").tag("verify")
                }
                if draft.string("database_tls_mode") == "verify" {
                    Picker("CA certificate", selection: nullableTextBinding("database_tls_certificate")) {
                        Text("System trust store").tag("")
                        ForEach(settings.objects("encrypted_entities").filter { $0.string("type") == "tls_certificate" }, id: \.workspaceID) {
                            Text($0.string("label").isEmpty ? "Unnamed certificate" : $0.string("label")).tag($0.string("uuid"))
                        }
                    }
                }
                LabeledContent("Timeout") { TextField("Seconds", text: intTextBinding("database_timeout", fallback: 30)).multilineTextAlignment(.trailing).keyboardType(.numberPad) }
            } else if type != "ftp" {
                Picker("Proxy jump", selection: nullableTextBinding(type == "sftp" ? "sftp_proxy_jump" : "ssh_proxy_jump")) {
                    Text("None").tag("")
                    ForEach(proxyConnections, id: \.workspaceID) { item in
                        Text(item.string("name").isEmpty ? item.string("host") : item.string("name")).tag(item.string("uuid"))
                    }
                }
                if type == "ssh" {
                    Picker("Connection persistence", selection: textBinding("ssh_persistence", fallback: "none")) { Text("None").tag("none"); Text("screen").tag("screen"); Text("tmux").tag("tmux") }
                }
            }
        }
        Section("Options") {
            Toggle("Override global settings", isOn: boolBinding("override_globals"))
            if type == "ssh" { Toggle("Use selected authentication only", isOn: boolBinding("ssh_force_selected_authentication")) }
            if type == "sftp" { Toggle("Use selected authentication only", isOn: boolBinding("sftp_force_selected_authentication")) }
            Toggle("Probe connection port", isOn: boolBinding("probe_connection_port"))
            if draft.bool("probe_connection_port") {
                LabeledContent("Probe timeout") { TextField("Seconds", text: intTextBinding("probe_connection_timeout", fallback: 0)).multilineTextAlignment(.trailing).keyboardType(.numberPad) }
            }
            protocolOptions
        }
        if type == "ssh" || type == "sftp" {
            stringListSection("Additional options", key: type == "ssh" ? "ssh_additional_options" : "sftp_additional_options")
        }
    }

    @ViewBuilder private var protocolOptions: some View {
        if type == "ssh" {
            Toggle("Compression", isOn: boolBinding("ssh_compression")); LabeledContent("Timeout") { TextField("Seconds", text: intTextBinding("ssh_timeout", fallback: 0)).multilineTextAlignment(.trailing).keyboardType(.numberPad) }
        } else if type == "sftp" {
            Toggle("Compression", isOn: boolBinding("sftp_compression")); LabeledContent("Timeout") { TextField("Seconds", text: intTextBinding("sftp_timeout", fallback: 0)).multilineTextAlignment(.trailing).keyboardType(.numberPad) }
        } else if type == "ftp" {
            Toggle("Active", isOn: boolBinding("ftp_active")); Toggle("Passive", isOn: boolBinding("ftp_passive"))
            Toggle("Trace", isOn: boolBinding("ftp_trace")); Toggle("Verbose", isOn: boolBinding("ftp_verbose"))
        }
    }

    @ViewBuilder private var startupPanel: some View {
        if type == "ssh" {
            startupSection("Before connection starts", key: "ssh_before_connection", localOnly: true)
            startupSection("After connection connects", key: "ssh_after_connection", localOnly: false)
        } else if type == "sftp" {
            startupSection("Before connection starts", key: "sftp_before_connection", localOnly: true)
        } else if type == "ftp" {
            startupSection("Before connection starts", key: "ftp_before_connection", localOnly: true)
        } else {
            Section { Text("Database connections open directly in the SQL terminal.").foregroundStyle(KaiTermPalette.secondaryText) }
        }
    }

    @ViewBuilder private var actionsPanel: some View {
        if type != "ssh" && type != "mysql" {
            Section { Text("Connection actions apply to SSH and MySQL connections only.").foregroundStyle(KaiTermPalette.secondaryText) }
        } else {
            ForEach(actions.indices, id: \.self) { index in
                Section("Action \(index + 1)") {
                    LabeledContent("Name") { TextField("Action name", text: actionTextBinding(index, "name")).multilineTextAlignment(.trailing) }
                    if type == "ssh" { Picker("Execution", selection: actionTextBinding(index, "execution", fallback: "remote")) { Text("Remote").tag("remote"); Text("Local").tag("local") } }
                    ForEach(actionCommands(index).indices, id: \.self) { commandIndex in
                        if type == "ssh" { Picker("Mode", selection: actionCommandModeBinding(index, commandIndex)) {
                            Text("Text").tag("text"); Text("Hidden").tag("hidden"); Text("Password").tag("password")
                        }.disabled(actions[index].string("execution") == "local") }
                        HStack {
                            TextField("Command", text: actionCommandTextBinding(index, commandIndex)).autocorrectionDisabled().textInputAutocapitalization(.never)
                            Button(role: .destructive) { removeActionCommand(index, commandIndex) } label: { Image(systemName: "trash") }.accessibilityLabel("Remove command")
                        }
                    }
                    Button { addActionCommand(index) } label: { Label("Add command", systemImage: "plus") }
                    Toggle("Show in terminal context menu", isOn: actionBoolBinding(index, "show_in_context_menu", fallback: true))
                    if actions[index]["show_in_context_menu"] as? Bool ?? true {
                        LabeledContent("Folder") { TextField("Folder", text: actionTextBinding(index, "folder")).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never) }
                    }
                    if actions[index].string("execution") == "local" {
                        Toggle("Suppress output", isOn: actionBoolBinding(index, "suppress_output", fallback: false))
                        ForEach(["all", "linux", "macos", "windows"], id: \.self) { platform in
                            Toggle(platform == "all" ? "All desktop platforms" : platform.capitalized, isOn: actionPlatformBinding(index, platform))
                        }
                    }
                    Button("Delete action", role: .destructive) { var next = actions; next.remove(at: index); draft[actionField] = next }
                }
            }
            Section { Button { var next = actions; next.append(defaultAction()); draft[actionField] = next } label: { Label("Add action", systemImage: "plus") } }
        }
    }

    private var type: String { draft.string("type").isEmpty ? "ssh" : draft.string("type") }
    private var actionField: String { type == "mysql" ? "sql_actions" : "ssh_actions" }
    private var actions: [[String: Any]] { draft[actionField] as? [[String: Any]] ?? [] }
    private var proxyConnections: [[String: Any]] { settings.connections.filter { $0.string("type") == "ssh" && $0.string("uuid") != draft.string("uuid") } }
    private var globalActions: [[String: Any]] { settings.objects("ssh_actions") }

    private var typeBinding: Binding<String> { Binding(get: { type }, set: { newType in
        let oldDefault = type == "ftp" ? 21 : type == "mysql" ? 3306 : 22, newDefault = newType == "ftp" ? 21 : newType == "mysql" ? 3306 : 22
        if (draft["port"] as? Int ?? oldDefault) == oldDefault { draft["port"] = newDefault }
        draft["type"] = newType
    }) }
    private func textBinding(_ key: String, fallback: String = "") -> Binding<String> { Binding(get: { draft[key] as? String ?? fallback }, set: { draft[key] = $0 }) }
    private func nullableTextBinding(_ key: String) -> Binding<String> { Binding(get: { draft[key] as? String ?? "" }, set: { draft[key] = $0.isEmpty ? NSNull() : $0 }) }
    private func boolBinding(_ key: String) -> Binding<Bool> { Binding(get: { draft[key] as? Bool ?? false }, set: { draft[key] = $0 }) }
    private func intTextBinding(_ key: String, fallback: Int) -> Binding<String> { Binding(get: { String(draft[key] as? Int ?? fallback) }, set: { draft[key] = Int($0) ?? $0 }) }

    private func stringListSection(_ title: String, key: String) -> some View {
        let values = draft[key] as? [String] ?? []
        return Section(title) {
            ForEach(values.indices, id: \.self) { index in
                HStack { LabeledContent("Option \(index + 1)") { TextField("Value", text: stringListBinding(key, index)).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never) }; Button(role: .destructive) { var next = values; next.remove(at: index); draft[key] = next } label: { Image(systemName: "trash") }.accessibilityLabel("Remove option") }
            }
            Button { draft[key] = values + [""] } label: { Label("Add option", systemImage: "plus") }
        }
    }
    private func stringListBinding(_ key: String, _ index: Int) -> Binding<String> { Binding(get: { let values = draft[key] as? [String] ?? []; return values.indices.contains(index) ? values[index] : "" }, set: { var values = draft[key] as? [String] ?? []; guard values.indices.contains(index) else { return }; values[index] = $0; draft[key] = values }) }

    private func startupSection(_ title: String, key: String, localOnly: Bool) -> some View {
        let compatible = (globalActions + actions).filter { !localOnly || $0.string("execution") == "local" }
        let selected = draft[key] as? [String] ?? []
        return Section {
            ForEach(selected.indices, id: \.self) { index in
                Picker("Action \(index + 1)", selection: startupBinding(key, index)) {
                    ForEach(compatible, id: \.workspaceID) { action in Text(action.string("name").isEmpty ? "Unnamed action" : action.string("name")).tag(action.string("uuid")) }
                }
                .swipeActions { Button("Remove", role: .destructive) { var next = selected; next.remove(at: index); draft[key] = next } }
            }
            Button { if let first = compatible.first { draft[key] = selected + [first.string("uuid")] } } label: { Label(compatible.isEmpty ? "No compatible actions" : "Add action", systemImage: "plus") }.disabled(compatible.isEmpty)
        } header: { HStack { Text(title); if localOnly { Text("Desktop only").font(.caption2).foregroundStyle(KaiTermPalette.secondaryText) } } }
    }
    private func startupBinding(_ key: String, _ index: Int) -> Binding<String> { Binding(get: { let values = draft[key] as? [String] ?? []; return values.indices.contains(index) ? values[index] : "" }, set: { var values = draft[key] as? [String] ?? []; guard values.indices.contains(index) else { return }; values[index] = $0; draft[key] = values }) }

    private func actionTextBinding(_ index: Int, _ key: String, fallback: String = "") -> Binding<String> { Binding(get: { actions.indices.contains(index) ? actions[index][key] as? String ?? fallback : fallback }, set: { updateAction(index, key, $0) }) }
    private func actionCommands(_ index: Int) -> [SSHActionCommand] { actions.indices.contains(index) ? SSHActionCommand.parse(actions[index]["commands"]) : [] }
    private func storeActionCommands(_ index: Int, _ commands: [SSHActionCommand]) { updateAction(index, "commands", commands.map { ["command": $0.command, "mode": $0.mode.rawValue] as Any }) }
    private func addActionCommand(_ index: Int) { storeActionCommands(index, actionCommands(index) + [SSHActionCommand(command: "", mode: .text)]) }
    private func removeActionCommand(_ index: Int, _ commandIndex: Int) { var commands = actionCommands(index); commands.remove(at: commandIndex); storeActionCommands(index, commands) }
    private func actionCommandTextBinding(_ index: Int, _ commandIndex: Int) -> Binding<String> { Binding(get: { let commands = actionCommands(index); return commands.indices.contains(commandIndex) ? commands[commandIndex].command : "" }, set: { text in var commands = actionCommands(index); guard commands.indices.contains(commandIndex) else { return }; commands[commandIndex] = SSHActionCommand(command: text, mode: commands[commandIndex].mode); storeActionCommands(index, commands) }) }
    private func actionCommandModeBinding(_ index: Int, _ commandIndex: Int) -> Binding<String> { Binding(get: { let commands = actionCommands(index); return commands.indices.contains(commandIndex) ? commands[commandIndex].mode.rawValue : "text" }, set: { mode in var commands = actionCommands(index); guard commands.indices.contains(commandIndex) else { return }; commands[commandIndex] = SSHActionCommand(command: commands[commandIndex].command, mode: SSHActionCommandMode(rawValue: mode) ?? .text); storeActionCommands(index, commands) }) }
    private func actionBoolBinding(_ index: Int, _ key: String, fallback: Bool = false) -> Binding<Bool> { Binding(get: { actions.indices.contains(index) ? actions[index][key] as? Bool ?? fallback : fallback }, set: { updateAction(index, key, $0) }) }
    private func actionPlatformBinding(_ index: Int, _ platform: String) -> Binding<Bool> { Binding(get: { let values = actions.indices.contains(index) ? actions[index]["platforms"] as? [String] ?? ["all"] : ["all"]; return values.contains(platform) }, set: { checked in
        var values = actions[index]["platforms"] as? [String] ?? ["all"]
        if platform == "all" { values = checked ? ["all"] : [] } else { values.removeAll { $0 == "all" || $0 == platform }; if checked { values.append(platform) } }
        if values.isEmpty { values = ["all"] }; updateAction(index, "platforms", values)
    }) }
    private func updateAction(_ index: Int, _ key: String, _ value: Any) { var next = actions; guard next.indices.contains(index) else { return }; next[index][key] = value; draft[actionField] = next }

    private func save(connectAfterSaving: Bool) {
        let cleanName = draft.string("name").trimmingCharacters(in: .whitespacesAndNewlines), cleanHost = draft.string("host").trimmingCharacters(in: .whitespacesAndNewlines)
        draft["name"] = cleanName; draft["host"] = cleanHost
        // The same checks, rules and messages as the desktop and Android editors.
        if let json = (try? JSONSerialization.data(withJSONObject: draft)).flatMap({ String(data: $0, encoding: .utf8) }),
           let secrets = (try? JSONSerialization.data(withJSONObject: settings.objects("encrypted_entities"))).flatMap({ String(data: $0, encoding: .utf8) }),
           let problem = try? WorkspaceBridgeFactory.shared.validateConnection(connectionJson: json, secretsJson: secrets, requireInlineLogin: false) {
            error = problem.message; panel = problem.page; return
        }
        draft["name"] = cleanName; draft["host"] = cleanHost; draft["folder"] = normalizeFolder(draft.string("folder"))
        draft[actionField] = actions.map { action -> [String: Any] in
            var normalized = action
            let folder = normalizeActionFolder(action["folder"] as? String)
            if folder.isEmpty { normalized.removeValue(forKey: "folder") } else { normalized["folder"] = folder }
            let execution = action.string("execution").isEmpty ? "remote" : action.string("execution")
            normalized["commands"] = SSHActionCommand.parse(action["commands"]).filter { !$0.command.isEmpty }.map { entry -> Any in
                let mode: SSHActionCommandMode = execution == "local" ? .text : entry.mode
                return ["command": entry.command, "mode": mode.rawValue]
            }
            return normalized
        }.sorted {
            let left = "\(normalizeActionFolder($0["folder"] as? String))/\($0.string("name"))"
            let right = "\(normalizeActionFolder($1["folder"] as? String))/\($1.string("name"))"
            return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
        }
        if !draft.string("identity_uuid").isEmpty { draft["auth_user"] = ""; draft["auth_password"] = NSNull(); draft["auth_private_key"] = NSNull(); draft["auth_key_passphrase"] = NSNull() }
        guard settings.saveConnection(draft, password: password, privateKey: privateKey, keyPassphrase: keyPassphrase) else { return }
        error = ""
        if connectAfterSaving {
            do {
                guard let saved = settings.connections.first(where: { $0.string("uuid") == draft.string("uuid") }) else { throw SyncError.message("The saved connection could not be loaded.") }
                if type == "mysql" {
                    let configuration = try settings.resolveDatabase(saved)
                    let session = DatabaseSession(configuration: configuration, verifyHostKey: configuration.sshConfiguration.map(connection.hostKeyVerifier))
                    session.connect { result in
                        switch result {
                        case .success:
                            settings.markConnectionUsed(saved.string("uuid"))
                            activeSessionID = TerminalSessionManager.shared.register(session: session,
                                name: saved.string("name").isEmpty ? saved.string("host") : saved.string("name"),
                                subtitle: "\(saved.string("auth_user"))@\(saved.string("host")):\(saved["port"] as? Int ?? 3306)",
                                connection: saved, aiConfiguration: nil, settings: settings)
                        case .failure(let failure): self.error = databaseErrorDescription(failure)
                        }
                    }
                    return
                }
                let configuration = try settings.resolveSSH(saved)
                let checksum = unsupportedOptionsChecksum(configuration.warningConfiguration)
                connection.connect(
                    configuration: configuration,
                    alreadyAcknowledged: settings.hasAcknowledgedOptionsWarning(connectionUUID: saved.string("uuid"), checksum: checksum),
                    remember: { settings.acknowledgeOptionsWarning(connectionUUID: saved.string("uuid"), checksum: checksum) }
                ) { session in
                    settings.markConnectionUsed(saved.string("uuid"))
                    activeSessionID = TerminalSessionManager.shared.register(
                        session: session,
                        name: saved.string("name").isEmpty ? saved.string("host") : saved.string("name"),
                        subtitle: sshEndpointSubtitle(saved),
                        connection: saved,
                        aiConfiguration: nil,
                        settings: settings
                    )
                }
            } catch { self.error = error.localizedDescription; panel = "general" }
        } else { dismiss() }
    }
}

struct TerminalScreen: View {
    let sessionID: String
    let session: any ManagedTerminalIO
    var aiConfiguration: [String: Any]? = nil
    var connection: [String: Any]? = nil
    var settings: SettingsViewModel? = nil
    var showsBackButton = true
    var onExit: (() -> Void)? = nil
    var inputWriter: (([UInt8]) -> Void)? = nil
    var onRunRemoteAction: (([String: Any]) -> Void)? = nil
    var closeWithoutPrompt = false
    var managesStartupActions = true
    var onBackground: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var isCluster = false

    @Environment(\.dismiss) private var dismiss
    @State private var showBackgroundPrompt = false
    @State private var showActionsPicker = false
    @State private var showStartupActionsPrompt = false
    @State private var showTerminal = false
    @State private var showDatabaseSource = false
    @State private var showDatabaseTee = false
    @StateObject private var terminalSelection = TerminalSelectionContext()

    var body: some View {
        ZStack {
            SwiftTermView(
                session: session,
                selectionContext: terminalSelection,
                inputWriter: inputWriter,
                themeName: settings?.text("theme", ThemeCatalog.fallbackName) ?? ThemeCatalog.fallbackName,
                scrollOnUserInput: settings?.bool("scroll_on_keystroke", true) ?? true,
                onTitleChange: { TerminalSessionManager.shared.setTitle(sessionID, $0) }
            )
                .opacity(aiConfiguration == nil || showTerminal ? 1 : 0)
                .allowsHitTesting(aiConfiguration == nil || showTerminal)
            if let session = session as? SSHSession, let aiConfiguration, let connection, let settings {
                MobileAIAssistant(
                    session: session,
                    configuration: aiConfiguration,
                    connection: connection,
                    settings: settings,
                    consumeTerminalSelection: { terminalSelection.consume() },
                    onShowTerminal: { showTerminal = true }
                )
                .opacity(showTerminal ? 0 : 1)
                .allowsHitTesting(!showTerminal)
            }
            FloatingRuntimeToolbar(showChat: aiConfiguration != nil && showTerminal, hasActions: !remoteActions.isEmpty, onClose: {
                if closeWithoutPrompt {
                    onExit?()
                    return
                }
                if !isCluster && (session.hasPersistentSession || session.isWaitingForReconnect) {
                    close()
                } else {
                    showBackgroundPrompt = true
                }
            }, onChat: { showTerminal = false }, onActions: { showActionsPicker = true })
        }
        .navigationBarBackButtonHidden(true)
        .background(SwipeBackInterceptor(enabled: showsBackButton) { showBackgroundPrompt = true })
        .onAppear {
            session.onCloseRequested = { close() }
            if let database = session as? DatabaseSession {
                database.onSourceRequested = { showDatabaseSource = true }
                database.onTeeRequested = { showDatabaseTee = true }
            }
            if managesStartupActions,
               settings?.text("mobile_after_connection_actions", "ask") == "ask",
               !startupActionPlan.remote.isEmpty,
               session.claimStartupActionPrompt() {
                showStartupActionsPrompt = true
            }
        }
        .onDisappear {
            session.onCloseRequested = nil
            if let database = session as? DatabaseSession { database.onSourceRequested = nil; database.onTeeRequested = nil }
        }
        .fileImporter(isPresented: $showDatabaseSource, allowedContentTypes: [.plainText, .data]) { result in
            guard let database = session as? DatabaseSession, case .success(let url) = result, url.startAccessingSecurityScopedResource() else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            if let data = try? Data(contentsOf: url), let source = String(data: data, encoding: .utf8) { database.runSource(source) }
        }
        .fileExporter(isPresented: $showDatabaseTee, document: EmptySQLLog(), contentType: .plainText, defaultFilename: "mysql-output.log") { result in
            if case .success(let url) = result { (session as? DatabaseSession)?.startTee(url) }
        }
        .toolbar {
            if showsBackButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showBackgroundPrompt = true } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                }
            }
        }
        .confirmationDialog(isCluster ? "Leave cluster?" : "Leave terminal?", isPresented: $showBackgroundPrompt, titleVisibility: .visible) {
            Button("Background") {
                if let onBackground { onBackground() } else { TerminalSessionManager.shared.background(sessionID) }
                finish()
            }
            Button(isCluster ? "Close cluster" : "Close connection", role: .destructive) {
                close()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isCluster ? "Keep every cluster connection running in the background, or close the full cluster now." : "Keep this connection running in the background, or close the remote session now.")
        }
        .confirmationDialog("Run startup actions?", isPresented: $showStartupActionsPrompt, titleVisibility: .visible) {
            Button("Run") {
                startupActionPlan.remote.forEach { session.runAction(name: $0.name, commands: $0.commands) }
            }
            Button("Skip", role: .cancel) {}
        } message: {
            Text(startupActionPromptMessage)
        }
        .sheet(isPresented: $showActionsPicker) {
            RemoteActionsSheet(actions: remoteActions) { action in
                showActionsPicker = false
                if let onRunRemoteAction { onRunRemoteAction(action) } else { runAction(action) }
            }
        }
    }

    private var remoteActions: [[String: Any]] {
        guard let connection, let settings else { return [] }
        let field = connection.string("type") == "mysql" ? "sql_actions" : "ssh_actions"
        let combined = settings.objects(field) + ((connection[field] as? [[String: Any]]) ?? [])
        var seen = Set<String>()
        return combined.filter { action in
            guard action.string("execution") != "local", (action["show_in_context_menu"] as? Bool) ?? true else { return false }
            return seen.insert(action.string("uuid")).inserted
        }
    }

    private var startupActionPlan: (remote: [SSHStartupAction], skippedLocal: Int) {
        guard let connection, let settings else { return ([], 0) }
        return settings.startupActionPlan(for: connection)
    }

    private var startupActionPromptMessage: String {
        let plan = startupActionPlan
        var message = "\(plan.remote.count) remote startup action\(plan.remote.count == 1 ? "" : "s") can run on mobile."
        if plan.skippedLocal > 0 {
            message += " \(plan.skippedLocal) desktop-only local action\(plan.skippedLocal == 1 ? "" : "s") will be skipped."
        }
        return message
    }

    private func runAction(_ action: [String: Any]) {
        let parsed = SSHActionCommand.parse(action["commands"])
        guard let commands = settings.map({ $0.resolveActionCommands(parsed, for: connection) }) ?? parsed else { return }
        session.runAction(name: action.string("name"), commands: commands)
    }

    private func finish() {
        if let onExit { onExit() } else { dismiss() }
    }

    private func close() {
        if let onClose { onClose() } else { TerminalSessionManager.shared.close(sessionID) }
        finish()
    }
}

private struct EmptySQLLog: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    init() {}
    init(configuration: ReadConfiguration) throws {}
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data()) }
}

private struct RemoteActionsSheet: View {
    let actions: [[String: Any]]
    let onSelect: ([String: Any]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(folders, id: \.self) { folder in
                    Section(folder.isEmpty ? "Root" : folder) {
                        ForEach(grouped[folder] ?? [], id: \.workspaceID) { action in
                            Button(action.string("name").isEmpty ? "Unnamed action" : action.string("name")) { onSelect(action) }
                        }
                    }
                }
            }
            .navigationTitle("Remote actions")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private var grouped: [String: [[String: Any]]] {
        Dictionary(grouping: actions) { normalizeActionFolder($0["folder"] as? String) }
    }

    private var folders: [String] {
        grouped.keys.sorted { left, right in
            if left.isEmpty != right.isEmpty { return left.isEmpty }
            return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
        }
    }
}

/// Hiding the back button disables the edge swipe; restore it, but route it to the leave prompt instead of popping.
private struct SwipeBackInterceptor: UIViewControllerRepresentable {
    let enabled: Bool
    let onSwipe: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        context.coordinator.onSwipe = onSwipe
        context.coordinator.enabled = enabled
        DispatchQueue.main.async {
            guard let gesture = controller.navigationController?.interactivePopGestureRecognizer else { return }
            gesture.delegate = context.coordinator
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onSwipe: () -> Void = {}
        var enabled = true

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if enabled { onSwipe() }
            return false
        }
    }
}

private struct FloatingRuntimeToolbar: View {
    let showChat: Bool
    let hasActions: Bool
    let onClose: () -> Void
    let onChat: () -> Void
    let onActions: () -> Void
    @Environment(\.kaiTermAccent) private var accent
    @State private var offset: CGSize?
    @State private var dragStart: CGSize?

    private let width: CGFloat = 58

    private var height: CGFloat {
        56 + CGFloat(1 + (showChat ? 1 : 0) + (hasActions ? 1 : 0)) * 48
    }

    var body: some View {
        GeometryReader { geometry in
            let maximum = CGSize(
                width: max(geometry.size.width - width - 6, 0),
                height: max(geometry.size.height - height - 6, 0)
            )
            let current = clamped(offset ?? savedOffset(in: maximum), maximum: maximum)

            KaiTermCard {
                VStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(KaiTermPalette.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture()
                                .onChanged { value in
                                    let start = dragStart ?? current
                                    if dragStart == nil { dragStart = start }
                                    offset = clamped(
                                        CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height),
                                        maximum: maximum
                                    )
                                }
                                .onEnded { _ in
                                    dragStart = nil
                                    save(offset ?? current, maximum: maximum)
                                }
                        )
                        .accessibilityLabel("Move toolbar")
                        .accessibilityHint("Swipe up or down to move the toolbar")
                        .accessibilityAdjustableAction { direction in
                            let step: CGFloat = direction == .increment ? 40 : -40
                            let moved = clamped(CGSize(width: current.width, height: current.height + step), maximum: maximum)
                            offset = moved
                            save(moved, maximum: maximum)
                        }
                    if showChat {
                        Button(action: onChat) {
                            Image(systemName: "sparkles")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Show AI chat")
                    }
                    if hasActions {
                        Button(action: onActions) {
                            Image(systemName: "bolt.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Remote actions")
                    }
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close terminal")
                }
                .padding(6)
            }
            .foregroundStyle(accent)
            .fixedSize()
            .offset(x: current.width + 6, y: current.height + 6)
            .onChange(of: geometry.size) { _, _ in offset = current }
            .onChange(of: height) { _, _ in offset = current }
        }
    }

    private func savedOffset(in maximum: CGSize) -> CGSize {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "terminal_toolbar_x") != nil else { return CGSize(width: maximum.width, height: 0) }
        return CGSize(
            width: defaults.double(forKey: "terminal_toolbar_x") * maximum.width,
            height: defaults.double(forKey: "terminal_toolbar_y") * maximum.height
        )
    }

    private func save(_ value: CGSize, maximum: CGSize) {
        let defaults = UserDefaults.standard
        defaults.set(maximum.width > 0 ? value.width / maximum.width : 1, forKey: "terminal_toolbar_x")
        defaults.set(maximum.height > 0 ? value.height / maximum.height : 0, forKey: "terminal_toolbar_y")
    }

    private func clamped(_ value: CGSize, maximum: CGSize) -> CGSize {
        CGSize(
            width: min(max(value.width, 0), maximum.width),
            height: min(max(value.height, 0), maximum.height)
        )
    }
}

func normalizeFolder(_ value: String) -> String { WorkspaceBridgeFactory.shared.normalizeFolderPath(value: value) }

private func defaultConnection() -> [String: Any] {
    var value: [String: Any] = ["uuid": UUID().uuidString, "name": "", "type": "ssh", "folder": "", "ai_context": "", "ai_memories": [Any](), "host": "", "port": 22, "identity_uuid": NSNull(), "auth_user": "", "auth_password": NSNull(), "auth_private_key": NSNull(), "auth_key_passphrase": NSNull(), "probe_connection_timeout": 0, "ssh_timeout": 0, "sftp_timeout": 0, "ssh_proxy_jump": NSNull(), "sftp_proxy_jump": NSNull()]
    ["probe_connection_port", "ssh_compression", "ssh_force_selected_authentication", "sftp_compression", "sftp_force_selected_authentication", "ftp_active", "ftp_passive", "ftp_trace", "ftp_verbose", "override_globals"].forEach { value[$0] = false }
    ["ssh_additional_options", "ssh_before_connection", "ssh_after_connection", "ssh_actions", "sftp_additional_options", "sftp_before_connection", "ftp_before_connection"].forEach { value[$0] = [Any]() }
    value["ssh_persistence"] = "none"
    value["database_name"] = ""
    value["database_route"] = "direct"
    value["database_ssh_profile"] = NSNull()
    value["database_tls_mode"] = "verify"
    value["database_tls_certificate"] = NSNull()
    value["database_timeout"] = 30
    value["sql_actions"] = [Any]()
    return value
}

private func defaultAction() -> [String: Any] { ["uuid": UUID().uuidString, "name": "", "execution": "remote", "commands": [String](), "show_in_context_menu": true, "platforms": ["all"]] }

func normalizeActionFolder(_ value: String?) -> String { normalizeFolder(value ?? "") }

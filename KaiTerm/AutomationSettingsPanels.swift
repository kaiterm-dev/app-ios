import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private func normalizeActionIcon(_ value: String?) -> String {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    let normalized = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let scalars = normalized.unicodeScalars.filter { allowed.contains($0) }
    let icon = String(String.UnicodeScalarView(scalars))
    switch icon {
    case "bolt": return "lightning"
    case "server": return "hard-drives"
    case "sync": return "arrows-clockwise"
    case "settings": return "gear"
    default: break
    }
    return icon.isEmpty ? "terminal" : icon
}

private func formatActionIconLabel(_ value: String) -> String {
    normalizeActionIcon(value).split(separator: "-").map { part in
        part.prefix(1).uppercased() + part.dropFirst()
    }.joined(separator: " ")
}

private let actionIconNames: [String] = {
    let fallback = ["terminal"]
    guard let url = Bundle.main.url(forResource: "index", withExtension: "json", subdirectory: "phosphoricons"),
          let data = try? Data(contentsOf: url),
          let names = try? JSONDecoder().decode([String].self, from: data)
    else { return fallback }
    let normalized = Array(Set(names.map(normalizeActionIcon))).sorted()
    return normalized.contains("terminal") ? normalized : fallback + normalized
}()

private struct ActionIconPicker: View {
    let title: String
    @Binding var value: String
    var body: some View {
        NavigationLink {
            ActionIconList(title: title, value: $value)
        } label: {
            LabeledContent(title) {
                HStack(spacing: 8) {
                    PhosphorIcon(value)
                        .accessibilityHidden(true)
                        .frame(width: 18, height: 18)
                        .foregroundStyle(KaiTermPalette.terminal)
                    Text(formatActionIconLabel(value))
                }
            }
        }
    }
}

private struct ActionIconList: View {
    let title: String
    @Binding var value: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.kaiTermAccent) private var accent
    @State private var query = ""
    var body: some View {
        List(actionIconNames.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) || formatActionIconLabel($0).localizedCaseInsensitiveContains(query) }, id: \.self) { icon in
            Button { value = icon; dismiss() } label: {
                HStack {
                    PhosphorIcon(icon)
                        .accessibilityHidden(true)
                        .frame(width: 20, height: 20)
                        .foregroundStyle(accent)
                    Text(formatActionIconLabel(icon)).foregroundStyle(.primary)
                    Spacer()
                    if value == icon { Image(systemName: "checkmark").foregroundStyle(accent) }
                }
            }
        }.navigationTitle(title).searchable(text: $query)
    }
}

private struct PhosphorIcon: View {
    let name: String

    init(_ name: String) {
        self.name = name
    }

    var body: some View {
        #if canImport(UIKit)
        if let image = phosphorUIImage(name) {
            Image(uiImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "terminal")
                .resizable()
                .scaledToFit()
        }
        #else
        Image(systemName: "terminal")
            .resizable()
            .scaledToFit()
        #endif
    }
}

#if canImport(UIKit)
private func phosphorUIImage(_ value: String) -> UIImage? {
    let icon = normalizeActionIcon(value)
    if let image = UIImage(named: "res/phosphoricons/\(icon)") ?? UIImage(named: icon) {
        return image
    }
    if let url = Bundle.main.url(forResource: icon, withExtension: "png", subdirectory: "phosphoricons-png")
        ?? Bundle.main.url(forResource: icon, withExtension: "png", subdirectory: "res/phosphoricons-png")
        ?? Bundle.main.url(forResource: icon, withExtension: "svg", subdirectory: "phosphoricons")
        ?? Bundle.main.url(forResource: icon, withExtension: "svg", subdirectory: "res/phosphoricons") {
        return UIImage(contentsOfFile: url.path)
    }
    return nil
}
#endif

enum AutomationKind: String {
    case action = "SSH Actions", sqlAction = "SQL Actions", tunnel = "Tunnels", runbook = "Runbooks", ai = "AI"
    var key: String { switch self { case .action: "ssh_actions"; case .sqlAction: "sql_actions"; case .tunnel: "tunnels"; case .runbook: "runbooks"; case .ai: "ai_configurations" } }
    var singular: String { switch self { case .action, .sqlAction: "Action"; case .tunnel: "Tunnel"; case .runbook: "Runbook"; case .ai: "AI configuration" } }
}

struct ObjectCollectionSettings: View {
    let kind: AutomationKind
    @ObservedObject var viewModel: SettingsViewModel
    @State private var draft: [String: Any]?
    @State private var query = ""
    @ObservedObject private var tunnels = TunnelManager.shared

    var body: some View {
        List {
            let values = displayValues
            if values.isEmpty { ContentUnavailableView("No \(kind.rawValue)", systemImage: "tray", description: Text("Add one to use it across your workspace.")) }
            if kind == .action || kind == .sqlAction {
                Section {
                    TextField("Search Action Library", text: $query)
                }
                ForEach(groupedActions.keys.sorted(), id: \.self) { folder in
                    Section("\(folder) (\(groupedActions[folder]?.count ?? 0))") {
                        ForEach(Array((groupedActions[folder] ?? []).enumerated()), id: \.element.selfString) { index, value in
                            standardRow(index: index, value: value)
                        }
                    }
                }
            } else {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    standardRow(index: index, value: value)
                }
            }
        }
        .scrollContentBackground(.hidden).background(KaiTermPalette.background).navigationTitle(kind.rawValue)
        .toolbar {
            Button { draft = newObject() } label: { Label("Add \(kind.singular)", systemImage: "plus") }
        }
        .alert("Verify Host Key", isPresented: Binding(get: { kind == .tunnel && tunnels.hostKeyPrompt != nil }, set: { if !$0 { tunnels.resolveHostKey(false) } })) {
            Button("Cancel", role: .cancel) { tunnels.resolveHostKey(false) }
            Button("Trust") { tunnels.resolveHostKey(true) }
        } message: { Text(tunnels.hostKeyPrompt ?? "") }
        .alert("Tunnel", isPresented: Binding(get: { kind == .tunnel && !tunnels.errorMessage.isEmpty }, set: { if !$0 { tunnels.errorMessage = "" } })) {
            Button("OK", role: .cancel) { tunnels.errorMessage = "" }
        } message: { Text(tunnels.errorMessage) }
        .sheet(item: Binding(get: { draft.map(JSONDraft.init) }, set: { draft = $0?.value })) { item in
            AutomationEditor(kind: kind, initial: item.value, viewModel: viewModel) { draft = nil }
        }
    }

    private var displayValues: [[String: Any]] {
        let values = viewModel.objects(kind.key).filter { value in
            guard kind == .action || kind == .sqlAction, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return [
                value["name"] as? String ?? "",
                value["folder"] as? String ?? "",
                value["execution"] as? String ?? "remote",
                SSHActionCommand.parse(value["commands"]).map(\.command).joined(separator: "\n")
            ].contains { $0.localizedCaseInsensitiveContains(needle) }
        }
        return values.sorted {
            let left = kind == .action || kind == .sqlAction ? "\(normalizeActionFolder($0["folder"] as? String))/\($0["name"] as? String ?? "")" : $0["name"] as? String ?? ""
            let right = kind == .action || kind == .sqlAction ? "\(normalizeActionFolder($1["folder"] as? String))/\($1["name"] as? String ?? "")" : $1["name"] as? String ?? ""
            return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
        }
    }

    private var groupedActions: [String: [[String: Any]]] {
        Dictionary(grouping: displayValues) { normalizeActionFolder($0["folder"] as? String).isEmpty ? "General" : normalizeActionFolder($0["folder"] as? String) }
    }

    private func summary(_ value: [String: Any]) -> String {
        switch kind {
        case .action, .sqlAction:
            let detail = "\((value["execution"] as? String ?? "remote").capitalized) · \(SSHActionCommand.parse(value["commands"]).first?.command ?? "No command")"
            return [normalizeActionFolder(value["folder"] as? String), detail, (value["show_in_context_menu"] as? Bool ?? true) ? "Menu" : "Hidden"].filter { !$0.isEmpty }.joined(separator: " · ")
        case .tunnel: return "\((value["type"] as? String ?? "local").capitalized) · port \((value["listen_port"] as? NSNumber)?.intValue ?? 0)"
        case .runbook:
            let count = (value["action_uuid"] as? String ?? "").isEmpty ? 0 : 1
            return "\(count) \(count == 1 ? "action" : "actions")"
        case .ai: return "\((value["provider"] as? String ?? "openai").capitalized) · \(value["model"] as? String ?? "No model")"
        }
    }

    private func newObject() -> [String: Any] {
        var value: [String: Any] = ["uuid": UUID().uuidString, "name": ""]
        switch kind {
        case .action: value.merge(["execution":"remote", "icon":"terminal", "commands":[String](), "show_in_context_menu":true, "show_in_sidebar":false]) { _, n in n }
        case .sqlAction: value.merge(["action_kind":"sql", "icon":"database", "commands":[String](), "show_in_context_menu":true, "show_in_sidebar":false]) { _, n in n }
        case .tunnel: value.merge(["type":"local", "bind_host":"127.0.0.1", "listen_port":0, "target_host":"", "target_port":0, "auto_start":false]) { _, n in n }
        case .runbook: value.merge(["connection_uuids":[String](), "folder_paths":[String](), "action_uuid":""]) { _, n in n }
        case .ai: value.merge(["provider":"openai", "model":""]) { _, n in n }
        }
        return value
    }

    @ViewBuilder private func tunnelControl(_ value: [String: Any]) -> some View {
        let uuid = value.string("uuid")
        if tunnels.endpoints[uuid] != nil {
            Button("Stop") { tunnels.stop(uuid) }.buttonStyle(.bordered)
        } else if tunnels.starting.contains(uuid) {
            ProgressView()
        } else if value.string("type") != "remote" {
            Button("Start") { tunnels.start(value, settings: viewModel) }.buttonStyle(.bordered)
        }
    }

    private func standardRow(index: Int, value: [String: Any]) -> some View {
        Button { draft = value } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text((value["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "\(kind.singular) \(index + 1)").foregroundStyle(.primary)
                    Text(kind == .tunnel ? (tunnels.endpoints[value.string("uuid")].map { "Running on \($0)" } ?? summary(value)) : summary(value)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if kind == .tunnel { tunnelControl(value) }
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }.padding(.vertical, 4)
        }.swipeActions { Button("Delete", role: .destructive) { viewModel.deleteObject(kind.key, id: value["uuid"] as? String ?? "") } }
    }

}

private struct JSONDraft: Identifiable {
    let value: [String: Any]
    var id: String { value["uuid"] as? String ?? "draft" }
}

private struct AutomationEditor: View {
    let kind: AutomationKind
    @ObservedObject var viewModel: SettingsViewModel
    let close: () -> Void
    @State private var value: [String: Any]
    @State private var apiKey = ""
    @State private var fetchedModels: [String] = []
    @State private var loadingModels = false

    init(kind: AutomationKind, initial: [String: Any], viewModel: SettingsViewModel, close: @escaping () -> Void) {
        self.kind = kind; self.viewModel = viewModel; self.close = close; _value = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack { Form {
            Section { text("Name", "name") }
            switch kind {
            case .action, .sqlAction: actionFields
            case .tunnel: tunnelFields
            case .runbook: runbookFields
            case .ai: aiFields
            }
        }
        .keyboardDoneToolbar()
        .navigationTitle("Edit \(kind.singular)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.cancellationAction) { Button("Cancel", action:close) }
            ToolbarItem(placement:.confirmationAction) { Button("Save", action:save) }
        }
        }
    }

    private var actionFields: some View { Group {
        Section("Command") {
            if kind == .action { Picker("Execution", selection:stringBinding("execution", "remote")) { Text("Remote").tag("remote"); Text("Local").tag("local") } }
            Toggle("Show in terminal context menu", isOn:boolBinding("show_in_context_menu", true))
            Toggle("Show in sidebar", isOn: boolBinding("show_in_sidebar", false))
            ActionIconPicker(title: "Icon", value: stringBinding("icon", "terminal"))
            LabeledContent("Folder") { TextField("Folder", text:stringBinding("folder")).multilineTextAlignment(.trailing).autocorrectionDisabled().textInputAutocapitalization(.never) }
            Text("Commands").font(.headline)
            ForEach(Array(actionCommands.indices), id: \.self) { index in
                if kind == .action { Picker("Mode", selection: commandModeBinding(index)) {
                    Text("Text").tag("text"); Text("Hidden").tag("hidden"); Text("Password").tag("password")
                }.disabled((value["execution"] as? String ?? "remote") == "local") }
                HStack {
                    TextField("Command", text: commandTextBinding(index)).autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button(role: .destructive) { removeCommand(index) } label: { Image(systemName: "trash") }.accessibilityLabel("Remove command")
                }
            }
            Button { addCommand() } label: { Label("Add command", systemImage: "plus") }
        }
        if kind == .action && (value["execution"] as? String) == "local" {
            Section {
                Toggle("Suppress output", isOn: boolBinding("suppress_output", false))
            }
            Section("Platforms") {
                Toggle("All platforms", isOn: platformBinding("all"))
                Toggle("Linux", isOn: platformBinding("linux")).disabled(platforms.contains("all"))
                Toggle("macOS", isOn: platformBinding("macos")).disabled(platforms.contains("all"))
                Toggle("Windows", isOn: platformBinding("windows")).disabled(platforms.contains("all"))
            }
        }
    } }

    private var tunnelFields: some View { Group {
        Section("Forward") {
            Picker("Host", selection:stringBinding("connection_uuid")) { Text("Select a host").tag(""); ForEach(viewModel.connections, id:\.selfString) { connection in Text(connection["name"] as? String ?? connection["host"] as? String ?? "Host").tag(connection["uuid"] as? String ?? "") } }
            Picker("Type", selection:stringBinding("type", "local")) { Text("Local (-L)").tag("local"); Text("Remote (-R)").tag("remote"); Text("Dynamic SOCKS (-D)").tag("dynamic") }
            text("Bind address", "bind_host", "127.0.0.1"); portField("Listen port", "listen_port")
            if (value["type"] as? String ?? "local") != "dynamic" { text("Target host", "target_host"); portField("Target port", "target_port") }
            text("URL to open after start", "open_url"); Toggle("Start with KaiTerm", isOn:boolBinding("auto_start"))
        }
    } }

    private var runbookFields: some View { Group {
        Section("Fleet") {
            DisclosureGroup("Hosts and folders (\(selectedTargetsCount) selected)") {
                let folders = availableFolders
                if !folders.isEmpty { Text("Folders (including subfolders)").font(.caption).foregroundStyle(.secondary) }
                ForEach(folders, id: \.self) { folder in Toggle(folder, isOn: arrayMembershipBinding("folder_paths", folder)) }
                if !viewModel.connections.isEmpty { Text("SSH hosts").font(.caption).foregroundStyle(.secondary) }
                ForEach(viewModel.connections.filter { ($0["type"] as? String ?? "ssh") == "ssh" }, id: \.selfString) { connection in
                    Toggle(isOn: arrayMembershipBinding("connection_uuids", connection["uuid"] as? String ?? "")) {
                        VStack(alignment:.leading) { Text(connection["name"] as? String ?? connection["host"] as? String ?? "Host"); if let folder = connection["folder"] as? String, !folder.isEmpty { Text(folder).font(.caption).foregroundStyle(.secondary) } }
                    }
                }
            }
        }
        Section("Actions") {
            Picker("Action", selection: singleActionBinding) {
                Text("Choose action").tag("")
                ForEach(viewModel.objects("ssh_actions").filter { ($0["execution"] as? String ?? "remote") == "remote" }, id: \.selfString) { action in
                    Text([normalizeActionFolder(action["folder"] as? String), action["name"] as? String ?? "Action"].filter { !$0.isEmpty }.joined(separator: " / ")).tag(action["uuid"] as? String ?? "")
                }
            }
        }
    } }

    private var aiFields: some View { Group {
        Section("Provider") {
            Picker("Provider", selection:stringBinding("provider", "openai")) { Text("OpenAI").tag("openai"); Text("Grok (xAI)").tag("xai"); Text("Gemini").tag("gemini"); Text("NVIDIA").tag("nvidia"); Text("Groq").tag("groq"); Text("Cloudflare Workers AI").tag("cloudflare"); Text("Ollama").tag("ollama") }
                .onChange(of: value["provider"] as? String ?? "openai") { _, _ in fetchedModels = [] }
            if (value["provider"] as? String ?? "openai") == "ollama" {
                Label("Ollama can be configured and synced here, but it is desktop-only and will not be available on this device.", systemImage:"desktopcomputer")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                if (value["provider"] as? String) == "cloudflare" { text("Cloudflare account ID", "account_id") }
                SecureField(value["api_key"] != nil ? "Saved \(aiProviderLabel) API key" : "\(aiProviderLabel) API key", text:$apiKey)
            }
            HStack {
                Picker("Model", selection:stringBinding("model")) {
                    Text("Choose a model").tag("")
                    ForEach(modelOptions, id:\.self) { Text($0).tag($0) }
                }
                Button(action:refreshModels) { if loadingModels { ProgressView() } else { Image(systemName:"arrow.clockwise") } }
                    .buttonStyle(.borderless)
                    .disabled(loadingModels || (value["provider"] as? String ?? "openai") == "ollama")
                    .accessibilityLabel("Refresh models")
            }
        }
    } }

    private func text(_ title: String, _ key: String, _ fallback: String = "") -> some View { TextField(title, text:stringBinding(key, fallback)).autocorrectionDisabled().textInputAutocapitalization(.never) }
    private func portField(_ title:String,_ key:String)->some View {
        LabeledContent(title) {
            TextField("Port", value:Binding(get:{ min(max((value[key] as? NSNumber)?.intValue ?? 0, 0), 65535) },set:{ value[key]=min(max($0,0),65535) }),format:.number)
                .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth:110)
        }
    }
    private func stringBinding(_ key: String, _ fallback: String = "") -> Binding<String> { Binding(get:{ value[key] as? String ?? fallback }, set:{ value[key] = $0 }) }
    private func boolBinding(_ key: String, _ fallback: Bool = false) -> Binding<Bool> { Binding(get:{ value[key] as? Bool ?? fallback }, set:{ value[key] = $0 }) }
    private func linesBinding(_ key: String) -> Binding<String> { Binding(get:{ (value[key] as? [String] ?? []).joined(separator:"\n") }, set:{ value[key] = $0.split(whereSeparator:\.isNewline).map(String.init) }) }
    private var platforms:[String] { value["platforms"] as? [String] ?? ["all"] }
    private func platformBinding(_ platform:String)->Binding<Bool> { Binding(get:{platforms.contains(platform)},set:{ checked in var next=platforms; if platform=="all" { next = checked ? ["all"] : [] } else { next.removeAll{$0=="all"}; if checked { if !next.contains(platform){next.append(platform)} } else {next.removeAll{$0==platform}}; if next.isEmpty {next=["all"]} }; value["platforms"]=next }) }
    private func arrayMembershipBinding(_ key:String,_ member:String)->Binding<Bool> { Binding(get:{(value[key] as? [String] ?? []).contains(member)},set:{checked in var next=value[key] as? [String] ?? []; if checked {if !next.contains(member){next.append(member)}} else {next.removeAll{$0==member}};value[key]=next}) }
    private var selectedTargetsCount:Int {(value["connection_uuids"] as? [String] ?? []).count + (value["folder_paths"] as? [String] ?? []).count}
    private var singleActionBinding: Binding<String> {
        Binding(
            get: { value["action_uuid"] as? String ?? "" },
            set: { value["action_uuid"] = $0 }
        )
    }
    private var availableFolders:[String] { Array(Set(viewModel.connections.flatMap { connection -> [String] in let parts=(connection["folder"] as? String ?? "").split(separator:"/").map(String.init); return parts.indices.map { parts.prefix($0+1).joined(separator:"/") } })).sorted() }
    private var modelOptions:[String] { let current=value["model"] as? String ?? ""; let provider=value["provider"] as? String ?? "openai"; let defaultModels: [String] = switch provider { case "xai": ["grok-3","grok-3-mini","grok-4"]; case "gemini": ["gemini-2.5-flash","gemini-2.5-pro"]; case "nvidia": ["nvidia/llama-3.3-nemotron-super-49b-v1.5","nvidia/nvidia-nemotron-nano-9b-v2","meta/llama-3.3-70b-instruct","qwen/qwen3-coder-480b-a35b-instruct"]; case "groq": ["openai/gpt-oss-120b","openai/gpt-oss-20b","llama-3.3-70b-versatile","moonshotai/kimi-k2-instruct-0905"]; case "cloudflare": ["@cf/meta/llama-3.3-70b-instruct-fp8-fast","@cf/meta/llama-4-scout-17b-16e-instruct","@cf/qwen/qwen2.5-coder-32b-instruct"]; case "ollama": ["llama3.2","qwen2.5-coder","mistral","deepseek-r1"]; default: ["gpt-4.1","gpt-4.1-mini","gpt-4o","gpt-4o-mini"] }; let choices = !fetchedModels.isEmpty ? fetchedModels : defaultModels; return ([current]+choices).filter{!$0.isEmpty}.reduce(into:[String]()){if !$0.contains($1){$0.append($1)}} }
    private var aiProviderLabel:String { switch value["provider"] as? String ?? "openai" { case "xai": "Grok"; case "gemini": "Gemini"; case "nvidia": "NVIDIA"; case "groq": "Groq"; case "cloudflare": "Cloudflare"; default: "OpenAI" } }

    private func refreshModels() {
        loadingModels = true
        Task {
            do {
                fetchedModels = try await viewModel.aiModels(for: value, enteredAPIKey: apiKey)
                if fetchedModels.isEmpty { viewModel.errorMessage = "\(aiProviderLabel) returned no models for this API key." }
                else if (value["model"] as? String ?? "").isEmpty { value["model"] = fetchedModels.first }
            } catch { viewModel.errorMessage = error.localizedDescription }
            loadingModels = false
        }
    }

    private func save() {
        let name = (value["name"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else { viewModel.errorMessage = "Enter a name."; return }
        value["name"] = name
        if kind == .action || kind == .sqlAction {
            let folder = normalizeActionFolder(value["folder"] as? String)
            if folder.isEmpty { value.removeValue(forKey: "folder") } else { value["folder"] = folder }
            let icon = normalizeActionIcon(value["icon"] as? String)
            if icon == "terminal" { value.removeValue(forKey: "icon") } else { value["icon"] = icon }
            if (value["show_in_sidebar"] as? Bool ?? false) == false { value.removeValue(forKey: "show_in_sidebar") }
        }
        if kind == .action || kind == .sqlAction {
            let execution = value["execution"] as? String ?? "remote"
            let commands = actionCommands.filter { !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !commands.isEmpty else { viewModel.errorMessage = "Enter at least one command."; return }
            value["commands"] = commands.map { entry -> Any in
                let mode: SSHActionCommandMode = execution == "local" ? .text : entry.mode
                return ["command": entry.command, "mode": mode.rawValue]
            }
            if kind == .sqlAction { value["action_kind"] = "sql"; value.removeValue(forKey: "execution") }
        }
        // The same checks the desktop and Android apply when saving actions, tunnels and runbooks.
        let rules: String? = switch kind { case .action: "actions"; case .tunnel: "tunnels"; case .runbook: "runbooks"; default: nil }
        if let rules, let problem = viewModel.validateAutomation(kind: rules, row: value) { viewModel.errorMessage = problem; return }
        if kind == .ai {
            guard !(value["model"] as? String ?? "").isEmpty else { viewModel.errorMessage = "Choose a model."; return }
            if (value["provider"] as? String) == "cloudflare" && (value["account_id"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                viewModel.errorMessage = "Enter the Cloudflare account ID."; return
            }
            if (value["provider"] as? String ?? "openai") == "ollama" {
                value.removeValue(forKey:"api_key")
            } else {
                if !apiKey.isEmpty { do { value["api_key"] = try SyncStore().encryptLocalSecret(apiKey) } catch { viewModel.errorMessage = error.localizedDescription; return } }
                if value["api_key"] == nil { viewModel.errorMessage = "Enter a provider API key."; return }
            }
        }
        var values = viewModel.objects(kind.key); let id = value["uuid"] as? String
        if let index = values.firstIndex(where:{ $0["uuid"] as? String == id }) { values[index] = value } else { values.append(value) }
        let saved = viewModel.saveObjects(kind.key, values.sorted {
            let left = kind == .action || kind == .sqlAction ? "\(normalizeActionFolder($0["folder"] as? String))/\($0["name"] as? String ?? "")" : $0["name"] as? String ?? ""
            let right = kind == .action || kind == .sqlAction ? "\(normalizeActionFolder($1["folder"] as? String))/\($1["name"] as? String ?? "")" : $1["name"] as? String ?? ""
            return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
        })
        if saved { close() }
    }

    private var actionCommands: [SSHActionCommand] { SSHActionCommand.parse(value["commands"]) }
    private func storeCommands(_ commands: [SSHActionCommand]) {
        value["commands"] = commands.map { ["command": $0.command, "mode": $0.mode.rawValue] as Any }
    }
    private func addCommand() { storeCommands(actionCommands + [SSHActionCommand(command: "", mode: .text)]) }
    private func removeCommand(_ index: Int) { var commands = actionCommands; commands.remove(at: index); storeCommands(commands) }
    private func commandTextBinding(_ index: Int) -> Binding<String> { Binding(
        get: { actionCommands.indices.contains(index) ? actionCommands[index].command : "" },
        set: { text in var commands = actionCommands; guard commands.indices.contains(index) else { return }; commands[index] = SSHActionCommand(command: text, mode: commands[index].mode); storeCommands(commands) }
    ) }
    private func commandModeBinding(_ index: Int) -> Binding<String> { Binding(
        get: { actionCommands.indices.contains(index) ? actionCommands[index].mode.rawValue : "text" },
        set: { mode in var commands = actionCommands; guard commands.indices.contains(index) else { return }; commands[index] = SSHActionCommand(command: commands[index].command, mode: SSHActionCommandMode(rawValue: mode) ?? .text); storeCommands(commands) }
    ) }
}

private extension Dictionary where Key == String, Value == Any {
    var selfString: String { self["uuid"] as? String ?? UUID().uuidString }
}

struct SecretsSettings: View {
    @ObservedObject var viewModel: SettingsViewModel
    @State private var draft: [String:Any]?
    var body: some View { List {
        let secrets = viewModel.objects("encrypted_entities")
        if secrets.isEmpty { ContentUnavailableView("No secrets saved", systemImage:"key", description:Text("Passwords and keys are encrypted with an iOS Keychain-backed key.")) }
        ForEach(Array(secrets.enumerated()), id:\.offset) { _, secret in
            Button { draft = secret } label: {
                VStack(alignment:.leading) {
                    Text(secret["label"] as? String ?? "Secret").foregroundStyle(.primary)
                    Text((secret["type"] as? String ?? "password").replacingOccurrences(of:"_",with:" ").capitalized)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
                .swipeActions { Button("Delete", role:.destructive) { viewModel.deleteObject("encrypted_entities", id:secret["uuid"] as? String ?? "") } }
        }
    }.navigationTitle("Secrets").toolbar { Button { draft = ["uuid":UUID().uuidString,"type":"login_password"] } label:{ Image(systemName:"plus") }.accessibilityLabel("Add secret").accessibilityIdentifier("addSecret") }
      .sheet(item:Binding(get:{ draft.map(JSONDraft.init) },set:{ draft=$0?.value })) { item in SecretEditor(initial:item.value, viewModel:viewModel) { draft=nil } }
    }
}

private struct SecretEditor: View {
    @ObservedObject var viewModel: SettingsViewModel; let close:()->Void
    @State private var value:[String:Any]; @State private var password=""; @State private var privateKey=""; @State private var passphrase=""
    init(initial:[String:Any],viewModel:SettingsViewModel,close:@escaping()->Void){self.viewModel=viewModel;self.close=close;_value=State(initialValue:initial)}
    var body: some View { NavigationStack { Form {
        Section {
            Picker("Type",selection:binding("type","login_password")) {
                Text("Password").tag("password")
                Text("Login password").tag("login_password")
                Text("Login key").tag("login_key")
                Text("TLS certificate").tag("tls_certificate")
            }
            TextField("Name",text:binding("label"))
            TextField("Slug",text:binding("slug")).autocorrectionDisabled().textInputAutocapitalization(.never)
        }
        if (value["type"] as? String) == "tls_certificate" { Section("Certificate") { TextField("PEM certificate", text: binding("public_key"), axis: .vertical).lineLimit(5...12) } }
        else {
            if (value["type"] as? String) != "password" {
                Section("Identity") {
                    TextField("Username",text:binding("user")).autocorrectionDisabled().textInputAutocapitalization(.never)
                    TextField("Public key",text:binding("public_key"),axis:.vertical).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
            }
            Section("Secret values") {
                if (value["type"] as? String) == "login_key" {
                    TextField(value["private_key"] != nil ? "Saved private key" : "Private key",text:$privateKey,axis:.vertical)
                        .lineLimit(5...12).autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField(value["key_passphrase"] != nil ? "Saved key passphrase" : "Key passphrase",text:$passphrase)
                } else {
                    SecureField(value["password"] != nil ? "Saved password" : "Password",text:$password)
                }
            }
        }
    }
    .keyboardDoneToolbar()
    .navigationTitle("Edit secret")
    .toolbar {
        ToolbarItem(placement:.cancellationAction) { Button("Cancel",action:close) }
        ToolbarItem(placement:.confirmationAction) {
            Button("Save") {
                if viewModel.saveSecret(value,password:password,privateKey:privateKey,passphrase:passphrase) { close() }
            }
        }
    } } }
    private func binding(_ key:String,_ fallback:String="")->Binding<String>{Binding(get:{value[key] as? String ?? fallback},set:{value[key]=$0})}
}

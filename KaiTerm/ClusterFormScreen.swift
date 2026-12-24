import SwiftUI

struct ClusterFormScreen: View {
    @ObservedObject var settings: SettingsViewModel
    let existing: [String: Any]?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var openMode: String
    @State private var selectedConnections: Set<String>
    @State private var selectedFolders: Set<String>
    @State private var error = ""

    init(settings: SettingsViewModel, existing: [String: Any]? = nil) {
        self.settings = settings
        self.existing = existing
        _name = State(initialValue: existing?.string("name") ?? "")
        let mode = existing?.string("open_mode") ?? ""
        _openMode = State(initialValue: mode.isEmpty ? "split" : mode)
        _selectedConnections = State(initialValue: Set(existing?["connection_uuids"] as? [String] ?? []))
        _selectedFolders = State(initialValue: Set(existing?["folder_paths"] as? [String] ?? []))
    }

    var body: some View {
        Form {
            if !error.isEmpty || settings.errorMessage != nil {
                Section { Text(error.isEmpty ? settings.errorMessage ?? "" : error).foregroundStyle(.red) }
            }
            Section("General") {
                TextField("Cluster name", text: $name)
                Picker("Open mode", selection: $openMode) {
                    Text("Split tab").tag("split")
                    Text("Separate tabs").tag("tabs")
                }
            }
            Section {
                if settings.connections.isEmpty {
                    Text("Create a connection first, or download your synced workspace.")
                        .foregroundStyle(KaiTermPalette.secondaryText)
                } else {
                    ForEach(settings.connections, id: \.workspaceID) { item in
                        Toggle(isOn: membership($selectedConnections, item.string("uuid"))) {
                            VStack(alignment: .leading) {
                                Text(item.string("name").isEmpty ? item.string("host") : item.string("name"))
                                Text([item.string("type").uppercased(), item.string("host")].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(KaiTermPalette.secondaryText)
                            }
                        }
                    }
                }
            } header: { Text("Connections") }
            if !folders.isEmpty {
                Section("Folders") {
                    ForEach(folders, id: \.self) { folder in
                        Toggle(folder, isOn: membership($selectedFolders, folder))
                    }
                }
            }
            Section {
                Button(existing == nil ? "Create cluster" : "Save cluster") { save() }
                    .frame(maxWidth: .infinity)
            }
        }
        .scrollContentBackground(.hidden)
        .background(KaiTermPalette.background)
        .navigationTitle(existing == nil ? "New Cluster" : "Edit Cluster")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var folders: [String] {
        Array(Set(settings.connections.flatMap { connection in
            let parts = normalizeFolder(connection.string("folder")).split(separator: "/").map(String.init)
            return parts.indices.map { parts.prefix($0 + 1).joined(separator: "/") }
        })).sorted()
    }

    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { error = "Enter a cluster name."; return }
        guard !selectedConnections.isEmpty || !selectedFolders.isEmpty else { error = "Choose at least one connection or folder."; return }
        let value: [String: Any] = [
            "uuid": existing?.string("uuid").isEmpty == false ? existing!.string("uuid") : UUID().uuidString,
            "name": cleanName,
            "open_mode": openMode,
            "connection_uuids": selectedConnections.sorted(),
            "folder_paths": selectedFolders.sorted()
        ]
        if settings.saveCluster(value) { dismiss() }
    }

    private func membership(_ values: Binding<Set<String>>, _ value: String) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(value) }, set: { selected in
            if selected { values.wrappedValue.insert(value) } else { values.wrappedValue.remove(value) }
        })
    }
}

extension Dictionary where Key == String, Value == Any {
    var workspaceID: String { string("uuid").isEmpty ? String(describing: self) : string("uuid") }
}

import SwiftUI
import UniformTypeIdentifiers

struct FileTransferScreen: View {
    @ObservedObject var controller: FileTransferController
    let close: () -> Void

    var body: some View {
        List {
            Section {
                Picker("Pane", selection: $controller.pane) {
                    Text("Local").tag(FileTransferController.Pane.local)
                    Text("Remote").tag(FileTransferController.Pane.remote)
                }
                .pickerStyle(.segmented)
            }
            Section {
                LabeledContent(controller.pathLabel) {
                    Button {
                        if controller.pane == .remote { controller.loadRemote() } else { controller.loadLocal() }
                    } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh")
                }
                if controller.pane == .remote ? controller.canGoUpRemote : controller.canGoUpLocal {
                    Button("Parent directory") {
                        if controller.pane == .remote { controller.remoteParent() } else { controller.localParent() }
                    }
                }
            }
            if !controller.transfers.isEmpty {
                Section("Transfers") {
                    ForEach(controller.transfers) { job in
                        TransferRow(job: job, onCancel: { controller.cancel(job) })
                    }
                    if controller.transfers.contains(where: { !$0.running }) {
                        Button("Clear finished") { controller.clearFinishedTransfers() }
                    }
                }
            }
            switch controller.pane {
            case .local: localSection
            case .remote: remoteSection
            }
        }
        .navigationTitle(controller.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Close", action: close) }
            ToolbarItemGroup(placement: .bottomBar) {
                Button { controller.creatingFolder = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
                Spacer()
                if controller.pane == .local {
                    Button { controller.choosingFolder = true } label: { Label("Choose folder", systemImage: "externaldrive") }
                }
            }
        }
        .fileImporter(isPresented: $controller.choosingFolder, allowedContentTypes: [.folder]) { result in
            controller.openLocalFolder(result)
        }
        .alert("New folder", isPresented: $controller.creatingFolder) {
            TextField("Name", text: $controller.newFolderName).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Create") {
                let name = controller.newFolderName
                controller.newFolderName = ""
                controller.createFolder(name)
            }
            Button("Cancel", role: .cancel) { controller.newFolderName = "" }
        }
        .alert("Rename", isPresented: Binding(get: { controller.renameTarget != nil }, set: { if !$0 { controller.renameTarget = nil } })) {
            TextField("Name", text: $controller.renameText).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Rename") { controller.confirmRename() }
            Button("Cancel", role: .cancel) { controller.renameTarget = nil }
        }
        .sheet(isPresented: Binding(get: { controller.permissionsTarget != nil }, set: { if !$0 { controller.permissionsTarget = nil } })) {
            NavigationStack {
                Form {
                    TextField("Octal, e.g. 644", text: $controller.permissionsText).keyboardType(.numberPad)
                }
                .keyboardDoneToolbar()
                .scrollContentBackground(.hidden)
                .background(KaiTermPalette.background)
                .navigationTitle("Permissions")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { controller.permissionsTarget = nil } }
                    ToolbarItem(placement: .confirmationAction) { Button("Apply") { controller.confirmPermissions() } }
                }
            }
            .presentationDetents([.height(220)])
        }
        .confirmationDialog(
            "Delete \(controller.deleteTarget?.name ?? "")?",
            isPresented: Binding(get: { controller.deleteTarget != nil }, set: { if !$0 { controller.deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { controller.confirmDelete() }
            Button("Cancel", role: .cancel) { controller.deleteTarget = nil }
        }
        .alert("Files", isPresented: Binding(get: { !controller.notice.isEmpty }, set: { if !$0 { controller.notice = "" } })) {
            Button("OK", role: .cancel) { controller.notice = "" }
        } message: { Text(controller.notice) }
        .alert("Verify Host Key", isPresented: Binding(get: { controller.hostKeyPrompt != nil }, set: { if !$0 { controller.resolveHostKey(false) } })) {
            Button("Cancel", role: .cancel) { controller.resolveHostKey(false) }
            Button("Trust") { controller.resolveHostKey(true) }
        } message: { Text(controller.hostKeyPrompt ?? "") }
    }

    @ViewBuilder private var remoteSection: some View {
        if controller.remoteLoading {
            HStack { Spacer(); ProgressView(); Spacer() }
        } else if !controller.remoteError.isEmpty {
            ContentUnavailableView("Connection failed", systemImage: "exclamationmark.triangle", description: Text(controller.remoteError))
        } else if controller.remoteEntries.isEmpty {
            ContentUnavailableView("No files", systemImage: "folder", description: Text("No files in this directory."))
        } else {
            ForEach(controller.remoteEntries) { entry in
                Button {
                    if entry.directory { controller.loadRemote(entry.path) }
                } label: {
                    FileRow(name: entry.name, directory: entry.directory, size: entry.size)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if !entry.directory {
                        Button { controller.download(entry) } label: { Label("Download to Local", systemImage: "arrow.down.circle") }
                    }
                    Button { controller.beginRename(entry) } label: { Label("Rename", systemImage: "pencil") }
                    Button { controller.beginPermissions(entry) } label: { Label("Permissions", systemImage: "lock") }
                    Button(role: .destructive) { controller.requestDelete(.remote(entry)) } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }
    }

    @ViewBuilder private var localSection: some View {
        if !controller.localError.isEmpty {
            ContentUnavailableView("Error", systemImage: "exclamationmark.triangle", description: Text(controller.localError))
        } else if controller.localEntries.isEmpty {
            ContentUnavailableView("No files", systemImage: "folder", description: Text("No files in this directory."))
        } else {
            ForEach(controller.localEntries) { entry in
                Button {
                    if entry.directory { controller.openLocal(entry) }
                } label: {
                    FileRow(name: entry.name, directory: entry.directory, size: entry.size)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    if !entry.directory {
                        Button { controller.upload(entry) } label: { Label("Upload to Remote", systemImage: "arrow.up.circle") }
                    }
                    Button(role: .destructive) { controller.requestDelete(.local(entry)) } label: { Label("Delete", systemImage: "trash") }
                }
            }
        }
    }
}

private struct FileRow: View {
    let name: String
    let directory: Bool
    let size: Int64

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: directory ? "folder.fill" : "doc.fill").font(.caption)
            Text(name).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
            Spacer()
            Text(directory ? "DIR" : size.formatted(.byteCount(style: .file)))
                .font(.caption2).foregroundStyle(KaiTermPalette.secondaryText).lineLimit(1)
        }
    }
}

private struct TransferRow: View {
    let job: FileTransferJob
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: job.upload ? "arrow.up.circle" : "arrow.down.circle").font(.caption)
                Text(job.name).font(.subheadline).lineLimit(1)
                Spacer()
                Text(statusText).font(.caption2).foregroundStyle(job.failureMessage != nil ? .red : KaiTermPalette.secondaryText)
                if job.running {
                    Button(action: onCancel) { Image(systemName: "xmark.circle") }.buttonStyle(.plain).accessibilityLabel("Cancel transfer")
                }
            }
            if job.running { ProgressView(value: job.fraction) }
        }
    }

    private var statusText: String {
        if let message = job.failureMessage { return message }
        if !job.running { return "Done" }
        let transferred = job.transferred.formatted(.byteCount(style: .file))
        return job.total > 0 ? "\(transferred) of \(job.total.formatted(.byteCount(style: .file)))" : transferred
    }
}

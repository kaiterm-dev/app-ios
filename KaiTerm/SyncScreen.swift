import SwiftUI
import UniformTypeIdentifiers

struct SyncScreen: View {
    @ObservedObject var viewModel: SyncViewModel
    @Environment(\.openURL) private var openURL
    @Environment(\.kaiTermAccent) private var accent
    @State private var code = ""
    @State private var recoveryCode = ""
    @State private var passphrase = ""
    @State private var savingPassphrase = false
    @State private var backupPassword = ""
    @State private var backupPasswordConfirmation = ""
    @State private var restorePassword = ""
    @State private var showBackup = false
    @State private var showRestore = false
    @State private var showReplacePasskey = false
    @State private var passkeyCode = ""
    @State private var importingBackup = false
    @State private var importingCSV = false
    @State private var exportingBackup = false
    @State private var exportingTemplate = false
    @State private var exportingCSV = false
    @State private var confirmCSVExport = false
    @State private var pendingRestore: Data?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Encrypted Cloud Sync").font(.title2.weight(.semibold))
                    Text("Use a sync passphrase to encrypt settings before they leave this device.")
                        .foregroundStyle(KaiTermPalette.secondaryText)
                }
                if !viewModel.state.message.isEmpty {
                    KaiTermCard(tint: viewModel.state.isError ? .red : accent, emphasized: true) {
                        Text(viewModel.state.message)
                            .font(.subheadline)
                            .foregroundStyle(viewModel.state.isError ? .red : KaiTermPalette.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
                if viewModel.state.signedIn { accountCard; passphraseCard } else { signInCard; if !viewModel.state.verificationSent { recoveryCard } }
                backupCard
                csvCard
            }
            .padding(16)
        }
        .background(KaiTermPalette.background.ignoresSafeArea())
        .keyboardDoneToolbar()
        .overlay {
            if viewModel.state.busy {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text(savingPassphrase ? "Saving sync passphrase…" : "Working…").font(.headline)
                        Text(savingPassphrase ? "Encrypting and checking cloud settings." : "Please wait.").font(.subheadline).foregroundStyle(KaiTermPalette.secondaryText)
                    }
                    .padding(24)
                    .background(KaiTermPalette.surfaceContainerHigh)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .navigationTitle("Account & Data")
        .navigationBarTitleDisplayMode(.inline)
        .task { viewModel.refreshSession() }
        .onChange(of: viewModel.state.busy) { _, busy in if !busy { savingPassphrase = false } }
        .alert("Replace passkey?", isPresented: $showReplacePasskey) {
            Button("Cancel", role: .cancel) {}
            Button("Replace", role: .destructive) { viewModel.beginPasskey(enrollment: true, replace: true, openURL: openURL) }
        } message: { Text("The current passkey and every existing recovery code will stop working after the new passkey is verified.") }
        .alert("Export backup", isPresented: $showBackup) {
            SecureField("Backup password", text: $backupPassword)
            SecureField("Confirm backup password", text: $backupPasswordConfirmation)
            Button("Export") {
                viewModel.prepareBackup(password: backupPassword); backupPassword = ""; backupPasswordConfirmation = ""
            }
            .disabled(backupPassword.count < 8 || backupPassword != backupPasswordConfirmation)
            Button("Cancel", role: .cancel) { backupPassword = ""; backupPasswordConfirmation = "" }
        } message: {
            Text(backupPasswordConfirmation.isEmpty || backupPassword == backupPasswordConfirmation
                ? "Use at least 8 characters. Settings remain readable JSON, while passwords, private keys, passphrases, and API keys are encrypted."
                : "Passwords do not match.")
        }
        .alert("Restore backup?", isPresented: $showRestore) {
            SecureField("Backup password", text: $restorePassword)
            Button("Restore", role: .destructive) { if let pendingRestore { viewModel.restore(pendingRestore, password: restorePassword) }; pendingRestore = nil; restorePassword = "" }
                .disabled(restorePassword.count < 8)
            Button("Cancel", role: .cancel) { pendingRestore = nil; restorePassword = "" }
        } message: { Text("This replaces local settings. It does not upload or change cloud settings.") }
        .onChange(of: viewModel.backupToExport != nil) { _, ready in if ready { exportingBackup = true } }
        .onChange(of: viewModel.csvToExport != nil) { _, ready in if ready { exportingCSV = true } }
        .alert("Download unencrypted CSV?", isPresented: $confirmCSVExport) {
            Button("Download", role: .destructive) { viewModel.prepareConnectionsCSV() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Anyone with the file can read its passwords and private keys.") }
        .fileExporter(isPresented: $exportingBackup, document: viewModel.backupToExport, contentType: .json, defaultFilename: "kaiterm-backup-\(timestamp).json") { result in
            switch result { case .success: viewModel.reportSaved("Backup saved."); case .failure(let error): viewModel.report(error) }
        }
        .fileExporter(isPresented: $exportingTemplate, document: SyncFile(data: Data(connectionsCSVTemplate.utf8)), contentType: .commaSeparatedText, defaultFilename: "kaiterm-connections-template.csv") { result in
            switch result { case .success: viewModel.reportSaved("CSV template saved."); case .failure(let error): viewModel.report(error) }
        }
        .fileExporter(isPresented: $exportingCSV, document: viewModel.csvToExport, contentType: .commaSeparatedText, defaultFilename: "kaiterm-connections.csv") { result in
            switch result { case .success: viewModel.reportSaved("Connections CSV saved."); case .failure(let error): viewModel.report(error) }
        }
        .fileImporter(isPresented: $importingBackup, allowedContentTypes: [.json, .plainText]) { result in
            read(result, label: "backup") { pendingRestore = $0; showRestore = true }
        }
        .fileImporter(isPresented: $importingCSV, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            read(result, label: "CSV") { viewModel.importCSV($0) }
        }
    }

    private var signInCard: some View {
        SyncCard {
            Text("Sign in").font(.headline)
            Text("First time here? Verify your account by email once, then add a passkey after signing in.").secondary()
            TextField("Email", text: Binding(get: { viewModel.state.email }, set: viewModel.setEmail))
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .syncField()
                .disabled(viewModel.state.verificationSent)
            if viewModel.state.verificationSent {
                TextField("Verification code", text: $code)
                    .keyboardType(.numberPad)
                    .syncField()
                    .onChange(of: code) { _, value in code = String(value.filter(\.isNumber).prefix(6)) }
                Button("Verify") { viewModel.verifyEmail(code) }.buttonStyle(SyncPrimaryButton()).disabled(viewModel.state.busy || code.count != 6)
                Button("Cancel") { code = ""; viewModel.cancelEmailLogin() }.frame(maxWidth: .infinity)
            } else {
                Button("Set Up with Email") { viewModel.startEmailLogin() }.buttonStyle(SyncPrimaryButton()).disabled(viewModel.state.busy || viewModel.state.email.isEmpty)
                Button { passkeyCode = ""; viewModel.beginPasskey(openURL: openURL) } label: { Label("Sign in with Passkey", systemImage: "key.fill") }.buttonStyle(SyncOutlineButton()).disabled(viewModel.state.busy)
                if viewModel.state.passkeyPending {
                    TextField("Code shown in the browser", text: $passkeyCode)
                        .keyboardType(.numberPad)
                        .syncField()
                        .onChange(of: passkeyCode) { _, value in passkeyCode = String(value.filter(\.isNumber).prefix(6)); viewModel.enterPasskeyCode(passkeyCode) }
                }
            }
        }
    }
    private var recoveryCard: some View {
        SyncCard {
            Text("Recovery code").font(.headline)
            SecureField("Recovery code", text: $recoveryCode).syncField()
            Button("Use Recovery Code") { viewModel.loginWithRecoveryCode(recoveryCode); recoveryCode = "" }.buttonStyle(SyncOutlineButton())
                .disabled(viewModel.state.busy || viewModel.state.email.isEmpty || recoveryCode.isEmpty)
        }
    }
    private var accountCard: some View {
        SyncCard {
            HStack { VStack(alignment: .leading) { Text(viewModel.state.userLabel.isEmpty ? "KaiTerm account" : viewModel.state.userLabel).font(.headline); Text("Signed in").secondary() }; Spacer(); Image(systemName: "lock.fill").foregroundStyle(KaiTermPalette.terminal) }
            Text(viewModel.state.hasPasskey ? "Passkey enabled. \(viewModel.state.recoveryCodeCount) recovery codes remain." : "Add a passkey so future sign-ins do not need email.").secondary()
            Button(viewModel.state.hasPasskey ? "Replace Passkey & Recovery Codes" : "Add Passkey") {
                if viewModel.state.hasPasskey { showReplacePasskey = true } else { viewModel.beginPasskey(enrollment: true, openURL: openURL) }
            }.buttonStyle(SyncOutlineButton()).disabled(viewModel.state.busy)
            HStack { Button("Refresh") { viewModel.refresh() }; Button("Logout", role: .destructive) { viewModel.logout() } }
        }
    }
    private var passphraseCard: some View {
        SyncCard {
            Text("Sync passphrase").font(.headline); Text("Use the same passphrase as desktop. It never leaves this device.").secondary()
            HStack(spacing: 0) {
                SecureField(viewModel.state.hasStoredPassphrase ? "Saved in settings" : "Passphrase", text: $passphrase)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                Divider().frame(height: 28)
                Button("Save") { savingPassphrase = true; viewModel.savePassphrase(passphrase); passphrase = "" }
                    .fontWeight(.semibold)
                    .padding(.horizontal, 12)
                    .disabled(viewModel.state.busy || passphrase.count < 8)
            }
            .frame(minHeight: 44)
            .background(KaiTermPalette.surfaceContainerHigh)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Button { viewModel.download("") } label: { Label("Download Cloud", systemImage: "icloud.and.arrow.down") }.buttonStyle(SyncOutlineButton()).disabled(viewModel.state.busy || !viewModel.state.hasStoredPassphrase)
            Button { viewModel.upload("") } label: { Label("Upload Local", systemImage: "icloud.and.arrow.up") }.buttonStyle(SyncOutlineButton()).disabled(viewModel.state.busy || !viewModel.state.hasStoredPassphrase)
        }
    }
    private var backupCard: some View {
        SyncCard { Text("Backup / Restore").font(.headline); Text("Back up or restore all local settings and secrets.").secondary()
            Button { showBackup = true } label: { Label("Backup", systemImage: "square.and.arrow.down") }.buttonStyle(SyncPrimaryButton()).disabled(viewModel.state.busy || !viewModel.state.hasRetainedDocument)
            Button { importingBackup = true } label: { Label("Restore", systemImage: "doc.badge.arrow.up") }.buttonStyle(SyncOutlineButton()).disabled(viewModel.state.busy)
        }
    }
    private var csvCard: some View {
        SyncCard { Text("Connections CSV").font(.headline); Text("Import connections or download an unencrypted, importable copy.").secondary()
            Button { importingCSV = true } label: { Label("Import CSV", systemImage: "tablecells") }.buttonStyle(SyncPrimaryButton()).disabled(viewModel.state.busy)
            Button { confirmCSVExport = true } label: { Label("Download CSV", systemImage: "square.and.arrow.down") }.buttonStyle(SyncOutlineButton()).disabled(viewModel.state.busy)
            Button { exportingTemplate = true } label: { Label("Download Template", systemImage: "square.and.arrow.down") }.buttonStyle(SyncOutlineButton()).disabled(viewModel.state.busy)
        }
    }
    private var timestamp: String { let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMddHHmmss"; return formatter.string(from: Date()) }
    private func read(_ result: Result<URL, Error>, label: String, completion: (Data) -> Void) {
        do { let url = try result.get(); guard url.startAccessingSecurityScopedResource() else { throw SyncError.message("Could not open the selected \(label) file.") }; defer { url.stopAccessingSecurityScopedResource() }; let data = try Data(contentsOf: url); guard data.count <= 10 * 1024 * 1024 else { throw SyncError.message("The selected \(label) file is larger than 10 MB.") }; completion(data) } catch { viewModel.report(error) }
    }
}

private struct SyncCard<Content: View>: View {
    @ViewBuilder let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View { KaiTermCard { VStack(alignment: .leading, spacing: 12) { content }.frame(maxWidth: .infinity, alignment: .leading).padding(16) } }
}
private struct SyncPrimaryButton: ButtonStyle {
    @Environment(\.kaiTermAccent) private var accent
    func makeBody(configuration: Configuration) -> some View { configuration.label.fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 11).foregroundStyle(.white).background(accent.opacity(configuration.isPressed ? 0.7 : 1)).clipShape(RoundedRectangle(cornerRadius: 10)) }
}
private struct SyncOutlineButton: ButtonStyle {
    @Environment(\.kaiTermAccent) private var accent
    func makeBody(configuration: Configuration) -> some View { configuration.label.fontWeight(.medium).frame(maxWidth: .infinity).padding(.vertical, 10).foregroundStyle(accent).overlay(RoundedRectangle(cornerRadius: 10).stroke(KaiTermPalette.outline)).opacity(configuration.isPressed ? 0.7 : 1) }
}
private extension View {
    func secondary() -> some View { foregroundStyle(KaiTermPalette.secondaryText).font(.subheadline) }
    func syncField() -> some View { padding(12).background(KaiTermPalette.surfaceContainerHigh).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).textFieldStyle(.plain) }
}

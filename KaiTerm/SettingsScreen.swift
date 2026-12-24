import SwiftUI

struct SettingsScreen: View {
    @ObservedObject var sync: SyncViewModel
    @StateObject private var settings = SettingsViewModel()

    var body: some View {
        List {
            Section {
                SettingRoute("Appearance", "Theme and interface density", "paintpalette.fill") { AppearanceSettings(viewModel: settings) }
                SettingRoute("Terminal", "Cursor, scrollback and behavior", "terminal.fill") { TerminalSettings(viewModel: settings) }
                SettingRoute("Connections", "Display, probing and stagger", "point.3.connected.trianglepath.dotted") { ConnectionSettings(viewModel: settings) }
                SettingRoute("Secrets", "Passwords, logins and private keys", "key.fill") { SecretsSettings(viewModel: settings) }
            } header: { SettingsHeader("KaiTerm", "Configure this mobile workspace.") }
            Section("Protocols") {
                SettingRoute("SSH", "Authentication and transport defaults", "network") { SSHSettings(viewModel: settings) }
                SettingRoute("SFTP", "Authentication and transfer defaults", "folder.fill") { SFTPSettings(viewModel: settings) }
                SettingRoute("FTP", "Transfer mode and diagnostics", "arrow.left.arrow.right") { FTPSettings(viewModel: settings) }
                SettingRoute("MySQL / MariaDB", "TLS and database defaults", "cylinder.fill") { DatabaseSettings(viewModel: settings) }
            }
            Section("Automation") {
                SettingRoute("SSH Actions", "Reusable SSH commands", "command") { ObjectCollectionSettings(kind: .action, viewModel: settings) }
                SettingRoute("SQL Actions", "Reusable SQL statements", "cylinder.split.1x2") { ObjectCollectionSettings(kind: .sqlAction, viewModel: settings) }
                SettingRoute("Runbooks", "Ordered fleet command workflows", "checklist") { ObjectCollectionSettings(kind: .runbook, viewModel: settings) }
                SettingRoute("Tunnels", "Reusable SSH port forwards", "arrow.triangle.branch") { ObjectCollectionSettings(kind: .tunnel, viewModel: settings) }
                SettingRoute("AI", "Provider and model configurations", "sparkles") { ObjectCollectionSettings(kind: .ai, viewModel: settings) }
            }
            Section("Advanced") {
                SettingRoute("Variables", "Placeholders for actions and automation", "curlybraces") { VariablesSettings() }
            }
            Section("KaiTerm") {
                NavigationLink { SyncScreen(viewModel: sync) } label: { SettingsRow("Account & Data", "Sync and local storage", "icloud.fill") }
                    .accessibilityIdentifier("Account & Data")
                SettingRoute("About", "Version, links and legal information", "info.circle.fill") { AboutSettings() }
            }
            Section { Text("The complete desktop-compatible settings document is retained. Fields not exposed on mobile remain untouched.").font(.footnote).foregroundStyle(.secondary) }
        }
        .scrollContentBackground(.hidden)
        .background(KaiTermPalette.background)
        .navigationTitle("Settings")
        .alert("Settings", isPresented: Binding(get: { settings.errorMessage != nil }, set: { if !$0 { settings.errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(settings.errorMessage ?? "") }
    }
}

private struct SettingRoute<Destination: View>: View {
    let title: String, subtitle: String, icon: String
    @ViewBuilder let destination: Destination
    init(_ title: String, _ subtitle: String, _ icon: String, @ViewBuilder destination: () -> Destination) { self.title = title; self.subtitle = subtitle; self.icon = icon; self.destination = destination() }
    var body: some View { NavigationLink { destination } label: { SettingsRow(title, subtitle, icon) }.accessibilityIdentifier(title) }
}

private struct SettingsRow: View {
    let title: String, subtitle: String, icon: String
    @Environment(\.kaiTermAccent) private var accent
    init(_ title: String, _ subtitle: String, _ icon: String) { self.title = title; self.subtitle = subtitle; self.icon = icon }
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(accent).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) { Text(title); Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 3)
    }
}

private struct SettingsHeader: View {
    let title: String, subtitle: String
    init(_ title: String, _ subtitle: String) { self.title = title; self.subtitle = subtitle }
    var body: some View { VStack(alignment: .leading, spacing: 4) { Text(title).font(.headline); Text(subtitle).font(.subheadline).textCase(nil) } }
}

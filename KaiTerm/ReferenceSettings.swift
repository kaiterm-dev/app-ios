import SwiftUI

struct VariablesSettings: View {
    @Environment(\.kaiTermAccent) private var accent
    private let variables = [
        ("{name}","Connection name"),
        ("{type}","Connection protocol"),
        ("{folder}","Fleetbook folder"),
        ("{host}","Remote host"),
        ("{host_rslv}","Selected host resolved to an IP address"),
        ("{port}","Remote port"),
        ("{identity_user}","Resolved identity username"),
        ("{identity_password}","Resolved identity password"),
        ("{identity_key_file}","Resolved identity private key file"),
        ("{identity_key_passphrase}","Resolved identity key passphrase"),
        ("{proxy_port}","Proxy port"),
        ("{proxy_host}","Proxy host"),
        ("{proxy_url}","Proxy URL"),
        ("{uuid}","Connection UUID"),
        ("{connection_path}","Connection folder and name"),
        ("{user_host}","user@host"),
        ("{host_port}","host:port"),
        ("{home}","User home directory"),
        ("{config_dir}","KaiTerm configuration directory"),
        ("{password slug}","Saved password by slug"),
        ("{user slug}","Saved username by slug"),
        ("{key_file slug}","Saved private key by slug"),
        ("{key_passphrase slug}","Saved key passphrase by slug")
    ]
    var body: some View {
        List(variables,id:\.0) { variable in
            VStack(alignment:.leading,spacing:3) {
                Text(variable.0).font(.system(.body,design:.monospaced)).foregroundStyle(accent)
                Text(variable.1).font(.caption).foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
        }
        .navigationTitle("Variables")
    }
}

struct AboutSettings: View {
    var body: some View { List {
        Section { HStack(spacing:16){KaiTermMark(size:54);VStack(alignment:.leading){Text("KaiTerm").font(.title2.bold());Text("A focused terminal and connection workspace.").foregroundStyle(.secondary)}}.padding(.vertical,8) }
        Section("Application") { LabeledContent("Version",value:Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development");LabeledContent("License",value:"GPL 3.0") }
        Section("Links") { Link("Homepage",destination:URL(string:"https://kaiterm.dev")!);Link("Source code",destination:URL(string:"https://github.com/kaiterm-dev/app-ios")!) }
        Section("Security") { Text("Passwords, private keys, API keys, and sync passphrases are stored using Keychain-backed encryption on this device.").foregroundStyle(.secondary) }
    }.navigationTitle("About") }
}

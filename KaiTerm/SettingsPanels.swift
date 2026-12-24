import SwiftUI
import UIKit

private struct Choice: Identifiable { let id: String; let label: String }

private struct ChoiceField: View {
    let title: String; @Binding var value: String; let choices: [Choice]
    var body: some View { Picker(title, selection: $value) { ForEach(choices) { Text($0.label).tag($0.id) } } }
}

private struct SearchableChoiceField: View {
    let title: String; @Binding var value: String; let options: [String]
    var body: some View {
        NavigationLink { SearchableChoiceList(title: title, value: $value, options: options) } label: {
            LabeledContent(title, value: value)
        }
    }
}

private struct SearchableChoiceList: View {
    let title: String; @Binding var value: String; let options: [String]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.kaiTermAccent) private var accent
    @State private var query = ""
    var body: some View {
        List(options.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }, id: \.self) { option in
            Button { value = option; dismiss() } label: {
                HStack { Text(option).foregroundStyle(.primary); Spacer(); if value == option { Image(systemName: "checkmark").foregroundStyle(accent) } }
            }
        }.navigationTitle(title).searchable(text: $query)
    }
}

private struct HexColorPicker: View {
    let title: String; @Binding var hex: String
    var body: some View { ColorPicker(title, selection: Binding(get: { Color(hex: hex) }, set: { hex = $0.hexRGB }), supportsOpacity: false) }
}

private struct IntegerField: View {
    let title: String; @Binding var value: Int; let range: ClosedRange<Int>
    var body: some View {
        LabeledContent(title) {
            TextField("Value", value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = min(max($0, range.lowerBound), range.upperBound) }), format: .number)
                .keyboardType(range.lowerBound < 0 ? .numbersAndPunctuation : .numberPad)
                .multilineTextAlignment(.trailing).frame(maxWidth: 110)
        }
    }
}

private struct DecimalField: View {
    let title: String; @Binding var value: Double; let range: ClosedRange<Double>
    var body: some View {
        LabeledContent(title) {
            TextField("Value", value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = min(max($0, range.lowerBound), range.upperBound) }), format: .number.precision(.fractionLength(0...2)))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 110)
        }
    }
}

private struct StringListEditor: View {
    let title: String; @Binding var values: [String]
    var body: some View {
        Section(title) {
            ForEach(values.indices, id: \.self) { index in
                HStack { TextField("Option \(index + 1)", text: $values[index]).autocorrectionDisabled().textInputAutocapitalization(.never); Button(role: .destructive) { values.remove(at: index) } label: { Image(systemName: "trash") }.accessibilityLabel("Remove option") }
            }
            Button { values.append("") } label: { Label("Add option", systemImage: "plus") }
        }
    }
}

private extension Color {
    init(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let value = UInt64(clean, radix: 16) ?? 0xffffff
        self.init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
    var hexRGB: String {
        let components = UIColor(self).cgColor.components ?? [1, 1, 1]
        let red = components[0], green = components.count > 2 ? components[1] : components[0], blue = components.count > 2 ? components[2] : components[0]
        return String(format: "#%02X%02X%02X", Int(red * 255), Int(green * 255), Int(blue * 255))
    }
}

private let fontFamilies = ["Anonymous Pro","B612","Courier Prime","Cousine","Cutive","DejaVu Sans","DM","Fira","Fragment","Hack","IBM Plex","Inconsolata","Intel One","JetBrains","Lekton","Liberation","Libertinus","Noto Sans","Oxygen","PT","Roboto","Share Tech","Source Code Pro","Space","Syne","Ubuntu","VT323"]

private func panel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    Form { content() }.keyboardDoneToolbar().scrollContentBackground(.hidden).background(KaiTermPalette.background).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
}

struct AppearanceSettings: View {
    @ObservedObject var viewModel: SettingsViewModel
    var body: some View { panel("Appearance") {
        Section("Typography") {
            SearchableChoiceField(title: "Font family", value: viewModel.binding("font_family", default: "Noto Sans"), options: fontFamilies)
            IntegerField(title: "Font size", value: Binding(get: { Int(viewModel.number("font_size", 14)) }, set: { viewModel.save("font_size", $0) }), range: 8...48)
        }
        Section("Colors") {
            ChoiceField(title: "Color mode", value: viewModel.binding("color_mode", default: "system"), choices: [Choice(id:"system",label:"System"),Choice(id:"light",label:"Light"),Choice(id:"dark",label:"Dark")])
            SearchableChoiceField(title: "Theme", value: viewModel.binding("theme", default: ThemeCatalog.fallbackName), options: ThemeCatalog.names)
            HexColorPicker(title: "Accent", hex: viewModel.binding("accent_color", default: "#58a6ff"))
            Toggle("Show connection type", isOn:viewModel.binding("show_connection_type", default:true))
            Toggle("Show connection host", isOn:viewModel.binding("show_connection_host", default:true))
            Toggle("Customize tree colors", isOn: viewModel.binding("tree_colors_enabled", default: true))
            if viewModel.bool("tree_colors_enabled", true) {
                HexColorPicker(title: "Folder color", hex: viewModel.binding("tree_color_folder", default: "#ffffff"))
                HexColorPicker(title: "Cluster color", hex: viewModel.binding("tree_color_cluster", default: "#ff9f6e"))
                HexColorPicker(title: "SSH color", hex: viewModel.binding("tree_color_ssh", default: "#8ff0a4"))
                HexColorPicker(title: "MySQL color", hex: viewModel.binding("tree_color_mysql", default: "#62d6e8"))
                HexColorPicker(title: "SFTP color", hex: viewModel.binding("tree_color_sftp", default: "#f9f06b"))
                HexColorPicker(title: "FTP color", hex: viewModel.binding("tree_color_ftp", default: "#dc8add"))
            }
        }
        Section("Layout") { Toggle("Sidebar on right", isOn: viewModel.binding("sidebar_on_right")) }
    } }
}

struct DatabaseSettings: View {
    @ObservedObject var viewModel: SettingsViewModel
    var body: some View { panel("MySQL / MariaDB") {
        Section("Connection") {
            ChoiceField(title: "TLS", value: viewModel.binding("database_tls_mode", default: "verify"), choices: [
                Choice(id: "disabled", label: "Disabled"), Choice(id: "trust", label: "Enabled, trust everything"), Choice(id: "verify", label: "Enabled, verify certificate")
            ])
            Picker("CA certificate", selection: viewModel.binding("database_tls_certificate", default: "")) {
                Text("System trust store").tag("")
                ForEach(viewModel.objects("encrypted_entities").filter { $0.string("type") == "tls_certificate" }, id: \.workspaceID) {
                    Text($0.string("label").isEmpty ? "Unnamed certificate" : $0.string("label")).tag($0.string("uuid"))
                }
            }
            IntegerField(title: "Timeout", value: Binding(get: { Int(viewModel.number("database_timeout", 30)) }, set: { viewModel.save("database_timeout", $0) }), range: 1...3600)
        }
    } }
}

struct TerminalSettings: View {
    @ObservedObject var viewModel: SettingsViewModel
    var body: some View { panel("Terminal") {
        Section {
            ChoiceField(title:"Cursor shape", value:viewModel.binding("cursor_shape", default:"block"), choices:[Choice(id:"block",label:"Block"),Choice(id:"underline",label:"Underline"),Choice(id:"bar",label:"Bar")])
            ChoiceField(title:"On disconnect", value:viewModel.binding("on_disconnect_behavior", default:"wait_for_key"), choices:[Choice(id:"wait_for_key",label:"Wait for key"),Choice(id:"exit",label:"Close immediately")])
            ChoiceField(title:"After connection actions", value:viewModel.binding("mobile_after_connection_actions", default:"ask"), choices:[Choice(id:"ask",label:"Ask"),Choice(id:"run_remote",label:"Run remote"),Choice(id:"never",label:"Never run")])
            Toggle("Retain terminal history on reconnect", isOn:viewModel.binding("retain_terminal_history_on_reconnect"))
            Toggle("Hide KaiTerm commands from shell history", isOn:viewModel.binding("hide_commands_from_history", default:true))
            IntegerField(title:"Scrollback lines", value:Binding(get:{Int(viewModel.number("scrollback_lines",-1))},set:{viewModel.save("scrollback_lines",$0)}), range:(-1)...100000)
            Toggle("Scroll on keystroke", isOn:viewModel.binding("scroll_on_keystroke", default:true))
            Toggle("Scrollbar visible", isOn:viewModel.binding("scrollbar_visible", default: true))
            Toggle("Audible bell", isOn:viewModel.binding("audible_bell"))
        }
    } }
}

struct ConnectionSettings: View {
    @ObservedObject var viewModel: SettingsViewModel
    var body: some View { panel("Connections") { Section {
        Toggle("Probe connection port", isOn:viewModel.binding("probe_connection_port"))
        if viewModel.bool("probe_connection_port") { IntegerField(title:"Probe timeout", value:Binding(get:{Int(viewModel.number("probe_connection_timeout",5))},set:{viewModel.save("probe_connection_timeout",$0)}), range:1...120) }
        DecimalField(title:"Connections and commands stagger", value:Binding(get:{viewModel.number("connection_stagger",0)},set:{viewModel.save("connection_stagger",$0)}), range:0...60)
    } } }
}

struct ShortcutsSettings: View {
    @ObservedObject var viewModel: SettingsViewModel
    var body: some View { panel("Shortcuts") {
        Section {
            ForEach(shortcutDefinitions) { shortcut in
                TextField(shortcut.label, text: viewModel.shortcutBinding(shortcut.id, default: shortcut.defaultValue))
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
        }
    } }
}

private struct ProtocolSettings: View {
    @ObservedObject var viewModel: SettingsViewModel; let kind: String
    private var prefix: String { kind.lowercased() }
    var body: some View { panel(kind) { Section("Authentication and transport") {
        if kind != "FTP" {
            Toggle("Use selected authentication only", isOn:viewModel.binding("\(prefix)_force_selected_authentication"))
            Toggle("Compression", isOn:viewModel.binding("\(prefix)_compression"))
            IntegerField(title:"Timeout", value:Binding(get:{Int(viewModel.number("\(prefix)_timeout",30))},set:{viewModel.save("\(prefix)_timeout",$0)}), range:1...300)
        } else {
            Toggle("Active", isOn:viewModel.binding("ftp_active")); Toggle("Passive", isOn:viewModel.binding("ftp_passive")); Toggle("Trace", isOn:viewModel.binding("ftp_trace")); Toggle("Verbose", isOn:viewModel.binding("ftp_verbose"))
        }
    }; if kind != "FTP" { StringListEditor(title:"Additional options", values:Binding(get:{viewModel.strings("\(prefix)_additional_options")},set:{viewModel.save("\(prefix)_additional_options",$0)})) } } }
}

struct SSHSettings: View { @ObservedObject var viewModel: SettingsViewModel; var body: some View { ProtocolSettings(viewModel:viewModel, kind:"SSH") } }
struct SFTPSettings: View { @ObservedObject var viewModel: SettingsViewModel; var body: some View { ProtocolSettings(viewModel:viewModel, kind:"SFTP") } }
struct FTPSettings: View { @ObservedObject var viewModel: SettingsViewModel; var body: some View { ProtocolSettings(viewModel:viewModel, kind:"FTP") } }

private struct ShortcutDefinition: Identifiable {
    let id: String
    let label: String
    let defaultValue: String
}

private let shortcutDefinitions = [
    ShortcutDefinition(id: "edit_selected", label: "Edit selected item", defaultValue: "Alt+E"),
    ShortcutDefinition(id: "focus_search", label: "Focus search", defaultValue: "Primary+F"),
    ShortcutDefinition(id: "toggle_connection_tree", label: "Collapse or expand connection tree", defaultValue: "Primary+Alt+B"),
    ShortcutDefinition(id: "split_horizontal", label: "Split horizontally", defaultValue: "Primary+Alt+H"),
    ShortcutDefinition(id: "split_vertical", label: "Split vertically", defaultValue: "Primary+Alt+V"),
    ShortcutDefinition(id: "copy_terminal", label: "Copy terminal selection", defaultValue: "Primary+Shift+C"),
    ShortcutDefinition(id: "paste_terminal", label: "Paste into terminal", defaultValue: "Primary+Shift+V"),
    ShortcutDefinition(id: "duplicate_terminal", label: "Duplicate terminal", defaultValue: "Primary+Shift+D"),
    ShortcutDefinition(id: "open_local_terminal", label: "Open local terminal", defaultValue: "Primary+Shift+T"),
    ShortcutDefinition(id: "switch_tab_previous", label: "Previous tab", defaultValue: "Shift+ArrowLeft"),
    ShortcutDefinition(id: "switch_tab_next", label: "Next tab", defaultValue: "Shift+ArrowRight")
]

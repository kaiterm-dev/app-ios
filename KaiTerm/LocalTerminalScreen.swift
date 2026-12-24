import Foundation
import SwiftUI
import Combine

struct LocalTerminalScreen: View {
    @ObservedObject var settings: SettingsViewModel
    @StateObject private var model = LocalTerminalModel()

    var body: some View {
        SwiftTermView(session: model.session, scrollOnUserInput: settings.bool("scroll_on_keystroke", true))
            .background(.black)
            .navigationTitle("Local Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Text("Sandbox").font(.caption).foregroundStyle(KaiTermPalette.secondaryText)
                }
            }
            .onDisappear { model.session.disconnect() }
    }
}

@MainActor
private final class LocalTerminalModel: ObservableObject {
    let session = SandboxTerminalSession()
}

private final class SandboxTerminalSession: TerminalSessionIO {
    var onOutput: (([UInt8]) -> Void)? { didSet { startIfNeeded() } }
    private let rootDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].standardizedFileURL
    private lazy var workingDirectory = rootDirectory
    private var pending = ""
    private var started = false

    func write(_ bytes: [UInt8]) {
        for byte in bytes {
            if byte == 3 { pending = ""; emit("^C\r\n"); prompt() }
            else if byte == 13 || byte == 10 {
                let command = pending; pending = ""; emit("\r\n"); execute(command); prompt()
            } else if byte == 127 || byte == 8 {
                if !pending.isEmpty { pending.removeLast(); emit("\u{8} \u{8}") }
            } else if byte >= 32, let scalar = UnicodeScalar(Int(byte)) {
                let text = String(Character(scalar)); pending += text; emit(text)
            }
        }
    }

    func resize(columns: Int, rows: Int) {}
    func disconnect() { onOutput = nil }

    private func startIfNeeded() {
        guard !started, onOutput != nil else { return }
        started = true
        emit("\u{1B}[1;36mKaiTerm iOS sandbox terminal\u{1B}[0m\r\nType help for available commands. Commands operate only inside the app container.\r\n\r\n")
        prompt()
    }

    private func prompt() { emit("\u{1B}[1;32mkaiterm\u{1B}[0m:\(workingDirectory.lastPathComponent)$ ") }
    private func emit(_ text: String) { DispatchQueue.main.async { [weak self] in self?.onOutput?(Array(text.utf8)) } }

    private func execute(_ input: String) {
        let parts = split(input.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let command = parts.first else { return }
        let arguments = Array(parts.dropFirst())
        switch command {
        case "help": emit("Available commands: help, pwd, ls, cd, cat, mkdir, touch, rm, echo, date, clear\r\n")
        case "pwd": emit("\(workingDirectory.path)\r\n")
        case "echo": emit(arguments.joined(separator: " ") + "\r\n")
        case "date": emit("\(Date().formatted(date: .abbreviated, time: .standard))\r\n")
        case "clear": emit("\u{1B}[2J\u{1B}[H")
        case "ls": list(arguments.first)
        case "cd": changeDirectory(arguments.first ?? ".")
        case "cat": withPath(arguments.first) { url in emit((try String(contentsOf: url, encoding: .utf8)) + "\r\n") }
        case "mkdir": withPath(arguments.first) { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false) }
        case "touch": withPath(arguments.first) { FileManager.default.createFile(atPath: $0.path, contents: nil) }
        case "rm": withPath(arguments.first) { try FileManager.default.removeItem(at: $0) }
        default: emit("Unknown command: \(command). Type help.\r\n")
        }
    }

    private func list(_ path: String?) {
        withPath(path ?? ".") { url in
            let values = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]).sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            for value in values { let directory = (try? value.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true; emit("\(directory ? "\u{1B}[34m" : "")\(value.lastPathComponent)\(directory ? "/\u{1B}[0m" : "")\r\n") }
        }
    }

    private func changeDirectory(_ path: String) {
        withPath(path) { url in
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else { throw LocalTerminalError("Not a directory: \(path)") }
            workingDirectory = url.standardizedFileURL
        }
    }

    private func withPath(_ path: String?, action: (URL) throws -> Void) {
        guard let path, !path.isEmpty else { emit("A path is required.\r\n"); return }
        do { try action(try resolve(path)) } catch { emit("\(error.localizedDescription)\r\n") }
    }

    private func resolve(_ path: String) throws -> URL {
        let value = (path.hasPrefix("/") ? rootDirectory.appendingPathComponent(String(path.dropFirst())) : workingDirectory.appendingPathComponent(path)).standardizedFileURL
        guard value.path == rootDirectory.path || value.path.hasPrefix(rootDirectory.path + "/") else { throw LocalTerminalError("Paths outside Documents are not available.") }
        return value
    }

    private func split(_ value: String) -> [String] {
        var values = [String](), current = "", quote: Character?
        for character in value {
            if character == "\"" || character == "'" { if quote == character { quote = nil } else if quote == nil { quote = character } else { current.append(character) } }
            else if character.isWhitespace && quote == nil { if !current.isEmpty { values.append(current); current = "" } }
            else { current.append(character) }
        }
        if !current.isEmpty { values.append(current) }; return values
    }
}

private struct LocalTerminalError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

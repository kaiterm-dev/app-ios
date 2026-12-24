import Foundation
import SwiftUI
import Combine
import KaiTermShared

struct RunbooksScreen: View {
    @ObservedObject var settings: SettingsViewModel
    @StateObject private var runner: RunbookRunner

    init(settings: SettingsViewModel) {
        self.settings = settings
        _runner = StateObject(wrappedValue: RunbookRunner(settings: settings))
    }

    var body: some View {
        List {
            if runbooks.isEmpty {
                ContentUnavailableView("No runbooks", systemImage: "checklist", description: Text("Create a Fleet Runbook in Settings or download your synced workspace."))
                    .listRowBackground(Color.clear)
            }
            ForEach(runbooks, id: \.workspaceID) { runbook in
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(runbook.string("name").isEmpty ? "Unnamed runbook" : runbook.string("name")).fontWeight(.semibold)
                                Text("\(targetCount(runbook)) \(targetCount(runbook) == 1 ? "host" : "hosts") · \(runner.actions(for: runbook).count) \(runner.actions(for: runbook).count == 1 ? "action" : "actions")")
                                    .font(.caption).foregroundStyle(KaiTermPalette.secondaryText)
                            }
                            Spacer()
                            Button(runner.runningID == runbook.string("uuid") ? "Stop" : "Run") {
                                runner.runningID == runbook.string("uuid") ? runner.stop() : runner.run(runbook)
                            }
                            .disabled(runner.runningID != nil && runner.runningID != runbook.string("uuid"))
                        }
                        if let results = runner.runs[runbook.string("uuid")], !results.isEmpty {
                            RunbookResultsPanel(results: results)
                        }
                    }
                }
                .listRowBackground(KaiTermPalette.surfaceContainer)
            }
        }
        .scrollContentBackground(.hidden)
        .background(KaiTermPalette.background)
        .navigationTitle("Runbooks")
        .alert("Verify host key", isPresented: Binding(get: { runner.hostPrompt != nil }, set: { if !$0 { runner.resolveHost(false) } })) {
            Button("Cancel", role: .cancel) { runner.resolveHost(false) }
            Button("Connect") { runner.resolveHost(true) }
        } message: { Text(runner.hostPrompt ?? "") }
        .alert("Unsupported mobile SSH options", isPresented: Binding(get: { runner.optionsPrompt != nil }, set: { if !$0 { runner.dismissOptionsWarning() } })) {
            Button("Cancel", role: .cancel) { runner.resolveOptionsWarning(accepted: false) }
            Button("OK") { runner.resolveOptionsWarning(accepted: true) }
        } message: { Text(runner.optionsPrompt ?? "") }
        .onDisappear { runner.stop() }
    }

    private var runbooks: [[String: Any]] { settings.objects("runbooks").sorted { $0.string("name").localizedCaseInsensitiveCompare($1.string("name")) == .orderedAscending } }
    private func targetCount(_ runbook: [String: Any]) -> Int { runner.targets(for: runbook).count }
}

private enum RunbookStatus { case pending, running, passed, skipped, failed
    var color: Color {
        switch self {
        case .pending: KaiTermPalette.secondaryText
        case .running: KaiTermPalette.accent
        case .passed: KaiTermPalette.runbookPassed
        case .skipped: KaiTermPalette.runbookSkipped
        case .failed: KaiTermPalette.runbookFailed
        }
    }
}

private struct RunbookResult: Identifiable {
    let id: String
    let stepID: String
    let step: String
    let host: String
    var status: RunbookStatus
    var output = ""
}

private struct RunbookResultsPanel: View {
    let results: [RunbookResult]
    @Environment(\.kaiTermAccent) private var accent
    @State private var expanded = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(summary(results)).font(.caption).foregroundStyle(KaiTermPalette.secondaryText)
            ForEach(Array(Set(results.map(\.stepID))).sorted { left, right in
                (results.firstIndex { $0.stepID == left } ?? 0) < (results.firstIndex { $0.stepID == right } ?? 0)
            }, id: \.self) { stepID in
                let hosts = results.filter { $0.stepID == stepID }
                let status = aggregate(hosts)
                DisclosureGroup(isExpanded: binding(stepID)) {
                    VStack(spacing: 4) {
                        ForEach(hosts) { result in
                            DisclosureGroup(isExpanded: binding(result.id)) {
                                if !result.output.isEmpty {
                                    ScrollView {
                                        Text(runbookOutput(result.output)).font(.system(.caption, design: .monospaced))
                                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                    }
                                    .frame(maxHeight: 180).background(KaiTermPalette.background)
                                }
                            } label: { statusLabel(result.host, result.status) }
                            .font(.caption).padding(8)
                            .background(KaiTermPalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(KaiTermPalette.outline))
                        }
                    }.padding(.top, 4)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        statusLabel(hosts.first?.step ?? "Action", status)
                        Text(summary(hosts)).font(.caption).foregroundStyle(KaiTermPalette.secondaryText)
                    }
                }
                .font(.caption).padding(8)
                .background(KaiTermPalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(KaiTermPalette.outline))
            }
        }
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { expanded.contains(key) }, set: { if $0 { expanded.insert(key) } else { expanded.remove(key) } })
    }
    private func statusLabel(_ text: String, _ status: RunbookStatus) -> some View {
        HStack(spacing: 6) {
            Circle().fill(status == .running ? accent : status.color).frame(width: 8, height: 8)
            Text(text).fontWeight(.semibold).foregroundStyle(status == .running ? accent : status.color)
        }
    }
    private func names(_ rows: [RunbookResult]) -> [String] {
        rows.map { row in
            switch row.status {
            case .pending: "pending"
            case .running: "running"
            case .passed: "passed"
            case .skipped: "skipped"
            case .failed: "failed"
            }
        }
    }
    private func summary(_ rows: [RunbookResult]) -> String { WorkspaceBridgeFactory.shared.fleetSummary(statuses: names(rows)) }
    private func aggregate(_ rows: [RunbookResult]) -> RunbookStatus {
        switch WorkspaceBridgeFactory.shared.fleetAggregate(statuses: names(rows)) {
        case "failed": .failed
        case "skipped": .skipped
        case "passed": .passed
        case "running": .running
        default: .pending
        }
    }
}

private func runbookOutput(_ text: String) -> AttributedString {
    let pattern = "\u{001B}\\[([0-?]*)([ -/]*)([@-~])"
    let regex = try! NSRegularExpression(pattern: pattern)
    let value = text.replacingOccurrences(of: "\u{001B}\\][^\u{0007}]*(?:\u{0007}|\u{001B}\\\\)", with: "", options: .regularExpression) as NSString
    let colors: [Int: Color] = [30: Color(red: 16/255, green: 18/255, blue: 20/255), 31: Color(red: 1, green: 107/255, blue: 107/255),
        32: RunbookStatus.passed.color, 33: Color(red: 1, green: 209/255, blue: 102/255),
        34: Color(red: 122/255, green: 162/255, blue: 1), 35: Color(red: 209/255, green: 131/255, blue: 1),
        36: Color(red: 77/255, green: 212/255, blue: 212/255), 37: Color(red: 217/255, green: 222/255, blue: 228/255),
        90: Color(red: 116/255, green: 128/255, blue: 139/255), 91: Color(red: 1, green: 135/255, blue: 135/255),
        92: Color(red: 105/255, green: 240/255, blue: 174/255), 93: Color(red: 1, green: 224/255, blue: 138/255),
        94: Color(red: 155/255, green: 184/255, blue: 1), 95: Color(red: 224/255, green: 163/255, blue: 1),
        96: Color(red: 114/255, green: 239/255, blue: 221/255), 97: .white]
    var result = AttributedString(), offset = 0
    var color: Color = .primary
    var bold = false
    func append(_ range: NSRange) {
        var part = AttributedString(value.substring(with: range))
        part.foregroundColor = color
        if bold { part.inlinePresentationIntent = .stronglyEmphasized }
        result += part
    }
    for match in regex.matches(in: value as String, range: NSRange(location: 0, length: value.length)) {
        append(NSRange(location: offset, length: match.range.location - offset))
        let codes = value.substring(with: match.range(at: 3)) == "m"
            ? value.substring(with: match.range(at: 1)).split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 } : []
        for code in codes {
            if code == 0 { color = .primary; bold = false }
            else if code == 1 { bold = true }
            else if code == 22 { bold = false }
            else if code == 39 { color = .primary }
            else if let next = colors[code] { color = next }
        }
        offset = NSMaxRange(match.range)
    }
    append(NSRange(location: offset, length: value.length - offset))
    return result
}

/// Receives the shared engine's state on whatever thread it changes and hands it to the main actor.
private final class RunbookListener: NSObject, FleetListener, @unchecked Sendable {
    weak var runner: RunbookRunner?
    func onState(stateJson: String) {
        DispatchQueue.main.async { self.runner?.apply(stateJson) }
    }
}

/// One host of a run, done here (connect, run the action, close); the shared engine decides the order, statuses and skips.
private final class RunbookHostRunner: NSObject, FleetHostRunner, @unchecked Sendable {
    weak var runner: RunbookRunner?
    func run(connectionJson: String, actionJson: String, onConnected: @escaping () -> Void) async throws -> String {
        guard let runner else { throw RunbookError("The run was stopped.") }
        return await runner.runHost(connectionJson: connectionJson, actionJson: actionJson, onConnected: onConnected)
    }
    func cancel() { Task { @MainActor in self.runner?.abandonHost() } }
}

@MainActor
private final class RunbookRunner: ObservableObject {
    @Published var runningID: String?
    @Published var runs = [String: [RunbookResult]]()
    @Published var hostPrompt: String?
    @Published var optionsPrompt: String?
    private let settings: SettingsViewModel
    private let listener = RunbookListener()
    private let hostRunner = RunbookHostRunner()
    private let bridge: FleetBridge
    private var resultID = ""
    private var actionName = "Action"
    private var activeSession: SSHSession?
    private var hostResolver: ((Bool) -> Void)?
    private var pendingOptionsRunbook: [String: Any]?

    init(settings: SettingsViewModel) {
        self.settings = settings
        bridge = FleetBridge(listener: listener)
        listener.runner = self
        hostRunner.runner = self
    }

    func targets(for runbook: [String: Any]) -> [[String: Any]] { settings.runbookTargets(runbook) }

    func run(_ runbook: [String: Any]) {
        let warnings = targets(for: runbook).flatMap { (try? settings.resolveSSH($0, includeStartupActions: false))?.warnings ?? [] }
        if !warnings.isEmpty {
            optionsPrompt = "This runbook will ignore these desktop-only SSH options:\n\n\(Array(Set(warnings)).sorted().joined(separator: ", "))"
            pendingOptionsRunbook = runbook
            return
        }
        start(runbook)
    }

    private func start(_ runbook: [String: Any]) {
        guard runningID == nil else { return }
        resultID = runbook.string("uuid")
        actionName = actions(for: runbook).first.map { $0.string("name").isEmpty ? "Action" : $0.string("name") } ?? "Action"
        runningID = resultID
        runs[resultID] = []
        guard let text = try? JSONSerialization.data(withJSONObject: runbook), let json = String(data: text, encoding: .utf8) else { runningID = nil; return }
        do { try bridge.start(runbookJson: json, documentJson: settings.workspaceDocumentJSON(), runner: hostRunner) }
        catch { runningID = nil }
    }

    /// Shows the engine's state as rows: a Connection group and the action's group, one row per host.
    func apply(_ stateJson: String) {
        guard let data = stateJson.data(using: .utf8), let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        func rows(_ key: String, id: String, step: String) -> [RunbookResult] {
            (state[key] as? [[String: Any]] ?? []).enumerated().map { index, row in
                let status: RunbookStatus = switch row.string("status") {
                case "passed": .passed
                case "failed": .failed
                case "skipped": .skipped
                case "running": .running
                default: .pending
                }
                return RunbookResult(id: "\(id):\(index)", stepID: id, step: step, host: row.string("name"), status: status, output: row.string("details"))
            }
        }
        runs[resultID] = rows("connections", id: "connection", step: "Connection") + rows("actions", id: "action:0", step: actionName)
        if (state["busy"] as? Bool) != true { activeSession?.disconnect(); activeSession = nil; runningID = nil }
    }

    /// Connects to one host, runs the action there and closes: the result for the engine, as JSON text.
    func runHost(connectionJson: String, actionJson: String, onConnected: @escaping () -> Void) async -> String {
        guard let target = object(connectionJson), let action = object(actionJson) else { return bridge.notConnected(connectionError: "The runbook could not be read.") }
        if action.string("execution") == "local" { return bridge.localOnly() }
        let session: SSHSession
        do { session = try await connect(target) } catch { return bridge.notConnected(connectionError: error.localizedDescription) }
        defer { session.disconnect(); if activeSession === session { activeSession = nil } }
        onConnected()
        let commands = (settings.resolveActionCommands(SSHActionCommand.parse(action["commands"]), for: target) ?? [])
            .filter { !$0.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var partial = ""
        let response = await session.runActionForResult(name: actionName, commands: commands) { partial = String($0.suffix(8000)) }
        if response.exitCode == 0 && response.error.isEmpty { return bridge.passed(output: String(response.output.suffix(8000))) }
        return bridge.actionFailed(output: response.output.isEmpty ? partial : String(response.output.suffix(8000)),
                                   error: response.error.isEmpty ? "Command exited with code \(response.exitCode)." : response.error)
    }

    func abandonHost() { activeSession?.disconnect(); hostResolver?(false); hostResolver = nil; hostPrompt = nil }

    private func object(_ json: String) -> [String: Any]? {
        json.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    func dismissOptionsWarning() {
        optionsPrompt = nil
        pendingOptionsRunbook = nil
    }

    func resolveOptionsWarning(accepted: Bool) {
        let runbook = pendingOptionsRunbook
        optionsPrompt = nil
        pendingOptionsRunbook = nil
        if accepted, let runbook { start(runbook) }
    }

    func stop() { bridge.stop(); abandonHost() }
    func resolveHost(_ accepted: Bool) { let resolver = hostResolver; hostResolver = nil; hostPrompt = nil; resolver?(accepted) }

    private func connect(_ target: [String: Any]) async throws -> SSHSession {
        let configuration = try settings.resolveSSH(target, includeStartupActions: false)
        let session = SSHSession()
        activeSession = session
        return try await withCheckedThrowingContinuation { continuation in
            session.connect(configuration: configuration, verifyHostKey: { [weak self] host, port, fingerprint, resolve in
                let trusted = SSHHostTrustStore.shared.fingerprint(host: host, port: port)
                switch configuration.hostKeyDecision(host: host, port: port, fingerprint: fingerprint) {
                case .accept: resolve(true); return
                case .acceptAndRemember: SSHHostTrustStore.shared.trust(fingerprint, host: host, port: port); resolve(true); return
                case .refuse: resolve(false); return
                case .ask: break
                }
                self?.hostPrompt = "\(host)\n\(trusted == nil ? fingerprint : "WARNING: host key changed\nOld: \(trusted!)\nNew: \(fingerprint)")"
                self?.hostResolver = { accepted in
                    if accepted { SSHHostTrustStore.shared.trust(fingerprint, host: host, port: port) }
                    resolve(accepted)
                }
            }, completion: { result in
                switch result { case .success: continuation.resume(returning: session); case .failure(let error): continuation.resume(throwing: error) }
            })
        }
    }

    func actions(for runbook: [String: Any]) -> [[String: Any]] {
        let byUUID = settings.objects("ssh_actions").reduce(into: [String: [String: Any]]()) { result, action in
            let uuid = action.string("uuid")
            if !uuid.isEmpty { result[uuid] = action }
        }
        return [byUUID[runbook.string("action_uuid")]].compactMap { $0 }
    }
}

private struct RunbookError: LocalizedError { let message: String; init(_ message: String) { self.message = message }; var errorDescription: String? { message } }

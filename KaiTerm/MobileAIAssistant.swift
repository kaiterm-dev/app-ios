import KaiTermShared
import SwiftUI

private let maxTerminalSelectionLength = 30_000
private var environmentDiscoveryCommand: String { AiBridge.shared.environmentDiscoveryCommand }

private struct MobileAIMessage: Identifiable {
    let id = UUID()
    let role: String
    let text: String
}

private struct MobileAICommand: Identifiable {
    let proposal: AiCommandProposal
    var id: String { proposal.callId }
    var command: String { proposal.command }
    var explanation: String { proposal.explanation }
    var risk: String { proposal.risk }
}

private struct MobileAIMemory: Identifiable {
    let proposal: AiMemoryProposal
    var id: String { proposal.callId }
    var text: String { proposal.text }
    var reason: String { proposal.reason }
}

private struct MobileAICommandResult {
    let ok: Bool
    let output: String
}

struct MobileAIAssistant: View {
    let session: SSHSession
    let configuration: [String: Any]
    let connection: [String: Any]
    @ObservedObject var settings: SettingsViewModel
    let consumeTerminalSelection: () -> String
    let onShowTerminal: () -> Void

    @State private var messages: [MobileAIMessage] = []
    @State private var commands: [MobileAICommand] = []
    @State private var memories: [MobileAIMemory] = []
    @State private var input = ""
    @State private var busy = false
    @State private var thinking = false
    @State private var error = ""
    @State private var chatSession: AiChatSession?
    @State private var transport = AiURLSessionTransport()
    @State private var runningCommand: String?
    @State private var abortRequested = false
    @State private var currentRequestTask: Task<Void, Never>?
    @Environment(\.kaiTermAccent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("AI assistant · \(configuration.string("name").isEmpty ? "AI" : configuration.string("name"))").font(.headline)
                    Text(connection.string("name").isEmpty ? connection.string("host") : connection.string("name")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Show terminal", action: onShowTerminal).buttonStyle(.bordered)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(messages) { message in
                            Text(message.text)
                                .font(message.role == "context" ? .system(.caption, design: .monospaced) : .body)
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(message.role == "user" ? accent.opacity(0.16) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                        }
                        if thinking { thinkingRow }
                        ForEach(commands) { proposal in commandCard(proposal) }
                        ForEach(memories) { proposal in memoryCard(proposal) }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                }
                .onChange(of: messages.last?.id) { _, _ in scrollToBottom(proxy) }
                .onChange(of: thinking) { _, _ in scrollToBottom(proxy) }
                .onChange(of: commands.last?.id) { _, _ in scrollToBottom(proxy) }
                .onChange(of: memories.last?.id) { _, _ in scrollToBottom(proxy) }
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
            HStack(alignment: .bottom) {
                TextField("Ask what to inspect or change", text: $input, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .disabled(busy)
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(accent)
                .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.35)))
        }
        .padding(10)
        .background(KaiTermPalette.background)
        .task { await discoverEnvironment() }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        Task { @MainActor in
            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private var thinkingRow: some View {
        HStack {
            Text("Thinking…").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Stop") { currentRequestTask?.cancel(); chatSession?.stop() }.buttonStyle(.bordered).controlSize(.small)
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func commandCard(_ proposal: MobileAICommand) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(proposal.risk.replacingOccurrences(of: "_", with: " ").capitalized, systemImage: "terminal").font(.caption.bold())
            Text(proposal.command).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if !proposal.explanation.isEmpty { Text(proposal.explanation).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Skip") { commands.removeAll { $0.id == proposal.id }; decline(proposal) }.disabled(busy)
                Spacer()
                if runningCommand == proposal.id {
                    Button(abortRequested ? "Send Ctrl+C again" : "Abort") {
                        abortRequested = true
                        session.write([3])
                    }
                }
                Button(runningCommand == proposal.id ? "Running" : "Run") { run(proposal) }.buttonStyle(.borderedProminent).disabled(busy)
            }
        }
        .padding(8).background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func memoryCard(_ proposal: MobileAIMemory) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Remember for this connection", systemImage: "brain").font(.caption.bold())
            Text(proposal.text)
            if !proposal.reason.isEmpty { Text(proposal.reason).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Dismiss") { memories.removeAll { $0.id == proposal.id }; chatSession?.memoryResult(memory: proposal.proposal, saved: false) }
                Spacer()
                Button("Save") {
                    let saved = settings.saveAIMemory(connectionUUID: connection.string("uuid"), text: proposal.text)
                    chatSession?.memoryResult(memory: proposal.proposal, saved: saved)
                    memories.removeAll { $0.id == proposal.id }
                    messages.append(MobileAIMessage(role: "system", text: saved ? "Connection memory saved." : "Connection memory could not be saved."))
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(8).background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func send() {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        input = ""
        messages.append(MobileAIMessage(role: "user", text: prompt))
        let selection = captureTerminalSelection(consumeTerminalSelection())
        if !selection.text.isEmpty {
            messages.append(MobileAIMessage(role: "context", text: selection.truncated
                ? "Terminal selection included · last \(selection.includedLength) of \(selection.totalLength) characters"
                : "Terminal selection included · \(selection.includedLength) characters"))
        }
        turn { try await $0.chat(message: prompt, terminalSelection: selection.text) }
    }

    private func decline(_ proposal: MobileAICommand) {
        turn { try await $0.declineCommand(proposal: proposal.proposal) }
    }

    /// One round trip with the shared chat session (the same one Android and the desktop run): its answer, proposals and any error.
    private func turn(_ block: @escaping (AiChatSession) async throws -> AiTurnResult) {
        guard let chat = chatSession else { error = "The AI assistant is not ready yet."; return }
        busy = true
        thinking = true
        error = ""
        currentRequestTask = Task {
            do {
                let result = try await block(chat)
                messages.append(MobileAIMessage(role: "assistant", text: result.text.isEmpty ? "Review the proposal below." : result.text))
                commands.append(contentsOf: result.commands.map(MobileAICommand.init))
                memories.append(contentsOf: result.memories.map(MobileAIMemory.init))
            } catch { self.error = Task.isCancelled ? "Stopped by user." : error.localizedDescription }
            busy = false
            thinking = false
            currentRequestTask = nil
        }
    }

    private func run(_ proposal: MobileAICommand) {
        busy = true
        error = ""
        runningCommand = proposal.id
        abortRequested = false
        Task {
            let result = await execute(proposal.command, allowLongRunning: true)
            let aborted = abortRequested
            commands.removeAll { $0.id == proposal.id }
            runningCommand = nil
            busy = false
            turn { try await $0.submitCommandResult(proposal: proposal.proposal, output: result.output, ok: result.ok, aborted: aborted) }
        }
    }

    private func discoverEnvironment() async {
        guard chatSession == nil else { return }
        busy = true
        error = ""
        messages = [MobileAIMessage(role: "system", text: "Discovering remote environment...")]
        let discovery = await execute(environmentDiscoveryCommand, hideOutput: true)
        messages = [MobileAIMessage(role: "system", text: discovery.ok ? "Discovery complete." : "Discovery did not complete.")]
        do {
            chatSession = try AiBridge.shared.createSession(
                configurationJson: jsonText(configuration), apiKey: try settings.aiAPIKey(for: configuration), connectionJson: jsonText(connection),
                discoveryOutput: discovery.output, discoveryOk: discovery.ok, transport: transport)
        } catch { self.error = error.localizedDescription }
        busy = false
    }

    private func jsonText(_ value: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private func execute(_ command: String, hideOutput: Bool = false, allowLongRunning: Bool = false) async -> MobileAICommandResult {
        let capture = AiBridge.shared.captureCommand(command: command, id: UUID().uuidString.replacingOccurrences(of: "-", with: ""))
        let baseline = session.transcriptMark()
        if hideOutput { session.hideOutputBetween(start: capture.startMarker, end: capture.endPrefix) }
        let input = "\(capture.line)\r"
        session.hideNextInputEcho(input, until: capture.startMarker)
        session.writeSystemCommand(Array(input.utf8))
        let deadline = Date().addingTimeInterval(120)
        var outcome: AiCommandOutcome?
        while outcome == nil && !Task.isCancelled && !session.isWaitingForReconnect && (allowLongRunning || Date() < deadline) {
            try? await Task.sleep(for: .milliseconds(150))
            outcome = capture.result(terminalOutput: session.transcript(since: baseline))
        }
        if hideOutput { session.stopHidingOutput() }
        if let outcome { return MobileAICommandResult(ok: outcome.ok, output: outcome.output) }
        return MobileAICommandResult(ok: false, output: capture.partial(terminalOutput: session.transcript(since: baseline)))
    }
}

private struct TerminalSelection {
    let text: String
    let includedLength: Int
    let totalLength: Int
    let truncated: Bool
}

private func captureTerminalSelection(_ value: String) -> TerminalSelection {
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return TerminalSelection(text: "", includedLength: 0, totalLength: 0, truncated: false)
    }
    let marker = "[Earlier terminal selection omitted]\n"
    let truncated = value.count > maxTerminalSelectionLength
    let includedLength = truncated ? maxTerminalSelectionLength - marker.count : value.count
    return TerminalSelection(
        text: truncated ? marker + String(value.suffix(includedLength)) : value,
        includedLength: includedLength,
        totalLength: value.count,
        truncated: truncated
    )
}

/// AI provider HTTP over URLSession, for the shared chat session. Failures carry the same readable messages as the other apps.
final class AiURLSessionTransport: NSObject, AiTextTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var stopRequested = false

    func post(url: String, headers: [String: String], body: String, timeoutMs: Int32, providerName: String) async throws -> String {
        guard let target = URL(string: url) else { throw AiTransportError("The \(providerName) address is invalid.") }
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        request.timeoutInterval = Double(timeoutMs) / 1000
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.httpBody = Data(body.utf8)
        lock.withLock { stopRequested = false }
        return try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.dataTask(with: request) { [self] data, response, error in
                lock.withLock { task = nil }
                if let error = error as? URLError {
                    if error.code == .cancelled, lock.withLock({ stopRequested }) { continuation.resume(throwing: AiTransportError("Stopped by user.")) }
                    else if error.code == .timedOut { continuation.resume(throwing: AiTransportError("The \(providerName) request timed out.")) }
                    else { continuation.resume(throwing: AiTransportError("Could not complete the \(providerName) request: \(error.localizedDescription)")) }
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                guard (200...299).contains(status) else {
                    continuation.resume(throwing: AiTransportError(AiBridge.shared.responseError(body: text, fallback: "\(providerName) request failed with status \(status).")))
                    return
                }
                continuation.resume(returning: text)
            }
            lock.withLock { self.task = task }
            task.resume()
        }
    }

    func cancel() {
        lock.withLock { stopRequested = true; task?.cancel() }
    }
}

private struct AiTransportError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

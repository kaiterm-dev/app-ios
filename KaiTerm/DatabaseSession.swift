import Foundation
import KaiTermShared

func databaseErrorDescription(_ error: Error) -> String {
    return error.localizedDescription
}

struct DatabaseRuntimeConfiguration {
    let host: String
    let port: Int
    let username: String
    let password: String
    let database: String
    let tlsMode: String
    let certificate: String
    let timeoutSeconds: Int
    let actions: [[String: Any]]
    let sshConfiguration: SSHRuntimeConfiguration?
}

final class DatabaseSession: ManagedTerminalIO {
    var onOutput: (([UInt8]) -> Void)?
    var onDisconnected: (() -> Void)?
    var onReconnected: (() -> Void)?
    var onCloseRequested: (() -> Void)?
    var onSourceRequested: (() -> Void)?
    var onTeeRequested: (() -> Void)?
    var hasPersistentSession: Bool { false }
    var isWaitingForReconnect: Bool { lock.withLock { waitingForReconnect } }

    private let configuration: DatabaseRuntimeConfiguration
    private let worker = DispatchQueue(label: "dev.kaiterm.mysql")
    private let lock = NSLock()
    private var connection: AppleDatabaseConnection?
    private var transcript = Data()
    private var line = ""
    private var pending = ""
    private var cursor = 0
    private var delimiter = ";"
    private var database: String
    private var warnings = false
    private var history = [String]()
    private var historyIndex = 0
    private var waitingForReconnect = false
    private var stopped = false
    private var busy = false
    private var keepalive: DispatchSourceTimer?
    private var tee: FileHandle?

    private let verifyHostKey: ((String, Int, String, @escaping (Bool) -> Void) -> Void)?
    private var forward: DatabaseSSHForward?

    init(configuration: DatabaseRuntimeConfiguration, verifyHostKey: ((String, Int, String, @escaping (Bool) -> Void) -> Void)? = nil) {
        self.configuration = configuration
        self.verifyHostKey = verifyHostKey
        database = configuration.database
    }

    func connect(completion: @escaping (Result<Void, Error>) -> Void) {
        worker.async { [weak self] in
            guard let self else { return }
            do {
                if let ssh = self.configuration.sshConfiguration {
                    guard let verifyHostKey = self.verifyHostKey else { throw DatabaseSessionError("SSH host verification is unavailable.") }
                    self.forward = try SSHSession().startDatabaseForward(configuration: ssh, targetHost: self.configuration.host, targetPort: self.configuration.port, verifyHostKey: verifyHostKey)
                }
                let connection = try self.openConnection()
                self.lock.withLock { self.connection = connection; self.stopped = false; self.waitingForReconnect = false }
                self.startKeepalive()
                self.emit("Welcome to the KaiTerm MySQL monitor.\r\nCommands end with ;, \\g, or \\G. Type help; for help.\r\n")
                self.prompt()
                DispatchQueue.main.async { completion(.success(())); self.onReconnected?() }
            } catch {
                self.forward?.close(); self.forward = nil
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func write(_ bytes: [UInt8]) {
        if isWaitingForReconnect {
            if bytes == [27] { DispatchQueue.main.async { [weak self] in self?.onCloseRequested?() } }
            else if bytes == [10] || bytes == [13] { connect { _ in } }
            return
        }
        if bytes == [3], lock.withLock({ busy }) {
            lock.withLock { connection }?.interrupt()
            return
        }
        if bytes == [4], !lock.withLock({ busy }) {
            worker.async { [weak self] in
                guard let self, self.line.isEmpty, self.pending.isEmpty else { return }
                self.reconnect("Connection closed")
            }
            return
        }
        worker.async { [weak self] in self?.receive(String(decoding: bytes, as: UTF8.self)) }
    }

    func resize(columns: Int, rows: Int) {}
    func disconnect() {
        keepalive?.cancel(); keepalive = nil
        let connection = lock.withLock { () -> AppleDatabaseConnection? in stopped = true; let value = self.connection; self.connection = nil; return value }
        connection?.interrupt()
        if let connection { worker.async { connection.close() } }
        forward?.close(); forward = nil
        try? tee?.close(); tee = nil
    }
    func terminatePersistentSession() { disconnect() }
    func claimStartupActionPrompt() -> Bool { false }
    func transcriptSnapshot() -> String { lock.withLock { String(decoding: transcript, as: UTF8.self) } }
    func runAction(name: String, commands: [SSHActionCommand]) {
        worker.async { [weak self] in
            for command in commands where !command.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard self?.execute(command.command) == true else { break }
            }
            self?.prompt()
        }
    }

    private func openConnection() throws -> AppleDatabaseConnection {
        try AppleDatabaseConnection.companion.connect(
            host: forward == nil ? configuration.host : "127.0.0.1",
            port: Int32(forward?.port ?? configuration.port),
            username: configuration.username,
            password: configuration.password,
            database: configuration.database,
            tlsMode: configuration.tlsMode,
            certificate: configuration.certificate,
            timeoutSeconds: Int32(configuration.timeoutSeconds)
        )
    }

    private func receive(_ input: String) {
        switch input {
        case "\u{03}": line = ""; pending = ""; cursor = 0; emit("^C\r\n"); prompt(); return
        case "\u{0C}": emit("\u{1B}[2J\u{1B}[H"); redraw(); return
        case "\u{1B}[A", "\u{1B}OA": if historyIndex > 0 { historyIndex -= 1; replace(history[historyIndex]) }; return
        case "\u{1B}[B", "\u{1B}OB": if historyIndex < history.count { historyIndex += 1; replace(historyIndex < history.count ? history[historyIndex] : "") }; return
        case "\u{1B}[D", "\u{1B}OD": cursor = max(0, cursor - 1); redraw(); return
        case "\u{1B}[C", "\u{1B}OC": cursor = min(line.count, cursor + 1); redraw(); return
        case "\u{1B}[H", "\u{1B}OH", "\u{1B}[1~", "\u{1B}[7~": cursor = 0; redraw(); return
        case "\u{1B}[F", "\u{1B}OF", "\u{1B}[4~", "\u{1B}[8~": cursor = line.count; redraw(); return
        case "\u{1B}[3~": if cursor < line.count { line.remove(at: line.index(line.startIndex, offsetBy: cursor)); redraw() }; return
        default: break
        }
        if input.hasPrefix("\u{1B}") { return }
        for character in input.replacingOccurrences(of: "\r\n", with: "\n") {
            if character == "\r" || character == "\n" { submit() }
            else if character == "\u{7F}" || character == "\u{08}" {
                if cursor > 0 { cursor -= 1; line.remove(at: line.index(line.startIndex, offsetBy: cursor)); redraw() }
            } else if character >= " " {
                line.insert(character, at: line.index(line.startIndex, offsetBy: cursor)); cursor += 1; redraw()
            }
        }
    }

    private func submit() {
        let text = (pending + line).trimmingCharacters(in: .whitespacesAndNewlines)
        line = ""; cursor = 0; emit("\r\n")
        if text == "\\W" { pending = ""; warnings = true; prompt(); return }
        if text == "\\w" { pending = ""; warnings = false; prompt(); return }
        if text.lowercased().hasPrefix("source") || text.hasPrefix("\\.") { pending = ""; DispatchQueue.main.async { [weak self] in self?.onSourceRequested?() }; return }
        if text.lowercased().hasPrefix("tee") || text.hasPrefix("\\T") { pending = ""; DispatchQueue.main.async { [weak self] in self?.onTeeRequested?() }; return }
        if text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ";")) == "notee" || text == "\\t" { pending = ""; try? tee?.close(); tee = nil; prompt(); return }
        switch text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ";")) {
        case "": pending = ""
        case "exit", "quit", "\\q": reconnect("Connection closed"); return
        case "clear", "\\c": pending = ""
        case "help", "\\h", "\\?": pending = ""; emit("delimiter, source (\\.), warnings (\\W), nowarning (\\w), use (\\u), status (\\s), tee (\\T), notee (\\t), connect (\\r), quit. Ctrl+C interrupts.\r\n")
        case "warnings": pending = ""; warnings = true
        case "nowarning": pending = ""; warnings = false
        case "status", "\\s": pending = ""; _ = execute("SELECT CONNECTION_ID() AS Connection, DATABASE() AS Database, CURRENT_USER() AS Current_user, VERSION() AS Server_version")
        case "connect", "\\r": reconnect("Connection closed"); return
        default:
            if text.lowercased().hasPrefix("delimiter ") { delimiter = String(text.dropFirst(10)).trimmingCharacters(in: .whitespaces); pending = "" }
            else if text.lowercased().hasPrefix("use ") || text.lowercased().hasPrefix("\\u ") {
                pending = ""
                let name = String(text.drop(while: { !$0.isWhitespace })).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ";`")))
                if execute("USE `\(name.replacingOccurrences(of: "`", with: "``"))`") { database = name }
            }
            else if let terminator = statementTerminator(text) {
                pending = ""; history.append(text); historyIndex = history.count
                let vertical = terminator.hasPrefix("\\G")
                let sql = String(text.dropLast(terminator.count))
                _ = execute(sql, vertical: vertical)
            } else { pending = text + "\n" }
        }
        if !lock.withLock({ stopped }) { prompt() }
    }

    private func statementTerminator(_ text: String) -> String? {
        ["\\G\(delimiter)", "\\g\(delimiter)", "\\G", "\\g", delimiter].first { !$0.isEmpty && text.hasSuffix($0) }
    }

    @discardableResult private func execute(_ sql: String, vertical: Bool = false) -> Bool {
        guard let connection = lock.withLock({ self.connection }) else { reconnect("Connection closed"); return false }
        lock.withLock { busy = true }
        defer { lock.withLock { busy = false } }
        var started = Date()
        do {
            let results = try connection.execute(sql: sql)
            for index in 0..<Int(results.count) {
                let result = results.get(index: Int32(index))
                let elapsed = String(format: "%.2f", Date().timeIntervalSince(started))
                if result.columnCount == 0 {
                    emit("Query OK, \(result.affectedRows) rows affected (\(elapsed) sec)\r\n")
                    if result.insertId != 0 { emit("Generated key: \(result.insertId)\r\n") }
                }
                else { emit(result.format(vertical: vertical, elapsed: elapsed)) }
                started = Date()
            }
            if warnings && !sql.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("show warnings") { _ = execute("SHOW WARNINGS") }
            return true
        } catch {
            emit("\(databaseErrorDescription(error))\r\n")
            if (try? connection.ping()) == nil { reconnect("Connection lost") }
            return false
        }
    }

    private func replace(_ value: String) { pending = ""; line = value.replacingOccurrences(of: "\n", with: " "); cursor = line.count; redraw() }
    private func promptText() -> String { pending.isEmpty ? (database.isEmpty ? "mysql> " : "mysql [\(database)]> ") : "    -> " }
    private func prompt() { emit(promptText()) }
    private func redraw() { emit("\r\u{1B}[2K\(promptText())\(line)" + (cursor < line.count ? "\u{1B}[\(line.count - cursor)D" : ""), transcript: false) }
    private func reconnect(_ status: String) {
        keepalive?.cancel(); keepalive = nil
        guard let resources = lock.withLock({ () -> (AppleDatabaseConnection?, DatabaseSSHForward?)? in
            guard !waitingForReconnect else { return nil }
            waitingForReconnect = true; stopped = true
            let resources = (connection, forward); connection = nil; forward = nil
            return resources
        }) else { return }
        if let connection = resources.0 { connection.close() }
        resources.1?.close()
        emit("\r\n\u{1B}[33m-------------------------------------------\u{1B}[0m\r\n\u{1B}[33m \(status)\u{1B}[0m\r\n\u{1B}[33m Enter: restart        Esc: close terminal\u{1B}[0m\r\n\u{1B}[33m-------------------------------------------\u{1B}[0m\r\n")
        DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
    }
    private func emit(_ text: String, transcript shouldStore: Bool = true) {
        let bytes = Array(text.utf8)
        if shouldStore {
            lock.withLock { transcript.append(contentsOf: bytes); if transcript.count > 200_000 { transcript.removeFirst(transcript.count - 200_000) } }
            do { try tee?.write(contentsOf: bytes) } catch { try? tee?.close(); tee = nil }
        }
        DispatchQueue.main.async { [weak self] in self?.onOutput?(bytes) }
    }

    func runSource(_ source: String) {
        guard source.utf8.count <= 32 * 1024 * 1024 else { emit("ERROR: SQL source files cannot exceed 32 MB.\r\n"); prompt(); return }
        worker.async { [weak self] in
            guard let self else { return }
            for sourceLine in source.split(separator: "\n", omittingEmptySubsequences: false) where !self.lock.withLock({ self.stopped }) {
                self.line = String(sourceLine); self.submit()
            }
            if !self.pending.isEmpty { self.emit("ERROR: Incomplete statement at end of source file.\r\n") }
        }
    }

    func startTee(_ url: URL) {
        worker.async { [weak self] in
            guard let self else { return }
            try? self.tee?.close()
            self.tee = try? FileHandle(forWritingTo: url)
            try? self.tee?.truncate(atOffset: 0)
            self.prompt()
        }
    }

    private func startKeepalive() {
        keepalive?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: worker)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler { [weak self] in
            guard let self, !self.lock.withLock({ self.busy || self.waitingForReconnect }), let connection = self.lock.withLock({ self.connection }) else { return }
            do { try connection.ping() } catch { self.reconnect("Connection lost") }
        }
        keepalive = timer
        timer.resume()
    }
}

private struct DatabaseSessionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

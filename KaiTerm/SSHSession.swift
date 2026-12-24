import Darwin
import Foundation
import KaiTermShared
import LibSSH2

final class SSHSession: ManagedTerminalIO {
    var onOutput: (([UInt8]) -> Void)?
    var onDisconnected: (() -> Void)?
    var onReconnected: (() -> Void)?
    /// The "Retain terminal history on reconnect" setting, read each time the connection is restarted.
    var retainsHistoryOnReconnect: () -> Bool = { false }
    var onCloseRequested: (() -> Void)?

    private let worker = DispatchQueue(label: "dev.kaiterm.ssh")
    private let pendingLock = NSLock()
    private var pendingWrites: [[UInt8]] = []
    private var pendingRemoteActions: [SSHStartupAction] = []
    private var resolvedHostAddress = ""
    private var pendingSize: (columns: Int, rows: Int)?
    private var shouldStop = false
    private var waitingForReconnect = false
    private var probeRequested = false
    private var startupActionPromptClaimed = false
    private var reconnectConfiguration: SSHRuntimeConfiguration?
    private var reconnectConfigurationProvider: (@MainActor () throws -> SSHRuntimeConfiguration)?
    private var reconnectVerifier: ((String, Int, String, @escaping (Bool) -> Void) -> Void)?
    private var transcript = Data()
    private var transcriptDropped = 0
    private var hiddenOutput = HiddenOutputState()
    // The prompt-driven action engine shared with Android and the desktop app. It is only touched under pendingLock, and the
    // commands, timers and messages it produces are collected here for the read loop to carry out.
    private var actionRunner: ActionRunner?
    private var actionWrites: [String] = []
    private var actionTasks: [(due: Date, task: () -> Void)] = []
    private var actionMessages: [String] = []
    private var actionResult: (continuation: CheckedContinuation<ActionRunResult, Never>, buffer: String, progress: ((String) -> Void)?)?

    func connect(
        configuration: SSHRuntimeConfiguration,
        verifyHostKey: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        pendingLock.withLock {
            reconnectConfiguration = configuration
            reconnectVerifier = verifyHostKey
        }
        worker.async { [weak self] in
            guard let self else { return }
            do {
                try self.run(
                    configuration: configuration,
                    verifyHostKey: verifyHostKey,
                    connected: { DispatchQueue.main.async { completion(.success(())) } }
                )
                self.connectionEnded()
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func setReconnectConfigurationProvider(_ provider: @escaping @MainActor () throws -> SSHRuntimeConfiguration) {
        pendingLock.withLock { reconnectConfigurationProvider = provider }
    }

    func connectSFTP(
        configuration: SSHRuntimeConfiguration,
        verifyHostKey: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void,
        completion: @escaping (Result<SFTPConnection, Error>) -> Void
    ) {
        // The caller keeps no reference, so the block holds the session until it has called completion.
        worker.async { [self] in
            do { let connection = try self.openSFTP(configuration: configuration, verifyHostKey: verifyHostKey); DispatchQueue.main.async { completion(.success(connection)) } }
            catch { DispatchQueue.main.async { completion(.failure(error)) } }
        }
    }

    func write(_ bytes: [UInt8]) {
        let action = pendingLock.withLock { () -> ReconnectInputAction in
            guard waitingForReconnect else { return .none }
            if bytes.contains(27) { return .close }
            if bytes.contains(10) || bytes.contains(13) {
                waitingForReconnect = false
                shouldStop = false
                return .reconnect
            }
            return .none
        }
        if action == .close {
            DispatchQueue.main.async { [weak self] in self?.onCloseRequested?() }
            return
        }
        if action == .reconnect {
            reconnectNow()
            return
        }
        // While a hidden system command (e.g. AI environment discovery) is in flight, defer
        // rather than send this, otherwise a command the user types concurrently can have its
        // output land inside the hidden window and get silently discarded by visibleOutput().
        pendingLock.withLock {
            if hiddenOutput.start.isEmpty {
                pendingWrites.append(bytes)
            } else {
                hiddenOutput.deferredUserInput.append(contentsOf: bytes)
            }
        }
    }

    func writeSystemCommand(_ bytes: [UInt8]) {
        pendingLock.withLock { pendingWrites.append(bytes) }
    }

    struct ActionRunResult {
        let exitCode: Int
        let output: String
        let failedCommand: String
        let error: String
    }

    /// Runs a saved action and waits for it: the shared action engine sends each command, waits for the prompt, checks the exit
    /// status, answers password prompts, and stops at the first failure. [progress] gets the output as it arrives.
    func runActionForResult(name: String, commands: [SSHActionCommand], progress: ((String) -> Void)? = nil) async -> ActionRunResult {
        await withCheckedContinuation { continuation in
            pendingLock.withLock {
                actionResult = (continuation, "", progress)
                pendingRemoteActions.append(SSHStartupAction(name: name, commands: expandResolvedHost(commands)))
            }
        }
    }

    func runAction(name: String, commands: [SSHActionCommand]) {
        pendingLock.withLock {
            pendingRemoteActions.append(SSHStartupAction(name: name, commands: expandResolvedHost(commands)))
        }
    }

    private func expandResolvedHost(_ commands: [SSHActionCommand]) -> [SSHActionCommand] {
        commands.map { SSHActionCommand(command: $0.command.replacingOccurrences(of: "{host_rslv}", with: resolvedHostAddress), mode: $0.mode) }
    }

    func claimStartupActionPrompt() -> Bool {
        pendingLock.withLock {
            guard !startupActionPromptClaimed else { return false }
            startupActionPromptClaimed = true
            return true
        }
    }

    func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        pendingLock.withLock { pendingSize = (columns, rows) }
    }

    func disconnect() {
        pendingLock.withLock { shouldStop = true }
    }

    /// Asks the read loop to send a keepalive now. A dead connection ends the loop and shows the usual reconnect prompt.
    func probeConnection() {
        pendingLock.withLock { probeRequested = true }
    }

    var hasPersistentSession: Bool {
        pendingLock.withLock { reconnectConfiguration?.persistence == "tmux" || reconnectConfiguration?.persistence == "screen" }
    }

    var isWaitingForReconnect: Bool {
        pendingLock.withLock { waitingForReconnect }
    }

    func terminatePersistentSession() {
        // While the reconnect prompt is shown, the Return that ends the stop command would be read as "restart".
        guard !isWaitingForReconnect else { return }
        guard let configuration = pendingLock.withLock({ reconnectConfiguration }), !configuration.persistenceName.isEmpty else { return }
        guard let stop = WorkspaceBridgeFactory.shared.persistenceStop(tool: configuration.persistence, name: configuration.persistenceName) else { return }
        write(Array((stop + "\r").utf8))
    }

    private func reconnectNow() {
        guard let verifier = pendingLock.withLock({ reconnectVerifier }) else { return }
        let provider = pendingLock.withLock { reconnectConfigurationProvider }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            do {
                let configuration = try provider?() ?? self.pendingLock.withLock {
                    guard let configuration = self.reconnectConfiguration else {
                        throw SSHError("The connection settings could not be loaded.")
                    }
                    return configuration
                }
                self.pendingLock.withLock { self.reconnectConfiguration = configuration }
                self.worker.async { [weak self] in
                    guard let self else { return }
                    do {
                        try self.run(configuration: configuration, verifyHostKey: verifier, connected: {
                            DispatchQueue.main.async { [weak self] in
                                self?.clearHistoryUnlessRetained()
                                self?.onReconnected?()
                            }
                        })
                        self.connectionEnded()
                    } catch {
                        self.showReconnectMessage("Reconnect failed: \(error.localizedDescription)")
                    }
                }
            } catch {
                self.showReconnectMessage("Reconnect failed: \(error.localizedDescription)")
            }
        }
    }

    private func clearHistoryUnlessRetained() {
        guard !retainsHistoryOnReconnect() else { return }
        pendingLock.withLock { transcriptDropped += transcript.count; transcript.removeAll() }
        onOutput?(Array("\u{001B}[2J\u{001B}[3J\u{001B}[H".utf8))
    }

    private func connectionEnded() {
        let stopped = pendingLock.withLock { shouldStop }
        if !stopped { showReconnectMessage("Connection closed") }
    }

    private func showReconnectMessage(_ status: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let text = "\r\n\u{001B}[33m-------------------------------------------\u{001B}[0m\r\n\u{001B}[33m \(status) at \(formatter.string(from: Date()))\u{001B}[0m\r\n\u{001B}[33m Enter: restart        Esc: close terminal\u{001B}[0m\r\n\u{001B}[33m-------------------------------------------\u{001B}[0m\r\n"
        let output = Array(text.utf8)
        pendingLock.withLock {
            waitingForReconnect = true
            appendTranscript(output)
        }
        DispatchQueue.main.async { [weak self] in
            self?.onOutput?(output)
            self?.onDisconnected?()
        }
    }

    private enum ReconnectInputAction { case none, reconnect, close }

    func transcriptSnapshot() -> String {
        pendingLock.withLock { String(decoding: transcript, as: UTF8.self) }
    }

    /// A position in everything this session has output so far. It stays valid after older output is trimmed.
    func transcriptMark() -> Int {
        pendingLock.withLock { transcriptDropped + transcript.count }
    }

    /// The output received since `mark`, or the part of it that is still kept.
    func transcript(since mark: Int) -> String {
        pendingLock.withLock { String(decoding: transcript.dropFirst(max(0, min(mark - transcriptDropped, transcript.count))), as: UTF8.self) }
    }

    /// Appends to the transcript and keeps its most recent 200,000 bytes. Call with `pendingLock` held.
    private func appendTranscript(_ bytes: [UInt8]) {
        transcript.append(contentsOf: bytes)
        if transcript.count > 200_000 {
            let dropped = transcript.count - 200_000
            transcript.removeFirst(dropped)
            transcriptDropped += dropped
        }
    }

    func hideOutputBetween(start: String, end: String) {
        pendingLock.withLock {
            hiddenOutput.start = start
            hiddenOutput.end = end
            hiddenOutput.buffer = ""
            hiddenOutput.hiding = false
        }
    }

    func stopHidingOutput() {
        pendingLock.withLock { clearHiding() }
    }

    private func clearHiding() {
        hiddenOutput.start = ""
        hiddenOutput.end = ""
        hiddenOutput.buffer = ""
        hiddenOutput.hiding = false
        if !hiddenOutput.deferredUserInput.isEmpty {
            pendingWrites.append(hiddenOutput.deferredUserInput)
            hiddenOutput.deferredUserInput.removeAll()
        }
    }

    private func run(
        configuration: SSHRuntimeConfiguration,
        verifyHostKey: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void,
        connected: @escaping () -> Void
    ) throws {
        guard libssh2_init(0) == 0 else {
            throw SSHError("Could not initialize libssh2.")
        }
        defer { libssh2_exit() }

        let resolvedHost = configuration.proxyJump == nil
            ? try resolveProbedHost(hosts: configuration.hosts, port: configuration.port, enabled: configuration.probeConnectionPort, timeoutSeconds: configuration.probeTimeoutSeconds)
            : configuration.host
        pendingLock.withLock { resolvedHostAddress = resolveHostAddress(resolvedHost) }
        let proxy = try configuration.proxyJump.map {
            try setupProxy(targetHost: resolvedHost, targetPort: configuration.port, configuration: $0, probeEnabled: configuration.probeConnectionPort, probeTimeoutSeconds: configuration.probeTimeoutSeconds, verifyHostKey: verifyHostKey)
        }
        let socketDescriptor = try proxy?.targetDescriptor ?? connectSocket(host: resolvedHost, port: String(configuration.port))
        defer { if proxy == nil { Darwin.close(socketDescriptor) } }
        defer { proxy?.close() }

        guard let session = libssh2_session_init_ex(nil, nil, nil, nil) else {
            throw SSHError("Could not create an SSH session.")
        }
        defer {
            libssh2_session_disconnect_ex(session, SSH_DISCONNECT_BY_APPLICATION, "KaiTerm disconnected", "")
            libssh2_session_free(session)
        }

        libssh2_session_set_blocking(session, 1)
        libssh2_session_set_timeout(session, configuration.timeoutSeconds * 1_000)
        guard libssh2_session_flag(session, LIBSSH2_FLAG_COMPRESS, configuration.compression ? 1 : 0) == 0 else {
            throw sessionError(session, fallback: "Could not configure SSH compression.")
        }
        for (method, preference) in configuration.methodPreferences {
            let result = preference.withCString { libssh2_session_method_pref(session, method, $0) }
            guard result == 0 else { throw sessionError(session, fallback: "The configured SSH algorithms are not supported.") }
        }
        guard libssh2_session_handshake(session, socketDescriptor) == 0 else {
            throw sessionError(session, fallback: "Could not complete the SSH handshake.")
        }

        let fingerprint = try hostFingerprint(session)
        guard verifyFingerprint(host: resolvedHost, port: configuration.port, fingerprint: fingerprint, using: verifyHostKey) else {
            throw SSHError("The host key was not accepted.")
        }

        try authenticate(session, username: configuration.username, password: configuration.password, privateKey: configuration.privateKey,
            keyPassphrase: configuration.keyPassphrase, forceSelectedAuthentication: configuration.forceSelectedAuthentication)

        guard let channel = "session".withCString({ typePointer in
            libssh2_channel_open_ex(session, typePointer, 7, 2 * 1024 * 1024, 32_768, nil, 0)
        }) else {
            throw sessionError(session, fallback: "Could not open the SSH channel.")
        }
        defer {
            libssh2_channel_send_eof(channel)
            libssh2_channel_close(channel)
            libssh2_channel_free(channel)
        }

        let ptyResult = "xterm-256color".withCString { terminalPointer in
            libssh2_channel_request_pty_ex(channel, terminalPointer, 14, nil, 0, 80, 24, 0, 0)
        }
        guard ptyResult == 0 else {
            throw sessionError(session, fallback: "Could not request a remote terminal.")
        }
        let persistenceCommand: String? = switch configuration.persistence {
        case "tmux", "screen": WorkspaceBridgeFactory.shared.persistenceStart(tool: configuration.persistence, name: configuration.persistenceName)
        default: nil
        }
        let startupResult = if let persistenceCommand {
            persistenceCommand.withCString { commandPointer in
                libssh2_channel_process_startup(channel, "exec", 4, commandPointer, UInt32(persistenceCommand.utf8.count))
            }
        } else {
            libssh2_channel_process_startup(channel, "shell", 5, nil, 0)
        }
        guard startupResult == 0 else {
            throw sessionError(session, fallback: "Could not start the remote terminal.")
        }

        libssh2_keepalive_config(session, 1, UInt32(configuration.keepaliveSeconds))

        libssh2_session_set_blocking(session, 0)
        connected()
        readLoop(
            session: session,
            channel: channel,
            keepaliveSeconds: configuration.keepaliveSeconds,
            startupActions: configuration.startupActions.map { SSHStartupAction(name: $0.name, commands: expandResolvedHost($0.commands)) },
            commandStaggerSeconds: configuration.commandStaggerSeconds
        )
        DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
    }

    private func openSFTP(
        configuration: SSHRuntimeConfiguration,
        verifyHostKey: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void
    ) throws -> SFTPConnection {
        guard libssh2_init(0) == 0 else { throw SSHError("Could not initialize libssh2.") }
        var proxy: SSHProxyBridge?
        var socketDescriptor: Int32 = -1
        var session: OpaquePointer?
        do {
            let resolvedHost = configuration.proxyJump == nil
                ? try resolveProbedHost(hosts: configuration.hosts, port: configuration.port, enabled: configuration.probeConnectionPort, timeoutSeconds: configuration.probeTimeoutSeconds)
                : configuration.host
            proxy = try configuration.proxyJump.map {
                try setupProxy(targetHost: resolvedHost, targetPort: configuration.port, configuration: $0, probeEnabled: configuration.probeConnectionPort, probeTimeoutSeconds: configuration.probeTimeoutSeconds, verifyHostKey: verifyHostKey)
            }
            socketDescriptor = try proxy?.targetDescriptor ?? connectSocket(host: resolvedHost, port: String(configuration.port))
            guard let created = libssh2_session_init_ex(nil, nil, nil, nil) else { throw SSHError("Could not create an SFTP session.") }
            session = created
            libssh2_session_set_blocking(created, 1)
            libssh2_session_set_timeout(created, configuration.timeoutSeconds * 1_000)
            guard libssh2_session_flag(created, LIBSSH2_FLAG_COMPRESS, configuration.compression ? 1 : 0) == 0 else { throw sessionError(created, fallback: "Could not configure SFTP compression.") }
            for (method, preference) in configuration.methodPreferences {
                guard preference.withCString({ libssh2_session_method_pref(created, method, $0) }) == 0 else { throw sessionError(created, fallback: "The configured SFTP algorithms are not supported.") }
            }
            guard libssh2_session_handshake(created, socketDescriptor) == 0 else { throw sessionError(created, fallback: "Could not complete the SFTP handshake.") }
            let fingerprint = try hostFingerprint(created)
            guard verifyFingerprint(host: resolvedHost, port: configuration.port, fingerprint: fingerprint, using: verifyHostKey) else { throw SSHError("The SFTP host key was not accepted.") }
            try authenticate(created, username: configuration.username, password: configuration.password, privateKey: configuration.privateKey,
                keyPassphrase: configuration.keyPassphrase, forceSelectedAuthentication: configuration.forceSelectedAuthentication)
            guard let sftp = libssh2_sftp_init(created) else { throw sessionError(created, fallback: "Could not open the SFTP subsystem.") }
            return SFTPConnection(socketDescriptor: socketDescriptor, session: created, sftp: sftp, proxy: proxy)
        } catch {
            if let session { libssh2_session_disconnect_ex(session, SSH_DISCONNECT_BY_APPLICATION, "KaiTerm disconnected", ""); libssh2_session_free(session) }
            if proxy == nil, socketDescriptor >= 0 { Darwin.close(socketDescriptor) }
            proxy?.close()
            libssh2_exit()
            throw error
        }
    }

    private func verifyFingerprint(
        host: String, port: Int, fingerprint: String,
        using verifier: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void
    ) -> Bool {
        let verification = DispatchSemaphore(value: 0)
        var accepted = false
        DispatchQueue.main.async {
            verifier(host, port, fingerprint) { decision in
                accepted = decision
                verification.signal()
            }
        }
        verification.wait()
        return accepted
    }

    private func authenticate(
        _ session: OpaquePointer, username: String, password: String, privateKey: String,
        keyPassphrase: String, forceSelectedAuthentication: Bool
    ) throws {
        var keyResult: Int32?
        if !privateKey.isEmpty {
            keyResult = username.withCString { usernamePointer in
                privateKey.withCString { privateKeyPointer in
                    keyPassphrase.withCString { passphrase in
                        libssh2_userauth_publickey_frommemory(
                            session, usernamePointer, username.utf8.count,
                            nil, 0, privateKeyPointer, privateKey.utf8.count, passphrase
                        )
                    }
                }
            }
            if keyResult == 0 { return }
            if forceSelectedAuthentication || password.isEmpty {
                throw sessionError(session, fallback: "Private key authentication failed.")
            }
        }
        if !password.isEmpty {
            let passwordResult = username.withCString { usernamePointer in
                password.withCString { passwordPointer in
                    libssh2_userauth_password_ex(session, usernamePointer, UInt32(username.utf8.count), passwordPointer, UInt32(password.utf8.count), nil)
                }
            }
            if passwordResult == 0 { return }
        }
        throw sessionError(session, fallback: keyResult == nil ? "Password authentication failed." : "Authentication failed.")
    }

    private func setupProxy(
        targetHost: String,
        targetPort: Int,
        configuration: SSHProxyConfiguration,
        probeEnabled: Bool,
        probeTimeoutSeconds: Int,
        verifyHostKey: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void
    ) throws -> SSHProxyBridge {
        let resolvedHost = try resolveProbedHost(hosts: configuration.hosts, port: configuration.port, enabled: probeEnabled, timeoutSeconds: probeTimeoutSeconds, proxy: true)
        let socketDescriptor = try connectSocket(host: resolvedHost, port: String(configuration.port))
        guard let session = libssh2_session_init_ex(nil, nil, nil, nil) else {
            Darwin.close(socketDescriptor)
            throw SSHError("Could not create the proxy SSH session.")
        }
        let bridge = SSHProxyBridge(socketDescriptor: socketDescriptor, session: session)
        do {
            libssh2_session_set_blocking(session, 1)
            libssh2_session_set_timeout(session, max(1, configuration.timeoutSeconds) * 1_000)
            guard libssh2_session_flag(session, LIBSSH2_FLAG_COMPRESS, configuration.compression ? 1 : 0) == 0 else {
                throw sessionError(session, fallback: "Could not configure proxy SSH compression.")
            }
            for (method, preference) in configuration.methodPreferences {
                let result = preference.withCString { libssh2_session_method_pref(session, method, $0) }
                guard result == 0 else { throw sessionError(session, fallback: "The proxy SSH algorithms are not supported.") }
            }
            guard libssh2_session_handshake(session, socketDescriptor) == 0 else {
                throw sessionError(session, fallback: "Could not complete the proxy SSH handshake.")
            }
            let fingerprint = try hostFingerprint(session)
            guard verifyFingerprint(host: resolvedHost, port: configuration.port, fingerprint: fingerprint, using: verifyHostKey) else {
                throw SSHError("The proxy host key was not accepted.")
            }
            try authenticate(session, username: configuration.username, password: configuration.password, privateKey: configuration.privateKey,
                keyPassphrase: configuration.keyPassphrase, forceSelectedAuthentication: configuration.forceSelectedAuthentication)
            bridge.channel = targetHost.withCString { host in
                libssh2_channel_direct_tcpip_ex(session, host, Int32(targetPort), "127.0.0.1", 0)
            }
            guard bridge.channel != nil else { throw sessionError(session, fallback: "Could not open the proxy jump channel.") }
            try bridge.start()
            return bridge
        } catch {
            bridge.close()
            throw error
        }
    }

    /// Opens an SSH connection (same host key, jump host and authentication rules as a terminal) and serves a local (`target` given)
    /// or SOCKS5 (`target` nil) tunnel on `bindHost:bindPort`; port 0 picks a free one. Every connection gets its own channel.
    func startTunnel(
        configuration: SSHRuntimeConfiguration,
        bindHost: String,
        bindPort: Int,
        target: (String, Int)?,
        verifyHostKey: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void
    ) throws -> SSHTunnelServer {
        guard libssh2_init(0) == 0 else { throw SSHError("Could not initialize libssh2.") }
        do {
            // Behind a jump host the target is only reachable through it, so it is not probed from here.
            let resolvedHost = configuration.proxyJump == nil
                ? try resolveProbedHost(hosts: configuration.hosts, port: configuration.port,
                    enabled: configuration.probeConnectionPort, timeoutSeconds: configuration.probeTimeoutSeconds)
                : configuration.host
            let proxy = try configuration.proxyJump.map {
                try setupProxy(targetHost: resolvedHost, targetPort: configuration.port, configuration: $0,
                    probeEnabled: configuration.probeConnectionPort, probeTimeoutSeconds: configuration.probeTimeoutSeconds,
                    verifyHostKey: verifyHostKey)
            }
            let descriptor = try proxy?.targetDescriptor ?? connectSocket(host: resolvedHost, port: String(configuration.port))
            guard let session = libssh2_session_init_ex(nil, nil, nil, nil) else { throw SSHError("Could not create the SSH session.") }
            let bridge = SSHProxyBridge(socketDescriptor: descriptor, session: session, parent: proxy)
            do {
                libssh2_session_set_blocking(session, 1)
                libssh2_session_set_timeout(session, max(1, configuration.timeoutSeconds) * 1_000)
                guard libssh2_session_handshake(session, descriptor) == 0 else { throw sessionError(session, fallback: "Could not complete the SSH handshake.") }
                let fingerprint = try hostFingerprint(session)
                guard verifyFingerprint(host: resolvedHost, port: configuration.port, fingerprint: fingerprint, using: verifyHostKey) else { throw SSHError("The host key was not accepted.") }
                try authenticate(session, username: configuration.username, password: configuration.password, privateKey: configuration.privateKey,
                    keyPassphrase: configuration.keyPassphrase, forceSelectedAuthentication: configuration.forceSelectedAuthentication)
                return try SSHTunnelServer(bridge: bridge, bindHost: bindHost, bindPort: bindPort, target: target)
            } catch { bridge.close(); throw error }
        } catch { libssh2_exit(); throw error }
    }

    func startDatabaseForward(
        configuration: SSHRuntimeConfiguration,
        targetHost: String,
        targetPort: Int,
        verifyHostKey: @escaping (String, Int, String, @escaping (Bool) -> Void) -> Void
    ) throws -> DatabaseSSHForward {
        guard libssh2_init(0) == 0 else { throw SSHError("Could not initialize libssh2.") }
        do {
            // Behind a jump host the target is only reachable through it, so it is not probed from here.
            let resolvedHost = configuration.proxyJump == nil
                ? try resolveProbedHost(hosts: configuration.hosts, port: configuration.port,
                    enabled: configuration.probeConnectionPort, timeoutSeconds: configuration.probeTimeoutSeconds)
                : configuration.host
            let proxy = try configuration.proxyJump.map {
                try setupProxy(targetHost: resolvedHost, targetPort: configuration.port, configuration: $0,
                    probeEnabled: configuration.probeConnectionPort, probeTimeoutSeconds: configuration.probeTimeoutSeconds,
                    verifyHostKey: verifyHostKey)
            }
            let descriptor = try proxy?.targetDescriptor ?? connectSocket(host: resolvedHost, port: String(configuration.port))
            guard let session = libssh2_session_init_ex(nil, nil, nil, nil) else { throw SSHError("Could not create the SSH session.") }
            let bridge = SSHProxyBridge(socketDescriptor: descriptor, session: session, parent: proxy)
            do {
                libssh2_session_set_blocking(session, 1)
                libssh2_session_set_timeout(session, max(1, configuration.timeoutSeconds) * 1_000)
                guard libssh2_session_handshake(session, descriptor) == 0 else { throw sessionError(session, fallback: "Could not complete the SSH handshake.") }
                let fingerprint = try hostFingerprint(session)
                guard verifyFingerprint(host: resolvedHost, port: configuration.port, fingerprint: fingerprint, using: verifyHostKey) else { throw SSHError("The host key was not accepted.") }
                try authenticate(session, username: configuration.username, password: configuration.password, privateKey: configuration.privateKey,
                    keyPassphrase: configuration.keyPassphrase, forceSelectedAuthentication: configuration.forceSelectedAuthentication)
                bridge.channel = targetHost.withCString { libssh2_channel_direct_tcpip_ex(session, $0, Int32(targetPort), "127.0.0.1", 0) }
                guard bridge.channel != nil else { throw sessionError(session, fallback: "Could not open the database SSH channel.") }
                try bridge.start()
                return try DatabaseSSHForward(bridge: bridge)
            } catch { bridge.close(); throw error }
        } catch { libssh2_exit(); throw error }
    }

    private func readLoop(
        session: OpaquePointer,
        channel: OpaquePointer,
        keepaliveSeconds: Int,
        startupActions: [SSHStartupAction],
        commandStaggerSeconds: TimeInterval
    ) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var lastKeepalive = Date()
        let runner = makeActionRunner(startupActions: startupActions, staggerSeconds: commandStaggerSeconds)
        pendingLock.withLock { actionRunner = runner }
        defer {
            pendingLock.withLock {
                actionRunner = nil
                if let pending = actionResult {
                    actionResult = nil
                    pending.continuation.resume(returning: ActionRunResult(exitCode: 1, output: Self.cleanActionOutput(pending.buffer), failedCommand: "",
                                                                          error: "The connection closed before the command finished."))
                }
            }
        }

        while libssh2_channel_eof(channel) == 0 {
            let queuedActions = pendingLock.withLock { () -> [SSHStartupAction] in
                let actions = pendingRemoteActions
                pendingRemoteActions.removeAll(keepingCapacity: true)
                return actions
            }
            if !queuedActions.isEmpty {
                pendingLock.withLock {
                    for action in queuedActions {
                        runner.enqueue(name: action.name, execution: "remote", commands: action.commands.map { ActionCommand(command: $0.command, mode: $0.mode.shared) })
                    }
                }
            }
            pendingLock.withLock { runDueActionTasks() }
            flushActionOutput(channel: channel)
            let work = pendingLock.withLock { () -> ([[UInt8]], (Int, Int)?, Bool) in
                let writes = pendingWrites
                let size = pendingSize.map { ($0.columns, $0.rows) }
                let stop = shouldStop
                pendingWrites.removeAll(keepingCapacity: true)
                pendingSize = nil
                return (writes, size, stop)
            }

            if work.2 { break }
            if let size = work.1 {
                _ = libssh2_channel_request_pty_size_ex(
                    channel,
                    Int32(size.0),
                    Int32(size.1),
                    0,
                    0
                )
            }
            for bytes in work.0 {
                write(bytes, to: channel)
            }
            if pendingLock.withLock({ let requested = probeRequested; probeRequested = false; return requested }) {
                // keepalive_send is a no-op while the interval is 0, so force a 1 second interval for the probe.
                libssh2_keepalive_config(session, 1, 1)
                var next = Int32(0)
                let result = libssh2_keepalive_send(session, &next)
                if result != 0 && result != LIBSSH2_ERROR_EAGAIN { break }
                lastKeepalive = Date()
            }
            if keepaliveSeconds > 0, Date().timeIntervalSince(lastKeepalive) >= Double(keepaliveSeconds) {
                var next = Int32(0)
                _ = libssh2_keepalive_send(session, &next)
                lastKeepalive = Date()
            }

            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                libssh2_channel_read_ex(channel, 0, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                let output = Array(buffer.prefix(count))
                let visible = pendingLock.withLock { () -> [UInt8] in
                    let sanitized = Self.swiftBytes(runner.filter(raw: Self.kotlinBytes(output)))
                    appendTranscript(sanitized)
                    let shown = visibleOutput(sanitized)
                    if let pending = actionResult {
                        let buffer = pending.buffer + String(decoding: shown, as: UTF8.self)
                        actionResult = (pending.continuation, buffer, pending.progress)
                        if let progress = pending.progress {
                            let text = Self.cleanActionOutput(buffer)
                            DispatchQueue.main.async { progress(text) }
                        }
                    }
                    return shown
                }
                if !visible.isEmpty {
                    DispatchQueue.main.async { [weak self] in self?.onOutput?(visible) }
                }
                flushActionOutput(channel: channel)
            } else if count != LIBSSH2_ERROR_EAGAIN {
                break
            } else {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    private func makeActionRunner(startupActions: [SSHStartupAction], staggerSeconds: TimeInterval) -> ActionRunner {
        let specs = startupActions.map { action in
            StartupActionSpec(name: action.name, execution: "remote", commands: action.commands.map { ActionCommand(command: $0.command, mode: $0.mode.shared) }, suppressOutput: false)
        }
        let runner = ActionRunner(
            startupActions: specs, passwords: [], usernames: [], keyPassphrases: [],
            write: { [weak self] text in self?.actionWrites.append(text) },
            runLocal: { _, output in output("Local actions run on the desktop app."); return KotlinInt(int: 1) },
            schedule: { [weak self] delayMillis, task in
                self?.actionTasks.append((Date().addingTimeInterval(Double(truncating: delayMillis) / 1000), { _ = task() }))
            },
            newId: { UUID().uuidString },
            commandStaggerMillis: Int64(staggerSeconds * 1000),
            passwordPromptTimeoutMillis: 30_000
        )
        runner.onLocalActionOutput = { [weak self] message in self?.actionMessages.append(message) }
        runner.onActionsFinished = { [weak self, weak runner] code, reason in
            // Called by the runner while the read loop holds pendingLock.
            guard let self, let pending = self.actionResult else { return }
            self.actionResult = nil
            pending.continuation.resume(returning: ActionRunResult(exitCode: Int(truncating: code), output: Self.cleanActionOutput(pending.buffer),
                                                                  failedCommand: runner?.failedCommand ?? "", error: reason))
        }
        return runner
    }

    // Timers the runner asked for (command stagger, password prompt timeout); run on the read loop, under pendingLock.
    private func runDueActionTasks() {
        let now = Date()
        let due = actionTasks.filter { $0.due <= now }
        actionTasks.removeAll { $0.due <= now }
        due.forEach { $0.task() }
    }

    // Sends what the runner wants typed and shows its messages (a failed action) in the terminal.
    private func flushActionOutput(channel: OpaquePointer) {
        let (writes, messages) = pendingLock.withLock { () -> ([String], [String]) in
            defer { actionWrites.removeAll(); actionMessages.removeAll() }
            return (actionWrites, actionMessages)
        }
        for text in writes { write(Array(text.utf8), to: channel) }
        for message in messages {
            let localOutput = Array("\r\n\(message)\r\n".utf8)
            pendingLock.withLock {
                appendTranscript(localOutput)
            }
            DispatchQueue.main.async { [weak self] in self?.onOutput?(localOutput) }
        }
    }

    private static func cleanActionOutput(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{001B}\\][^\u{0007}]*(?:\u{0007}|\u{001B}\\\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{001B}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func kotlinBytes(_ bytes: [UInt8]) -> KotlinByteArray {
        let array = KotlinByteArray(size: Int32(bytes.count))
        for (index, byte) in bytes.enumerated() { array.set(index: Int32(index), value: Int8(bitPattern: byte)) }
        return array
    }

    private static func swiftBytes(_ array: KotlinByteArray) -> [UInt8] {
        (0..<Int(array.size)).map { UInt8(bitPattern: array.get(index: Int32($0))) }
    }

    private func visibleOutput(_ output: [UInt8]) -> [UInt8] {
        let result = hiddenOutput.visibleOutput(output)
        if result.finished { clearHiding() }
        return result.output
    }

    func hideNextInputEcho(_ command: String, until marker: String? = nil) {
        pendingLock.withLock {
            actionRunner?.beginHidden(
                command: command,
                marker: marker ?? "",
                replacement: nil,
                discardUntilMarker: false,
                eraseLine: false
            )
        }
    }

    private func write(_ bytes: [UInt8], to channel: OpaquePointer) {
        var written = 0
        while written < bytes.count {
            let count = bytes.withUnsafeBytes { rawBuffer in
                libssh2_channel_write_ex(
                    channel,
                    0,
                    rawBuffer.baseAddress?.advanced(by: written),
                    rawBuffer.count - written
                )
            }
            if count > 0 {
                written += count
            } else if count == LIBSSH2_ERROR_EAGAIN {
                // A stalled link must not keep a closed session writing forever.
                if pendingLock.withLock({ shouldStop }) { return }
                Thread.sleep(forTimeInterval: 0.005)
            } else {
                return
            }
        }
    }

    private func connectSocket(host: String, port: String) throws -> Int32 {
        var hints = addrinfo(
            ai_flags: AI_ADDRCONFIG,
            ai_family: AF_UNSPEC,
            ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var results: UnsafeMutablePointer<addrinfo>?
        let lookup = getaddrinfo(host, port, &hints, &results)
        guard lookup == 0, let firstResult = results else {
            throw SSHError("Could not resolve \(host).")
        }
        defer { freeaddrinfo(firstResult) }

        var candidate: UnsafeMutablePointer<addrinfo>? = firstResult
        while let address = candidate?.pointee {
            let descriptor = Darwin.socket(address.ai_family, address.ai_socktype, address.ai_protocol)
            if descriptor >= 0 {
                if Darwin.connect(descriptor, address.ai_addr, address.ai_addrlen) == 0 {
                    return descriptor
                }
                Darwin.close(descriptor)
            }
            candidate = address.ai_next
        }
        throw SSHError("Could not connect to \(host):\(port).")
    }

    private func hostFingerprint(_ session: OpaquePointer) throws -> String {
        guard let hash = libssh2_hostkey_hash(session, LIBSSH2_HOSTKEY_HASH_SHA256) else {
            throw sessionError(session, fallback: "Could not fingerprint the server host key.")
        }
        let data = Data(bytes: hash, count: 32)
        return "SHA256:" + data.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    private func sessionError(_ session: OpaquePointer, fallback: String) -> SSHError {
        var message: UnsafeMutablePointer<CChar>?
        let length = libssh2_session_last_error(session, &message, nil, 0)
        guard length > 0, let message else { return SSHError(fallback) }
        return SSHError(String(cString: message))
    }
}

import Combine
import Foundation

@MainActor
final class ConnectionController: ObservableObject {
    @Published private(set) var isConnecting = false
    @Published var isShowingHostKey = false
    @Published var isShowingError = false
    @Published var isShowingOptionsWarning = false
    @Published private(set) var hostKeyFingerprint = ""
    @Published private(set) var errorMessage = ""
    @Published private(set) var optionsWarningMessage = ""

    private var hostKeyResolution: ((Bool) -> Void)?
    private var pendingTrust: (host: String, port: Int, fingerprint: String)?
    private var pendingOptionsAction: (() -> Void)?
    private var pendingRememberAction: (() -> Void)?

    func hostKeyVerifier(configuration: SSHRuntimeConfiguration) -> (String, Int, String, @escaping (Bool) -> Void) -> Void {
        { [weak self] host, port, fingerprint, resolve in
            DispatchQueue.main.async {
                guard let self else { resolve(false); return }
                let trusted = SSHHostTrustStore.shared.fingerprint(host: host, port: port)
                switch configuration.hostKeyDecision(host: host, port: port, fingerprint: fingerprint) {
                case .accept: resolve(true); return
                case .acceptAndRemember: SSHHostTrustStore.shared.trust(fingerprint, host: host, port: port); resolve(true); return
                case .refuse: resolve(false); return
                case .ask: break
                }
                self.hostKeyFingerprint = trusted == nil ? fingerprint : "WARNING: host key changed\nOld: \(trusted!)\nNew: \(fingerprint)"
                self.pendingTrust = (host, port, fingerprint)
                self.hostKeyResolution = resolve
                self.isShowingHostKey = true
            }
        }
    }

    /// - Parameters:
    ///   - alreadyAcknowledged: when true, skips the warning prompt entirely (the connection
    ///     already has a saved "connect and remember" acknowledgement for these options).
    ///   - remember: called before `completion` if the user picks "Connect and remember".
    ///     the caller is responsible for persisting that choice on the connection.
    func connect(configuration: SSHRuntimeConfiguration, alreadyAcknowledged: Bool = false, remember: (() -> Void)? = nil, completion: @escaping (SSHSession) -> Void) {
        confirmUnsupportedOptions(alreadyAcknowledged ? [] : configuration.warnings, remember: remember) { [weak self] in
            self?.startConnection(session: SSHSession(), configuration: configuration) { result in
                if case .success(let session) = result { completion(session) }
            }
        }
    }

    func connect(session: SSHSession, configuration: SSHRuntimeConfiguration, alreadyAcknowledged: Bool = false, remember: (() -> Void)? = nil, completion: @escaping (Result<Void, Error>) -> Void) {
        confirmUnsupportedOptions(alreadyAcknowledged ? [] : configuration.warnings, remember: remember) { [weak self] in
            self?.startConnection(session: session, configuration: configuration) { result in
                completion(result.map { _ in () })
            }
        }
    }

    func confirmUnsupportedOptions(_ warnings: [String], remember: (() -> Void)? = nil, proceed: @escaping () -> Void) {
        guard !warnings.isEmpty else { proceed(); return }
        optionsWarningMessage = "This connection will ignore these desktop-only SSH options:\n\n\(warnings.joined(separator: ", "))"
        pendingOptionsAction = proceed
        pendingRememberAction = remember
        isShowingOptionsWarning = true
    }

    private func startConnection(session newSession: SSHSession, configuration: SSHRuntimeConfiguration, completion: @escaping (Result<SSHSession, Error>) -> Void) {
        isConnecting = true

        newSession.connect(
            configuration: configuration,
            verifyHostKey: hostKeyVerifier(configuration: configuration),
            completion: { [weak self] result in
                guard let self else { return }
                self.isConnecting = false
                switch result {
                case .success:
                    completion(.success(newSession))
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                    self.isShowingError = true
                    completion(.failure(error))
                }
            }
        )
    }

    enum OptionsWarningChoice {
        case cancel, connect, connectAndRemember
    }

    func resolveOptionsWarning(_ choice: OptionsWarningChoice) {
        isShowingOptionsWarning = false
        let action = pendingOptionsAction
        let remember = pendingRememberAction
        pendingOptionsAction = nil
        pendingRememberAction = nil
        switch choice {
        case .cancel: break
        case .connect: action?()
        case .connectAndRemember: remember?(); action?()
        }
    }

    func resolveHostKey(accepted: Bool) {
        isShowingHostKey = false
        if accepted, let pendingTrust { SSHHostTrustStore.shared.trust(pendingTrust.fingerprint, host: pendingTrust.host, port: pendingTrust.port) }
        hostKeyResolution?(accepted)
        hostKeyResolution = nil
        pendingTrust = nil
    }
}

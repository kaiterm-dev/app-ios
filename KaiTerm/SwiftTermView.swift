import Combine
import SwiftTerm
import SwiftUI
import UIKit

protocol TerminalSessionIO: AnyObject {
    var onOutput: (([UInt8]) -> Void)? { get set }
    func write(_ bytes: [UInt8])
    func resize(columns: Int, rows: Int)
    func disconnect()
}

protocol ManagedTerminalIO: TerminalSessionIO {
    var onDisconnected: (() -> Void)? { get set }
    var onReconnected: (() -> Void)? { get set }
    var onCloseRequested: (() -> Void)? { get set }
    var hasPersistentSession: Bool { get }
    var isWaitingForReconnect: Bool { get }
    func claimStartupActionPrompt() -> Bool
    func runAction(name: String, commands: [SSHActionCommand])
    func terminatePersistentSession()
    func transcriptSnapshot() -> String
}

@MainActor
final class TerminalSelectionContext: ObservableObject {
    fileprivate weak var terminal: TerminalView?

    func consume() -> String {
        terminal?.getSelection() ?? ""
    }
}

private final class MetalTerminalView: TerminalView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        // SwiftTerm can only switch to Metal once the view is in a window; on failure it keeps drawing with Core Graphics.
        if window != nil { try? setUseMetal(true) }
    }
}

struct SwiftTermView: UIViewRepresentable {
    let session: any TerminalSessionIO
    var selectionContext: TerminalSelectionContext? = nil
    var inputWriter: (([UInt8]) -> Void)? = nil
    var themeName: String = ThemeCatalog.fallbackName
    var scrollOnUserInput = true
    var onTitleChange: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session, selectionContext: selectionContext, inputWriter: inputWriter, themeName: themeName, scrollOnUserInput: scrollOnUserInput, onTitleChange: onTitleChange)
    }

    func makeUIView(context: Context) -> TerminalView {
        let terminal = MetalTerminalView(frame: .zero)
        terminal.terminalDelegate = context.coordinator
        context.coordinator.applyTheme(to: terminal, themeName: themeName)
        context.coordinator.scrollOnUserInput = scrollOnUserInput
        context.coordinator.onTitleChange = onTitleChange
        context.coordinator.attach(terminal)
        return terminal
    }

    func updateUIView(_ terminal: TerminalView, context: Context) {
        context.coordinator.applyTheme(to: terminal, themeName: themeName)
        context.coordinator.attach(terminal)
    }

    final class Coordinator: NSObject, TerminalViewDelegate {
        private let session: any TerminalSessionIO
        private let selectionContext: TerminalSelectionContext?
        private let inputWriter: (([UInt8]) -> Void)?
        private var themeName: String
        var scrollOnUserInput: Bool
        var onTitleChange: ((String) -> Void)?
        private var appliedThemeName: String?
        private weak var terminal: TerminalView?
        private var pendingTranscript: [UInt8]?

        init(session: any TerminalSessionIO, selectionContext: TerminalSelectionContext?, inputWriter: (([UInt8]) -> Void)?, themeName: String, scrollOnUserInput: Bool, onTitleChange: ((String) -> Void)?) {
            self.session = session
            self.selectionContext = selectionContext
            self.inputWriter = inputWriter
            self.themeName = themeName
            self.scrollOnUserInput = scrollOnUserInput
            self.onTitleChange = onTitleChange
        }

        func applyTheme(to terminal: TerminalView, themeName: String) {
            guard appliedThemeName != themeName else { return }
            self.themeName = themeName
            appliedThemeName = themeName
            let theme = ThemeCatalog.theme(named: themeName)
            terminal.backgroundColor = theme.backgroundColor
            terminal.nativeBackgroundColor = theme.backgroundColor
            terminal.nativeForegroundColor = theme.foregroundColor
            terminal.caretColor = theme.cursorColor
            terminal.feed(byteArray: theme.controlSequence[...])
        }

        func attach(_ terminal: TerminalView) {
            let isNewTerminal = self.terminal !== terminal
            self.terminal = terminal
            selectionContext?.terminal = terminal
            session.onOutput = { [weak terminal] bytes in
                terminal?.feed(byteArray: bytes[...])
            }
            if isNewTerminal, let managedSession = session as? any ManagedTerminalIO {
                let transcript = Array(managedSession.transcriptSnapshot().utf8)
                if !transcript.isEmpty { pendingTranscript = transcript }
            }
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            if scrollOnUserInput { source.scroll(toPosition: 1) }
            let bytes = Array(data)
            if let inputWriter { inputWriter(bytes) } else { session.write(bytes) }
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            if let transcript = pendingTranscript {
                pendingTranscript = nil
                source.feed(byteArray: transcript[...])
            }
            session.resize(columns: newCols, rows: newRows)
        }

        func setTerminalTitle(source: TerminalView, title: String) { onTitleChange?(title) }
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return }
            UIApplication.shared.open(url)
        }
        func bell(source: TerminalView) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        func clipboardCopy(source: TerminalView, content: Data) {
            UIPasteboard.general.setData(content, forPasteboardType: "public.utf8-plain-text")
        }
        // Deliberately nil: remote programs must not be able to read the device clipboard.
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

import SwiftUI

enum KaiTermPalette {
    static let accent = Color(red: 0.345, green: 0.651, blue: 1)
    static let terminal = Color(red: 0.373, green: 1, blue: 0.878)
    static let cluster = Color(red: 1, green: 0.624, blue: 0.431)
    static let background = Color(red: 0.063, green: 0.071, blue: 0.078)
    static let surface = Color(red: 0.086, green: 0.102, blue: 0.114)
    static let surfaceContainer = Color(red: 0.106, green: 0.125, blue: 0.145)
    static let surfaceContainerHigh = Color(red: 0.129, green: 0.149, blue: 0.176)
    static let secondaryText = Color(red: 0.616, green: 0.686, blue: 0.765)
    static let outline = Color(red: 0.188, green: 0.212, blue: 0.239)
    static let success = Color(red: 0.247, green: 0.725, blue: 0.314)
    static let runbookPassed = Color(red: 87 / 255, green: 227 / 255, blue: 137 / 255)
    static let runbookSkipped = Color(red: 210 / 255, green: 153 / 255, blue: 34 / 255)
    static let runbookFailed = Color(red: 248 / 255, green: 81 / 255, blue: 73 / 255)
}

private struct KaiTermAccentKey: EnvironmentKey {
    static let defaultValue = KaiTermPalette.accent
}

extension EnvironmentValues {
    var kaiTermAccent: Color {
        get { self[KaiTermAccentKey.self] }
        set { self[KaiTermAccentKey.self] = newValue }
    }
}

struct KaiTermCard<Content: View>: View {
    let tint: Color
    let emphasized: Bool
    @ViewBuilder let content: Content

    init(tint: Color = KaiTermPalette.outline, emphasized: Bool = false, @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.emphasized = emphasized
        self.content = content()
    }

    var body: some View {
        content
            .background(emphasized ? tint.opacity(0.18) : KaiTermPalette.surfaceContainer)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(tint.opacity(emphasized ? 0.42 : 1), lineWidth: 1)
            }
    }
}

extension View {
    /// Number pads have no return key, so give every keyboard in this view a Done button.
    func keyboardDoneToolbar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
            }
        }
    }
}

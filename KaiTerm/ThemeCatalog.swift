import SwiftUI
import UIKit

struct TerminalTheme: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let variant: String?
    let color01: String
    let color02: String
    let color03: String
    let color04: String
    let color05: String
    let color06: String
    let color07: String
    let color08: String
    let color09: String
    let color10: String
    let color11: String
    let color12: String
    let color13: String
    let color14: String
    let color15: String
    let color16: String
    let background: String
    let foreground: String
    let cursor: String?

    var backgroundColor: UIColor { UIColor(hex: background) ?? .black }
    var foregroundColor: UIColor { UIColor(hex: foreground) ?? .white }
    var cursorColor: UIColor { UIColor(hex: cursor ?? foreground) ?? foregroundColor }
    var ansiColors: [String] {
        [color01, color02, color03, color04, color05, color06, color07, color08,
         color09, color10, color11, color12, color13, color14, color15, color16]
    }

    enum CodingKeys: String, CodingKey {
        case name, variant, background, foreground, cursor
        case color01 = "color_01", color02 = "color_02", color03 = "color_03", color04 = "color_04"
        case color05 = "color_05", color06 = "color_06", color07 = "color_07", color08 = "color_08"
        case color09 = "color_09", color10 = "color_10", color11 = "color_11", color12 = "color_12"
        case color13 = "color_13", color14 = "color_14", color15 = "color_15", color16 = "color_16"
    }
    var controlSequence: [UInt8] {
        var sequence = ""
        for (index, color) in ansiColors.enumerated() {
            sequence += "\u{001B}]4;\(index);\(color)\u{0007}"
        }
        sequence += "\u{001B}]10;\(foreground)\u{0007}"
        sequence += "\u{001B}]11;\(background)\u{0007}"
        sequence += "\u{001B}]12;\(cursor ?? foreground)\u{0007}"
        return Array(sequence.utf8)
    }
}

enum ThemeCatalog {
    static let fallbackName = "KaiTerm Dark"

    static let themes: [TerminalTheme] = {
        guard let url = Bundle.main.url(forResource: "themes", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([TerminalTheme].self, from: data),
              !decoded.isEmpty else {
            return [
                TerminalTheme(
                    name: fallbackName,
                    variant: "dark",
                    color01: "#000000", color02: "#cc0000", color03: "#4e9a06", color04: "#c4a000",
                    color05: "#3465a4", color06: "#75507b", color07: "#06989a", color08: "#d3d7cf",
                    color09: "#555753", color10: "#ef2929", color11: "#8ae234", color12: "#fce94f",
                    color13: "#729fcf", color14: "#ad7fa8", color15: "#34e2e2", color16: "#eeeeec",
                    background: "#000000",
                    foreground: "#cccccc",
                    cursor: "#cccccc"
                )
            ]
        }
        return decoded
    }()

    static var names: [String] { themes.map(\.name) }

    static func theme(named name: String) -> TerminalTheme {
        themes.first { $0.name == name } ?? themes.first { $0.name == fallbackName } ?? themes[0]
    }
}

private extension UIColor {
    convenience init?(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard clean.count == 6, let value = UInt64(clean, radix: 16) else { return nil }
        self.init(
            red: CGFloat((value >> 16) & 255) / 255,
            green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255,
            alpha: 1
        )
    }
}

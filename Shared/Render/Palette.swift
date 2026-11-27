import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

extension Color {
    /// A colour that follows light and dark mode.
    init(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
        func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
        }
        #if canImport(UIKit)
        self.init(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let (r, g, b) = components(isDark ? dark : light)
            return UIColor(red: r, green: g, blue: b, alpha: isDark ? darkAlpha : lightAlpha)
        })
        #else
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (r, g, b) = components(isDark ? dark : light)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: isDark ? darkAlpha : lightAlpha)
        })
        #endif
    }
}

/// Paper, ink and one highlighter.
enum Theme {
    static let paper = Color(light: 0xFAF7F1, dark: 0x0B0B0D)
    static let surface = Color(light: 0xFFFFFF, dark: 0x16171A)
    static let raised = Color(light: 0xF1EDE5, dark: 0x1F2024)
    static let ink = Color(light: 0x1A1A1E, dark: 0xF3F1EC)
    static let inkSoft = Color(light: 0x505158, dark: 0xB4B2AC)
    static let inkFaint = Color(light: 0x8B8C92, dark: 0x77777D)
    static let hairline = Color(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.10)

    /// The highlighter itself, for fills.
    static let marker = Color(light: 0xFFDD3C, dark: 0xFFD84D)
    /// The highlighter drawn over text.
    static let markerWash = Color(light: 0xFFE14A, dark: 0xFFD84D, lightAlpha: 0.60, darkAlpha: 0.22)
    /// Highlighter-coloured text that stays readable on paper.
    static let markerText = Color(light: 0x7A5C00, dark: 0xFFD84D)
    static let onMarker = Color(light: 0x231C00, dark: 0x231C00)

    static let good = Color(light: 0x1E8E3E, dark: 0x5BD778)
    static let warn = Color(light: 0xB26A00, dark: 0xFFB454)
    static let bad = Color(light: 0xC5221F, dark: 0xFF7B72)
    static let link = Color(light: 0x1558D6, dark: 0x8AB4F8)

    static let codeBackground = Color(light: 0xF3EFE7, dark: 0x121316)
    static let inlineCode = Color(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.065, darkAlpha: 0.11)
}

private struct GlossScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    /// The reader's text size, as a multiplier on every font in an answer.
    var glossScale: CGFloat {
        get { self[GlossScaleKey.self] }
        set { self[GlossScaleKey.self] = newValue }
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

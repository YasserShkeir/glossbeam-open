import SwiftUI

extension String {
    /// Whether this text reads right to left, judged by its first letters.
    /// An answer is laid out by its own language, not the app's: an English
    /// answer inside an Arabic interface still starts at the left.
    var readsRightToLeft: Bool {
        var rightToLeft = 0
        var leftToRight = 0
        for scalar in unicodeScalars.prefix(240) {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF:  // Hebrew, Arabic and their presentation forms
                rightToLeft += 1
            case 0x0041...0x005A, 0x0061...0x007A, 0x00C0...0x024F, 0x0370...0x052F:  // Latin, Greek, Cyrillic
                leftToRight += 1
            default:
                break
            }
            if rightToLeft + leftToRight >= 40 { break }
        }
        return rightToLeft > leftToRight
    }
}

extension View {
    /// Lays this view out in the direction its text reads.
    func readingDirection(of text: String) -> some View {
        environment(\.layoutDirection, text.readsRightToLeft ? .rightToLeft : .leftToRight)
    }
}

/// The labelled lines some answer styles end on ("Remember", "Check
/// yourself"…), in each language the apps are translated into. Claude is told
/// the exact word to use for the reply language, and the same table is how
/// the line is recognised and boxed when the answer is drawn.
enum CalloutLabels {
    struct Kind {
        let symbol: String
        /// The label in English, Arabic, French, Spanish and German.
        let names: [String: String]
    }

    static let kinds: [Kind] = [
        Kind(symbol: "pin.fill", names: ["English": "Remember", "Arabic": "تذكّر", "French": "À retenir", "Spanish": "Recuerda", "German": "Merke"]),
        Kind(symbol: "arrow.right.circle.fill", names: ["English": "Next step", "Arabic": "الخطوة التالية", "French": "Étape suivante", "Spanish": "Siguiente paso", "German": "Nächster Schritt"]),
        Kind(symbol: "questionmark.circle.fill", names: ["English": "Check yourself", "Arabic": "اختبر نفسك", "French": "À vous", "Spanish": "Compruébalo", "German": "Teste dich"]),
        Kind(symbol: "text.quote", names: ["English": "In short", "Arabic": "باختصار", "French": "En bref", "Spanish": "En resumen", "German": "Kurz gesagt"]),
        Kind(symbol: "checkmark.circle.fill", names: ["English": "Result", "Arabic": "النتيجة", "French": "Résultat", "Spanish": "Resultado", "German": "Ergebnis"]),
        Kind(symbol: "lightbulb.fill", names: ["English": "Like this", "Arabic": "يشبه ذلك", "French": "C’est comme", "Spanish": "Es como", "German": "Das ist wie"]),
    ]

    /// The word to use for a label in a reply language; English when the language is not one of the five.
    static func name(_ english: String, in language: String) -> String {
        kinds.first { $0.names["English"] == english }?.names[language] ?? english
    }
}

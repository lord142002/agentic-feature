#if BIBBLES_DEVELOPER
import Foundation

/// Live mode: recognise "click <name>" before any screenshot is taken.
enum ScreenDecider {
    static func namedTarget(_ text: String) -> String? {
        guard let prefix = text.range(of: #"(?i)^(?:click|press|tap) (?:on )?(?:the )?"#, options: .regularExpression) else { return nil }
        let label = String(text[prefix.upperBound...])
            .replacingOccurrences(of: #"(?i) button$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"“”"))
        guard !label.isEmpty, label.count <= 64, label.split(separator: " ").count <= 6,
              label.range(of: #"(?i)[,;:\n+]|(\b(and|then|until|while|if|after|before|unless|instead|or|here|there|this|that|twice|enter|return|escape|space|tab|command|option|control|shift)\b)"#, options: .regularExpression) == nil
        else { return nil }
        return label
    }
}
#endif

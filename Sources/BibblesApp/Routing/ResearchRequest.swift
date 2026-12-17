import Foundation

enum ResearchRequest {
    /// A separate, explicit route so ordinary questions about research stay in chat.
    static func goal(in request: String) -> String? {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = #"^(?:/research(?=\s|:|$)|(?:(?:hey )?bibbles[, ]+)?(?:(?:can|could|would|will) you )?(?:please )?(?:start research on\b|research\b(?!\s+(?:shows?|suggests?|indicates?|finds?|found|is|was|from|into|and development)\b)))"#
        guard let range = text.range(of: prefix, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return text[range.upperBound...].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":")))
    }
}

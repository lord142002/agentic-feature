#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import Foundation

/// A narrowly scoped local operation for explicitly formatted scratch-document transfers.
struct ExplicitDocumentTransfer {
    private let template: String
    private let keys: [String]
    let readsCurrentRecord: Bool

    init?(_ request: String) {
        guard let marker = request.range(
            of: #"(?i)\bswitch to (?:the )?(?:already[- ]open )?TextEdit scratch document and write (?:exactly )?one line (?:in the format|using this format)\s*:?\s*"#,
            options: .regularExpression
        ) else { return nil }
        let sourceClause = request[..<marker.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard sourceClause.hasSuffix("."),
              sourceClause.range(of: #"(?i)\bread\b"#, options: .regularExpression) != nil else { return nil }
        let tail = String(request[marker.upperBound...])
        let pattern = #/<([\p{L}][\p{L}0-9 ]{0,39})>/#
        let slots = Array(tail.matches(of: pattern))
        guard (2...4).contains(slots.count), let last = slots.last else { return nil }
        let remainder = tail[last.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["", ".", ". leave it open.", ". leave the scratch document open."].contains(remainder) else { return nil }
        let template = String(tail[..<last.range.upperBound])
        guard template.count <= 180, template.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let keys = slots.map { String($0.1) }
        guard Set(keys.map { $0.lowercased() }).count == keys.count else { return nil }
        self.template = template
        self.keys = keys
        self.readsCurrentRecord = sourceClause.caseInsensitiveCompare("Read the visible record.") == .orderedSame
    }

    /// Require one self-contained record. Never combine values from separate rows.
    func output(from records: [String]) -> String? {
        var matches: [String] = []
        for record in records where record.count <= 600 {
            var separated = record
            for key in keys {
                let match = #"(?i)\.\s+(?="# + NSRegularExpression.escapedPattern(for: key) + #"\s*:)"#
                separated = separated.replacingOccurrences(of: match, with: " | ", options: .regularExpression)
            }
            let pairs = separated.split(whereSeparator: { $0 == "|" || $0.isNewline })
            var values: [String: String] = [:]
            var duplicate = false
            for (index, pair) in pairs.enumerated() {
                guard let colon = pair.firstIndex(of: ":") else { continue }
                let label = pair[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard keys.contains(where: { $0.lowercased() == label }) else { continue }
                var value = pair[pair.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                // A sentence boundary in a compact, browser-supplied record.
                if index == pairs.count - 1, value.hasSuffix("."), !value.dropLast().contains(".") {
                    value.removeLast()
                }
                guard !value.isEmpty, value.count <= 100,
                      !value.contains(where: { $0 == "<" || $0 == ">" }),
                      value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { continue }
                if values.updateValue(value, forKey: label) != nil { duplicate = true }
            }
            guard !duplicate, values.count == keys.count else { continue }
            var answer = template
            for key in keys {
                guard let value = values[key.lowercased()] else { continue }
                answer = answer.replacingOccurrences(of: "<\(key)>", with: value)
            }
            matches.append(answer)
        }
        // Duplicate AX nodes for the same visible text are harmless. Conflicting
        // complete records are ambiguous and go back to the ordinary planner.
        let distinct = Set(matches)
        return distinct.count == 1 ? distinct.first : nil
    }
}
#endif

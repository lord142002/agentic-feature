import Foundation

/// "can u do this again", "same for John", "phir se karo": a request that only
/// points back at the last task. It becomes that task's own words (plus the
/// change, if any), so the router and the agent see a whole request.
enum TaskFollowUp {
    /// Words that clearly point back at the task ("do this again", "same for John").
    static let strongPointers = ["once more", "one more time", "repeat", "redo", "re do", "do it", "do this", "do that",
                                 "same thing", "the same", "same for", "same to", "same with", "same but", "this time",
                                 "dobara", "phir se", "fir se", "ek aur baar", "wahi", "vahi"]
    /// Words that may: "send it again" repeats, "open safari again" is a new request.
    static let weakPointers = ["again", "same"]

    /// Asking about the answer, not for the task again ("explain that again").
    static let questionWords = ["explain", "why", "what is", "what was", "what does", "what did", "meaning",
                                "tell me", "say that", "say it", "read it", "translate", "summar", "how did", "how does",
                                "kya hai", "kyun", "matlab", "samjha"]

    /// Words that add nothing to the task: what is left after them is the change.
    static let filler = Set(["can", "could", "would", "will", "u", "you", "ya", "please", "pls", "plz", "do", "it",
                             "this", "that", "again", "agin", "the", "same", "thing", "one", "more", "time", "once",
                             "repeat", "redo", "re", "bibbles", "hey", "ok", "okay", "now", "just", "then", "yes",
                             "yeah", "task", "for", "me", "us", "kar", "karo", "kardo", "dobara", "phir", "fir", "se",
                             "ek", "aur", "baar", "wahi", "vahi", "and", "also", "too", "a", "it's", "its", "lets",
                             "let's", "go", "thanks", "thank", "bro", "na", "try"])

    /// Doing words: "send it again" is still the same task.
    static let verbs = Set(["send", "post", "write", "make", "create", "open", "play", "search", "find", "close",
                            "quit", "arrange", "draft", "add", "delete", "move", "rename", "show", "take", "save",
                            "set", "turn", "put", "run", "start", "check", "read", "share", "upload", "copy",
                            "mail", "email", "message", "text", "book", "order", "type", "fill", "export", "place"])

    /// Whether the text only points back at an earlier task.
    static func isPointer(_ text: String, lastTask: String? = nil) -> Bool {
        kind(of: text, lastTask: lastTask) != nil
    }

    private enum Kind { case strong, weak }

    private static func kind(of text: String, lastTask: String?) -> Kind? {
        let folded = fold(text)
        guard !folded.isEmpty, folded.split(separator: " ").count <= 14 else { return nil }
        let padded = " " + folded + " "
        if questionWords.contains(where: { padded.contains(" " + $0) }) { return nil }
        if strongPointers.contains(where: { padded.contains(" " + $0 + " ") }) { return .strong }
        guard weakPointers.contains(where: { padded.contains(" " + $0 + " ") }) else { return nil }
        // "again" with something new in it ("open safari again") is a request of its own.
        let words = changeWords(folded)
        guard words.allSatisfy({ verbs.contains($0) }) else { return nil }
        // "close it again" after sending a mail isn't the mail again.
        if let lastTask {
            let taskWords = Set(fold(lastTask).split(separator: " ").map(String.init))
            guard words.allSatisfy({ taskWords.contains($0) }) else { return nil }
        }
        return .weak
    }

    /// The whole request: the last task, or the last task with the change asked for.
    /// nil when the text isn't a follow-up of a task.
    static func request(for text: String, lastTask: String?) -> String? {
        guard let lastTask = lastTask?.trimmingCharacters(in: .whitespacesAndNewlines), !lastTask.isEmpty,
              let kind = kind(of: text, lastTask: lastTask) else { return nil }
        let change = changeWords(fold(text)).filter { !verbs.contains($0) }
        if kind == .weak || change.isEmpty { return lastTask }
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(lastTask) (do it again, with this change: \(said))"
    }

    private static func changeWords(_ folded: String) -> [String] {
        folded.split(separator: " ").map(String.init).filter { !filler.contains($0) }
    }

    /// Lowercase words, no punctuation, single spaces.
    static func fold(_ text: String) -> String {
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let kept = lower.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "'" ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }
}

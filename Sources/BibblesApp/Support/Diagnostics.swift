import Foundation

/// A small local log of what Bibbles decided (counts, timings and error
/// kinds only: never questions, answers, screen text or keys), so a bug that
/// happens "sometimes" can be traced. Kept on this Mac only, last ~5,000 lines (25 Dec: 300 held six minutes of Live):
/// ~/Library/Application Support/Bibbles/diagnostics.log
enum Diagnostics {
    private static let queue = DispatchQueue(label: "bibbles.diagnostics")
    private static let limit = 5_000
    /// The lines in the file; only touched on `queue`.
    private static var count: Int?

    static var file: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Bibbles/diagnostics.log")
    }

    static func log(_ area: String, _ fields: [String: Any]) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let body = fields.keys.sorted().map { "\($0)=\(fields[$0].map { "\($0)" } ?? "nil")" }.joined(separator: " ")
        let line = "\(stamp) [\(area)] \(body)\n"
        queue.async {
            guard let file else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            append(line, to: file)
        }
    }

    /// Adds the line at the end. The oldest go now and then, not with every line: the file isn't written anew each time.
    private static func append(_ line: String, to file: URL) {
        func lines() -> [Substring] { ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n") }
        guard let handle = try? FileHandle(forWritingTo: file) else {
            try? line.write(to: file, atomically: true, encoding: .utf8)
            count = 1
            return
        }
        let before = count ?? lines().count
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
        try? handle.close()
        count = before + 1
        guard before + 1 > limit + limit / 10 else { return }
        let kept = lines().suffix(limit)
        try? (kept.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        count = kept.count
    }
}

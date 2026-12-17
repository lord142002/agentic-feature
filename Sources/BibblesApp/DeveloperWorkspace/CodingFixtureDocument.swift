import Foundation

/// A versioned UTF-8 buffer shared by the sample and the local project editor.
struct CodingFixtureDocument {
    static let initialText = """
    // Fieldnote project tracker
    export function projectTotal(projects: string[]): number {
      return projects.length - 1;
    }

    """

    struct Snapshot {
        let url: URL
        let revision: UInt64
        let text: String
    }

    struct Patch {
        let url: URL
        let expectedRevision: UInt64
        let original: String
        let replacement: String

        init?(snapshot: Snapshot, original: String, replacement: String) {
            guard !original.isEmpty,
                  let range = snapshot.text.range(of: original),
                  snapshot.text.range(of: original, range: range.upperBound..<snapshot.text.endIndex) == nil
            else { return nil }
            url = snapshot.url
            expectedRevision = snapshot.revision
            self.original = original
            self.replacement = replacement
        }
    }

    enum Issue: LocalizedError {
        case stalePatch
        case diskConflict

        var errorDescription: String? {
            switch self {
            case .stalePatch:
                return "The file changed after this edit was proposed. Run the demo again."
            case .diskConflict:
                return "The file changed on disk. Your edits are still in the editor."
            }
        }
    }

    let url: URL
    private(set) var text: String
    private(set) var savedText: String
    private(set) var revision: UInt64 = 0
    var isDirty: Bool { text.utf8.elementsEqual(savedText.utf8) == false }
    var snapshot: Snapshot { Snapshot(url: url, revision: revision, text: text) }

    init(url: URL, text: String) {
        self.url = url
        self.text = text
        savedText = text
    }

    static func create() throws -> Self {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Bibbles-Fieldnote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("projects.ts")
        try initialText.write(to: url, atomically: true, encoding: .utf8)
        return Self(url: url, text: initialText)
    }

    mutating func edit(_ newText: String) {
        guard !newText.utf8.elementsEqual(text.utf8) else { return }
        text = newText
        revision += 1
    }

    mutating func apply(_ patch: Patch) throws {
        guard patch.url == url, patch.expectedRevision == revision,
              let range = text.range(of: patch.original) else {
            throw Issue.stalePatch
        }
        try verifySavedFile()
        edit(text.replacingCharacters(in: range, with: patch.replacement))
    }

    mutating func save() throws {
        try verifySavedFile()
        try Data(text.utf8).write(to: url, options: .atomic)
        savedText = text
    }

    func verifySavedFile() throws {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let expected = Data(savedText.utf8)
        guard values?.isRegularFile == true, values?.isSymbolicLink == false,
              values?.fileSize == expected.count, (try? Data(contentsOf: url)) == expected else {
            throw Issue.diskConflict
        }
    }
}

import CryptoKit
import Foundation

/// Immutable, local input to an isolated run. Paths are relative to the
/// selected workspace. The runtime never receives the host folder.
struct WorkspaceExecutionSnapshot {
    struct File {
        let path: String
        let bytes: Data
        let isDraft: Bool
    }

    enum Issue: LocalizedError {
        case invalidSelection
        case sizeLimit

        var errorDescription: String? {
            switch self {
            case .invalidSelection: return "Choose files from the open project to run."
            case .sizeLimit: return "The selected run is too large. Choose fewer or smaller files."
            }
        }
    }

    static let maxFiles = 64
    static let maxBytes = 4 * 1024 * 1024
    let files: [File]
    let revision: String
    var revisionLabel: String { String(revision.prefix(12)) }

    init(files: [File]) throws {
        guard !files.isEmpty, Set(files.map(\.path)).count == files.count,
              files.allSatisfy({ Self.isRelativePath($0.path) }) else { throw Issue.invalidSelection }
        guard files.count <= Self.maxFiles,
              files.allSatisfy({ $0.bytes.count <= LocalCodingProject.maxFileBytes }),
              files.reduce(0, { $0 + $1.bytes.count }) <= Self.maxBytes else { throw Issue.sizeLimit }
        self.files = files.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
        var hash = SHA256()
        hash.update(data: Data("bibbles-execution-v1".utf8))
        for file in self.files {
            Self.hashField(Data(file.path.utf8), into: &hash)
            Self.hashField(file.bytes, into: &hash)
        }
        revision = hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isRelativePath(_ path: String) -> Bool {
        !path.utf8.contains(0) && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }

    private static func hashField(_ data: Data, into hash: inout SHA256) {
        // Length framing distinguishes file boundaries from identical bytes
        // split across different path and content fields.
        var length = UInt64(data.count).bigEndian
        withUnsafeBytes(of: &length) { hash.update(bufferPointer: $0) }
        hash.update(data: data)
    }
}

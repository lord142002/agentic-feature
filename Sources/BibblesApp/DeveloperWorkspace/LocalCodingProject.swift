import Foundation

/// The user's explicit folder selection is the boundary for local editing.
struct LocalCodingProject {
    static let maxFileBytes = 256 * 1024
    private static let maxEntries = 8_000
    private static let maxFiles = 500
    private static let extensions: Set<String> = ["ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts", "css", "html"]
    private static let manifests: Set<String> = ["package.json", "package-lock.json", "tsconfig.json"]
    private static let excluded: Set<String> = ["node_modules", "dist", "build", "coverage", "vendor"]
    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]

    enum Issue: LocalizedError {
        case unavailableFolder
        case unavailableFile
        case invalidText

        var errorDescription: String? {
            switch self {
            case .unavailableFolder: return "Bibbles couldn’t read this project folder."
            case .unavailableFile: return "This file is missing, too large, or outside the selected project."
            case .invalidText: return "Bibbles can edit UTF-8 source files in this workspace."
            }
        }
    }

    struct File: Identifiable, Hashable {
        fileprivate let url: URL
        let relativePath: String
        var id: URL { url }
        var isTypeScriptPage: Bool { ["page.ts", "page.mts"].contains(url.lastPathComponent) }
        var isHTML: Bool { url.pathExtension.lowercased() == "html" }
        var isRootPackageManifest: Bool { relativePath == "package.json" }
        var isStyleSheet: Bool { url.pathExtension.lowercased() == "css" }
        var isRunnableJavaScript: Bool { ["js", "mjs", "cjs"].contains(url.pathExtension.lowercased()) }
    }

    let root: URL
    let files: [File]
    let hitLimit: Bool

    init(folder: URL) throws {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: Array(Self.keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
              ) else { throw Issue.unavailableFolder }

        var result: [File] = []
        var hitLimit = false
        for (index, entry) in walker.enumerated() {
            guard index < Self.maxEntries, result.count < Self.maxFiles else { hitLimit = true; break }
            guard let url = entry as? URL, let info = try? url.resourceValues(forKeys: Self.keys) else { continue }
            if info.isSymbolicLink == true || Self.excluded.contains(url.lastPathComponent.lowercased()) {
                walker.skipDescendants()
                continue
            }
            let supported = Self.extensions.contains(url.pathExtension.lowercased())
                || Self.manifests.contains(url.lastPathComponent)
            guard supported, Self.isEditable(info) else { continue }
            // Foundation's enumerator may return /private/var for a /var root.
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard let path = Self.relativePath(for: resolved, in: root) else { continue }
            result.append(File(url: URL(fileURLWithPath: resolved.path), relativePath: path))
        }
        self.root = root
        self.files = result.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        self.hitLimit = hitLimit
    }

    func open(_ file: File) throws -> CodingFixtureDocument {
        try validate(file)
        let handle = try FileHandle(forReadingFrom: file.url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maxFileBytes + 1) ?? Data()
        guard data.count <= Self.maxFileBytes, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw Issue.invalidText
        }
        return CodingFixtureDocument(url: file.url, text: text)
    }

    func save(_ document: inout CodingFixtureDocument, for file: File) throws {
        guard document.url == file.url, document.text.utf8.count <= Self.maxFileBytes else { throw Issue.unavailableFile }
        try validate(file)
        try document.save()
    }

    func validate(_ file: File) throws {
        let resolved = file.url.resolvingSymlinksInPath().standardizedFileURL
        guard files.contains(file), resolved.path == file.url.standardizedFileURL.path,
              Self.relativePath(for: resolved, in: root) == file.relativePath,
              let info = try? resolved.resourceValues(forKeys: Self.keys), Self.isEditable(info) else {
            throw Issue.unavailableFile
        }
    }

    private static func isEditable(_ values: URLResourceValues) -> Bool {
        values.isRegularFile == true && values.isSymbolicLink == false
            && (values.fileSize ?? .max) <= maxFileBytes
    }

    private static func relativePath(for file: URL, in root: URL) -> String? {
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard file.path.hasPrefix(prefix) else { return nil }
        return String(file.path.dropFirst(prefix.count))
    }
}

/// Loaded buffers are keyed by file, so opening another file preserves drafts.
struct LocalCodingBuffers {
    let project: LocalCodingProject
    private(set) var selected: LocalCodingProject.File?
    private var documents: [LocalCodingProject.File: CodingFixtureDocument] = [:]

    var activeDocument: CodingFixtureDocument? { selected.flatMap { documents[$0] } }
    var hasDrafts: Bool { documents.values.contains(where: \.isDirty) }

    func preview(entry: LocalCodingProject.File, refresh: UUID) -> LocalCodingPreviewSource {
        let drafts = documents.filter { file, document in
            document.isDirty && (file == entry || file.isStyleSheet)
        }.mapValues(\.text)
        return LocalCodingPreviewSource(project: project, entry: entry, drafts: drafts, refresh: refresh)
    }

    init(project: LocalCodingProject) { self.project = project }

    mutating func select(_ file: LocalCodingProject.File) throws {
        if documents[file]?.isDirty != true {
            documents[file] = try project.open(file)
        }
        if let selected, selected != file, documents[selected]?.isDirty == false {
            documents.removeValue(forKey: selected)
        }
        selected = file
    }

    func isDirty(_ file: LocalCodingProject.File) -> Bool { documents[file]?.isDirty == true }

    mutating func edit(_ text: String, in file: LocalCodingProject.File) {
        guard selected == file else { return }
        documents[file]?.edit(text)
    }

    func sitePreviewSnapshot() throws -> WorkspaceExecutionSnapshot {
        try executionSnapshot(selecting: project.files.filter { $0.isHTML || $0.isStyleSheet })
    }

    func executionSnapshot(selecting files: [LocalCodingProject.File]) throws -> WorkspaceExecutionSnapshot {
        guard files.count <= WorkspaceExecutionSnapshot.maxFiles else { throw WorkspaceExecutionSnapshot.Issue.sizeLimit }
        var prepared: [WorkspaceExecutionSnapshot.File] = []
        var totalBytes = 0
        for file in files {
            try Task.checkCancellation()
            let document: CodingFixtureDocument
            if let open = documents[file] {
                try project.validate(file)
                try open.verifySavedFile()
                document = open
            } else {
                document = try project.open(file)
            }
            let bytes = Data(document.text.utf8)
            totalBytes += bytes.count
            guard bytes.count <= LocalCodingProject.maxFileBytes,
                  totalBytes <= WorkspaceExecutionSnapshot.maxBytes else { throw WorkspaceExecutionSnapshot.Issue.sizeLimit }
            prepared.append(.init(path: file.relativePath, bytes: bytes, isDraft: document.isDirty))
        }
        return try WorkspaceExecutionSnapshot(files: prepared)
    }

    mutating func save() throws {
        guard let selected, var document = documents[selected], document.isDirty else { return }
        try project.save(&document, for: selected)
        documents[selected] = document
    }
}

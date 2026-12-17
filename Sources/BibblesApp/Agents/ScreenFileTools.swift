#if BIBBLES_DEVELOPER
import AppKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// MARK: - Off-screen work

/// Work Bibbles does on the Mac's files directly, without the screen: faster than
/// clicking through Finder, and the user can keep working meanwhile. Each step is
/// checked before it runs and shown in the preview. Nothing is ever deleted or
/// replaced: a name that is taken gets " 2". Every change can be undone.
///
/// list_files, read_file and calculate only read: what they give goes to the
/// next look ("Already done"), like look_up.
enum ScreenFileStep: Equatable {
    case listFiles(folder: String, kind: String?)
    case readFile(name: String, folder: String?)
    case writeFile(name: String, folder: String?, text: String)
    case makeFolder(name: String, folder: String?)
    case moveFiles(names: [String], folder: String?, to: String, copy: Bool)
    case renameFile(name: String, folder: String?, newName: String)
    case convertImages(names: [String], folder: String?, format: String, maxSize: Int?)
    case calculate(String)

    /// Gives the planner something to read on the next look (nothing after it in the same answer).
    var givesData: Bool {
        switch self {
        case .listFiles, .readFile, .calculate: return true
        default: return false
        }
    }
}

/// A checked file step, with real places on the Mac.
enum ScreenFileTask {
    case listFiles(URL, kind: String?)
    case readFile(URL)
    case writeFile(URL, text: String)
    case makeFolder(URL)
    case moveFiles([URL], to: URL, copy: Bool)
    case renameFile(URL, to: String)
    case convertImages([URL], format: String, maxSize: Int?)
    case calculate(String)

    var requiresApproval: Bool {
        if case .readFile = self { return true }
        return changesFiles
    }

    /// File changes can be undone.
    var changesFiles: Bool {
        switch self {
        case .listFiles, .readFile, .calculate: return false
        default: return true
        }
    }
}

/// What a file step changed, for Undo.
enum ScreenFileChange: Equatable {
    /// A new file or folder: Undo moves it to the Trash.
    case created(URL, identity: ScreenFileIdentity)
    /// Moved or renamed: Undo moves it back.
    case moved(from: URL, to: URL, identity: ScreenFileIdentity)
}

/// Identifies the item Undo is allowed to touch.
struct ScreenFileIdentity: Equatable {
    let volume: UInt64
    let inode: UInt64
    let modifiedAt: Date
    let directory: Bool

    init?(_ url: URL, fileManager: FileManager) {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let modifiedAt = attributes[.modificationDate] as? Date else { return nil }
        self.volume = volume.uint64Value
        self.inode = inode.uint64Value
        self.modifiedAt = modifiedAt
        directory = attributes[.type] as? FileAttributeType == .typeDirectory
    }

    func matches(_ url: URL, fileManager: FileManager) -> Bool {
        guard let current = Self(url, fileManager: fileManager),
              volume == current.volume, inode == current.inode, directory == current.directory else { return false }
        return directory || modifiedAt == current.modifiedAt
    }
}

/// What a file step gave back.
struct ScreenFileOutcome {
    var problem: String?
    /// Lines for the next look (a folder's files, a file's text, a sum).
    var found: [String] = []
    var changes: [ScreenFileChange] = []
    /// Files the next steps may name (listed, made, moved).
    var known: [URL] = []
    /// A file made, for Show in Finder.
    var made: URL?
}

enum ScreenFileTools {
    static let maxListed = 60
    static let maxFiles = 100
    static let maxImages = 50
    static let maxReadBytes = 30 * 1_024 * 1_024
    static let maxTextRead = 6_000
    static let maxTextWritten = 20_000
    static let writableTypes: Set<String> = ["txt", "md", "csv", "html", "json"]
    static let imageFormats: [String: UTType] = ["jpg": .jpeg, "jpeg": .jpeg, "png": .png, "heic": .heic, "tiff": .tiff]
    static let kinds: [String: Set<String>] = [
        "pdf": ["pdf"],
        "image": ["jpg", "jpeg", "png", "heic", "gif", "tiff", "tif", "webp", "bmp", "svg", "raw", "dng"],
        "document": ["pdf", "doc", "docx", "pages", "txt", "rtf", "md", "odt", "xls", "xlsx", "numbers", "csv", "ppt", "pptx", "key"],
        "spreadsheet": ["xls", "xlsx", "numbers", "csv"],
        "video": ["mp4", "mov", "m4v", "avi", "mkv", "webm"],
        "audio": ["mp3", "m4a", "wav", "aac", "flac", "aiff"],
        "archive": ["zip", "rar", "7z", "tar", "gz", "dmg"]
    ]

    // MARK: Checking (before the preview)

    /// Checks a step and finds its real files. `known`: files this task listed or made,
    /// which the planner may name exactly; other files must be named with the user's words.
    static func check(_ step: ScreenFileStep, request requestFolded: String, known: [URL],
                      madeFolders: [URL], fileManager: FileManager = .default) -> Result<(ScreenFileTask, String), AgentPlanParser.StepProblem> {
        func fail(_ reason: String) -> Result<(ScreenFileTask, String), AgentPlanParser.StepProblem> { .failure(.init(reason: reason)) }
        switch step {
        case .listFiles(let folder, let kind):
            guard case .success(let url) = existingFolder(folder, request: requestFolded, madeFolders: [], fileManager: fileManager) else {
                return fail("there's no folder “\(folder)”")
            }
            let filter = kind.map { " (\($0))" } ?? ""
            return .success((.listFiles(url, kind: kind), "List the files in \(ScreenSaveLocation.display(url))\(filter)"))
        case .readFile(let name, let folder):
            switch file(name, folder: folder, request: requestFolded, known: known, fileManager: fileManager) {
            case .failure(let problem): return .failure(problem)
            case .success(let url):
                guard readableText(url) else { return fail("Bibbles can't read the text of “\(url.lastPathComponent)”: open it instead") }
                return .success((.readFile(url), "Read “\(url.lastPathComponent)” (its text goes to the AI)"))
            }
        case .writeFile(let name, let folder, let text):
            guard let clean = fileName(name, defaultExtension: "txt") else { return fail("“\(name)” isn't a file name Bibbles can use") }
            let ext = (clean as NSString).pathExtension.lowercased()
            guard writableTypes.contains(ext) else { return fail("Bibbles writes only .txt, .md, .csv, .html and .json files") }
            switch existingFolder(folder ?? "Desktop", request: requestFolded, madeFolders: madeFolders, fileManager: fileManager) {
            case .failure(let problem): return .failure(problem)
            case .success(let parent):
                let url = parent.appendingPathComponent(clean)
                return .success((.writeFile(url, text: text), "Write a new file “\(clean)” in \(ScreenSaveLocation.display(parent)) (\(text.count) characters)"))
            }
        case .makeFolder(let name, let folder):
            guard let clean = fileName(name, defaultExtension: nil) else { return fail("“\(name)” isn't a folder name Bibbles can use") }
            switch existingFolder(folder ?? "Desktop", request: requestFolded, madeFolders: madeFolders, fileManager: fileManager) {
            case .failure(let problem): return .failure(problem)
            case .success(let parent):
                let url = parent.appendingPathComponent(clean, isDirectory: true)
                return .success((.makeFolder(url), "Make a folder “\(clean)” in \(ScreenSaveLocation.display(parent))"))
            }
        case .moveFiles(let names, let folder, let to, let copy):
            guard !names.isEmpty else { return fail("say which files to \(copy ? "copy" : "move")") }
            guard names.count <= maxFiles else { return fail("at most \(maxFiles) files at a time") }
            var urls: [URL] = []
            for name in names {
                switch file(name, folder: folder, request: requestFolded, known: known, allowFolders: true, fileManager: fileManager) {
                case .failure(let problem): return .failure(problem)
                case .success(let url): if !urls.contains(url) { urls.append(url) }
                }
            }
            switch existingFolder(to, request: requestFolded, madeFolders: madeFolders, fileManager: fileManager) {
            case .failure(let problem): return .failure(problem)
            case .success(let target):
                if let inside = urls.first(where: { target.path == $0.path || target.path.hasPrefix($0.path + "/") }) {
                    return fail("“\(inside.lastPathComponent)” can't go inside itself")
                }
                let what = urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) files"
                return .success((.moveFiles(urls, to: target, copy: copy),
                                 "\(copy ? "Copy" : "Move") \(what) to \(ScreenSaveLocation.display(target))"))
            }
        case .renameFile(let name, let folder, let newName):
            switch file(name, folder: folder, request: requestFolded, known: known, allowFolders: true, fileManager: fileManager) {
            case .failure(let problem): return .failure(problem)
            case .success(let url):
                let ext = url.pathExtension
                let wanted = (newName as NSString).pathExtension.isEmpty && !ext.isEmpty ? newName + "." + ext : newName
                guard let clean = fileName(wanted, defaultExtension: nil) else { return fail("“\(newName)” isn't a name Bibbles can use") }
                guard clean != url.lastPathComponent else { return fail("“\(clean)” already has that name") }
                return .success((.renameFile(url, to: clean), "Rename “\(url.lastPathComponent)” to “\(clean)”"))
            }
        case .convertImages(let names, let folder, let format, let maxSize):
            let format = format.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            guard imageFormats[format] != nil else { return fail("Bibbles converts pictures to jpg, png, heic or tiff") }
            guard !names.isEmpty else { return fail("say which pictures to convert") }
            guard names.count <= maxImages else { return fail("at most \(maxImages) pictures at a time") }
            var urls: [URL] = []
            for name in names {
                switch file(name, folder: folder, request: requestFolded, known: known, fileManager: fileManager) {
                case .failure(let problem): return .failure(problem)
                case .success(let url):
                    guard kinds["image"]?.contains(url.pathExtension.lowercased()) == true else {
                        return fail("“\(url.lastPathComponent)” isn't a picture")
                    }
                    if !urls.contains(url) { urls.append(url) }
                }
            }
            let size = maxSize.map { min(max($0, 64), 8_000) }
            let what = urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) pictures"
            return .success((.convertImages(urls, format: format, maxSize: size),
                             "Make \(format.uppercased()) copies of \(what)" + (size.map { ", at most \($0) px" } ?? "") + " (originals stay)"))
        case .calculate(let expression):
            guard ScreenCalculator.evaluate(expression) != nil else { return fail("Bibbles couldn't work out “\(expression)”") }
            return .success((.calculate(expression), "Calculate \(expression)"))
        }
    }

    /// A folder that is there now, or one an earlier step of this answer makes.
    static func existingFolder(_ spec: String, request requestFolded: String, madeFolders: [URL],
                               fileManager: FileManager) -> Result<URL, AgentPlanParser.StepProblem> {
        switch ScreenSaveLocation.resolve(spec, request: requestFolded, fileManager: fileManager) {
        case .success(let resolved):
            if resolved.create, !madeFolders.contains(resolved.url.standardizedFileURL) {
                return .failure(.init(reason: "there's no folder “\(spec)”: make it first (make_folder)"))
            }
            return safe(resolved.url, allowFolders: true, fileManager: fileManager)
        case .failure(let problem):
            // A folder that make_folder makes earlier in the same answer.
            if let made = madeFolders.first(where: { ToolGateText.fold($0.lastPathComponent) == ToolGateText.fold((spec as NSString).lastPathComponent) }) {
                return safe(made, allowFolders: true, fileManager: fileManager)
            }
            return .failure(problem)
        }
    }

    /// The file a step names: one this task listed or made (exact name), else words the user said.
    static func file(_ name: String, folder: String?, request requestFolded: String, known: [URL], allowFolders: Bool = false,
                     fileManager: FileManager) -> Result<URL, AgentPlanParser.StepProblem> {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty, !wanted.contains("/") else { return .failure(.init(reason: "say which file")) }
        let folderURL = folder.flatMap { spec -> URL? in
            if case .success(let url) = existingFolder(spec, request: requestFolded, madeFolders: [], fileManager: fileManager) { return url }
            return nil
        }
        let folded = ToolGateText.fold(wanted)
        if let match = known.first(where: { url in
            ToolGateText.fold(url.lastPathComponent) == folded
                && (folderURL == nil || url.deletingLastPathComponent().standardizedFileURL == folderURL?.standardizedFileURL)
        }), fileManager.fileExists(atPath: match.path) {
            return safe(match, allowFolders: allowFolders, fileManager: fileManager)
        }
        // The exact name in the folder, when the user said it.
        if let folderURL {
            let exact = folderURL.appendingPathComponent(wanted)
            let nameWords = ScreenFileFinder.words((wanted as NSString).deletingPathExtension)
            if fileManager.fileExists(atPath: exact.path), !nameWords.isEmpty, nameWords.allSatisfy({ requestFolded.contains($0) }) {
                return safe(exact, allowFolders: allowFolders, fileManager: fileManager)
            }
        }
        switch ScreenFileFinder.find(name: wanted, folder: folder, request: requestFolded, opening: false, fileManager: fileManager) {
        case .failure(let problem):
            return .failure(.init(reason: problem.reason + " (list the folder first to see its files)"))
        case .success(let url):
            return safe(url, allowFolders: allowFolders, fileManager: fileManager)
        }
    }

    /// Inside the home folder, not hidden, not Library, not an app.
    static func safe(_ url: URL, allowFolders: Bool, fileManager: FileManager) -> Result<URL, AgentPlanParser.StepProblem> {
        let home = fileManager.homeDirectoryForCurrentUser.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(home + "/"), !path.hasPrefix(home + "/Library"), !path.contains("/."),
              !hasSymbolicLink(url, below: home, fileManager: fileManager) else {
            return .failure(.init(reason: "Bibbles only works with files in your own folders"))
        }
        let ext = url.pathExtension.lowercased()
        guard !ScreenFileFinder.runnable.contains(ext) else { return .failure(.init(reason: "Bibbles doesn't touch apps or scripts")) }
        var isDirectory: ObjCBool = false
        _ = fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
        if isDirectory.boolValue, !allowFolders { return .failure(.init(reason: "“\(url.lastPathComponent)” is a folder")) }
        return .success(url.standardizedFileURL)
    }

    private static func hasSymbolicLink(_ url: URL, below home: String, fileManager: FileManager) -> Bool {
        var current = url.standardizedFileURL
        while current.path.hasPrefix(home + "/") {
            if (try? fileManager.destinationOfSymbolicLink(atPath: current.path)) != nil { return true }
            current.deleteLastPathComponent()
        }
        return false
    }

    /// A plain file name: no folders, not hidden, not too long.
    static func fileName(_ raw: String, defaultExtension: String?) -> String? {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !name.isEmpty, !name.hasPrefix("."), name != "..", name.count <= 120 else { return nil }
        if let defaultExtension, (name as NSString).pathExtension.isEmpty { name += "." + defaultExtension }
        return name
    }

    /// "Plan.txt" → "Plan 2.txt" while the name is taken: nothing is ever replaced.
    static func freeURL(_ url: URL, fileManager: FileManager = .default) -> URL {
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        for number in 2...999 {
            let candidate = folder.appendingPathComponent(base + " \(number)" + (ext.isEmpty ? "" : "." + ext))
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        return folder.appendingPathComponent(base + " " + UUID().uuidString.prefix(6) + (ext.isEmpty ? "" : "." + ext))
    }

    static func readableText(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["txt", "md", "markdown", "csv", "tsv", "json", "xml", "log", "pdf", "rtf", "rtfd", "doc", "docx", "odt", "html", "htm",
                "webarchive"].contains(ext)
    }

    // MARK: Running

    static func run(_ task: ScreenFileTask, fileManager: FileManager = .default) async -> ScreenFileOutcome {
        var outcome = ScreenFileOutcome()
        let paths: [URL]
        switch task {
        case .listFiles(let folder, _), .readFile(let folder), .writeFile(let folder, _),
             .makeFolder(let folder), .renameFile(let folder, _): paths = [folder]
        case .moveFiles(let sources, let folder, _): paths = sources + [folder]
        case .convertImages(let sources, _, _): paths = sources
        case .calculate: paths = []
        }
        for path in paths {
            if case .failure(let problem) = safe(path, allowFolders: true, fileManager: fileManager) {
                outcome.problem = problem.reason
                return outcome
            }
        }
        func recordChange(at url: URL, movedFrom: URL? = nil) {
            guard let identity = ScreenFileIdentity(url, fileManager: fileManager) else { return }
            if let movedFrom {
                outcome.changes.append(.moved(from: movedFrom, to: url, identity: identity))
            } else {
                outcome.changes.append(.created(url, identity: identity))
            }
        }
        switch task {
        case .listFiles(let folder, let kind):
            let (line, listed) = list(folder, kind: kind, fileManager: fileManager)
            outcome.found.append(line)
            outcome.known = listed
        case .readFile(let url):
            switch text(of: url, fileManager: fileManager) {
            case .success(let text): outcome.found.append("Text of “\(url.lastPathComponent)”: " + text)
            case .failure(let problem): outcome.problem = problem.reason
            }
        case .writeFile(let wanted, let text):
            let url = freeURL(wanted, fileManager: fileManager)
            do {
                try Data(text.utf8).write(to: url, options: [.withoutOverwriting])
                recordChange(at: url)
                outcome.known.append(url)
                outcome.made = url
                outcome.found.append("Wrote the file “\(url.lastPathComponent)” in \(ScreenSaveLocation.display(url.deletingLastPathComponent()))")
            } catch {
                outcome.problem = "couldn't write “\(url.lastPathComponent)” (\(error.localizedDescription))"
            }
        case .makeFolder(let url):
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue { break }
            let target = freeURL(url, fileManager: fileManager)
            do {
                try fileManager.createDirectory(at: target, withIntermediateDirectories: false)
                recordChange(at: target)
                outcome.known.append(target)
            } catch {
                outcome.problem = "couldn't make the folder “\(url.lastPathComponent)”"
            }
        case .moveFiles(let urls, let folder, let copy):
            for source in urls {
                guard !Task.isCancelled else { outcome.problem = "stopped"; break }
                guard fileManager.fileExists(atPath: source.path) else { outcome.problem = "“\(source.lastPathComponent)” isn't there any more"; break }
                // Already there: nothing to do.
                if !copy, source.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { continue }
                let target = freeURL(folder.appendingPathComponent(source.lastPathComponent), fileManager: fileManager)
                do {
                    if copy {
                        try fileManager.copyItem(at: source, to: target)
                        recordChange(at: target)
                    } else {
                        try fileManager.moveItem(at: source, to: target)
                        recordChange(at: target, movedFrom: source)
                    }
                    outcome.known.append(target)
                } catch {
                    outcome.problem = "couldn't \(copy ? "copy" : "move") “\(source.lastPathComponent)”"
                    break
                }
            }
        case .renameFile(let url, let name):
            let target = freeURL(url.deletingLastPathComponent().appendingPathComponent(name), fileManager: fileManager)
            do {
                try fileManager.moveItem(at: url, to: target)
                recordChange(at: target, movedFrom: url)
                outcome.known.append(target)
            } catch {
                outcome.problem = "couldn't rename “\(url.lastPathComponent)”"
            }
        case .convertImages(let urls, let format, let maxSize):
            let made = await Task.detached(priority: .userInitiated) { () -> [Result<URL, AgentPlanParser.StepProblem>] in
                urls.map { convert($0, to: format, maxSize: maxSize) }
            }.value
            for result in made {
                switch result {
                case .success(let url):
                    recordChange(at: url)
                    outcome.known.append(url)
                case .failure(let problem):
                    outcome.problem = outcome.problem ?? problem.reason
                }
            }
            if let first = outcome.known.first { outcome.made = first }
        case .calculate(let expression):
            guard let value = ScreenCalculator.evaluate(expression) else { outcome.problem = "couldn't work out “\(expression)”"; break }
            outcome.found.append("Calculated: \(expression) = \(ScreenCalculator.format(value))")
        }
        return outcome
    }

    /// "Files in Downloads (3, newest first): Invoice.pdf (PDF, 240 KB, 12 Dec 2026); …"
    static func list(_ folder: URL, kind: String?, fileManager: FileManager, now: Date = Date()) -> (String, [URL]) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey, .isPackageKey]
        let items = (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let wanted = kind.map { kind -> Set<String> in
            let key = kind.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            let singular = key.hasSuffix("s") ? String(key.dropLast()) : key
            return kinds[key] ?? kinds[singular] ?? [singular]
        }
        var entries: [(url: URL, date: Date, line: String)] = []
        for url in items {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isFolder = values?.isDirectory == true && values?.isPackage != true
            let ext = url.pathExtension.lowercased()
            if let wanted, isFolder || !wanted.contains(ext) { continue }
            let date = values?.contentModificationDate ?? .distantPast
            let detail = isFolder ? "folder" : [ext.isEmpty ? "file" : ext.uppercased(), sizeText(Int64(values?.fileSize ?? 0))].joined(separator: ", ")
            entries.append((url, date, "\(url.lastPathComponent)\(isFolder ? "/" : "") (\(detail), \(dateText(date)))"))
        }
        entries.sort { $0.date > $1.date }
        let shown = entries.prefix(maxListed)
        let place = ScreenSaveLocation.display(folder) + (kind.map { ", \($0) only" } ?? "")
        guard !shown.isEmpty else { return ("Files in \(place): none", []) }
        let more = entries.count > shown.count ? "; and \(entries.count - shown.count) older" : ""
        return ("Files in \(place) (\(entries.count), newest first): " + shown.map(\.line).joined(separator: "; ") + more,
                shown.map(\.url))
    }

    static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }

    /// The text of a PDF, Word, RTF, web or plain file, cut to `maxTextRead` characters.
    static func text(of url: URL, fileManager: FileManager) -> Result<String, AgentPlanParser.StepProblem> {
        let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size <= maxReadBytes else { return .failure(.init(reason: "“\(url.lastPathComponent)” is too big to read")) }
        var text: String?
        switch url.pathExtension.lowercased() {
        case "pdf":
            text = PDFDocument(url: url)?.string
        case "rtf", "rtfd", "doc", "docx", "odt", "html", "htm", "webarchive":
            text = (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string
        default:
            if let data = fileManager.contents(atPath: url.path) {
                text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            }
        }
        let cleaned = (text ?? "").replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return .failure(.init(reason: "“\(url.lastPathComponent)” has no text Bibbles can read (a scan?)")) }
        guard cleaned.count > maxTextRead else { return .success(cleaned) }
        return .success(String(cleaned.prefix(maxTextRead)) + " … (the first \(maxTextRead) of \(cleaned.count) characters)")
    }

    /// A new picture beside the original, in another format and maybe smaller.
    static func convert(_ url: URL, to format: String, maxSize: Int?) -> Result<URL, AgentPlanParser.StepProblem> {
        guard let type = imageFormats[format], let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return .failure(.init(reason: "couldn't open “\(url.lastPathComponent)”"))
        }
        let image: CGImage?
        if let maxSize {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxSize]
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        } else {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image else { return .failure(.init(reason: "couldn't read the picture “\(url.lastPathComponent)”")) }
        let ext = format == "jpeg" ? "jpg" : format
        let target = freeURL(url.deletingPathExtension().appendingPathExtension(ext))
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, type.identifier as CFString, 1, nil) else {
            return .failure(.init(reason: "couldn't make a \(ext.uppercased()) file"))
        }
        // Keep the orientation and colour info when the size stays.
        var properties = (maxSize == nil ? CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] : nil) ?? [:]
        properties[kCGImageDestinationLossyCompressionQuality] = 0.9
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return .failure(.init(reason: "couldn't save “\(target.lastPathComponent)”")) }
        return .success(target)
    }

    // MARK: Undo

    /// Puts file changes back, newest first: new files go to the Trash, moved ones go back.
    @discardableResult
    static func undo(_ changes: [ScreenFileChange], fileManager: FileManager = .default) -> Int {
        var restored = 0
        for change in changes.reversed() {
            switch change {
            case .created(let url, let identity):
                guard case .success = safe(url, allowFolders: true, fileManager: fileManager),
                      identity.matches(url, fileManager: fileManager) else { continue }
                if identity.directory,
                   (try? fileManager.contentsOfDirectory(atPath: url.path).isEmpty) != true { continue }
                if (try? fileManager.trashItem(at: url, resultingItemURL: nil)) != nil { restored += 1 }
            case .moved(let from, let to, let identity):
                guard case .success = safe(from, allowFolders: true, fileManager: fileManager),
                      case .success = safe(to, allowFolders: true, fileManager: fileManager),
                      identity.matches(to, fileManager: fileManager),
                      !fileManager.fileExists(atPath: from.path) else { continue }
                if (try? fileManager.moveItem(at: to, to: from)) != nil { restored += 1 }
            }
        }
        return restored
    }
}

// MARK: - Exact sums

/// Arithmetic worked out on the Mac, so totals, averages and percentages are exact:
/// + − × ÷ ^, brackets, "18%" (= 0.18), "4,250" and "₹4,250".
enum ScreenCalculator {
    static func evaluate(_ expression: String) -> Double? {
        var parser = Parser(expression)
        guard let value = parser.parse(), value.isFinite else { return nil }
        return value
    }

    /// "12750", "1234.5", "0.333333".
    static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private struct Parser {
        let characters: [Character]
        var position = 0

        init(_ text: String) {
            var cleaned = text.lowercased()
            for (from, to) in [("×", "*"), ("÷", "/"), ("−", "-"), ("x", "*"), ("**", "^")] {
                cleaned = cleaned.replacingOccurrences(of: from, with: to)
            }
            // "4,250" → 4250; currency signs and spaces go.
            cleaned = cleaned.replacingOccurrences(of: #"(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
            // Words ("18% of the total") mean it isn't a sum yet: refused, never half-read.
            characters = cleaned.contains(where: \.isLetter) ? [] : Array(cleaned.filter { "0123456789.+-*/^%()".contains($0) })
        }

        mutating func parse() -> Double? {
            guard !characters.isEmpty, let value = sum(), position == characters.count else { return nil }
            return value
        }

        private var next: Character? { position < characters.count ? characters[position] : nil }

        private mutating func sum() -> Double? {
            guard var value = product() else { return nil }
            while let symbol = next, symbol == "+" || symbol == "-" {
                position += 1
                guard let right = product() else { return nil }
                value = symbol == "+" ? value + right : value - right
            }
            return value
        }

        private mutating func product() -> Double? {
            guard var value = power() else { return nil }
            while let symbol = next, symbol == "*" || symbol == "/" {
                position += 1
                guard let right = power() else { return nil }
                if symbol == "/" { guard right != 0 else { return nil }; value /= right } else { value *= right }
            }
            return value
        }

        private mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if next == "^" {
                position += 1
                guard let exponent = power() else { return nil }
                return Foundation.pow(base, exponent)
            }
            return base
        }

        private mutating func unary() -> Double? {
            if next == "-" { position += 1; return unary().map { -$0 } }
            if next == "+" { position += 1; return unary() }
            return percent()
        }

        private mutating func percent() -> Double? {
            guard var value = atom() else { return nil }
            while next == "%" { position += 1; value /= 100 }
            return value
        }

        private mutating func atom() -> Double? {
            if next == "(" {
                position += 1
                guard let value = sum(), next == ")" else { return nil }
                position += 1
                return value
            }
            let start = position
            while let symbol = next, symbol.isNumber || symbol == "." { position += 1 }
            guard position > start else { return nil }
            return Double(String(characters[start..<position]))
        }
    }
}
#endif

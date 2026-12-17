import Foundation
import Darwin
import CryptoKit

/// An approved rename recorded before dispatch. It is used for readback only.
struct RenameCheckpoint: Codable, Equatable {
    struct Identity: Codable, Equatable {
        let device: UInt64
        let inode: UInt64
        let birthSeconds: Int64
        let birthNanoseconds: Int64

        static func read(_ url: URL) -> Identity? {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            return Identity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino),
                            birthSeconds: Int64(info.st_birthtimespec.tv_sec),
                            birthNanoseconds: Int64(info.st_birthtimespec.tv_nsec))
        }
    }

    enum Outcome: Equatable {
        case committed, unchanged, uncertain
    }

    let location: FileLocationName
    let sourceName: String
    let destinationName: String
    let identity: Identity

    /// Serialized values are limited to explicitly supported folders.
    enum FileLocationName: String, Codable {
        case desktop, documents, downloads, home
        var location: FileLocation { FileLocation(rawValue: rawValue)! }
    }

    static func prepare(source: URL, destination: URL, location: FileLocation) throws -> RenameCheckpoint {
        guard let base = location.url?.standardizedFileURL,
              source.deletingLastPathComponent().standardizedFileURL == base,
              destination.deletingLastPathComponent().standardizedFileURL == base,
              FileActionExecutor.cleanName(source.lastPathComponent) == source.lastPathComponent,
              FileActionExecutor.cleanName(destination.lastPathComponent) == destination.lastPathComponent,
              let identity = Identity.read(source),
              let name = FileLocationName(rawValue: location.rawValue) else {
            throw FileActionError.failed("the rename checkpoint could not be prepared")
        }
        return RenameCheckpoint(location: name, sourceName: source.lastPathComponent,
                                destinationName: destination.lastPathComponent, identity: identity)
    }

    func reconcile(in base: URL) -> Outcome {
        guard FileActionExecutor.cleanName(sourceName) == sourceName,
              FileActionExecutor.cleanName(destinationName) == destinationName,
              let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return .uncertain }
        let source = base.appendingPathComponent(sourceName)
        let destination = base.appendingPathComponent(destinationName)
        let sourceExists = names.contains(sourceName)
        let destinationExists = names.contains(destinationName)
        if destinationExists, Identity.read(destination) == identity, !sourceExists {
            return .committed
        }
        if sourceExists, Identity.read(source) == identity, !destinationExists {
            return .unchanged
        }
        return .uncertain
    }

    var resultText: String {
        guard let base = location.location.url else { return "The rename outcome is uncertain. Check the original and destination before retrying." }
        switch reconcile(in: base) {
        case .committed: return "Verified after restart: “\(sourceName)” was renamed to “\(destinationName)” in \(location.location.displayName)."
        case .unchanged: return "Verified after restart: “\(sourceName)” remains in \(location.location.displayName) and the requested destination was absent."
        case .uncertain: return "The rename outcome is uncertain. Check “\(sourceName)” and “\(destinationName)” in \(location.location.displayName) before retrying."
        }
    }
}

struct EventKitWriteCheckpoint: Codable, Equatable {
    enum Destination: String, Codable { case calendar = "Calendar", reminders = "Reminders" }
    enum Phase: String, Codable { case dispatching, acknowledged }

    struct Proof: Codable, Equatable {
        let itemID: String
        let containerID: String
        let payloadDigest: String

        init?(itemID: String, containerID: String, fields: [String]) {
            guard !itemID.isEmpty, !containerID.isEmpty else { return nil }
            self.itemID = itemID
            self.containerID = containerID
            let payload = fields.map { "\($0.utf8.count):\($0)" }.joined()
            payloadDigest = SHA256.hash(data: Data(payload.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    let destination: Destination
    let phase: Phase
    var proof: Proof? = nil

    var resultText: String { resultText(readback: { _ in nil }) }

    func resultText(readback: (Proof) -> Proof?) -> String {
        switch phase {
        case .dispatching:
            if let proof, readback(proof) == proof {
                return "Verified after restart: the approved item was found in \(destination.rawValue)."
            }
            return "The save in \(destination.rawValue) may have completed. Check \(destination.rawValue) before trying again."
        case .acknowledged:
            return "\(destination.rawValue) confirmed the save before Bibbles closed."
        }
    }

    static func commit(to destination: Destination, proof: Proof? = nil,
                       record: ((Self) throws -> Void)?, save: () throws -> Void) throws {
        try Task.checkCancellation()
        try record?(Self(destination: destination, phase: .dispatching, proof: proof))
        try Task.checkCancellation()
        do { try save() }
        catch { throw MacActionError.saveOutcomeUncertain(destination.rawValue) }
        // The provider has already acknowledged the save. If the disk write
        // fails, the durable pre-dispatch record still prevents a blind retry.
        try? record?(Self(destination: destination, phase: .acknowledged))
    }
}

struct RenameCheckpointStore {
    let directory: URL

    init(accountID: String?) throws {
        let digest = SHA256.hash(data: Data((accountID?.lowercased() ?? "signed-out").utf8))
        let account = digest.map { String(format: "%02x", $0) }.joined()
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw FileActionError.failed("the checkpoint folder is unavailable")
        }
        directory = root.appendingPathComponent("Bibbles/RenameCheckpoints/\(account)", isDirectory: true)
    }

    init(directory: URL) { self.directory = directory }

    func save(_ checkpoint: RenameCheckpoint, id: UUID) throws {
        try write(checkpoint, to: file(id))
        try? FileManager.default.removeItem(at: eventKitFile(id))
    }

    func saveEventKit(_ checkpoint: EventKitWriteCheckpoint, id: UUID) throws {
        try write(checkpoint, to: eventKitFile(id))
        try? FileManager.default.removeItem(at: file(id))
    }

    private func write<T: Encodable>(_ checkpoint: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(checkpoint)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    func load(id: UUID) -> RenameCheckpoint? {
        read(RenameCheckpoint.self, from: file(id))
    }

    func loadEventKit(id: UUID) -> EventKitWriteCheckpoint? {
        read(EventKitWriteCheckpoint.self, from: eventKitFile(id))
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url), data.count <= 8_192 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func remove(id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: eventKitFile(id))
    }

    private func eventKitFile(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".eventkit.json", isDirectory: false)
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".json", isDirectory: false)
    }
}

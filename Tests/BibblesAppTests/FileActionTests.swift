import XCTest
@testable import BibblesApp

final class FileActionTests: XCTestCase {
    func testFileRequestsAreDetectedAndStayOffTheScreenPath() {
        let router = IntentRouter()
        let request = #"Hey Bibbles, can u create a empty folder on desktop screen named "Mohit""#
        XCTAssertTrue(router.isFileRequest(request))
        XCTAssertEqual(router.route(transcript: request, mode: .command), .chat(message: request))
        XCTAssertTrue(router.isFileRequest("Rename Mohit to Mohit Singh"))
        XCTAssertTrue(router.isFileRequest("Desktop pe Mohit naam ka folder banao"))
        XCTAssertFalse(router.isFileRequest("how do I rename a file"))
    }

    func testNamesAreCleanedAndUnsafeNamesRejected() {
        XCTAssertEqual(FileActionExecutor.cleanName(" “Mohit” "), "Mohit")
        XCTAssertNil(FileActionExecutor.cleanName("../etc"))
        XCTAssertNil(FileActionExecutor.cleanName("a/b"))
        XCTAssertNil(FileActionExecutor.cleanName(".hidden"))
    }

    func testRenameReconcilesLostResponseWithoutRepeatingWrite() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("original.txt")
        let destination = folder.appendingPathComponent("renamed.txt")
        try Data("example".utf8).write(to: source)
        let identity = try XCTUnwrap(source.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier)
        var calls = 0
        try FileActionExecutor.rename(source, to: destination, in: .desktop, expectedID: identity) { from, to in
            calls += 1
            try FileManager.default.moveItem(at: from, to: to)
            throw NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        }
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
    }

    func testRenameDoesNotTreatDifferentDestinationAsCommitted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("original.txt")
        let destination = folder.appendingPathComponent("renamed.txt")
        try Data("original".utf8).write(to: source)
        let identity = try XCTUnwrap(source.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier)
        XCTAssertThrowsError(try FileActionExecutor.rename(source, to: destination, in: .desktop, expectedID: identity) { from, to in
            try FileManager.default.removeItem(at: from)
            try Data("different".utf8).write(to: to)
            throw NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        }) { error in
            XCTAssertEqual(error as? FileActionError, .uncertain)
            XCTAssertTrue(error.localizedDescription.contains("uncertain"))
        }
    }

    func testRenameCheckpointReconcilesAfterRelaunchWithoutReplaying() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("original.txt")
        let destination = folder.appendingPathComponent("renamed.txt")
        try Data("dummy".utf8).write(to: source)
        let identity = try XCTUnwrap(RenameCheckpoint.Identity.read(source))
        let checkpoint = RenameCheckpoint(location: .desktop, sourceName: source.lastPathComponent,
                                          destinationName: destination.lastPathComponent, identity: identity)
        let store = RenameCheckpointStore(directory: folder.appendingPathComponent("checkpoints"))
        let id = UUID()
        try store.save(checkpoint, id: id)
        XCTAssertEqual(store.load(id: id)?.reconcile(in: folder), .unchanged)
        try FileManager.default.moveItem(at: source, to: destination)
        let restored = try XCTUnwrap(RenameCheckpointStore(directory: store.directory).load(id: id))
        XCTAssertEqual(restored.reconcile(in: folder), .committed)
        try Data("replacement".utf8).write(to: source)
        XCTAssertEqual(restored.reconcile(in: folder), .uncertain)
        store.remove(id: id)
        XCTAssertNil(store.load(id: id))
    }

    func testUncertainRenameIsVisibleInCommandStatus() {
        let issue = UserFacingIssue.present(FileActionError.uncertain)
        XCTAssertTrue(issue.message.contains("uncertain"))
        XCTAssertTrue(issue.message.contains("before retrying"))
    }

    func testEventKitCheckpointDistinguishesLostResponseFromAcknowledgment() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RenameCheckpointStore(directory: directory)
        let id = UUID()
        var saves = 0

        for destination in [EventKitWriteCheckpoint.Destination.calendar, .reminders] {
            XCTAssertThrowsError(try EventKitWriteCheckpoint.commit(to: destination, record: {
                try store.saveEventKit($0, id: id)
            }, save: {
                saves += 1
                XCTAssertEqual(store.loadEventKit(id: id)?.phase, .dispatching)
                throw URLError(.timedOut)
            })) { error in
                XCTAssertTrue(UserFacingIssue.present(error).message.contains("may have completed"))
            }

            let reopened = RenameCheckpointStore(directory: directory)
            XCTAssertEqual(reopened.loadEventKit(id: id)?.phase, .dispatching)
            XCTAssertEqual(reopened.loadEventKit(id: id)?.destination, destination)

            try EventKitWriteCheckpoint.commit(to: destination, record: {
                try store.saveEventKit($0, id: id)
            }, save: { saves += 1 })
            XCTAssertEqual(reopened.loadEventKit(id: id)?.phase, .acknowledged)
        }
        XCTAssertEqual(saves, 4)

        XCTAssertThrowsError(try EventKitWriteCheckpoint.commit(to: .calendar, record: { _ in
            throw CocoaError(.fileWriteNoPermission)
        }, save: { saves += 1 }))
        XCTAssertEqual(saves, 4, "A save requires a durable dispatch checkpoint")
        store.remove(id: id)
        XCTAssertNil(store.loadEventKit(id: id))
    }

    func testInterruptedEventKitRecoveryRequiresTheExactItemAndPayload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RenameCheckpointStore(directory: directory)
        let id = UUID()
        let proof = try XCTUnwrap(EventKitWriteCheckpoint.Proof(itemID: "item", containerID: "list", fields: ["Private title", "Private notes"]))
        var saves = 0
        XCTAssertThrowsError(try EventKitWriteCheckpoint.commit(to: .reminders, proof: proof, record: {
            try store.saveEventKit($0, id: id)
        }, save: {
            saves += 1
            throw URLError(.timedOut)
        }))
        let restored = try XCTUnwrap(RenameCheckpointStore(directory: directory).loadEventKit(id: id))
        XCTAssertTrue(restored.resultText { requested in
            XCTAssertEqual(requested, proof)
            return proof
        }.contains("Verified after restart"))
        for (item, list, fields) in [
            ("other", "list", ["Private title", "Private notes"]),
            ("item", "other", ["Private title", "Private notes"]),
            ("item", "list", ["Private title", "Edited notes"])
        ] {
            XCTAssertTrue(restored.resultText { _ in
                EventKitWriteCheckpoint.Proof(itemID: item, containerID: list, fields: fields)
            }.contains("may have completed"))
        }
        XCTAssertTrue(restored.resultText.contains("may have completed"))
        XCTAssertEqual(saves, 1)
        let json = String(decoding: try JSONEncoder().encode(restored), as: UTF8.self)
        XCTAssertFalse(json.contains("Private"))
        let legacy = Data(#"{"destination":"Calendar","phase":"dispatching"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(EventKitWriteCheckpoint.self, from: legacy).proof)
    }

    func testParsesPlan() throws {
        let text = #"{"action":"create_folder","location":"desktop","name":"Mohit","from":null,"to":null,"note":""}"#
        let data = try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": text]]])
        let plan = try ClaudeFileActionPlanner.parse(data)
        XCTAssertEqual(plan.action, .createFolder)
        XCTAssertEqual(plan.location, .desktop)
        XCTAssertEqual(plan.name, "Mohit")
    }
}

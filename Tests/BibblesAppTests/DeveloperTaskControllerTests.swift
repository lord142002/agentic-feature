import Foundation
import XCTest
@testable import BibblesApp

final class DeveloperTaskControllerTests: XCTestCase {
    private let project = URL(fileURLWithPath: "/fixture/projects.ts")
    private let otherProject = URL(fileURLWithPath: "/other/projects.ts")

    func testLateResultCannotReplaceNewTaskAfterStop() throws {
        var controller = DeveloperTaskController<String>()
        let stopped = try XCTUnwrap(controller.begin(in: project))
        controller.stop()
        let current = try XCTUnwrap(controller.begin(in: project))

        XCTAssertFalse(controller.complete("late", for: stopped, in: project))
        XCTAssertTrue(controller.isRunning)
        XCTAssertTrue(controller.complete("current", for: current, in: project))
        XCTAssertEqual(controller.takeProposal(in: project), "current")
        XCTAssertNil(controller.takeProposal(in: project))
    }

    func testPrivatePauseInvalidatesInFlightWorkAndRequiresFreshAuthorizedScope() throws {
        var controller = DeveloperTaskController<String>()
        let ticket = try XCTUnwrap(controller.begin(in: project))

        controller.enterPrivatePause(in: project)
        controller.stop()
        XCTAssertFalse(controller.permitsResult(for: ticket, in: project))
        XCTAssertNil(controller.begin(in: project))
        XCTAssertEqual(controller.resume(in: otherProject, check: { XCTFail("Wrong scope"); return true }), .stillPrivate)
        XCTAssertEqual(controller.resume(in: project, check: { false }), .stillPrivate)
        XCTAssertTrue(controller.isPrivate)
        XCTAssertEqual(controller.resume(in: project, check: { true }), .resumed)
        XCTAssertFalse(controller.complete("late", for: ticket, in: project))
        XCTAssertNotNil(controller.begin(in: project))
    }

    func testProposalCanOnlyBeConsumedInItsOriginalScope() throws {
        var controller = DeveloperTaskController<String>()
        let ticket = try XCTUnwrap(controller.begin(in: project))

        XCTAssertFalse(controller.complete("wrong project", for: ticket, in: otherProject))
        XCTAssertTrue(controller.complete("right project", for: ticket, in: project))
        XCTAssertNil(controller.takeProposal(in: otherProject))
        XCTAssertEqual(controller.takeProposal(in: project), "right project")
    }

    func testScopeRevocationClearsProposal() throws {
        var controller = DeveloperTaskController<String>()
        let ticket = try XCTUnwrap(controller.begin(in: project))
        XCTAssertTrue(controller.complete("patch", for: ticket, in: project))

        controller.revokeScope()
        XCTAssertNil(controller.takeProposal(in: project))
        XCTAssertFalse(controller.complete("late", for: ticket, in: project))
    }
}

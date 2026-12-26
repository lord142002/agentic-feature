#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

final class IllustrationProviderTests: XCTestCase {
    @MainActor
    func testStreamsOnlyCompletedValidatedStagesOnce() throws {
        var received: [IllustrationStep] = []
        let accumulator = IllustrationAccumulator { received.append($0) }
        let first = #"{"title":"An atom","steps":[{"narration":"Nucleus ⚛","items":[{"shape":"circle","x":500,"y":300,"r":30}]}"#
        let second = first + #",{"narration":"Electrons","items":[{"shape":"circle","x":500,"y":120,"r":12}]}]}"#
        accumulator.beginAttempt()
        accumulator.receive(String(first.dropLast()))
        XCTAssertEqual(received.count, 0)
        accumulator.receive(first)
        XCTAssertEqual(received.count, 1)
        accumulator.receive(first)
        XCTAssertEqual(received.count, 1)
        accumulator.receive(second)
        accumulator.finishAttempt(second)
        XCTAssertEqual(received.count, 2)
        XCTAssertEqual(received, accumulator.plan.steps)
        XCTAssertEqual(accumulator.plan.title, "An atom")
        XCTAssertEqual(accumulator.plan.explanation, "Nucleus ⚛\n\nElectrons")
        XCTAssertFalse(accumulator.needsRepair)
        for step in received {
            let strokes = try LiveDrawing.parse(step.sceneJSON, aspect: 16.0 / 9.0).get()
            XCTAssertEqual(strokes.count, 1)
            XCTAssertFalse(try XCTUnwrap(strokes.first).instant)
        }
    }

    @MainActor
    func testTransparentIllustrationFiltersBlanketFillsWithoutARepairCall() throws {
        let accumulator = IllustrationAccumulator { _ in }
        accumulator.beginAttempt()
        let reply = ##"{"title":"Atom","steps":[{"narration":"Atom","items":[{"shape":"rect","x":0,"y":0,"w":1000,"h":600,"fill":"white","stroke":false},{"shape":"path","commands":[["M",20,20],["L",980,20],["L",980,580],["L",20,580],["Z"]],"fill":"#222222"},{"shape":"circle","x":500,"y":300,"r":80,"fill":"white"}]}]}"##
        accumulator.finishAttempt(reply)
        XCTAssertFalse(accumulator.needsRepair)
        XCTAssertTrue(accumulator.warnings.isEmpty)
        let stage = try XCTUnwrap(accumulator.plan.steps.first)
        let strokes = try LiveDrawing.parse(stage.sceneJSON, aspect: 16.0 / 9.0).get()
        XCTAssertEqual(strokes.count, 1)
        XCTAssertEqual(strokes.first?.fill, 0xFFFFFF)
        XCTAssertFalse(stage.sceneJSON.contains("222222"))
        XCTAssertFalse(stage.sceneJSON.contains("rect"))
    }

    @MainActor
    func testInvalidItemRetainsSiblingAndIncompleteStageIsNotDrawn() throws {
        var received: [IllustrationStep] = []
        let accumulator = IllustrationAccumulator { received.append($0) }
        accumulator.beginAttempt()
        let text = #"{"title":"Guitar","steps":[{"narration":"Body","items":[{"shape":"rect","x":100,"y":200,"w":200,"h":100},{"shape":"unknown"}]},{"narration":"Strings","items":[{"shape":"line"#
        accumulator.receive(text)
        accumulator.finishInterruptedAttempt()
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(try LiveDrawing.parse(try XCTUnwrap(received.first).sceneJSON).get().count, 1)
        XCTAssertTrue(accumulator.needsRepair)
        XCTAssertFalse(accumulator.warnings.isEmpty)
        XCTAssertFalse(received[0].sceneJSON.contains("unknown"))
        let repairPrompt = IllustrationProvider.repairPrompt("Draw a guitar", partial: accumulator.plan, reasons: accumulator.warnings)
        XCTAssertTrue(repairPrompt.contains("only missing or invalid components"))
        XCTAssertTrue(repairPrompt.contains("Body") == false)
        XCTAssertTrue(repairPrompt.contains("rect"))
    }

    @MainActor
    func testRepairAppendsNewStageWithoutReplayingAnEarlierOne() throws {
        var received: [IllustrationStep] = []
        let accumulator = IllustrationAccumulator { received.append($0) }
        accumulator.beginAttempt()
        let incomplete = #"{"title":"Eye","steps":[{"narration":"Eye","items":[{"shape":"circle","x":500,"y":300,"r":120}]}"#
        accumulator.receive(incomplete)
        accumulator.finishInterruptedAttempt()
        let first = try XCTUnwrap(received.first)
        accumulator.beginAttempt()
        let repair = #"{"title":"Repair","steps":[{"narration":"Pupil","items":[{"shape":"circle","x":500,"y":300,"r":40}]}]}"#
        accumulator.finishAttempt(repair)
        XCTAssertEqual(received.count, 2)
        XCTAssertEqual(received.first, first)
        XCTAssertEqual(accumulator.pieces, 2)
        XCTAssertFalse(accumulator.needsRepair)
        let prompt = IllustrationProvider.userPrompt("Change eye color", previous: accumulator.plan)
        XCTAssertTrue(prompt.contains("rebuild the entire scene including unchanged parts"))
        XCTAssertTrue(prompt.contains(first.sceneJSON))
    }

    func testPrecisionRequestsIncludeShortSubjectDrawings() {
        XCTAssertTrue(IllustrationProvider.prefersPrecision("Draw guitar", revising: false))
        XCTAssertTrue(IllustrationProvider.prefersPrecision("Explain the periodic table", revising: false))
        XCTAssertFalse(IllustrationProvider.prefersPrecision("Draw a rough sketch", revising: false))
        XCTAssertFalse(IllustrationProvider.prefersPrecision("Change the color", revising: true))
        XCTAssertTrue(IllustrationProvider.systemPrompt.contains("attachment anchor coordinates"))
        XCTAssertTrue(IllustrationProvider.systemPrompt.contains("six continuous parallel strings"))
        XCTAssertTrue(IllustrationProvider.systemPrompt.contains("explicit hex color"))
    }

    @MainActor
    func testPartCoveragePromptsRepairOnlyForOmittedPlannedParts() {
        var received: [IllustrationStep] = []
        let accumulator = IllustrationAccumulator { received.append($0) }
        accumulator.beginAttempt()
        let missing = #"{"title":"Mechanical object","layout":"Horizontal axis y=300","parts":["body","shaft"],"steps":[{"narration":"Body","parts":["Body"],"items":[{"shape":"rect","x":100,"y":100,"w":200,"h":300}]}]}"#
        accumulator.finishAttempt(missing)
        XCTAssertEqual(received.count, 1)
        XCTAssertTrue(accumulator.needsRepair)
        XCTAssertTrue(accumulator.warnings.contains { $0.contains("missing planned parts: shaft") })
        accumulator.beginAttempt()
        let repaired = #"{"title":"Repair","layout":"Horizontal axis y=300","parts":["shaft"],"steps":[{"narration":"Shaft","parts":["shaft"],"items":[{"shape":"rect","x":300,"y":275,"w":400,"h":50}]}]}"#
        accumulator.finishAttempt(repaired)
        XCTAssertEqual(received.count, 2)
        XCTAssertFalse(accumulator.needsRepair)
    }

    @MainActor
    func testInterruptedHeaderPreservesOriginalAxisAndCumulativePartCoverage() {
        var received: [IllustrationStep] = []
        let accumulator = IllustrationAccumulator { received.append($0) }
        accumulator.beginAttempt()
        let prefix = #"{"title":"Guitar","layout":"Horizontal [bridge x=200] to headstock; key \"steps\" stays quoted","parts":["body","bridge","soundhole","neck","headstock"],"steps":[{"narration":"Body","parts":["body","bridge","soundhole"],"items":[{"shape":"circle","x":200,"y":300,"r":80}]},{"narration":"unfinished"#
        accumulator.receive(prefix)
        accumulator.finishInterruptedAttempt()
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(accumulator.plan.title, "Guitar")
        XCTAssertEqual(accumulator.requiredParts.count, 5)
        XCTAssertEqual(accumulator.coveredParts, Set(["body", "bridge", "soundhole"]))
        let message = IllustrationProvider.repairPrompt("Draw guitar", partial: accumulator.plan, reasons: accumulator.warnings,
                                                        layout: accumulator.layout, requiredParts: accumulator.requiredParts,
                                                        coveredParts: accumulator.coveredParts)
        XCTAssertTrue(message.contains("Horizontal [bridge x=200]"))
        XCTAssertTrue(message.contains("Already rendered: body, bridge, soundhole"))
        XCTAssertTrue(message.contains("Still missing: neck, headstock"))
        accumulator.beginAttempt()
        let repair = #"{"title":"Repair","layout":"Different layout","parts":["body","bridge","soundhole","neck","headstock"],"steps":[{"narration":"Neck and headstock","parts":["neck","headstock"],"items":[{"shape":"rect","x":280,"y":285,"w":550,"h":30}]}]}"#
        accumulator.finishAttempt(repair)
        XCTAssertEqual(received.count, 2)
        XCTAssertFalse(accumulator.needsRepair)
        XCTAssertTrue(accumulator.warnings.isEmpty)
        XCTAssertEqual(accumulator.plan.title, "Guitar")
        XCTAssertTrue(accumulator.layout?.hasPrefix("Horizontal") == true)
    }

    @MainActor
    func testStageBudgetAndResponseBudget() throws {
        let accumulator = IllustrationAccumulator { _ in }
        let stage = #"{"narration":"A dot","items":[{"shape":"dot","x":50,"y":50}]}"#
        let text = #"{"title":"Dots","steps":["#
            + Array(repeating: stage, count: IllustrationProvider.maxStages + 1).joined(separator: ",") + "]}"
        accumulator.beginAttempt()
        accumulator.finishAttempt(text)
        XCTAssertEqual(accumulator.steps.count, IllustrationProvider.maxStages)
        XCTAssertTrue(accumulator.needsRepair)
        XCTAssertFalse(accumulator.hasRoom)
        let oversized = IllustrationAccumulator { _ in XCTFail("No oversized geometry may be rendered") }
        oversized.beginAttempt()
        oversized.receive(String(repeating: "x", count: IllustrationProvider.maxResponseBytes + 1))
        XCTAssertTrue(oversized.needsRepair)
        XCTAssertTrue(oversized.steps.isEmpty)
    }
}
#endif

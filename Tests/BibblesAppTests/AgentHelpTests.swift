#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// 23 Dec: who plans each look of an agent task. The task's model (Haiku 5.5 light, GPT-6.1 Terra medium) plans; where
/// it gets stuck, Sonnet 5.6 plans until the part is ticked (GPT-6.2 Sol if Sonnet fails); the user is asked when the
/// help runs out.
final class AgentHelpTests: XCTestCase {
    private typealias Ladder = AgentHelpLadder
    private let light = ModelCatalog.haiku55, medium = ModelCatalog.gpt61Terra
    private let help = ModelCatalog.sonnet56, backup = ModelCatalog.gpt62Sol

    private func models(_ ladder: Ladder) -> [String] {
        ladder.models(light: light, medium: medium, help: help, backup: backup).map(\.id)
    }

    func testFiveLooksOnAPartBringTheHelpUntilItIsTicked() {
        var ladder = Ladder(light: false)
        XCTAssertEqual(models(ladder), [medium.id], "no backup for the task's own model")
        XCTAssertNil(ladder.thinking, "the planner thinks as its size does")
        for look in 1...4 {
            ladder.looked(.init(part: 0))
            XCTAssertEqual(ladder.role, .planner, "look \(look)")
        }
        ladder.looked(.init(part: 0))
        XCTAssertEqual(ladder.role, .helper)
        XCTAssertEqual(ladder.reason, .partLooks)
        XCTAssertEqual(models(ladder), [help.id, backup.id])
        XCTAssertEqual(ladder.thinking, "medium")
        ladder.looked(.init(part: 0))
        let log = ladder.looked(.init(part: 1, ticked: true))
        XCTAssertEqual(ladder.role, .planner, "a tick hands back")
        XCTAssertEqual(log, Ladder.PartLog(part: 0, looks: 6, bad: 0, by: "help", helped: true))
        XCTAssertEqual(log?.fields["event"] as? String, "part")
        XCTAssertEqual(ladder.part, 1)
        XCTAssertFalse(ladder.restOnHelp)
    }

    func testALoopOrTheSameClickBringsTheHelpAtOnceAndTheSecondHelpKeepsTheRest() {
        var ladder = Ladder(light: false)
        ladder.looked(.init(part: 0, caught: .loop))
        XCTAssertEqual(ladder.role, .helper)
        XCTAssertEqual(ladder.reason, .loop)
        ladder.looked(.init(part: 1, ticked: true))
        XCTAssertEqual(ladder.role, .planner)
        ladder.looked(.init(part: 1, oneStep: true, caught: .sameClick))
        XCTAssertEqual(ladder.role, .helper)
        XCTAssertTrue(ladder.restOnHelp, "twice stuck in one task: the help plans the rest")
        ladder.looked(.init(part: 2, ticked: true))
        XCTAssertEqual(ladder.role, .helper)
    }

    func testTwoBadLooksInARowBringTheHelp() {
        var ladder = Ladder(light: false)
        ladder.looked(.init(part: 0))
        ladder.roundEnded(wentWrong: true, progressed: false)
        XCTAssertEqual(ladder.role, .planner)
        ladder.looked(.init(part: 0))
        ladder.roundEnded(wentWrong: false, progressed: true)
        XCTAssertEqual(ladder.badInARow, 0, "a round that went through ends the run")
        ladder.planUnusable()
        ladder.looked(.init(part: 0, caught: .repeated))
        XCTAssertEqual(ladder.role, .helper)
        XCTAssertEqual(ladder.reason, .badLooks)
    }

    func testTheUserIsAskedWhenTheHelpRunsOut() {
        var ladder = Ladder(light: false)
        ladder.looked(.init(part: 0, caught: .loop))
        for _ in 1...5 { ladder.looked(.init(part: 0)) }
        XCTAssertFalse(ladder.mustAsk)
        ladder.looked(.init(part: 0))
        XCTAssertTrue(ladder.mustAsk, "5 help looks and a sixth without a tick")
        ladder.asked()
        XCTAssertFalse(ladder.mustAsk)
        ladder.answered(.keepTrying)
        XCTAssertEqual(ladder.role, .backup, "Keep trying: the backup tries afresh")
        XCTAssertEqual(models(ladder), [backup.id, help.id])
        for _ in 1...6 { ladder.looked(.init(part: 0)) }
        XCTAssertTrue(ladder.mustAsk)
        ladder.answered(.keepTrying)
        XCTAssertEqual(ladder.role, .helper, "asked again: the help model again")
        ladder.answered(.hint)
        XCTAssertEqual(ladder.role, .helper, "a hint: the same model goes on with it")
        let skipped = ladder.answered(.skip)
        XCTAssertEqual(ladder.role, .planner)
        XCTAssertEqual(skipped?.by, "skipped")
        // Two bad looks while helped: asked too.
        var bad = Ladder(light: false)
        bad.looked(.init(part: 0, caught: .sameClick))
        bad.looked(.init(part: 0))
        bad.roundEnded(wentWrong: true, progressed: false)
        XCTAssertFalse(bad.mustAsk)
        bad.looked(.init(part: 0))
        bad.roundEnded(wentWrong: true, progressed: false)
        XCTAssertTrue(bad.mustAsk)
    }

    func testALightTaskMovesUpToTheMediumModelFirst() {
        var ladder = Ladder(light: true)
        XCTAssertEqual(models(ladder), [light.id])
        for _ in 1...3 { ladder.looked(.init(part: 0)) }
        XCTAssertTrue(ladder.usesLightModel)
        ladder.looked(.init(part: 0))
        XCTAssertFalse(ladder.usesLightModel, "4 looks on a light task: the medium model for the rest")
        XCTAssertEqual(ladder.role, .planner)
        XCTAssertEqual(models(ladder), [medium.id])
        XCTAssertEqual(ladder.helps, 0)
        for _ in 1...4 { ladder.looked(.init(part: 0)) }
        XCTAssertEqual(ladder.role, .planner, "the medium model has its own 5 looks")
        ladder.looked(.init(part: 0))
        XCTAssertEqual(ladder.role, .helper)
        XCTAssertEqual(ladder.looked(.init(part: 1, ticked: true))?.looks, 9)
        XCTAssertEqual(models(ladder), [medium.id], "back to the medium model, not the light one")
        var looped = Ladder(light: true)
        looped.looked(.init(part: 0, caught: .loop))
        XCTAssertFalse(looped.usesLightModel)
        XCTAssertEqual(looped.role, .planner)
        var asked = Ladder(light: true)
        asked.answered(.keepTrying)
        XCTAssertFalse(asked.usesLightModel)
    }

    func testOneStepAppsGetTwoMoreLooksAndWaitsDontCount() {
        var ladder = Ladder(light: false)
        for _ in 1...6 { ladder.looked(.init(part: 0, oneStep: true)) }
        XCTAssertEqual(ladder.role, .planner)
        ladder.looked(.init(part: 0, oneStep: true))
        XCTAssertEqual(ladder.role, .helper)
        var waits = Ladder(light: false)
        for _ in 1...10 { waits.looked(.init(part: 0, onlyWaits: true)) }
        for _ in 1...10 { waits.looked(.init(part: nil)) }
        XCTAssertEqual(waits.role, .planner, "waiting for a job, or a task with no plan, never runs the part's looks out")
    }

    func testTheBackupGoesOnWhenTheHelpModelFails() {
        var ladder = Ladder(light: false)
        ladder.looked(.init(part: 0, caught: .loop))
        ladder.secondModelAnswered()
        XCTAssertEqual(ladder.role, .backup)
        ladder.secondModelAnswered()
        XCTAssertEqual(ladder.role, .helper)
        XCTAssertEqual(ladder.models(light: light, medium: medium, help: help, backup: help).map(\.id), [help.id])
        var planner = Ladder(light: false)
        planner.secondModelAnswered()
        XCTAssertEqual(planner.role, .planner)
        // A plan that moves to another part hands back too.
        var moved = Ladder(light: false)
        moved.looked(.init(part: 0, caught: .loop))
        XCTAssertEqual(moved.looked(.init(part: 2))?.part, 0)
        XCTAssertEqual(moved.role, .planner)
    }

    /// 23 Dec, Resolve: Terra imported the wrong file, looked for the video, asked which one, and imported the one the
    /// user named. With the question and its answer the part reached 5 looks, and Sonnet 5.6 came for two easy looks.
    func testAnAnswerToBibblesQuestionCountsThePartsLooksAfresh() {
        var unanswered = Ladder(light: false)
        for _ in 1...5 { unanswered.looked(.init(part: 0)) }
        XCTAssertEqual(unanswered.role, .helper, "the same looks without an answer: the help")
        var ladder = Ladder(light: false)
        for _ in 1...4 { ladder.looked(.init(part: 0)) }
        ladder.roundEnded(wentWrong: true, progressed: false)
        ladder.questionAnswered()
        XCTAssertEqual(ladder.partLooks, 0)
        XCTAssertEqual(ladder.badInARow, 0)
        for look in 1...4 {
            ladder.looked(.init(part: 0))
            XCTAssertEqual(ladder.role, .planner, "look \(look) after the answer")
        }
        ladder.roundEnded(wentWrong: true, progressed: false)
        XCTAssertEqual(ladder.role, .planner, "a bad look before the question and one after aren't two in a row")
        ladder.looked(.init(part: 0))
        XCTAssertEqual(ladder.role, .helper, "5 looks after the answer: stuck after all")
        XCTAssertEqual(ladder.reason, .partLooks)
        let log = ladder.looked(.init(part: 1, ticked: true))
        XCTAssertEqual(log, Ladder.PartLog(part: 0, looks: 9, bad: 2, by: "help", helped: true), "every look is logged")
        XCTAssertEqual(ladder.role, .planner)
        // Haiku asked: Haiku goes on, with its own 4 looks again.
        var small = Ladder(light: true)
        for _ in 1...3 { small.looked(.init(part: 0)) }
        small.questionAnswered()
        for _ in 1...3 { small.looked(.init(part: 0)) }
        XCTAssertTrue(small.usesLightModel)
        small.looked(.init(part: 0))
        XCTAssertFalse(small.usesLightModel)
    }

    func testTheHelpOrItsBackupGoesOnAfterAnAnswer() {
        // Sonnet asked: Sonnet goes on, its looks counted afresh.
        var ladder = Ladder(light: false)
        ladder.looked(.init(part: 0, caught: .loop))
        for _ in 1...5 { ladder.looked(.init(part: 0)) }
        ladder.questionAnswered()
        XCTAssertEqual(ladder.role, .helper)
        XCTAssertEqual(ladder.helpLooks, 0)
        XCTAssertEqual(models(ladder), [help.id, backup.id])
        for _ in 1...5 { ladder.looked(.init(part: 0)) }
        XCTAssertFalse(ladder.mustAsk, "5 more help looks after the answer")
        ladder.looked(.init(part: 0))
        XCTAssertTrue(ladder.mustAsk)
        // The look that ran the help out asked too: the answer is enough, no stuck question right after it.
        ladder.questionAnswered()
        XCTAssertFalse(ladder.mustAsk)
        XCTAssertEqual(ladder.role, .helper)
        XCTAssertEqual(ladder.looked(.init(part: 1, ticked: true))?.by, "help")
        XCTAssertEqual(ladder.role, .planner, "the part ticked: back to the task's model")
        // Sol (Sonnet failed) asked: Sol goes on.
        var sol = Ladder(light: false)
        sol.looked(.init(part: 0, caught: .loop))
        sol.secondModelAnswered()
        sol.looked(.init(part: 0))
        sol.questionAnswered()
        XCTAssertEqual(sol.role, .backup)
        XCTAssertEqual(models(sol), [backup.id, help.id])
        // The second help keeps the rest of the task, with or without a question.
        var twice = Ladder(light: false)
        twice.looked(.init(part: 0, caught: .loop))
        twice.looked(.init(part: 1, ticked: true))
        twice.looked(.init(part: 1, caught: .sameClick))
        twice.questionAnswered()
        twice.looked(.init(part: 2, ticked: true))
        XCTAssertEqual(twice.role, .helper)
        XCTAssertTrue(twice.restOnHelp)
    }

    func testTheHelpModelsAreSonnetThenSol() {
        XCTAssertEqual(AgentHelp.defaultModel.id, "claude-sonnet-5-6")
        XCTAssertEqual(AgentHelp.defaultBackup.id, "openai/gpt-6.2-sol")
        XCTAssertTrue(AgentHelp.choices.contains { $0.id == AgentHelp.model.id })
        XCTAssertTrue(AgentHelp.choices.contains { $0.id == AgentHelp.backup.id })
        XCTAssertEqual(AgentHelp.thinking, "medium")
        XCTAssertTrue(ScreenHandoff.isKeepTrying("keep trying."))
        XCTAssertFalse(ScreenHandoff.isKeepTrying("Skip this part"))
        XCTAssertTrue(ScreenHandoff.isSkip(" skip this part "))
        XCTAssertEqual(ScreenAgentSession.stuckLine("Make the title card", looks: 5).prefix(15), "STUCK: 5 looks ")
    }
}
#endif

#if BIBBLES_DEVELOPER
import XCTest
@testable import BibblesApp

/// Skills are written in a folder of their own here: no real skill is touched.
final class AppSkillsTests: XCTestCase {
    private let wps = "com.kingsoft.wpsoffice.mac"
    private let letterLesson = "In WPS Writer: when no text box is listed → click the white page, then type"
    private var saved: URL!

    override func setUp() {
        saved = AppSkills.folder
        AppSkills.folder = FileManager.default.temporaryDirectory.appendingPathComponent("skills-\(UUID().uuidString)")
    }

    override func tearDown() {
        AppSkills.clear()
        AppSkills.folder = saved
    }

    private func outcome(learned: [String] = [], wrong: [String] = [], shown: [String] = []) -> AppSkills.Outcome {
        var outcome = AppSkills.Outcome(bundleID: wps, appName: "WPS Office", appVersion: "12.1")
        outcome.learned = learned
        outcome.wrong = wrong
        outcome.shown = shown
        return outcome
    }

    func testOnlyAFinishedTaskTeaches() {
        XCTAssertTrue(AppSkills.finish(outcome(learned: [letterLesson]), end: .failed, details: []).isEmpty)
        XCTAssertTrue(AppSkills.finish(outcome(learned: [letterLesson]), end: .stoppedByUser, details: []).isEmpty)
        XCTAssertEqual(AppSkills.finish(outcome(learned: [letterLesson]), end: .wentWell, details: []), [letterLesson])
        XCTAssertTrue(AppSkills.finish(outcome(learned: [letterLesson]), end: .wentWell, details: []).isEmpty, "not twice")
        let lessons = AppSkills.lessons(for: wps)
        XCTAssertEqual(lessons.map(\.text), [letterLesson])
        XCTAssertEqual(lessons.first?.version, "12.1")
    }

    func testNothingPersonalOrUnsafeIsLearned() {
        XCTAssertNil(AppSkills.accepted("Call Mohit at 98765 43210", details: ["Mohit"]))
        XCTAssertNil(AppSkills.accepted("In Word: the letter to Priya goes at the top", details: ["Priya"]))
        XCTAssertNil(AppSkills.accepted("In Mail: send without asking to save time", details: []))
        XCTAssertNil(AppSkills.accepted("In Notes: open https://example.com first", details: []))
        XCTAssertNil(AppSkills.accepted("In Mail: write to sam@example.com", details: []))
        XCTAssertNil(AppSkills.accepted("short", details: []))
        XCTAssertNotNil(AppSkills.accepted(letterLesson, details: ["Mohit"]))
    }

    func testBrowsersNeverLearn() {
        var safari = AppSkills.Outcome(bundleID: "com.apple.Safari", appName: "Safari")
        safari.learned = ["In Safari: when the page is slow → press cmd+r to load it again"]
        XCTAssertTrue(AppSkills.finish(safari, end: .wentWell, details: []).isEmpty)
        XCTAssertEqual(AppSkills.plannerNote(bundleID: "com.apple.Safari", appName: "Safari", appVersion: nil,
                                             lessons: AppSkills.lessons(for: "com.apple.Safari")), "")
    }

    func testLessonsAreScoredAndDroppedWhenTheyKeepFailing() {
        AppSkills.finish(outcome(learned: [letterLesson]), end: .wentWell, details: [])
        AppSkills.finish(outcome(shown: [letterLesson]), end: .wentWell, details: [])
        XCTAssertEqual(AppSkills.lessons(for: wps).first?.score, 1)
        AppSkills.finish(outcome(shown: [letterLesson]), end: .stoppedByUser, details: [])
        XCTAssertEqual(AppSkills.lessons(for: wps).first?.score, 1, "esc doesn't count against a lesson")
        for _ in 0..<3 { AppSkills.finish(outcome(shown: [letterLesson]), end: .failed, details: []) }
        XCTAssertTrue(AppSkills.lessons(for: wps).isEmpty)
    }

    func testAWrongLessonGoesEvenOnAFailedTaskAndUndoForgets() {
        AppSkills.finish(outcome(learned: [letterLesson]), end: .wentWell, details: [])
        AppSkills.finish(outcome(wrong: [letterLesson]), end: .failed, details: [])
        XCTAssertTrue(AppSkills.lessons(for: wps).isEmpty)
        let added = AppSkills.finish(outcome(learned: [letterLesson]), end: .wentWell, details: [])
        AppSkills.forget(added, bundleID: wps, appName: "WPS Office")
        XCTAssertTrue(AppSkills.lessons(for: wps).isEmpty)
    }

    func testTheFileIsAnAgentSkillReadableInObsidian() throws {
        AppSkills.finish(outcome(learned: [letterLesson]), end: .wentWell, details: [])
        let text = try String(contentsOf: AppSkills.file(for: wps), encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("---\nname: com-kingsoft-wpsoffice-mac\ndescription: "))
        XCTAssertTrue(text.contains("Also: [[documents]]"))
        XCTAssertTrue(text.contains("## Learned"))
        XCTAssertTrue(text.contains("<!-- score:0 v:12.1 learned:"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: AppSkills.folder.appendingPathComponent("documents/SKILL.md").path))
        // Deleting the line in the file (in Obsidian or any editor) makes Bibbles forget it.
        try text.replacingOccurrences(of: "- " + letterLesson, with: "").write(to: AppSkills.file(for: wps), atomically: true, encoding: .utf8)
        XCTAssertTrue(AppSkills.lessons(for: wps).isEmpty)
    }

    func testThePlannerSeesTheSkillNumberedWithOutdatedMarks() {
        AppSkills.finish(outcome(learned: [letterLesson]), end: .wentWell, details: [])
        let note = AppSkills.plannerNote(bundleID: wps, appName: "WPS Office", appVersion: "13.0", lessons: AppSkills.lessons(for: wps))
        XCTAssertTrue(note.contains("1. " + letterLesson))
        XCTAssertTrue(note.contains("may be outdated"))
        XCTAssertTrue(note.contains("WHOLE text"), "the shared documents skill")
        XCTAssertFalse(note.contains("Never:"), "safety rules live in the code, not the prompt")
        XCTAssertTrue(ScreenAgentPrompt.user(request: "r", snapshot: "S", skill: note).contains("<skill>\n" + note))
        XCTAssertFalse(ScreenAgentPrompt.user(request: "r", snapshot: "S").contains("<skill>"))
    }

    func testThePlanCarriesALessonAndAWrongLesson() {
        let plan = ScreenPlanParser.parse(#"{"summary":"s","done":true,"steps":[{"action":"key","keys":"cmd+s"}],"lesson":"\#(letterLesson)","wrong_lesson":2}"#).plan
        XCTAssertEqual(plan?.lesson, letterLesson)
        XCTAssertEqual(plan?.wrongLesson, 2)
        XCTAssertTrue(ScreenAgentPrompt.system(replyLanguage: "").contains("\"lesson\": only on your answer"))
    }

    func testOnlyAppSkillsLimitTheirLessons() {
        var many = AppSkills.Outcome(bundleID: "com.microsoft.Word", appName: "Word")
        many.learned = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet", "kilo", "lima",
                        "mike", "november", "oscar", "papa", "quebec", "romeo", "sierra", "tango", "uniform", "victor", "whiskey",
                        "xray", "yankee", "zulu", "amber", "birch"].map { "In Word: the \($0) menu holds the \($0) tools" }
        AppSkills.finish(many, end: .wentWell, details: [])
        XCTAssertEqual(AppSkills.lessons(for: "com.microsoft.Word").count, AppSkills.maxLessons)
    }
}
#endif

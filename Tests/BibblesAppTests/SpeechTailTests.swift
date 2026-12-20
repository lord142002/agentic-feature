import XCTest
@testable import BibblesApp

final class SpeechTailTests: XCTestCase {
    private let rate = 24_000

    private func pcm(_ samples: [Int16]) -> Data { samples.withUnsafeBytes { Data($0) } }

    private func voiced(_ seconds: Double) -> [Int16] {
        (0..<Int(seconds * Double(rate))).map { index in
            let t = Double(index) / Double(rate)
            return Int16(6000 * (0.6 * sin(2 * .pi * 125 * t) + 0.3 * sin(2 * .pi * 250 * t) + 0.1 * sin(2 * .pi * 375 * t)))
        }
    }

    private func silence(_ seconds: Double) -> [Int16] { [Int16](repeating: 0, count: Int(seconds * Double(rate))) }

    private func clicks(_ seconds: Double) -> [Int16] {
        var out = silence(seconds)
        var index = 30
        while index + 1 < out.count { out[index] = 20_000; out[index + 1] = -18_000; index += 700 }
        return out
    }

    func testACrackleAfterTheLastWordIsCutAndAShortLastWordStays() {
        let crackle = SpeechTail.cleaned(pcm(voiced(2) + silence(0.1) + clicks(0.15)))
        XCTAssertGreaterThanOrEqual(crackle.trimmedMilliseconds, 150)
        XCTAssertLessThanOrEqual(crackle.trimmedMilliseconds, 260)
        XCTAssertEqual(SpeechTail.cleaned(pcm(voiced(2) + silence(0.12) + voiced(0.25))).trimmedMilliseconds, 0)
        let plain = SpeechTail.cleaned(pcm(voiced(2)))
        XCTAssertEqual(plain.trimmedMilliseconds, 0)
        XCTAssertEqual(plain.pcm.count, voiced(2).count * 2)
    }

    /// The 9:36 PM recording: a dense 0.15 s burst about 0.5 s after every line's last word.
    func testASoundLongAfterTheLastWordIsCut() {
        let burst = voiced(0.05) + silence(0.02) + voiced(0.1)
        XCTAssertGreaterThanOrEqual(SpeechTail.cleaned(pcm(voiced(2) + silence(0.55) + burst)).trimmedMilliseconds, 400)
        XCTAssertEqual(SpeechTail.cleaned(pcm(voiced(2) + silence(0.4) + voiced(0.35))).trimmedMilliseconds, 0)
    }

#if BIBBLES_DEVELOPER
    func testTheFallbackVoiceMatchesTheChosenOne() throws {
        XCTAssertEqual(OpenAISpeech.voice(like: "Achird"), "ash")
        XCTAssertEqual(OpenAISpeech.voice(like: "Kore"), "sage")
        XCTAssertEqual(OpenAISpeech.voice(like: ""), "sage")
        XCTAssertEqual(OpenAISpeech.voice(like: "Unknown"), "coral")
        let request = try LocalBackend.openAISpeechRequest(text: "Hi", voice: "Charon", key: "test")
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["voice"] as? String, "onyx")
    }
#endif
}

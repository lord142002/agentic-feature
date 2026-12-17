#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import XCTest
@testable import BibblesApp

@MainActor
final class GeminiLiveAdapterTests: XCTestCase {
    func testDesktopTaskRecognitionRequiresAnAction() {
        for text in ["Click the green button", "Please write hello in Notes", "Open Safari then find the score"] {
            XCTAssertTrue(GeminiLiveAdapter.isDesktopTask(text), text)
        }
        for text in ["What color am I wearing?", "Don't click send", "I might open Safari", "write"] {
            XCTAssertFalse(GeminiLiveAdapter.isDesktopTask(text), text)
        }
    }
    func testClickAllowlistAdmitsNavigationAndRejectsWritesAndTextFields() {
        for (label, role, allowed) in [
            (" Next ", "AXButton", true),
            ("View details", "AXLink", true),
            ("Send", "AXButton", false),
            ("Purchase", "AXButton", false),
            ("Delete", "AXButton", false),
            ("next", "AXTextField", false),
            ("Next and Send", "AXButton", false),
        ] {
            let control = ScreenControl(role: role, title: label, isOn: nil, options: [])
            XCTAssertEqual(GeminiLiveAdapter.mayOfferClick(control), allowed, label)
        }
    }

    func testSpokenClickRequiresAnExactPositiveCommand() {
        XCTAssertTrue(GeminiLiveAdapter.spokenClickMatches("Please click the Next.", label: "Next"))
        XCTAssertTrue(GeminiLiveAdapter.spokenClickMatches("Press show details please", label: "Show details"))
        XCTAssertFalse(GeminiLiveAdapter.spokenClickMatches("Don't click Next", label: "Next"))
        XCTAssertFalse(GeminiLiveAdapter.spokenClickMatches("Click Previous", label: "Next"))
        XCTAssertFalse(GeminiLiveAdapter.spokenClickMatches("The screen says click Next", label: "Next"))
        XCTAssertFalse(GeminiLiveAdapter.spokenClickMatches("Click Next if I ask you later", label: "Next"))
    }

    func testRelayRequestOnlyIncludesScreenConsent() {
        let url = GeminiLiveAdapter.relayURL(screen: true)
        XCTAssertEqual(url?.path, "/v1/live/gemini")
        XCTAssertEqual(url?.query, "screen=1")
        XCTAssertEqual(GeminiLiveAdapter.relayURL(screen: false)?.query, "screen=0")
    }
}
#endif

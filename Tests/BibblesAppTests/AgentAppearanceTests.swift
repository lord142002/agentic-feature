#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import SwiftUI
import XCTest
@testable import BibblesApp

final class AgentAppearanceTests: XCTestCase {
    @MainActor
    func testClosingDictationDisarmsItBeforeCallback() {
        let entry = AgentTaskEntry()
        var cancelled = 0
        entry.onCancelVoice = { [weak entry] in
            XCTAssertEqual(entry?.listening, false)
            cancelled += 1
        }
        entry.listening = true
        entry.cancelVoice()
        entry.cancelVoice()
        XCTAssertEqual(cancelled, 1)
    }

    #if BIBBLES_WEBRTC
    @MainActor
    func testOnDeviceVoiceExcludesCloudDictationAndPreviewDisarmsScroll() {
        let entry = AgentTaskEntry()
        XCTAssertTrue(entry.allowsDictation)
        entry.realtime.deviceVoiceOnly = true
        XCTAssertFalse(entry.allowsDictation)
        entry.realtime.quickScrollEnabled = true
        entry.mode = .dryRun
        XCTAssertFalse(entry.realtime.quickScrollEnabled)
        entry.mode = .act
        XCTAssertFalse(entry.realtime.quickScrollEnabled)
        XCTAssertFalse(entry.allowsDictation)
    }
    #endif

    func testLavenderContrastInBothAppearances() throws {
        func luminance(_ color: Color) throws -> Double {
            let rgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
            func linear(_ channel: CGFloat) -> Double {
                let value = Double(channel)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        func contrast(_ foreground: Color, _ background: Color) throws -> Double {
            let a = try luminance(foreground), b = try luminance(background)
            return (max(a,b) + 0.05) / (min(a,b) + 0.05)
        }
        XCTAssertGreaterThan(try contrast(AgentPalette.ink, AgentPalette.lavender), 7)
        for scheme in [ColorScheme.light, .dark] {
            let palette = AgentPalette(scheme)
            let surface = palette.dark ? Color(red: 0.167, green: 0.145, blue: 0.226)
                                       : Color(red: 0.935, green: 0.92, blue: 0.989)
            for value in [palette.muted, palette.text, palette.accent, palette.amber] {
                XCTAssertGreaterThanOrEqual(try contrast(value, surface), 4.5)
            }
        }
    }
}
#endif

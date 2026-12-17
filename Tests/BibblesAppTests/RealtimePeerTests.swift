#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import XCTest
import CoreVideo
import AppKit
import AVFoundation
@testable import BibblesApp

final class RealtimePeerTests: XCTestCase {
    func testVoiceEndpointRejectsIncompleteClausesAndKeepsCompleteTasks() {
        for text in ["", "click", "click the", "open Notes and then", "fill the field with"] {
            XCTAssertNil(LiveUtterance.command(text), text)
        }
        let compound = "Click Next and fill the Practice field with lavender notebook."
        XCTAssertEqual(LiveUtterance.command(compound), compound)
        XCTAssertEqual(LiveUtterance.command("Continue."), "Continue.")
        XCTAssertEqual(LiveUtterance.command("Stop."), "Stop.")
    }

    func testEarlyNavigationRequiresAnExplicitNow() {
        XCTAssertEqual(EarlyCommand.navigationPrefix("Click Next now. Then fill the field")?.label, "Next")
        XCTAssertEqual(EarlyCommand.navigationPrefix("Click Next now, then fill the field")?.label, "Next")
        XCTAssertEqual(EarlyCommand.navigationPrefix("Click Next now and then fill the field")?.suffix, "fill the field")
        XCTAssertEqual(EarlyCommand.navigationPrefix("Click Next now")?.suffix, "")
        XCTAssertEqual(EarlyCommand.navigationRemainder("Click X now then fill the practice field"), "fill the practice field")
        XCTAssertEqual(EarlyCommand.navigationRemainder("Don't click Next now then fill the practice field"), "")
        for text in ["Click Next", "Don't click Next now then", "Click Send now, then archive"] {
            XCTAssertNil(EarlyCommand.navigationPrefix(text), text)
        }
    }

    func testQuickScrollIsRemovedOnlyFromTheBeginningOfAnExecutedCommand() {
        XCTAssertEqual(EarlyCommand.remainingTask("Down, and find Share", sentScroll: true, quick: true), "find Share")
        XCTAssertEqual(EarlyCommand.remainingTask("Download", sentScroll: true, quick: true), "")
        XCTAssertEqual(EarlyCommand.remainingTask("Up", sentScroll: false, quick: true), "Up")
        XCTAssertNil(EarlyCommand.direction("down"))
        var gate = EarlyCommand()
        XCTAssertNil(gate.takeQuick("down", partial: "up"))
        XCTAssertNil(gate.takeQuick("down", partial: "down actually wait"))
        XCTAssertEqual(gate.takeQuick("down", partial: "down and find Next"), -5)
        XCTAssertNil(gate.takeQuick("up", partial: ""))
        XCTAssertNil(gate.take("scroll down now"))
    }

    func testEarlyScrollRequiresExplicitPrefixAndCannotReplay() {
        var gate = EarlyCommand()
        for text in ["scroll", "scroll down", "don't scroll down now", "scroll down now actually wait", "scroll up now cancel", "click Send"] {
            XCTAssertNil(gate.take(text))
        }
        XCTAssertEqual(gate.take("Scroll down now, and find Share"), -5)
        XCTAssertNil(gate.take("Scroll down now"))
        XCTAssertNil(gate.take("Scroll up now"))
        XCTAssertEqual(EarlyCommand.target("Scroll down now and find the Share"), "Share")
    }

    func testPartialHighlightKeepsItsTargetAsSpeechContinues() {
        XCTAssertNil(EarlyCommand.target("Click Send"))
        XCTAssertEqual(EarlyCommand.target("Find Next, and keep listening"), "Next")
        XCTAssertEqual(EarlyCommand.target("Find Next while I keep talking"), "Next")
        XCTAssertEqual(EarlyCommand.target("Find Terms and Conditions"), "Terms and Conditions")
    }

    func testReviewExcludesAnAlreadyDispatchedScroll() {
        XCTAssertEqual(EarlyCommand.remainingTask("Scroll down now, and find Share", sentScroll: true), "find Share")
        XCTAssertEqual(EarlyCommand.remainingTask("Scroll up now", sentScroll: true), "")
        XCTAssertEqual(EarlyCommand.remainingTask("Scroll down", sentScroll: true), "")
        XCTAssertEqual(EarlyCommand.remainingTask("Scroll down", sentScroll: false), "Scroll down")
    }

    @MainActor
    func testLiveOpenRouterFromNativePeer() async throws {
        guard ProcessInfo.processInfo.environment["BIBBLES_LIVE_PROVIDER_TEST"] == "1" else {
            throw XCTSkip("Set BIBBLES_LIVE_PROVIDER_TEST=1 for the paid synthetic media check.")
        }
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let query = Process()
        let pipe = Pipe()
        query.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        query.arguments = ["find-generic-password", "-s", "com.bibbles.desktop.agentic.dev.keys", "-a", "openrouter", "-w"]
        query.standardOutput = pipe
        query.standardError = FileHandle.nullDevice
        try query.run()
        let secret = pipe.fileHandleForReading.readDataToEndOfFile()
        query.waitUntilExit()
        guard query.terminationStatus == 0, let key = String(data: secret, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            XCTFail("Saved OpenRouter credential unavailable")
            return
        }
        let peer = try RealtimePeer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [weak peer] in
            peer?.close()
        }
        defer { peer.close() }
        let started = ProcessInfo.processInfo.systemUptime
        let script = ProcessInfo.processInfo.environment["BIBBLES_TEST_PACKAGED"] == "1"
            ? ".build/bibbles-realtime/Bibbles Realtime.app/Contents/Resources/bridge.py"
            : "Tools/Realtime/bridge.py"
        print("Starting WebRTC negotiation")
        try await peer.connect(python: project.appendingPathComponent(".build/rtc-python/bin/python"),
                               script: project.appendingPathComponent(script), key: key)
        print("WebRTC negotiated")
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: 640, height: 480,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Share" as NSString).draw(at: CGPoint(x: 250, y: 200), withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        CVPixelBufferUnlockBaseAddress(pixels, [])
        let file = try AVAudioFile(forReading: project.appendingPathComponent(".build/realtime-spoken.wav"), commonFormat: .pcmFormatInt16, interleaved: true)
        let speech = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: speech)
        let audio = Data(bytes: speech.audioBufferList.pointee.mBuffers.mData!, count: Int(speech.frameLength) * 2)
        let video = Task {
            while !Task.isCancelled { peer.sendVideo(pixels); try? await Task.sleep(for: .milliseconds(80)) }
        }
        defer { video.cancel() }
        var sending: Task<Void, Error>?
        defer { sending?.cancel() }
        var transcript = ""
        var pointed = false
        for try await event in peer.events {
            print("Live event", event.kind)
            switch event.kind {
            case "videoReady":
                print("Packaged provider video ready in", ProcessInfo.processInfo.systemUptime - started)
                sending = Task {
                    for offset in stride(from: 0, to: audio.count, by: 640) {
                        var chunk = Data(audio[offset..<min(offset + 640, audio.count)])
                        chunk.append(Data(count: 640 - chunk.count))
                        try peer.send(chunk)
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    for _ in 0..<100 {
                        try peer.send(Data(count: 640))
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try await Task.sleep(for: .seconds(5))
                    try peer.send(Data("finish".utf8), binary: false)
                }
            case "transcript": transcript += event.text
            case "point": pointed = event.text.lowercased() == "share"
            case "finished":
                try await sending?.value
                XCTAssertTrue(transcript.lowercased().contains("share"), "Expected synthetic spoken control name in transcription")
                XCTAssertTrue(pointed, "Expected model to identify the generated Share control")
                return
            case "error": XCTFail("OpenRouter failure: \(Int(event.text) ?? 0)"); return
            default: break
            }
        }
        XCTFail("Live session ended before verification")
    }

    @MainActor
    func testNativePeerStreamsWhileReceivingEarlyIntent() async throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let peer = try RealtimePeer()
        let timeout = Task {
            try await Task.sleep(for: .seconds(35))
            peer.close()
        }
        defer { timeout.cancel(); peer.close() }
        try await peer.connect(python: project.appendingPathComponent(".build/rtc-python/bin/python"),
                               script: project.appendingPathComponent("Tools/Realtime/fixture.py"), key: "fixture")
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &buffer), kCVReturnSuccess)
        let pixels = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), 127, CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        // The bridge suppresses unchanged images. Supply a genuinely new
        // immutable surface after the early suggestion, as a real app would.
        var nextBuffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_32BGRA, nil, &nextBuffer), kCVReturnSuccess)
        let changed = try XCTUnwrap(nextBuffer)
        CVPixelBufferLockBaseAddress(changed, [])
        memset(CVPixelBufferGetBaseAddress(changed), 205, CVPixelBufferGetDataSize(changed))
        CVPixelBufferUnlockBaseAddress(changed, [])
        func publish(_ frame: CVPixelBuffer) -> Task<Void, Error> {
            Task { @MainActor in
                while !Task.isCancelled {
                    peer.sendVideo(frame)
                    try await Task.sleep(for: .milliseconds(80))
                }
            }
        }
        var video = publish(pixels)
        defer { video.cancel() }
        let audio = Data(repeating: 7, count: PCMFrame.byteCount)
        var received = [String]()
        for try await event in peer.events {
            received.append(event.kind)
            switch event.kind {
            case "videoReady":
                try peer.send(audio)
                try peer.send(audio)
            case "point":
                XCTAssertEqual(event.text, "Share")
                video.cancel()
                video = publish(changed)
                try peer.send(audio)
            case "transcript" where event.text == " while speaking":
                try peer.send(Data("finish".utf8), binary: false)
            case "finished":
                XCTAssertEqual(received, ["ready", "videoReady", "transcript", "point", "transcript", "finished"])
                return
            default: break
            }
        }
        XCTFail("WebRTC test stopped after \(received)")
    }
}
#endif

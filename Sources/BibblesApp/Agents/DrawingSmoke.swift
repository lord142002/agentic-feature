#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import AVFoundation

/// Signed-app regression probe. Only synthetic pixels and text go to the model.
@MainActor enum DrawingSmoke {
    static var chartImage: NSImage {
        NSImage(size: NSSize(width: 1000, height: 600), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.black, .font: NSFont.systemFont(ofSize: 19)]
            ("DEMO    5 min    Last 100.00" as NSString).draw(at: .init(x: 30, y: 550), withAttributes: attrs)
            for i in 0...8 {
                let y = CGFloat(60 + i * 55)
                NSColor.lightGray.setStroke()
                NSBezierPath.strokeLine(from: .init(x: 30, y: y), to: .init(x: 895, y: y))
                ((String(96+i) + ".00") as NSString).draw(at: .init(x: 915, y: y-10), withAttributes: attrs)
            }
            let path = NSBezierPath()
            path.move(to: .init(x: 30, y: 280))
            for (i, value) in [98,102,99,102,98,101,98,102,98,102,100].enumerated() {
                path.line(to: .init(x: 100+i*78, y: 280+(value-100)*55))
            }
            NSColor.systemBlue.setStroke()
            path.lineWidth = 4
            path.stroke()
            return true
        }
    }

    static var chartHTML: String {
        let png = NSBitmapImageRep(data: chartImage.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        return """
        <!doctype html><title>Bibbles practice</title><body style="margin:0">
        <img style="width:100vw;height:98vh" src="data:image/png;base64,\(png.base64EncodedString())">
        """
    }

    static func run() async {
        if CommandLine.arguments.contains("--desktop-voice-fixture") {
            let live = RealtimeSession()
            defer { live.cancel() }
            do {
                let url = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("realtime-spoken.wav")
                let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
                guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
                      let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(file.length)) else { return }
                try file.read(into: buffer)
                guard let data = buffer.int16ChannelData?[0] else { return }
                live.fixtureAudio = Data(bytes: data, count: Int(buffer.frameLength) * 2)
                live.start()
                try await Task.sleep(for: .seconds(4))
                Diagnostics.log("drawingSmoke", ["desktop": live.desktopVoice, "offline": live.localOnly,
                                                 "words": !live.words.isEmpty, "frames": live.capturedFrames])
                live.finish()
                try await Task.sleep(for: .seconds(1))
                Diagnostics.log("drawingSmoke", ["draft": !live.draft.isEmpty])
            } catch { Diagnostics.log("drawingSmoke", ["fixture": "unavailable"]) }
            return
        }
        do {
            let start = Date()
            let request = "Draw a little sailboat"
            let scene = try await ScreenSketch.generate(request)
            let marks = scene.marks(near: CGPoint(x: 500, y: 300), in: CGRect(x: 0, y: 0, width: 1000, height: 600))
            let renderer = TargetHighlightController()
            let drawn = NSScreen.main.map { renderer.draw(scene, near: CGPoint(x: $0.frame.midX, y: $0.frame.midY), on: $0) } ?? false
            let elapsed = Int(-start.timeIntervalSinceNow * 1000)
            try await Task.sleep(for: .milliseconds(700))
            let undone = renderer.undoDrawing()
            renderer.hide()
            Diagnostics.log("drawingSmoke", ["marks": marks.count, "sketchMs": elapsed, "drawn": drawn, "undo": undone])
        } catch { report(error, "sketch") }
        do {
            let image = chartImage
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let start = Date()
            let rect = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
            let descriptor = CaptureDescriptor(displayID: 0, displayFrameInQuartzPoints: rect, capturePixelSize: rect.size,
                cropRectInCapturePixels: rect, cropRectInQuartzPoints: rect, backingScaleFactor: 1, rotationDegrees: 0, capturedAt: start)
            let q = "Draw immediate support and resistance on this trading chart"
            let ocr = try await VisionOCRService().recognizeText(in: cg, accurate: true)
            let provider = MessagesVisionProvider(apiKey: nil, baseURL: "", model: ClaudeAPI.chartModel)
            let reply = try await provider.ground(.init(question: q, image: cg, ocr: ocr, descriptor: descriptor,
                                                        kind: ScreenQuestionKind.classify(q)))
            let levels = reply.priceLevels
            Diagnostics.log("drawingSmoke", ["model": DeveloperKeychain.has(.openrouter) ? LocalBackend.drawingModel : ModelCatalog.selected(.deep).id,
                "levels": levels.count, "axis": PriceAxis.detect(in: ocr) != nil,
                "support": levels.contains { $0.kind == .support && $0.price == 98 && abs($0.y - 0.717) < 0.02 },
                "resistance": levels.contains { $0.kind == .resistance && $0.price == 102 && abs($0.y - 0.35) < 0.02 },
                "chartMs": Int(-start.timeIntervalSinceNow * 1000)])
        } catch { report(error, "chart") }
    }

    private static func report(_ error: Error, _ stage: String) {
        var reason = String(describing: type(of: error))
        if let local = error as? LocalBackendError {
            switch local {
            case .missingKey(let slot): reason = "missing " + slot.title
            case .provider(let name, let code, _): reason = name + " \(code)"
            default: break
            }
        }
        if let worker = error as? WorkerError { reason = worker.localizedDescription }
        Diagnostics.log("drawingSmoke", ["stage": stage, "failure": reason])
    }
}
#endif

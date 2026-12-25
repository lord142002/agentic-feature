#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import CoreImage
import CoreMedia
import ImageIO
import ScreenCaptureKit

/// One retained sample. Only the consumer converts a requested frame to an image.
struct LatestWindowFrame<Value> {
    fileprivate private(set) var latest: (time: Double, value: Value)?

    mutating func offer(_ value: Value, at time: Double) {
        guard time.isFinite, time > (latest?.time ?? -.infinity) else { return }
        latest = (time, value)
    }

    func read(since boundary: Double, now: Double) -> Value? {
        guard let latest, latest.time >= boundary, latest.time <= now,
              now - latest.time <= 0.25 else { return nil }
        return latest.value
    }
}

private final class WindowSamples: NSObject, SCStreamOutput, SCStreamDelegate {
    private let lock = NSLock()
    private var frames = LatestWindowFrame<CVPixelBuffer>()
    private let privacy: LiveCapturePrivacy?
    private var message: String?

    init(privacy: LiveCapturePrivacy?) {
        self.privacy = privacy
    }

    var protectingVideo: Bool { privacy != nil }
    var videoPrivacyMessage: String? { lock.withLock { message } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, SCFrameStatus(rawValue: status) == .complete,
              let pixels = sample.imageBuffer else { return }
        // No expensive work under the reader lock, or on the audio/main queue.
        // An unprotected sample cannot enter the WebRTC slot, even on AX errors.
        let timestamp = sample.presentationTimeStamp.seconds
        if let privacy {
            let protected = privacy.protect(pixels)
            lock.withLock {
                guard let safe = protected.pixels else {
                    frames = LatestWindowFrame()
                    failed = true
                    return
                }
                guard timestamp.isFinite, timestamp > (frames.latest?.time ?? -.infinity) else { return }
                frames.offer(safe, at: timestamp)
                message = protected.message
            }
        } else {
            lock.withLock { frames.offer(pixels, at: timestamp) }
        }
    }

    private var failed = false
    var hasFailed: Bool { lock.withLock { failed } }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { failed = true }
    }

    func current() throws -> (time: Double, value: CVPixelBuffer)? {
        try lock.withLock {
            if failed { throw ScreenCaptureServiceError.invalidFrame }
            return frames.latest
        }
    }

    /// The latest frame, and whether it is only black: password boxes couldn't be told apart, or one is in use.
    func still() -> (value: CVPixelBuffer, hidden: Bool)? {
        lock.withLock { failed ? nil : frames.latest.map { ($0.value, LiveCapturePrivacy.hidesAll(message)) } }
    }

    func latest(since boundary: Double) -> CVPixelBuffer? {
        lock.withLock { failed ? nil : frames.read(since: boundary, now: CMClockGetTime(CMClockGetHostTimeClock()).seconds) }
    }
}

/// Writes the buttons' ids and the rings of the last clicks on the window's picture.
enum LivePictureInk {
    static func draw(_ marks: LivePictureMarks, on image: CGImage) -> CGImage? {
        guard !marks.tags.isEmpty || !marks.clicks.isEmpty else { return image }
        let size = CGSize(width: image.width, height: image.height)
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        // Drawing starts at the bottom left; the marks count from the top left.
        func write(_ text: NSAttributedString, in box: CGRect, on color: NSColor) {
            let box = CGRect(x: box.minX, y: size.height - box.maxY, width: box.width, height: box.height)
            context.setFillColor(color.cgColor)
            context.fill(box)
            text.draw(at: CGPoint(x: box.minX + 2, y: box.minY))
        }
        func words(_ text: String) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.white])
        }
        func room(_ text: String) -> CGSize {
            let size = words(text).size()
            return CGSize(width: size.width.rounded(.up) + 4, height: size.height.rounded(.up))
        }
        let ink = NSColor(srgbRed: 0.07, green: 0.10, blue: 0.36, alpha: 0.92), ring = NSColor(srgbRed: 0, green: 0.55, blue: 0.75, alpha: 1)
        for click in LivePictureMarks.rings(marks.clicks, in: size) {
            let round = CGRect(x: click.middle.x - 11, y: size.height - click.middle.y - 11, width: 22, height: 22)
            // Seen on dark and on light.
            for (color, width) in [(NSColor.white, 5.0), (ring, 2.5)] {
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(width)
                context.strokeEllipse(in: round)
            }
            write(words(click.name), in: CGRect(origin: CGPoint(x: click.middle.x + 11, y: click.middle.y - 20), size: room(click.name)), on: ring)
        }
        for tag in marks.places(in: size, size: room) { write(words(tag.id), in: tag.box, on: ink) }
        return context.makeImage()
    }
}

/// Overlap window capture with AX discovery. ScreenCaptureKit can emit idle
/// frames on static windows, so a miss always uses the existing still path.
@MainActor
final class LiveWindowFeed {
    private var startup: Task<Void, Never>?
    private var stream: SCStream?
    private var samples: WindowSamples?
    private var window: ScreenTaskWindow?
    private var bounds: CGRect?
    private var boundary = 0.0
    private static let context = CIContext(options: [.cacheIntermediates: false])

    var videoPrivacyMessage: String? { samples?.videoPrivacyMessage }

    func begin(_ target: ScreenTaskWindow, protectingVideo: Bool = false, patience: Double = 1) {
        guard #available(macOS 14.2, *), CGPreflightScreenCaptureAccess(), AXIsProcessTrusted(),
              let app = NSRunningApplication(processIdentifier: target.pid), LiveSecurity.captureAllowed(app),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              let frame = target.bounds(), frame.width > 0, frame.height > 0 else {
            stop()
            return
        }
        boundary = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        if target == window, frame == bounds, (stream != nil || startup != nil),
           let samples, samples.protectingVideo == protectingVideo, !samples.hasFailed { return }
        stop()
        window = target
        bounds = frame
        let output = WindowSamples(privacy: protectingVideo ? LiveCapturePrivacy(pid: target.pid, bounds: frame, patience: patience) : nil)
        samples = output
        let owner = target.owner ?? target.pid
        startup = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard !Task.isCancelled,
                      let selected = content.windows.first(where: {
                          $0.windowID == target.id && $0.owningApplication?.processID == owner && $0.frame == frame
                      }) else {
                    await self?.failedStartup(output)
                    return
                }
                let filter = SCContentFilter(desktopIndependentWindow: selected)
                let config = SCStreamConfiguration()
                let scale = min(CGFloat(filter.pointPixelScale), 2000 / max(frame.width, frame.height))
                config.width = max(1, Int((frame.width * scale).rounded()))
                config.height = max(1, Int((frame.height * scale).rounded()))
                config.ignoreShadowsSingleWindow = true
                config.ignoreGlobalClipSingleWindow = true
                config.showsCursor = false
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.capturesAudio = false
                config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
                config.queueDepth = 3
                let feed = SCStream(filter: filter, configuration: config, delegate: output)
                try feed.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "bibbles.window.frames"))
                try await feed.startCapture()
                let installed = await self?.install(feed, output: output) ?? false
                if !installed { try? await feed.stopCapture() }
            } catch {
                if !Task.isCancelled { Diagnostics.log("screenAgentCapture", ["result": "streamFallback"]) }
                await self?.failedStartup(output)
            }
        }
    }

    private func install(_ feed: SCStream, output: WindowSamples) -> Bool {
        guard !Task.isCancelled, samples === output else { return false }
        stream = feed
        startup = nil
        return true
    }

    private func failedStartup(_ output: WindowSamples) {
        if samples === output { stop() }
    }

    func image(for target: ScreenTaskWindow) -> (image: CGImage, frame: CGRect)? {
        guard window == target, let bounds, let top = NSScreen.screens.first?.frame.maxY,
              CGPreflightScreenCaptureAccess(), AXIsProcessTrusted(), !LiveSecurity.secureInput(),
              let app = NSRunningApplication(processIdentifier: target.pid), LiveSecurity.captureAllowed(app),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              target.bounds() == bounds, let pixels = samples?.latest(since: boundary) else { return nil }
        let source = CIImage(cvPixelBuffer: pixels)
        guard let image = Self.context.createCGImage(source, from: source.extent) else { return nil }
        return (image, ScreenTaskWindow.flipped(bounds, primaryTop: top))
    }

    // Static windows emit idle events. Repeat the last complete frame at a
    // lower rate for the video encoder, never for the action planner.
    func currentFrame() throws -> (time: Double, value: CVPixelBuffer)? {
        guard let window, let bounds, let app = NSRunningApplication(processIdentifier: window.pid),
              CGPreflightScreenCaptureAccess(), AXIsProcessTrusted(), LiveSecurity.captureAllowed(app),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
              window.bounds() == bounds else {
            stop()
            throw ScreenCaptureServiceError.invalidFrame
        }
        guard let frame = try samples?.current(), frame.time >= boundary else { return nil }
        return frame
    }

    /// The latest frame as a JPEG, for the cascade's MiniMax: only from a feed that hides password boxes, and only of the
    /// window in front, with the numbered guide lines the agent's screenshots have. Unlike `currentFrame`, it never ends the
    /// feed. nil, and why: there is none yet, or all of it is hidden.
    ///
    /// A window that stands still sends no new frame, so its last one is how it is now however old: every feed is one window's
    /// at one size. (Asking for one newer than the last `begin` never gave a picture: 25 Dec.)
    /// `marks`: asked for once there is a frame, so they fit the picture that goes out.
    ///
    /// `unit`: pixels for Haiku, which gives places as pixels of the picture: it has exactly the size they are counted on.
    func picture(longestEdge: CGFloat = 1_280, quality: CGFloat = 0.6, unit: LivePictureUnit = .thousandths,
                 marks: () -> LivePictureMarks) async -> (jpeg: Data?, why: PictureProblem) {
        guard let window, let bounds, let samples, samples.protectingVideo,
              CGPreflightScreenCaptureAccess(), AXIsProcessTrusted(), !LiveSecurity.secureInput(),
              let app = NSRunningApplication(processIdentifier: window.pid), LiveSecurity.captureAllowed(app),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid, window.bounds() == bounds,
              let frame = samples.still() else { return (nil, .noFrame) }
        guard !frame.hidden else { return (nil, .hidden) }
        let marks = marks()
        let source = CIImage(cvPixelBuffer: frame.value)
        let context = Self.context
        let exact = unit == .pixels ? LivePictureUnit.size(of: bounds.size) : nil
        let jpeg = await Task.detached(priority: .userInitiated) { () -> Data? in
            let scale = min(1, longestEdge / max(source.extent.width, source.extent.height, 1))
            let small = exact.map { source.transformed(by: CGAffineTransform(scaleX: $0.width / source.extent.width, y: $0.height / source.extent.height)) }
                ?? (scale < 1 ? source.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : source)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let whole = CGRect(origin: small.extent.origin, size: exact ?? CGSize(width: small.extent.width.rounded(.down), height: small.extent.height.rounded(.down)))
            if let image = context.createCGImage(small, from: whole, format: .RGBA8, colorSpace: space), let guided = ScreenGrid.overlay(image, digits: 13, pixels: exact != nil),
               let jpeg = NSBitmapImageRep(cgImage: LivePictureInk.draw(marks, on: guided) ?? guided).representation(using: .jpeg, properties: [.compressionFactor: quality]) { return jpeg }
            let options = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
            return context.jpegRepresentation(of: small, colorSpace: space, options: options)
        }.value
        return (jpeg, .notMade)
    }

    enum PictureProblem: String { case noFrame, hidden, notMade }

    func stop() {
        startup?.cancel()
        startup = nil
        if let stream { Task { try? await stream.stopCapture() } }
        stream = nil
        samples = nil
        window = nil
        bounds = nil
    }
}
#endif

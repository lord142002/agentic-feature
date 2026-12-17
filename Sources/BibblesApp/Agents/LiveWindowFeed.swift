#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import CoreImage
import CoreMedia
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

    func latest(since boundary: Double) -> CVPixelBuffer? {
        lock.withLock { failed ? nil : frames.read(since: boundary, now: CMClockGetTime(CMClockGetHostTimeClock()).seconds) }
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

    /// Developer Live captures the primary display, including its desktop and windows.
    func beginDisplay() {
        stop()
        let output = WindowSamples(privacy: nil)
        samples = output
        startup = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !Task.isCancelled,
                      let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                    await self?.failedStartup(output)
                    return
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                let scale = min(1, 1920.0 / Double(max(display.width, display.height)))
                config.width = max(1, Int(Double(display.width) * scale))
                config.height = max(1, Int(Double(display.height) * scale))
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = true
                config.capturesAudio = false
                config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
                config.queueDepth = 3
                let feed = SCStream(filter: filter, configuration: config, delegate: output)
                try feed.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "bibbles.display.frames"))
                try await feed.startCapture()
                if await self?.install(feed, output: output) != true { try? await feed.stopCapture() }
            } catch { await self?.failedStartup(output) }
        }
    }

    func begin(_ target: ScreenTaskWindow, protectingVideo: Bool = false) {
        guard #available(macOS 14.2, *), CGPreflightScreenCaptureAccess(),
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
        let output = WindowSamples(privacy: protectingVideo ? LiveCapturePrivacy(pid: target.pid, bounds: frame) : nil)
        samples = output
        startup = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard !Task.isCancelled,
                      let selected = content.windows.first(where: {
                          $0.windowID == target.id && $0.owningApplication?.processID == target.pid && $0.frame == frame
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
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              target.bounds() == bounds, let pixels = samples?.latest(since: boundary) else { return nil }
        let source = CIImage(cvPixelBuffer: pixels)
        guard let image = Self.context.createCGImage(source, from: source.extent) else { return nil }
        return (image, ScreenTaskWindow.flipped(bounds, primaryTop: top))
    }

    // Static windows emit idle events. Repeat the last complete frame at a
    // lower rate for the video encoder, never for the action planner.
    func currentFrame() throws -> (time: Double, value: CVPixelBuffer)? {
        try samples?.current()
    }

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

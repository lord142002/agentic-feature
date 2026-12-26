import AppKit
import SwiftUI

/// Nonactivating overlays must accept the first click while another app is active.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Compact controls occupy only their visible area below the camera.
enum NotchGeometry {
    enum BarMode {
        case idle, greeting, activity

        var size: CGSize {
            switch self {
            case .idle: return CGSize(width: 56, height: 24)
            case .greeting: return CGSize(width: 88, height: 26)
            case .activity: return CGSize(width: 132, height: 24)
            }
        }
    }
    /// Roundness of the bar's bottom corners.
    static let cornerRadius: CGFloat = 9
    static let shoulder: CGFloat = 4
    /// Above the menu bar when the visibility policy permits the notch.
    static let overlayLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
    /// Base behavior. Full-screen auxiliary is added only for Bibbles' own key window.
    static let everySpace: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

    /// The camera notch, in screen coordinates, or nil when there is none.
    static func notchRect(on screen: NSScreen) -> CGRect? {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return nil }
        let width = right.minX - left.maxX
        guard width > 40 else { return nil }
        let height = screen.safeAreaInsets.top
        return CGRect(x: left.maxX, y: screen.frame.maxY - height, width: width, height: height)
    }

    /// Shared anchor for every island. The camera housing and the menu bar
    /// stay above the panel, including when the menu bar is auto-hidden.
    static func islandTop(screenFrame: CGRect, visibleFrame: CGRect, notch: CGRect?) -> CGFloat {
        min(visibleFrame.maxY, notch?.minY ?? screenFrame.maxY - NSStatusBar.system.thickness)
    }

    private static func safeVisibleFrame(on screen: NSScreen) -> CGRect {
        var frame = screen.visibleFrame
        frame.size.height = max(0, min(frame.maxY, screen.frame.maxY - screen.safeAreaInsets.top) - frame.minY)
        return frame
    }

    static func islandTop(on screen: NSScreen) -> CGFloat {
        islandTop(screenFrame: screen.frame, visibleFrame: safeVisibleFrame(on: screen), notch: notchRect(on: screen))
    }

    static func islandFrame(on screen: NSScreen, width: CGFloat, height: CGFloat) -> CGRect {
        islandFrame(screenFrame: screen.frame, visibleFrame: safeVisibleFrame(on: screen), notch: notchRect(on: screen),
                    width: width, height: height)
    }

    static func islandFrame(screenFrame: CGRect, visibleFrame: CGRect, notch: CGRect?,
                            width: CGFloat, height: CGFloat) -> CGRect {
        let top = islandTop(screenFrame: screenFrame, visibleFrame: visibleFrame, notch: notch)
        let width = min(width, visibleFrame.width)
        let centre = notch?.midX ?? screenFrame.midX
        let x = max(visibleFrame.minX, min(centre - width / 2, visibleFrame.maxX - width))
        let height = min(height, max(0, top - visibleFrame.minY))
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    /// The workspace starts at the physical edge. Its narrow top bridge is
    /// confined to the central notch or compact pill over the menu bar.
    static func edgeFrame(screenFrame: CGRect, visibleFrame: CGRect, notch: CGRect?,
                          width: CGFloat, height: CGFloat) -> CGRect {
        let width = min(width, visibleFrame.width)
        let centre = notch?.midX ?? screenFrame.midX
        let x = max(visibleFrame.minX, min(centre - width / 2, visibleFrame.maxX - width))
        let height = min(height, screenFrame.maxY - visibleFrame.minY)
        return CGRect(x: x, y: screenFrame.maxY - height, width: width, height: height)
    }

    static func edgeFrame(on screen: NSScreen, width: CGFloat, height: CGFloat) -> CGRect {
        edgeFrame(screenFrame: screen.frame, visibleFrame: screen.visibleFrame, notch: notchRect(on: screen),
                  width: width, height: height)
    }

    static func bridgeWidth(on screen: NSScreen) -> CGFloat {
        notchRect(on: screen)?.width ?? 156
    }

    static func bridgeHeight(on screen: NSScreen) -> CGFloat {
        screen.frame.maxY - islandTop(on: screen)
    }

    static func containsPointer(_ point: CGPoint, in frame: CGRect, activity: Bool = false) -> Bool {
        guard frame.contains(point) else { return false }
        let local = CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
        return PillOutline(activity: activity).path(in: CGRect(origin: .zero, size: frame.size)).contains(local)
    }

    static func barFrame(on screen: NSScreen, mode: BarMode = .idle) -> CGRect {
        let size = mode.size
        let frame = edgeFrame(on: screen, width: size.width, height: size.height)
        return frame.offsetBy(dx: 0, dy: -screen.safeAreaInsets.top)
    }

    /// The built-in screen (the one with the notch) if there is one.
    static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }
}

/// Is the screen currently showing a full-screen app (its own Space)?
/// macOS shows a menu-bar app's windows even there, so Bibbles checks and
/// hides the bar itself, the way the menu bar hides.
enum FullScreenDetector {
    struct SpaceState: Equatable {
        let fullScreen: Bool
        let identifier: String?
    }

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    /// RTLD_DEFAULT: search every loaded library.
    private static let everyLibrary = UnsafeMutableRawPointer(bitPattern: -2)

    /// Takes only value snapshots so window-server work can run off the main thread.
    static func snapshot(displayID: CGDirectDisplayID, frame: CGRect, frontmostPID: pid_t?) -> SpaceState {
        if let managed = managedSpace(displayID: displayID) { return managed }
        return SpaceState(fullScreen: frontWindowFillsScreen(frame: frame, frontmostPID: frontmostPID), identifier: nil)
    }

    /// Asks the window server what kind of Space is showing on the screen
    /// (type 4 is a full-screen app). Returns nil if it can't tell.
    private static func managedSpace(displayID: CGDirectDisplayID) -> SpaceState? {
        guard let mainSymbol = dlsym(everyLibrary, "CGSMainConnectionID"),
              let copySymbol = dlsym(everyLibrary, "CGSCopyManagedDisplaySpaces") else { return nil }
        let connection = unsafeBitCast(mainSymbol, to: MainConnection.self)()
        let copySpaces = unsafeBitCast(copySymbol, to: CopyManagedDisplaySpaces.self)
        guard let displays = copySpaces(connection)?.takeRetainedValue() as? [[String: Any]],
              !displays.isEmpty else { return nil }
        let uuid = displayUUID(displayID)
        // With one shared set of Spaces there is a single entry ("Main").
        let display: [String: Any]
        if displays.count == 1 {
            display = displays[0]
        } else {
            guard let uuid,
                  let match = displays.first(where: { ($0["Display Identifier"] as? String) == uuid }) else { return nil }
            display = match
        }
        guard let current = display["Current Space"] as? [String: Any],
              let type = current["type"] as? Int else { return nil }
        let identifier = (current["id64"] as? NSNumber)?.stringValue
            ?? (current["ManagedSpaceID"] as? NSNumber)?.stringValue
            ?? current["uuid"] as? String
        return SpaceState(fullScreen: type == 4, identifier: identifier)
    }

    private static func displayUUID(_ displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, uuid)
        else { return nil }
        return string as String
    }

    /// Fallback: the front app has a window covering the whole screen.
    private static func frontWindowFillsScreen(frame: CGRect, frontmostPID: pid_t?) -> Bool {
        guard let pid = frontmostPID,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (bounds["Width"] ?? 0) >= frame.width - 1 && (bounds["Height"] ?? 0) >= frame.height - 1
        }
    }
}

/// Separate from AppKit so all space and key-window transitions share one rule.
enum NotchVisibilityPolicy {
    static func shouldShow(enabled: Bool, checkingSpace: Bool, fullScreen: Bool,
                           appHasKeyWindow: Bool, interactionActive: Bool) -> Bool {
        enabled && (interactionActive || (!checkingSpace && (appHasKeyWindow || !fullScreen)))
    }
}

/// Presentation state for the compact notch.
@MainActor
final class NotchPillState: ObservableObject {
    var barMode: NotchGeometry.BarMode {
        if status != nil { return .activity }
        return greetingStartedAt == nil ? .idle : .greeting
    }
    @Published var status: String?
    @Published var greetingStartedAt: Date?
    @Published var workspaceVisible = false
}

/// The Bibbles bar follows desktop Spaces, and stays out of other apps'
/// full-screen Spaces. Window-server checks never run on the UI thread.
@MainActor
final class NotchPillController {
    private let panel: NSPanel
    private let onHover: () -> Void
    private let onHidden: () -> Void
    private let activity: () -> String?
    private let interactionActive: () -> Bool
    private let state = NotchPillState()
    private let detectionQueue = DispatchQueue(label: "in.bibbles.notch.space", qos: .utility)
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var spaceGeneration = 0
    private var checkingSpace = true
    private var timer: Timer?
    private var pointerWasInside = false
    private var fullScreen = false
    private var lastInteractionActive = false
    private var lastPresentationAttempt = Date.distantPast
    private var hoverTask: Task<Void, Never>?
    private var hoverSuppressedUntilExit = false
    private var pendingSpaceCheck: DispatchWorkItem?
    private var hasShownGreeting = false
    private var greetingTask: Task<Void, Never>?

    /// - activity: what Bibbles is doing right now ("Listening", "Thinking",
    ///   "Speaking"), or nil when idle.
    init(store: ChatConversationStore,
         activity: @escaping () -> String?, interactionActive: @escaping () -> Bool,
         onHover: @escaping () -> Void,
         onHidden: @escaping () -> Void, onClick: @escaping () -> Void) {
        self.onHover = onHover
        self.activity = activity
        self.interactionActive = interactionActive
        self.onHidden = onHidden
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above the menu bar, so the bar sits beside the notch.
        panel.level = NotchGeometry.overlayLevel
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = NotchGeometry.everySpace
        let hosting = NotchHostingView(rootView: NotchPillView(
            history: store.taskHistory, state: state, onClick: onClick,
            onPointerChanged: { [weak self] inside in self?.pointerChanged(inside) }
        ))
        hosting.sizingOptions = []
        panel.contentView = hosting
    }

    var isVisible: Bool { panel.isVisible }
    var isOnActiveSpace: Bool {
        panel.isVisible && panel.isOnActiveSpace &&
            NotchVisibilityPolicy.shouldShow(enabled: timer != nil, checkingSpace: checkingSpace,
                                             fullScreen: fullScreen, appHasKeyWindow: appHasKeyWindow,
                                             interactionActive: interactionActive())
    }
    var frame: CGRect { panel.isVisible ? panel.frame : targetFrame }

    private var targetFrame: CGRect {
        NotchGeometry.preferredScreen().map { NotchGeometry.barFrame(on: $0, mode: state.barMode) } ?? panel.frame
    }

    private var appHasKeyWindow: Bool {
        guard NSApp.isActive, let keyWindow = NSApp.keyWindow, keyWindow !== panel else { return false }
        return keyWindow.isOnActiveSpace
    }

    /// Turns the bar on and begins event-driven Space observation.
    func show() {
        guard timer == nil else {
            updateVisibility()
            return
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification, refreshSpace: true)
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification, refreshSpace: true)
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification, refreshSpace: false)
        observe(NotificationCenter.default, NSApplication.didResignActiveNotification, refreshSpace: false)
        observe(NotificationCenter.default, NSWindow.didBecomeKeyNotification, refreshSpace: false)
        observe(NotificationCenter.default, NSWindow.didResignKeyNotification, refreshSpace: false)
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshSpace()
        tick()
    }

    /// Hotkeys call this immediately, before a nonactivating panel becomes key.
    func interactionDidBegin() {
        guard timer != nil else { return }
        lastPresentationAttempt = .distantPast
        tick()
        updateVisibility()
    }

    /// Shared by native tracking and the global fallback; only one dwell can be pending.
    // Leave the tracking window in place, but never draw two layers of glass
    // or intercept menu-bar clicks beside the expanded bridge.
    func setWorkspaceVisible(_ visible: Bool) {
        state.workspaceVisible = visible
        if visible { finishGreeting() }
        panel.ignoresMouseEvents = visible
    }

    func requestHover() {
        pointerChanged(panel.isVisible && NotchGeometry.containsPointer(NSEvent.mouseLocation, in: panel.frame, activity: state.status != nil))
    }

    func suppressHoverUntilExit() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverSuppressedUntilExit = NotchGeometry.containsPointer(NSEvent.mouseLocation, in: panel.frame, activity: state.status != nil)
    }

    private func pointerChanged(_ inside: Bool) {
        guard !state.workspaceVisible else { return }
        let inside = inside && NotchGeometry.containsPointer(NSEvent.mouseLocation, in: panel.frame, activity: state.status != nil)
        let passThrough = !inside && panel.frame.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != passThrough { panel.ignoresMouseEvents = passThrough }
        if !inside {
            pointerWasInside = false
            hoverSuppressedUntilExit = false
            hoverTask?.cancel()
            hoverTask = nil
            return
        }
        guard !pointerWasInside, !hoverSuppressedUntilExit, isOnActiveSpace,
              NSEvent.pressedMouseButtons == 0 else { return }
        pointerWasInside = true
        hoverTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 260_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.isOnActiveSpace, !self.hoverSuppressedUntilExit,
                  NotchGeometry.containsPointer(NSEvent.mouseLocation, in: self.panel.frame, activity: self.state.status != nil),
                  NSEvent.pressedMouseButtons == 0 else { return }
            self.hoverTask = nil
            self.onHover()
        }
    }

    /// Turns the bar off completely.
    func hide() {
        spaceGeneration += 1 // Ignore an in-flight window-server response.
        pendingSpaceCheck?.cancel()
        pendingSpaceCheck = nil
        timer?.invalidate()
        timer = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        conceal()
    }

    private func tick() {
        // Widen and show the status while Bibbles is working.
        let status = activity()
        let isInteracting = interactionActive()
        let visibilityChanged = lastInteractionActive != isInteracting
        lastInteractionActive = isInteracting
        if state.status != status {
            state.status = status
            resizeBar()
        }
        if status != nil || isInteracting { finishGreeting() }
        if visibilityChanged {
            lastPresentationAttempt = .distantPast
            updateVisibility()
        }
        if !isOnActiveSpace {
            pointerWasInside = false
            // AppKit can report a window as visible even when it remained on
            // the previous Space. Retry at most once per second, only while
            // our visibility rule says the notch should be present.
            if !checkingSpace, !panel.isOnActiveSpace,
               NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: false,
                                                fullScreen: fullScreen, appHasKeyWindow: appHasKeyWindow,
                                                interactionActive: isInteracting) {
                updateVisibility()
            }
            return
        }
        beginGreetingIfReady()
        requestHover()
    }

    private func beginGreetingIfReady() {
        guard !hasShownGreeting, isOnActiveSpace, !state.workspaceVisible,
              state.status == nil, !interactionActive() else { return }
        hasShownGreeting = true
        state.greetingStartedAt = Date()
        resizeBar()
        greetingTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 3_400_000_000) } catch { return }
            self?.finishGreeting()
        }
    }

    private func finishGreeting() {
        greetingTask?.cancel()
        greetingTask = nil
        guard state.greetingStartedAt != nil else { return }
        state.greetingStartedAt = nil
        resizeBar()
    }

    private func resizeBar() {
        guard panel.isVisible else { return }
        let frame = targetFrame
        guard frame != panel.frame else { return }
        if state.workspaceVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.8, 0.24, 1)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func observe(_ center: NotificationCenter, _ name: NSNotification.Name, refreshSpace: Bool) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.timer != nil else { return }
                if name == NSApplication.didChangeScreenParametersNotification {
                    self.reposition()
                }
                if refreshSpace { self.refreshSpace() }
                else { self.updateVisibility() }
            }
        }
        observers.append((center, token))
    }

    private func refreshSpace() {
        pendingSpaceCheck?.cancel()
        spaceGeneration += 1
        let generation = spaceGeneration
        checkingSpace = true
        if interactionActive() { updateVisibility() }
        else { conceal() } // No idle overlay during a Space switch.
        guard let screen = NotchGeometry.preferredScreen(),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            checkingSpace = false
            fullScreen = false
            updateVisibility()
            return
        }
        let displayID = CGDirectDisplayID(number.uint32Value)
        let frame = screen.frame
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // The notification can arrive before the window server finishes the
        // transition. Wait briefly on the utility queue for the new Space ID.
        let work = DispatchWorkItem { [weak self] in
            let result = FullScreenDetector.snapshot(displayID: displayID, frame: frame,
                                                     frontmostPID: frontmostPID)
            Task { @MainActor [weak self] in
                guard let self, self.timer != nil, generation == self.spaceGeneration else { return }
                self.fullScreen = result.fullScreen
                self.checkingSpace = false
                self.lastPresentationAttempt = .distantPast
                self.updateVisibility()
            }
        }
        pendingSpaceCheck = work
        detectionQueue.asyncAfter(deadline: .now() + .milliseconds(60), execute: work)
    }

    private func updateVisibility() {
        let hasKeyWindow = appHasKeyWindow
        let isInteracting = interactionActive()
        let shouldShow = NotchVisibilityPolicy.shouldShow(enabled: timer != nil, checkingSpace: checkingSpace,
                                                          fullScreen: fullScreen, appHasKeyWindow: hasKeyWindow,
                                                          interactionActive: isInteracting)
        if !shouldShow { conceal(); return }
        let behavior = isInteracting || (fullScreen && hasKeyWindow)
            ? NotchGeometry.everySpace.union(.fullScreenAuxiliary) : NotchGeometry.everySpace
        if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }
        if panel.isVisible && panel.isOnActiveSpace { return }
        guard Date().timeIntervalSince(lastPresentationAttempt) >= 0.8 else { return }
        lastPresentationAttempt = Date()
        if panel.isVisible { panel.orderOut(nil) }
        reposition()
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        panel.orderFrontRegardless()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    private func conceal() {
        finishGreeting()
        hoverTask?.cancel()
        hoverTask = nil
        pointerWasInside = false
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        onHidden()
    }

    private func reposition() {
        let frame = targetFrame
        if panel.frame != frame { panel.setFrame(frame, display: panel.isVisible) }
    }
}

/// Two mirrored silk folds and a separate knot, drawn in a 28 × 14 design space.
struct BibblesBowTie: View {
    static let ivory = Color(red: 0.98, green: 0.96, blue: 0.91)
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 28, y: size.height / 14)
            var wing = Path()
            wing.move(to: CGPoint(x: 11.5, y: 4.8))
            wing.addCurve(to: CGPoint(x: 2.2, y: 0.6), control1: CGPoint(x: 8, y: 3.1), control2: CGPoint(x: 4, y: 0.2))
            wing.addCurve(to: CGPoint(x: 2.2, y: 13.4), control1: CGPoint(x: -0.3, y: 1), control2: CGPoint(x: -0.3, y: 13))
            wing.addCurve(to: CGPoint(x: 11.5, y: 9.2), control1: CGPoint(x: 4, y: 13.8), control2: CGPoint(x: 8, y: 10.9))
            wing.addQuadCurve(to: CGPoint(x: 11.5, y: 4.8), control: CGPoint(x: 10.9, y: 7))
            wing.closeSubpath()

            var crease = Path()
            crease.move(to: CGPoint(x: 11.3, y: 6.4))
            crease.addQuadCurve(to: CGPoint(x: 3, y: 5), control: CGPoint(x: 7.5, y: 5))
            crease.addQuadCurve(to: CGPoint(x: 11.3, y: 8), control: CGPoint(x: 8, y: 6.6))
            crease.closeSubpath()

            for mirrored in [false, true] {
                var side = context
                if mirrored {
                    side.translateBy(x: 28, y: 0)
                    side.scaleBy(x: -1, y: 1)
                }
                side.fill(wing, with: .linearGradient(
                    Gradient(colors: [Self.ivory, Color(red: 0.88, green: 0.84, blue: 0.76), Self.ivory]),
                    startPoint: CGPoint(x: 3, y: 2), endPoint: CGPoint(x: 6, y: 13)))
                side.fill(crease, with: .color(.black.opacity(0.32)))
            }
            let knot = Path(roundedRect: CGRect(x: 12.1, y: 4.1, width: 3.8, height: 5.8), cornerRadius: 1.3)
            context.fill(knot, with: .color(Self.ivory))
        }
        .scaleEffect(x: hovering && !reduceMotion ? 1.07 : 1, y: hovering && !reduceMotion ? 1.04 : 1)
        .accessibilityHidden(true)
    }
}

struct PillOutline: Shape {
    let activity: Bool

    func path(in rect: CGRect) -> Path {
        guard activity else { return Capsule().path(in: rect) }
        return HardwareNotchShape(attached: true, radius: 10, shoulder: 4).path(in: rect)
    }
}

#if BIBBLES_DEVELOPER
private struct DoppioSignal: View {
    @ObservedObject var meter = DoppioMeter.live
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                let height = [5.0, 11, 8, 4][index]
                Capsule().fill(CompanionMode.doppio.accent.opacity(0.6 + 0.4 * meter.level))
                    .frame(width: 2, height: 3 + height * (reduced ? 0.5 : meter.level))
            }
        }
        .animation(reduced ? nil : .easeOut(duration: 0.11), value: meter.level)
    }
}
#endif

struct ActivitySurface: View {
    var body: some View {
        LinearGradient(colors: [.black, Color(red: 0.073, green: 0.07, blue: 0.103)],
                       startPoint: .top, endPoint: .bottom)
    }
}

struct ActivityDots: View {
    let tint: Color
    let speaking: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.animation(minimumInterval: 1/24, paused: reduced)) { tick in
            let phase = tick.date.timeIntervalSinceReferenceDate * (speaking ? 9 : 5)
            HStack(spacing: 2.5) {
                ForEach(0..<3, id: \.self) { i in
                    let wave = reduced ? 0.6 : (1 + sin(phase - Double(i) * 1.3)) / 2
                    Circle().fill(tint.opacity(0.4 + 0.6 * wave))
                        .frame(width: 3, height: 3)
                        .offset(y: (0.5 - wave) * (speaking ? 5 : 3))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct NotchPillView: View {
    @ObservedObject var history: TaskHistorySnapshot
    @ObservedObject var state: NotchPillState
    let onClick: () -> Void
    let onPointerChanged: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var pulse = false
    private static let tallBars: [CGFloat] = [9, 14, 11, 7]
    private static let shortBars: [CGFloat] = [5, 8, 6, 4]

    private var tasksToday: Int {
        history.items.filter { Calendar.current.isDateInToday($0.date) }.count
    }

    var body: some View {
        ZStack {
            if state.status != nil {
                ActivitySurface()
                PillOutline(activity: true).stroke(NotchDesign.rim, lineWidth: 1)
            } else if state.greetingStartedAt != nil {
                Capsule().fill(LinearGradient(colors: [.black, Color(red: 0.12, green: 0.11, blue: 0.18)],
                                              startPoint: .top, endPoint: .bottom))
                Capsule().strokeBorder(NotchDesign.rim, lineWidth: 1)
            }

            if let status = state.status {
                HStack(spacing: 6) {
                    SelectedNotchMark(hovering: hovering).frame(width: 22, height: 11)
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(BibblesBowTie.ivory)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    rightWing.frame(width: 16)
                }
                .padding(.horizontal, 10)
                .transition(.opacity)
            } else if let startedAt = state.greetingStartedAt {
                NotchStartupGreeting(startedAt: startedAt)
                    .padding(.bottom, 2)
                    .transition(.opacity)
            } else {
                NotchLens(hovering: hovering)
            }
        }
        .opacity(state.workspaceVisible ? 0 : 1)
        .clipShape(PillOutline(activity: state.status != nil))
        .contentShape(PillOutline(activity: state.status != nil))
        .onHover { inside in
            withAnimation(reduceMotion ? nil : NotchDesign.switching) { hovering = inside }
            onPointerChanged(inside)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.status)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: state.greetingStartedAt)
        .onTapGesture(perform: onClick)
        .help("Bibbles · workspace")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bibbles workspace")
        .accessibilityValue(state.status ?? (state.greetingStartedAt != nil ? "Hello from Bibbles" : "\(tasksToday) tasks today"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onClick() }
    }

    @ViewBuilder private var rightWing: some View {
        if state.status == "Speaking" || state.status == "Listening" || state.status == "Dictating" {
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(BibblesBowTie.ivory.opacity(0.96 - Double(index) * 0.10))
                        .frame(width: 2.5, height: pulse ? Self.tallBars[index] : Self.shortBars[index])
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = !reduceMotion }
            .onChange(of: reduceMotion) { pulse = !$0 }
            .onDisappear { pulse = false }
        } else if state.status == "Doppio" {
            #if BIBBLES_DEVELOPER
            DoppioSignal()
            #endif
        } else if state.status == "Thinking" {
            ActivityDots(tint: NotchDesign.lavender, speaking: false)
        } else if state.status != nil {
            Image(systemName: state.status == "Espresso" ? CompanionMode.espresso.symbol : "sparkle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(state.status == "Espresso" ? CompanionMode.espresso.accent : BibblesBowTie.ivory)
        }
    }
}


// A short, readable greeting confined to the safe area beneath the camera.
private struct NotchStartupGreeting: View {
    let startedAt: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let gradient = LinearGradient(colors: [
        Color(red: 0.42, green: 0.62, blue: 1),
        Color(red: 0.66, green: 0.55, blue: 1),
        Color(red: 0.98, green: 0.58, blue: 0.86),
        Color(red: 1, green: 0.82, blue: 0.50),
        Color(red: 0.58, green: 0.95, blue: 0.74)
    ], startPoint: .leading, endPoint: .trailing)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            let landing = reduceMotion ? 1 : eased(elapsed / 2.6)
            let visibility = reduceMotion ? 1 : eased(elapsed / 0.65)
            let remaining = 1 - landing
            ZStack {
                if !reduceMotion {
                    lettering
                        .blur(radius: 4 + 3 * remaining)
                        .opacity(visibility * remaining * 0.65)
                        .offset(y: -12 * remaining)
                }
                lettering
                    .blur(radius: 5.5 * remaining)
                    .opacity(visibility)
                    .offset(y: -15 * remaining)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 23)
            .clipped()
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private var lettering: some View {
        Text("hello")
            .font(.custom("SnellRoundhand-Bold", size: 24))
            .foregroundStyle(gradient)
            .fixedSize()
    }

    private func eased(_ value: Double) -> Double {
        let progress = min(1, max(0, value))
        return progress * progress * (3 - 2 * progress)
    }
}

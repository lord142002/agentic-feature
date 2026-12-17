import AppKit
import SwiftUI

/// Nonactivating overlays must accept the first click while another app is active.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Where the Bibbles bar sits at the top of a screen. On a Mac with a notch
/// it wraps the notch with a "wing" on each side; elsewhere it is a small
/// tab attached to the top edge of the primary display.
enum NotchGeometry {
    /// Just wide enough for the logo and the badge, so menu-bar items next
    /// to the notch stay clickable.
    static let wing: CGFloat = 46
    /// While Bibbles is working the bar widens to show what it's doing
    /// ("Listening", "Thinking"…), like HeyClicky.
    static let activeWing: CGFloat = 120
    static let activityHeaderHeight: CGFloat = 30
    static let panelGap: CGFloat = 4
    /// The bar hangs a little below the menu bar, like a tab under the notch.
    static let drop: CGFloat = 4
    /// Roundness of the bar's bottom corners.
    static let cornerRadius: CGFloat = 13
    /// Above the menu bar when the visibility policy permits the notch.
    static let overlayLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
    /// Keep the status and task history accessible in every Space.
    static let everySpace: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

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

    static func barFrame(on screen: NSScreen, wing: CGFloat = NotchGeometry.wing) -> CGRect {
        barFrame(display: screen.frame, hardwareNotch: notchRect(on: screen),
                 menuBarHeight: NSStatusBar.system.thickness, wing: wing)
    }

    static func barFrame(display: CGRect, hardwareNotch: CGRect?, menuBarHeight: CGFloat,
                         wing: CGFloat = NotchGeometry.wing) -> CGRect {
        if let notch = hardwareNotch {
            return CGRect(x: notch.minX - wing, y: notch.minY - drop,
                          width: notch.width + 2 * wing, height: notch.height + drop)
        }
        let height = menuBarHeight + drop
        let width: CGFloat = wing > NotchGeometry.wing ? 330 : 220
        return CGRect(x: (display.midX - width / 2).rounded(), y: display.maxY - height,
                      width: width, height: height)
    }

    /// The built-in screen (the one with the notch) if there is one.
    static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first { notchRect(on: $0) != nil } ?? NSScreen.screens.first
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
    static func snapshot(displayID: CGDirectDisplayID, frontmostPID: pid_t?) -> SpaceState {
        if let managed = managedSpace(displayID: displayID) { return managed }
        return SpaceState(fullScreen: frontWindowFillsScreen(frame: CGDisplayBounds(displayID), frontmostPID: frontmostPID), identifier: nil)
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

    static func coversDisplay(window: CGRect, display: CGRect) -> Bool {
        window.contains(display.insetBy(dx: 1, dy: 1))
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
            guard let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"] else { return false }
            return coversDisplay(window: CGRect(x: x, y: y, width: width, height: height), display: frame)
        }
    }
}

/// Separate from AppKit so all space and key-window transitions share one rule.
enum NotchVisibilityPolicy {
    static func shouldShow(enabled: Bool, checkingSpace: Bool, interactionActive: Bool) -> Bool {
        enabled && (interactionActive || !checkingSpace)
    }
}

/// What the bar is showing: how wide its sides are and Bibbles' status.
@MainActor
final class NotchPillState: ObservableObject {
    @Published var wing: CGFloat = NotchGeometry.wing
    @Published var status: String?
    @Published var desktopStopID: UUID?
    @Published var hasHardwareNotch = false
}

/// The notch keeps the same display anchor as desktop Spaces change.
@MainActor
final class NotchPillController {
    private let panel: NSPanel
    private let onHover: () -> Void
    private let onHidden: () -> Void
    private let activity: () -> String?
    private let interactionActive: () -> Bool
    private let history: TaskHistorySnapshot
    private let state = NotchPillState()
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var spaceGeneration = 0
    private var checkingSpace = true
    private var timer: Timer?
    private var pointerWasInside = false
    private var lastInteractionActive = false
    private var lastPresentationAttempt = Date.distantPast
    private var hoverTask: Task<Void, Never>?
    private var hoverSuppressedUntilExit = false
    private var pendingSpaceCheck: DispatchWorkItem?

    /// - activity: what Bibbles is doing right now ("Listening", "Thinking",
    ///   "Speaking"), or nil when idle.
    init(store: ChatConversationStore,
         activity: @escaping () -> String?, interactionActive: @escaping () -> Bool,
         onHover: @escaping () -> Void,
         onHidden: @escaping () -> Void, onOpenBibbles: @escaping () -> Void,
         onHistory: @escaping () -> Void,
         onStopDesktop: @escaping (UUID) -> Void) {
        self.onHover = onHover
        self.history = store.taskHistory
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
        panel.title = "Bibbles Notch Island"
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above the menu bar, so the bar sits beside the notch.
        panel.level = NotchGeometry.overlayLevel
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = NotchGeometry.everySpace
        panel.contentView = NotchHostingView(rootView: NotchPillView(
            history: store.taskHistory, state: state, onOpenBibbles: onOpenBibbles, onHistory: onHistory, onStopDesktop: onStopDesktop,
            onPointerChanged: { [weak self] inside in self?.pointerChanged(inside) }
        ))
    }

    func setDesktopStop(_ id: UUID?) {
        guard state.desktopStopID != id else { return }
        state.desktopStopID = id
        if id != nil { interactionDidBegin() }
    }

    var isVisible: Bool { panel.isVisible }
    var isOnActiveSpace: Bool {
        panel.isVisible && panel.isOnActiveSpace &&
            NotchVisibilityPolicy.shouldShow(enabled: timer != nil, checkingSpace: checkingSpace,
                                             interactionActive: interactionActive())
    }
    var frame: CGRect { panel.isVisible ? panel.frame : targetFrame }

    private var targetFrame: CGRect {
        NotchGeometry.preferredScreen().map { NotchGeometry.barFrame(on: $0, wing: state.wing) } ?? panel.frame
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
    func requestHover() {
        pointerChanged(panel.isVisible && panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation))
    }

    func suppressHoverUntilExit() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverSuppressedUntilExit = panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    private func pointerChanged(_ inside: Bool) {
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
            do { try await Task.sleep(nanoseconds: 70_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.isOnActiveSpace, !self.hoverSuppressedUntilExit,
                  self.panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation),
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
        let status = activity() ?? (history.items.contains { $0.kind == .research && $0.isActive } ? "Researching" : nil)
        let isInteracting = interactionActive()
        let visibilityChanged = lastInteractionActive != isInteracting
        lastInteractionActive = isInteracting
        if state.status != status { state.status = status }
        if visibilityChanged {
            lastPresentationAttempt = .distantPast
            updateVisibility()
        }
        let wing = status != nil || state.desktopStopID != nil ? NotchGeometry.activeWing : NotchGeometry.wing
        if state.wing != wing {
            state.wing = wing
            if panel.isVisible {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.14
                    self.panel.animator().setFrame(self.targetFrame, display: true)
                }
            }
        }
        if !isOnActiveSpace {
            requestHover()
            pointerWasInside = false
            // AppKit can report a window as visible even when it remained on
            // the previous Space. Retry at most once per second, only while
            // our visibility rule says the notch should be present.
            if !checkingSpace, !panel.isOnActiveSpace,
               NotchVisibilityPolicy.shouldShow(enabled: true, checkingSpace: false,
                                                   interactionActive: isInteracting) {
                updateVisibility()
            }
            return
        }
        requestHover()
    }

    private func observe(_ center: NotificationCenter, _ name: NSNotification.Name, refreshSpace: Bool) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.timer != nil else { return }
                if name == NSApplication.didChangeScreenParametersNotification { self.reposition() }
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
        // Space notifications can precede the window server transition.
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.timer != nil, generation == self.spaceGeneration else { return }
                self.checkingSpace = false
                self.lastPresentationAttempt = .distantPast
                self.updateVisibility()
            }
        }
        pendingSpaceCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(60), execute: work)
    }

    private func updateVisibility() {
        let isInteracting = interactionActive()
        let shouldShow = NotchVisibilityPolicy.shouldShow(enabled: timer != nil, checkingSpace: checkingSpace,
                                                          interactionActive: isInteracting)
        if !shouldShow { conceal(); return }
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
        hoverTask?.cancel()
        hoverTask = nil
        pointerWasInside = false
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        onHidden()
    }

    private func reposition() {
        let hasHardwareNotch = NotchGeometry.preferredScreen().flatMap(NotchGeometry.notchRect(on:)) != nil
        if state.hasHardwareNotch != hasHardwareNotch { state.hasHardwareNotch = hasHardwareNotch }
        let frame = targetFrame
        if panel.frame != frame { panel.setFrame(frame, display: panel.isVisible) }
    }
}

private struct NotchPillView: View {
    @ObservedObject var history: TaskHistorySnapshot
    @ObservedObject var state: NotchPillState
    let onOpenBibbles: () -> Void
    let onHistory: () -> Void
    let onStopDesktop: (UUID) -> Void
    let onPointerChanged: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var pulse = false
    private static let tallBars: [CGFloat] = [9, 14, 11, 7]
    private static let shortBars: [CGFloat] = [5, 8, 6, 4]

    private var isResearching: Bool {
        history.items.contains { $0.isActive && $0.kind == .research }
    }

    private var tasksToday: Int {
        history.items.filter { !$0.isActive && Calendar.current.isDateInToday($0.date) }.count
    }

    var body: some View {
        GeometryReader { proxy in
            let shape = NotchShape(radius: min(NotchGeometry.cornerRadius, proxy.size.height * 0.42))
            HStack(spacing: 0) {
                Button(action: onOpenBibbles) {
                    leftWing.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open Bibbles")
                .accessibilityLabel("Open Bibbles")
                .accessibilityValue(state.status ?? "Idle")
                .frame(width: state.wing)

                if state.hasHardwareNotch {
                    Spacer(minLength: 0)
                } else {
                    Text("Bibbles")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.70))
                        .opacity(state.status == nil ? 1 : 0)
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }

                if let id = state.desktopStopID {
                    Button { onStopDesktop(id) } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(red: 1, green: 0.80, blue: 0.82))
                            .padding(.horizontal, 9)
                            .frame(minHeight: 19)
                            .background(Color(red: 0.44, green: 0.17, blue: 0.24).opacity(0.70), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(width: state.wing)
                    .help("Stop desktop action")
                    .accessibilityLabel("Stop desktop action")
                    .id(id)
                } else {
                    Button(action: onHistory) {
                        rightWing.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: state.wing)
                    .help("Task history")
                    .accessibilityLabel("Task history")
                    .accessibilityValue("\(tasksToday) completed today")
                }
            }
            .padding(.bottom, NotchGeometry.drop)
            .background {
                shape.fill(LinearGradient(colors: [.black, Color(red: 0.08, green: 0.065, blue: 0.12)],
                                          startPoint: .top, endPoint: .bottom))
            }
            .overlay {
                shape.stroke(BibblesStyle.accent.opacity(hovering ? 0.52 : 0.24), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .onHover { inside in hovering = inside; onPointerChanged(inside) }
    }

    private var leftWing: some View {
        HStack(spacing: 7) {
            Image(nsImage: BibblesBrandIcon.menuBarImage())
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 15)
                .foregroundStyle(hovering ? BibblesStyle.accent : Color.white.opacity(0.92))
            if let status = state.status {
                Text(status)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, state.status == nil ? 0 : 10)
        .frame(maxWidth: .infinity, alignment: state.status == nil ? .center : .leading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.status)
    }

    @ViewBuilder private var rightWing: some View {
        if state.status == "Speaking" || state.status == "Listening" || state.status == "Dictating" {
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(BibblesStyle.barColors[index])
                        .frame(width: 2.5, height: pulse ? Self.tallBars[index] : Self.shortBars[index])
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = !reduceMotion }
            .onChange(of: reduceMotion) { pulse = !$0 }
            .onDisappear { pulse = false }
        } else if isResearching {
            Image(systemName: "doc.text.magnifyingglass")
                .foregroundStyle(BibblesStyle.accent)
        } else if state.status != nil && reduceMotion {
            Circle().fill(BibblesStyle.accent).frame(width: 7, height: 7)
        } else if state.status != nil {
            ProgressView()
                .controlSize(.mini)
                .tint(BibblesStyle.accent)
        } else if tasksToday > 0 {
            Text(tasksToday > 99 ? "99+" : "\(tasksToday)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(BibblesStyle.accent)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 17)
                .background(BibblesStyle.accent.opacity(0.14), in: Capsule())
        } else {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(BibblesStyle.accent)
        }
    }
}

/// Flat along the top edge, with smooth, generously rounded bottom corners,
/// like a tab hanging from the notch.
private struct NotchShape: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 2)
        // Control points at 0.45 of the radius give a softer, "continuous" curve.
        let k = r * 0.45
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY),
                      control1: CGPoint(x: rect.maxX, y: rect.maxY - r + k + r * 0.1),
                      control2: CGPoint(x: rect.maxX - r + k, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r),
                      control1: CGPoint(x: rect.minX + r - k, y: rect.maxY),
                      control2: CGPoint(x: rect.minX, y: rect.maxY - r + k + r * 0.1))
        path.closeSubpath()
        return path
    }
}

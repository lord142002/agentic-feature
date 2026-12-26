#if BIBBLES_DEVELOPER
import AppKit
import Combine
import SwiftUI

@MainActor
final class NotchShellState: ObservableObject {
    #if BIBBLES_WEBRTC
    @Published var mode: CompanionMode = .doppio
    #else
    @Published var mode: CompanionMode = .assistant
    #endif
    @Published var pinned = false
    @Published var expanded = false
    @Published var contentVisible = false
    @Published private(set) var attached = true
    @Published private(set) var bridgeWidth: CGFloat = 156
    @Published private(set) var bridgeHeight: CGFloat = 0
    @Published private(set) var cameraInset: CGFloat = 0

    var contentHeight: CGFloat {
        let base: CGFloat
        switch mode {
        case .assistant: base = 236
        case .espresso: base = 272
        case .doppio: base = 244
        }
        return base + bridgeHeight + (expanded ? 130 : 0)
    }

    func update(screen: NSScreen) {
        attached = true
        bridgeWidth = NotchGeometry.bridgeWidth(on: screen)
        bridgeHeight = NotchGeometry.bridgeHeight(on: screen)
        cameraInset = screen.safeAreaInsets.top
    }
}

/// The window server receives mouse events only within the visible silhouette.
/// Keyboard focus is requested explicitly by a field, not when selecting modes.
final class CompanionNotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class NotchShellController {
    static let preferredWidth: CGFloat = 408
    let state: NotchShellState
    private let panel: CompanionNotchPanel
    private let pointerNearNotch: () -> Bool
    private let onVisibilityChanged: () -> Void
    private var screenID: NSNumber?
    private var watcher: Timer?
    private var globalPointerMonitor: Any?
    private var localPointerMonitor: Any?
    private var observations = Set<AnyCancellable>()
    private var displayObservation: NSObjectProtocol?
    private var leftAt: Date?
    private var requestedKeyboard = false
    private var animationID = UUID()
    private var reopenOnHover = false
    private var collapsing = false
    private var destination: CGRect?

    init<Content: View>(state: NotchShellState, pointerNearNotch: @escaping () -> Bool,
                       onVisibilityChanged: @escaping () -> Void,
                       @ViewBuilder content: () -> Content) {
        self.state = state
        self.pointerNearNotch = pointerNearNotch
        self.onVisibilityChanged = onVisibilityChanged
        panel = CompanionNotchPanel(contentRect: NSRect(x: 0, y: 0, width: Self.preferredWidth, height: 320),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.acceptsMouseMovedEvents = true
        panel.level = NSWindow.Level(rawValue: NotchGeometry.overlayLevel.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        let hosting = NotchHostingView(rootView: content())
        hosting.sizingOptions = []
        panel.contentView = hosting
        state.$mode.dropFirst().sink { [weak self] _ in self?.scheduleResize() }.store(in: &observations)
        state.$expanded.dropFirst().sink { [weak self] _ in self?.scheduleResize() }.store(in: &observations)
        displayObservation = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reposition() }
        }
    }

    var isVisible: Bool { panel.isVisible && watcher != nil }
    var frame: CGRect { panel.frame }

    func show(mode: CompanionMode? = nil, anchor: CGRect? = nil) {
        if let mode { state.mode = mode }
        guard let screen = anchor.flatMap({ rect in NSScreen.screens.first { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) } })
                ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NotchGeometry.preferredScreen() else { return }
        screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        state.update(screen: screen)
        leftAt = nil
        let end = target(on: screen)
        let wasVisible = panel.isVisible
        animationID = UUID()
        collapsing = false
        if !wasVisible {
            state.contentVisible = false
            panel.alphaValue = 1
            panel.setFrame(end, display: true)
            destination = end
            panel.orderFrontRegardless()
        }
        if wasVisible { resize(to: end) }
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        state.contentVisible = true
        refreshHitTest()
        startWatching()
        onVisibilityChanged()
    }

    func focusInput() {
        guard isVisible else { return }
        requestedKeyboard = true
        panel.makeKey()
    }

    func releaseInput() {
        requestedKeyboard = false
        if panel.isKeyWindow { panel.resignKey() }
    }

    func hide(animated: Bool = false, reopenOnHover: Bool = false) {
        if animated, isVisible, !collapsing, currentScreen() != nil,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            collapsing = true
            self.reopenOnHover = reopenOnHover
            panel.ignoresMouseEvents = true
            releaseInput()
            let id = UUID()
            animationID = id
            let complete: @MainActor @Sendable () -> Void = { [weak self] in
                guard let self, self.animationID == id else { return }
                self.hide()
            }
            if #available(macOS 14, *) {
                withAnimation(.easeOut(duration: 0.30), completionCriteria: .removed) {
                    state.contentVisible = false
                } completion: {
                    complete()
                }
            } else {
                state.contentVisible = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: complete)
            }
            return
        }
        animationID = UUID()
        destination = nil
        collapsing = false
        state.contentVisible = false
        watcher?.invalidate()
        watcher = nil
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        globalPointerMonitor = nil
        localPointerMonitor = nil
        leftAt = nil
        releaseInput()
        panel.orderOut(nil)
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
        onVisibilityChanged()
    }

    private func scheduleResize() {
        Task { @MainActor [weak self] in
            guard let self, self.isVisible else { return }
            self.reposition()
        }
    }

    private func currentScreen() -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber) == screenID }
            ?? NotchGeometry.preferredScreen()
    }

    private func reposition() {
        guard isVisible, !collapsing, let screen = currentScreen() else { return }
        state.update(screen: screen)
        resize(to: target(on: screen))
    }

    private func target(on screen: NSScreen) -> CGRect {
        NotchGeometry.edgeFrame(on: screen, width: Self.preferredWidth, height: state.contentHeight)
    }

    private func resize(to frame: CGRect) {
        guard destination != frame else { return }
        destination = frame
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(frame, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.24, 1)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func startWatching() {
        guard watcher == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            Task { @MainActor in self?.refreshHitTest() }
        }
        localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor in self?.refreshHitTest() }
            return event
        }
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watcher = timer
    }

    private func refreshHitTest() {
        guard !collapsing else { panel.ignoresMouseEvents = true; return }
        let pointer = NSEvent.mouseLocation
        let local = CGPoint(x: pointer.x - panel.frame.minX, y: panel.frame.maxY - pointer.y)
        let bounds = CGRect(origin: .zero, size: panel.frame.size)
        let inside = local.y >= state.cameraInset && HardwareNotchShape(attached: state.attached, bridgeWidth: state.bridgeWidth, bridgeHeight: state.bridgeHeight).path(in: bounds).contains(local)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    }

    private func tick() {
        guard isVisible else { return }
        if collapsing {
            if reopenOnHover && pointerNearNotch() { show() }
            return
        }
        refreshHitTest()
        let inside = panel.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) || pointerNearNotch()
        if inside || state.pinned || RunLoop.current.currentMode == .eventTracking || requestedKeyboard && panel.isKeyWindow {
            leftAt = nil
        } else if let leftAt, Date().timeIntervalSince(leftAt) > 0.28 {
            hide(animated: true, reopenOnHover: true)
        } else if leftAt == nil { leftAt = Date() }
    }
}
#endif

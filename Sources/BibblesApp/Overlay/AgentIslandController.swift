#if BIBBLES_DEVELOPER
import AppKit
import Combine
import SwiftUI

/// The Screen agent lives in the notch: while a task runs, the notch grows down
/// into a black island that shows the step and progress, asks when Bibbles needs
/// the user (amber), and shows the result with Undo when done (green). It shrinks
/// back into the notch a few seconds after the task ends (not while the pointer is on it).
///
/// The AI never sees it (screenshots leave Bibbles' windows out) and its clicks
/// pass through it (see `ScreenAX.letThrough`).
@MainActor
final class AgentIslandController: ObservableObject {
    static let islandWidth: CGFloat = 456
    /// Room around the island for its shadow.
    static let margin: CGFloat = 0
    /// How long a finished task stays before the island shrinks back.
    static let doneLifetime: UInt64 = 12
    static let failedLifetime: UInt64 = 30
    /// An answer to a question ("the latest comment") is there to be read: it stays longer.
    static let answerLifetime: UInt64 = 30

    private let panel: IslandPanel
    @Published private(set) var session: ScreenAgentSession?
    /// An Apps & windows task shows here too, in its own simpler view.
    @Published private(set) var appsSession: AppsAgentSession?
    /// A Files task (organise, move, rename) shows here too.
    @Published private(set) var filesSession: FilesAgentSession?
    private var watch: AnyCancellable?
    private var pausedWatch: AnyCancellable?
    private var hideWork: Task<Void, Never>?
    private var hovering = false
    private var hitTestTimer: Timer?
    private var contentHeight: CGFloat = 120
    /// While the island is tucked away: the violet "Bibbles is working" pill and the frame round the screen.
    private let driving = AgentDrivingOverlay()

    init() {
        panel = IslandPanel(contentRect: NSRect(x: 0, y: 0, width: Self.islandWidth + 2 * Self.margin, height: 140),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Just above the notch bar, so the island grows out of it.
        panel.level = NSWindow.Level(rawValue: NotchGeometry.overlayLevel.rawValue + 1)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    var isVisible: Bool { panel.isVisible }
    /// The island has the keyboard (its answer box or task box): an Esc pressed now was pressed in the notch.
    var hasKeyboard: Bool { panel.isVisible && panel.isKeyWindow }
    var ownsNotch: Bool { isVisible || driving.isShown }
    var canStartAnotherTask: Bool {
        if let session {
            switch session.phase {
            case .done, .undone, .failed: return true
            default: return false
            }
        }
        if let appsSession {
            switch appsSession.phase {
            case .done, .undone, .failed: return true
            default: return false
            }
        }
        if let filesSession {
            switch filesSession.phase {
            case .done, .undone, .failed: return true
            default: return false
            }
        }
        return true
    }
    /// A screen task is working with the island tucked away (nothing else should open over the screen).
    var isWorking: Bool { session.map { Self.tucksAway($0.phase, asking: false) } ?? false }
    var frame: CGRect { panel.frame }

    /// A new Screen agent task: the island shows it from now on.
    func follow(_ session: ScreenAgentSession) {
        askingForTask = false
        pausedWatch = nil
        self.session = session
        session.onDismiss = { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            self.close()
        }
        panel.allowsKeyboard = false
        appsSession = nil
        filesSession = nil
        hideWork?.cancel()
        hovering = false
        let topInset = NSStatusBar.system.thickness
        let view = AgentIslandView(session: session, topInset: topInset, notchWidth: 0,
                                   onClose: { [weak self] in self?.close() },
                                   onMode: { [weak self] mode in self?.onModeRequested?(mode) },
                                   onHover: { [weak self] inside in self?.hovering = inside })
            .background(GeometryReader { proxy in
                Color.clear.preference(key: IslandHeightKey.self, value: proxy.size.height)
            })
            .onPreferenceChange(IslandHeightKey.self) { [weak self] height in
                Task { @MainActor in self?.resize(to: height) }
            }
            .frame(width: Self.islandWidth + 2 * Self.margin, alignment: .top)
        panel.contentView = NotchHostingView(rootView: view)
        // A question waiting on the user brings the island back while it's tucked away.
        // Acts on where the task is by the time this runs, not on each phase it passed through:
        // a task that runs straight on goes preview → running in the same moment, and reacting to
        // that preview faded the "Bibbles is working" bar out for the clicks that followed.
        watch = session.$phase.combineLatest(session.$pendingConfirmation).sink { [weak self, weak session] _, _ in
            Task { @MainActor in
                guard let self, let session, self.session === session else { return }
                self.objectWillChange.send()
                self.phaseChanged(session.phase)
            }
        }
        // Waited 5 minutes for a code: tuck away (the chat shows Resume).
        pausedWatch = session.$handoffPaused.dropFirst().sink { [weak self] paused in
            Task { @MainActor in if paused { self?.hide() } }
        }
        if Self.tucksAway(session.phase, asking: session.pendingConfirmation != nil) {
            driving.show(for: session)
            onVisibilityChanged?()
        } else {
            show()
        }
    }

    /// Close (✕, Cancel or Close): before Start the task is cancelled, a waiting
    /// question is answered no; a running task keeps going with the island shown.
    /// Waiting for the user's code it only tucks away: "continue" or Resume still work.
    func close() {
        if askingForTask {
            askingForTask = false
            panel.allowsKeyboard = false
            hide()
            return
        }
        if let files = filesSession {
            switch files.phase {
            case .scanning, .planning, .preview: _ = files.handle(.stop)
            case .running, .stopping, .undoing: return
            default: break
            }
            hide()
            return
        }
        if let apps = appsSession {
            switch apps.phase {
            case .planning, .preview: _ = apps.handle(.stop)
            case .running, .stopping, .undoing: return
            default: break
            }
            hide()
            return
        }
        guard let session else { hide(); return }
        // The task's drawing goes with its island (the answer explaining it is closed too).
        if session.drewOnScreen { LiveDrawingOverlay.shared.clear() }
        if session.pendingConfirmation != nil { session.answerConfirmation(false) }
        switch session.phase {
        case .looking, .planning, .preview:
            _ = session.handle(.stop)
        case .running, .stopping, .undoing:
            return
        default:
            break
        }
        hide()
    }

    /// Brings the island back (Resume in the chat).
    func reshow() {
        guard session != nil || appsSession != nil || filesSession != nil else { return }
        hideWork?.cancel()
        show()
        takeKeysIfAsked(focus: true)
    }

    /// Bibbles asked the user something: the island takes the keys for its answer box, without bringing Bibbles
    /// to the front (like the task box), and a question puts the cursor in the box at once. Once it's answered the
    /// task looks again, so the island tucks away and the keys are back in the user's app before anything is typed.
    private func takeKeysIfAsked(focus: Bool = false) {
        guard !askingForTask else { return }
        guard let session, session.phase == .needsYou, let handoff = session.handoff, handoff.takesReply,
              !session.handoffAnswered else {
            panel.allowsKeyboard = false
            return
        }
        panel.allowsKeyboard = true
        // Paused (5 minutes, the chat shows Resume): only Resume takes the keys again.
        if handoff.takesAnswer, focus || !session.handoffPaused, panel.isVisible { panel.makeKey() }
    }

    /// A new Apps & windows task: the island shows it from now on.
    func follow(_ apps: AppsAgentSession) {
        appsSession = apps
        panel.allowsKeyboard = false
        session = nil
        filesSession = nil
        driving.hide(finished: true)
        let (topInset, notchWidth) = beginFollowing()
        host(AppsIslandView(session: apps, topInset: topInset, notchWidth: notchWidth,
                            onClose: { [weak self] in self?.close() },
                            onHover: { [weak self] inside in self?.hovering = inside }))
        watch = apps.$phase.sink { [weak self, weak apps] _ in
            Task { @MainActor in
                guard let self, let apps, self.appsSession === apps else { return }
                self.objectWillChange.send()
                switch apps.phase {
                case .done, .undone: self.finished(failed: false)
                case .failed: self.finished(failed: true)
                default: self.working()
                }
            }
        }
        show()
    }

    /// A new Files task (organise, move, rename): the island shows it from now on.
    func follow(_ files: FilesAgentSession) {
        filesSession = files
        panel.allowsKeyboard = false
        session = nil
        appsSession = nil
        driving.hide(finished: true)
        let (topInset, notchWidth) = beginFollowing()
        host(FilesIslandView(session: files, topInset: topInset, notchWidth: notchWidth,
                             onClose: { [weak self] in self?.close() },
                             onHover: { [weak self] inside in self?.hovering = inside }))
        watch = files.$phase.sink { [weak self, weak files] _ in
            Task { @MainActor in
                guard let self, let files, self.filesSession === files else { return }
                self.objectWillChange.send()
                switch files.phase {
                case .done, .undone: self.finished(failed: false)
                case .failed: self.finished(failed: true)
                default: self.working()
                }
            }
        }
        show()
    }

    /// Typing a task for the agents ("New Espresso Task…"): the island holds the task box.
    private var askingForTask = false

    /// The task box in the notch: type a task and press Return, or tap the mic and say it.
    func askForTask(_ entry: AgentTaskEntry) {
        session = nil
        appsSession = nil
        filesSession = nil
        watch = nil
        driving.hide(finished: true)
        askingForTask = true
        let (topInset, notchWidth) = beginFollowing()
        host(TaskBoxIslandView(entry: entry, topInset: topInset, notchWidth: notchWidth,
                               onClose: { [weak self] in self?.close() },
                               onHover: { [weak self] inside in self?.hovering = inside }))
        // Keys for the text box, without bringing Bibbles to the front: the
        // user's app stays the one the agent works in.
        panel.allowsKeyboard = true
        show()
        panel.makeKey()
    }

    /// The notch's size, and a clean start for a new task.
    private func beginFollowing() -> (topInset: CGFloat, notchWidth: CGFloat) {
        if session != nil || appsSession != nil || filesSession != nil { askingForTask = false }
        pausedWatch = nil
        hideWork?.cancel()
        hovering = false
        return (NSStatusBar.system.thickness, 0)
    }

    private func host<Content: View>(_ content: Content) {
        let view = content
            .background(GeometryReader { proxy in
                Color.clear.preference(key: IslandHeightKey.self, value: proxy.size.height)
            })
            .onPreferenceChange(IslandHeightKey.self) { [weak self] height in
                Task { @MainActor in self?.resize(to: height) }
            }
            .frame(width: Self.islandWidth + 2 * Self.margin, alignment: .top)
        panel.contentView = NotchHostingView(rootView: view)
    }

    private func working() {
        hideWork?.cancel()
        show()
    }

    private func finished(failed: Bool) {
        hideWork?.cancel()
        scheduleHide(after: failed ? Self.failedLifetime : Self.doneLifetime)
    }

    private func phaseChanged(_ phase: ScreenAgentSession.Phase) {
        hideWork?.cancel()
        defer { onVisibilityChanged?() }
        switch phase {
        case .done:
            driving.hide(finished: true)
            show()
            let answered = session?.answer?.isEmpty == false && session?.card?.status == .done
            scheduleHide(after: answered ? Self.answerLifetime : Self.doneLifetime)
        case .undone:
            driving.hide(finished: true)
            show()
            scheduleHide(after: Self.doneLifetime)
        case .failed:
            driving.hide(finished: true)
            show()
            scheduleHide(after: Self.failedLifetime)
        default:
            if let session, Self.tucksAway(phase, asking: session.pendingConfirmation != nil) {
                tuck()
                driving.show(for: session)
                driving.phaseChanged(phase)
            } else {
                driving.hide(finished: false)
                show()
            }
        }
        takeKeysIfAsked()
    }

    /// While Bibbles looks, plans and clicks, the island stays out of the way: it hung over the
    /// top of the screen, where apps keep their toolbars (Excel's ribbon, Conditional Formatting
    /// and its menu), so only the plain notch shows. It comes back when the user is needed
    /// (a question, a preview, a code) and with the result. Esc still stops the task.
    static func tucksAway(_ phase: ScreenAgentSession.Phase, asking: Bool) -> Bool {
        guard !asking else { return false }
        switch phase {
        case .looking, .planning, .running, .stopping, .undoing: return true
        default: return false
        }
    }

    /// Gone at once (no fade): a click may come right after.
    private func tuck() {
        guard panel.isVisible else { return }
        panel.alphaValue = 0
        panel.orderOut(nil)
        hitTestTimer?.invalidate()
        hitTestTimer = nil
    }

    private func scheduleHide(after seconds: UInt64) {
        hideWork = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            // Still being read (the pointer is on it): wait while it stays there.
            while !Task.isCancelled, self?.hovering == true {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard let self, !Task.isCancelled else { return }
            self.hide()
        }
    }

    var onPresent: (() -> Void)?
    var onVisibilityChanged: (() -> Void)?
    var onModeRequested: ((CompanionMode) -> Void)?

    func tuckForWorkspace() {
        hideWork?.cancel()
        tuck()
        onVisibilityChanged?()
    }

    private func show() {
        onPresent?()
        place()
        if panel.isVisible {
            // Perhaps fading out from the last task: bring it back to full.
            panel.animator().alphaValue = 1
            return
        }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        panel.orderFrontRegardless()
        updateHitTesting()
        hitTestTimer?.invalidate()
        hitTestTimer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateHitTesting() }
        }
        onVisibilityChanged?()
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        }
    }

    private func hide() {
        hideWork?.cancel()
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.panel.alphaValue < 0.05 else { return }
                self.tuck()
                self.onVisibilityChanged?()
            }
        })
    }

    private func updateHitTesting() {
        guard panel.isVisible, let screen = NotchGeometry.preferredScreen() else { return }
        let pointer = NSEvent.mouseLocation
        let local = CGPoint(x: pointer.x - panel.frame.minX, y: panel.frame.maxY - pointer.y)
        let shape = HardwareNotchShape(attached: true, bridgeWidth: NotchGeometry.bridgeWidth(on: screen),
                                       bridgeHeight: NotchGeometry.bridgeHeight(on: screen))
        panel.ignoresMouseEvents = !shape.path(in: CGRect(origin: .zero, size: panel.frame.size)).contains(local)
    }

    private func resize(to height: CGFloat) {
        let height = max(60, height.rounded(.up))
        guard abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        if panel.isVisible { place() }
    }

    /// Hangs from the top of the notch screen, centred on the notch.
    private func place() {
        guard let screen = NotchGeometry.preferredScreen() else { return }
        let width = Self.islandWidth + 2 * Self.margin
        let frame = NotchGeometry.edgeFrame(on: screen, width: width, height: contentHeight)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
}

private struct IslandHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Flat along the top (it meets the screen's edge), rounded at the bottom.
private struct IslandShape: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r,
                    startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r,
                    startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// What the island shows for each moment of a Screen agent task.
private struct AgentIslandView: View {
    @ObservedObject var session: ScreenAgentSession
    /// The menu bar's height: the header sits there, beside the camera.
    let topInset: CGFloat
    /// The camera notch's width (0 without one): the header leaves it free.
    let notchWidth: CGFloat
    let onClose: () -> Void
    let onMode: (CompanionMode) -> Void
    let onHover: (Bool) -> Void

    enum Mood { case working, needsYou, done, failed }

    static let amber = Color(red: 1.0, green: 0.706, blue: 0.29)
    static let green = Color(red: 0.133, green: 0.773, blue: 0.545)
    static let red = Color(red: 1.0, green: 0.42, blue: 0.48)

    private var mood: Mood {
        if session.pendingConfirmation != nil { return .needsYou }
        switch session.phase {
        case .preview, .needsYou: return .needsYou
        case .undone: return .done
        case .done:
            if let card = session.card {
                switch card.status {
                case .done: return .done
                case .waiting, .handedOver: return .needsYou
                default: return .failed
                }
            }
            return session.resultSummary.contains("Stopped") ? .failed : .done
        case .failed: return .failed
        default: return .working
        }
    }

    private var tint: Color {
        switch mood {
        case .working: return CompanionMode.espresso.accent
        case .needsYou: return Self.amber
        case .done: return Self.green
        case .failed: return Self.red
        }
    }

    private var moodWord: String {
        switch mood {
        case .working: return "Espresso"
        case .needsYou:
            if session.phase == .done, let card = session.card { return card.status.label }
            return "Needs you"
        case .done: return "Done"
        case .failed:
            if case .failed = session.phase { return "Problem" }
            if let card = session.card { return card.status.label }
            return "Stopped"
        }
    }

    private var canStartNewTask: Bool {
        switch session.phase {
        case .done, .undone, .failed: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                NotchModeSwitcher(selection: .espresso, onSelect: onMode)
                Spacer()
                header.fixedSize(horizontal: true, vertical: false)
            }
            content
            if canStartNewTask {
                HStack {
                    Spacer()
                    Button { onMode(.espresso) } label: {
                        Label("New task", systemImage: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NotchDesign.obsidian)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(CompanionMode.espresso.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .modifier(IslandChrome(onHover: onHover))
        .animation(.easeOut(duration: 0.2), value: mood)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bibbles agent")
    }

    // MARK: Header (beside the camera)

    private var header: some View {
        HStack(spacing: 7) {
            Text(moodWord)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
            Text(counter)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
        }
    }

    /// "2 / 4": plan steps when there is a plan, else this part's steps.
    private var counter: String {
        let checklist = session.checklist
        if session.phase == .done, let seconds = session.elapsedSeconds {
            let time = AgentTaskCard.duration(seconds)
            return checklist.isEmpty ? time : "\(time) · \(checklist.doneCount) of \(checklist.items.count)"
        }
        if !checklist.isEmpty { return "\(checklist.doneCount) / \(checklist.items.count)" }
        if case let .running(done, total) = session.phase { return "\(done) / \(total)" }
        if let seconds = session.elapsedSeconds { return "\(seconds) s" }
        return ""
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let ask = session.pendingConfirmation {
            VStack(alignment: .leading, spacing: 10) {
                if !session.pendingFiles.isEmpty { AgentFileThumbnails(files: session.pendingFiles) }
                question(ask + "?", detail: "It may not be possible to undo this. You can also say “continue” or “stop”.",
                         no: "Stop", yes: "Do it",
                         onNo: { session.answerConfirmation(false) }, onYes: { session.answerConfirmation(true) })
            }
        } else {
            switch session.phase {
            case .looking:
                working(session.verifying ? "Checking the work…" : session.apiOnly ? "Working in your connected apps…"
                        : session.round > 1 ? "Looking again…" : "Looking at the app…")
            case .planning:
                working(session.strings.planning)
            case .preview:
                approval
            case .running(let done, let total):
                let lines = session.preview.lines
                let line = lines.isEmpty ? session.progressText : lines[min(done, lines.count - 1)].text
                working(line, done: done, total: total)
            case .stopping:
                working("Stopping…")
            case .undoing:
                working(session.strings.undo + "…", stoppable: false)
            case .needsYou:
                handoffView
            case .done:
                finished
            case .undone:
                message("Undone. Typed fields, dark mode and files are back as they were.", icon: "arrow.uturn.backward.circle.fill")
            case .failed(let problem):
                message(problem, icon: "exclamationmark.triangle.fill")
            }
        }
    }

    /// The step in progress, the plan's progress and Stop.
    private func working(_ title: String, done: Int = 0, total: Int = 0, stoppable: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                EspressoActivityIcon(tint: tint)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if stoppable { pill(session.strings.stop, primary: false) { session.stop() } }
            }
            progress(done: done, total: total)
            if let detail = workingDetail {
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
    }

    /// "Plan: Search flights" or what this part does.
    private var workingDetail: String? {
        let checklist = session.checklist
        if !checklist.isEmpty, checklist.doneCount < checklist.items.count {
            return "Now: " + checklist.items[checklist.doneCount]
        }
        return session.planSummary.isEmpty ? nil : session.planSummary
    }

    /// One segment per plan step (ticked, current, to do), or this part's steps as a bar.
    @ViewBuilder private func progress(done: Int, total: Int) -> some View {
        let checklist = session.checklist
        if !checklist.isEmpty {
            HStack(spacing: 4) {
                ForEach(0..<checklist.items.count, id: \.self) { index in
                    Capsule()
                        .fill(index == checklist.userStepIndex && checklist.state(of: index) == .now
                              ? Self.amber : segmentColor(checklist.state(of: index)))
                        .frame(height: 4)
                }
            }
        } else if total > 0 {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(gradient)
                        .frame(width: proxy.size.width * CGFloat(done) / CGFloat(max(1, total)))
                }
            }
            .frame(height: 4)
        }
    }

    private func segmentColor(_ state: ScreenChecklist.State) -> Color {
        switch state {
        case .done: return BibblesStyle.accent
        case .now: return BibblesStyle.accent.opacity(0.45)
        case .failed: return Self.red
        case .waiting: return Color.white.opacity(0.12)
        }
    }

    /// The plan, waiting for Start (or Continue for a later part).
    @ViewBuilder private var approval: some View {
        let preview = session.preview
        if preview.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Nothing Bibbles can do safely here.")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                notes(preview.dropped.map { "Skipped: " + $0.reason }, color: Self.amber)
                HStack { Spacer(); pill(session.strings.close, primary: true, action: onClose) }
            }
        } else {
            VStack(alignment: .leading, spacing: 9) {
                Text((session.round > 1 ? "Part \(session.round): " : "") + (session.planSummary.isEmpty ? "Ready to start" : session.planSummary))
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(preview.lines.prefix(5)) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text("\(line.id + 1).").foregroundStyle(.white.opacity(0.4))
                            Text(line.text).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                            Spacer(minLength: 0)
                            if line.asksFirst {
                                Image(systemName: "hand.raised.fill").font(.system(size: 9.5)).foregroundStyle(Self.amber)
                            }
                        }
                        .font(.system(size: 12))
                    }
                    if preview.lines.count > 5 {
                        Text("+ \(preview.lines.count - 5) more step\(preview.lines.count == 6 ? "" : "s")")
                            .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.45))
                    }
                }
                notes(preview.notes.prefix(2).map { "Note: " + $0 }, color: .white.opacity(0.55))
                notes(preview.dropped.prefix(2).map { "Skipped: " + $0.reason }, color: Self.amber)
                HStack(spacing: 8) {
                    pill(session.strings.cancel, primary: false, action: onClose)
                    pill(session.startTitle, primary: true) { session.confirm() }
                    Spacer()
                    Text("or say “continue”").font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                }
                .padding(.top, 2)
            }
        }
    }

    /// The result: what came out (headline + app icon), table size, the plan with times,
    /// then Undo, Close and Show table / Show in <app>.
    @ViewBuilder private var finished: some View {
        if let card = session.card, card.status == .done, card.table == nil, let answer = session.answer, !answer.isEmpty {
            answered(answer, card: card)
        } else if let card = session.card {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 11) {
                    AgentAppIcon(card: card, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.headline)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(5)
                            .fixedSize(horizontal: false, vertical: true)
                        if !card.detail.isEmpty {
                            Text(card.detail)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(2)
                        }
                        if card.model != nil { IslandModelLine() }
                    }
                }
                if let table = card.table, card.status == .done {
                    HStack(spacing: 7) {
                        tile("\(table.totalRows)", "rows")
                        tile("\(table.header.count)", "columns")
                        if !card.sources.isEmpty { tile("\(card.sources.count)", card.sources.count == 1 ? "source" : "sources") }
                    }
                }
                if !card.steps.isEmpty {
                    AgentStepList(steps: Array(card.steps.prefix(ScreenChecklist.maxItems + 1)), fontSize: 12.5)
                }
                HStack(spacing: 8) {
                    if session.undoAvailable {
                        pill("↶ " + session.strings.undo, primary: false) { session.undo() }
                    }
                    if let file = session.savedFile, card.table == nil {
                        pill("Show in Finder", primary: false) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    }
                    Spacer()
                    if let reveal = card.revealTitle, card.status == .done, !(card.savedFile != nil && card.bundleID == nil) {
                        pill(session.strings.close, primary: false, action: onClose)
                        pill(reveal, primary: true) {
                            if card.tableToRebuild != nil { Task { @MainActor in _ = await ScreenTableReopen.show(card) } }
                            else { card.reveal() }
                            onClose()
                        }
                    } else {
                        pill(session.strings.close, primary: true, action: onClose)
                    }
                }
            }
        } else {
            message(session.resultSummary, icon: "checkmark.circle.fill")
        }
    }

    // MARK: The user's turn

    /// "Almost done": what the user does (enter the code…), the plan with their step
    /// in amber, then "I've entered it, continue" / "Stop here" (or say the code).
    /// A question: the question, its likely answers, a box for the answer and Send under it.
    @ViewBuilder private var handoffView: some View {
        if let handoff = session.handoff {
            let sent = session.handoffAnswered
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .center, spacing: 11) {
                    Image(systemName: Self.icon(for: handoff.kind))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Self.amber)
                        .frame(width: 36, height: 36)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.amber.opacity(0.16)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(handoff.takesAnswer ? "Bibbles has a question" : "Almost done")
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(.white)
                        Text(handoff.ask)
                            .font(.system(size: handoff.takesAnswer ? 12.5 : 12))
                            .foregroundStyle(.white.opacity(handoff.takesAnswer ? 0.85 : 0.72))
                            .lineLimit(handoff.takesAnswer ? 6 : 3)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                progress(done: 0, total: 0)
                handoffSteps
                if handoff.takesReply {
                    // The id: a new question gets a fresh, empty box.
                    let id = session.handoffID
                    IslandAnswerBox(options: handoff.options, needsAnswer: handoff.takesAnswer, sent: sent,
                                    onSend: { session.answerQuestion($0, id: id) },
                                    onContinue: { session.continueAfterHandoff() },
                                    onStop: { session.stopAtHandoff() })
                        .id(id)
                } else if let seconds = session.handoffCountdown {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small).tint(Self.green)
                        Text("Got it, verifying in \(seconds) s…")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        Spacer()
                        pill(session.strings.cancel, primary: false) { session.cancelCountdown() }
                    }
                } else {
                    if let note = session.handoffNote {
                        Text(note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Self.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if session.listeningForCode {
                        HStack(spacing: 7) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Self.red)
                            Text("Listening… say the code, like “4 8 2 9 1 5”")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    // Pressed once: the buttons close, so the task hears it once.
                    HStack(spacing: 8) {
                        pill("Stop here", primary: false) { session.stopAtHandoff() }
                        if handoff.acceptsSpokenCode, !session.listeningForCode {
                            pill("🎙 Say the code", primary: false) { session.listenForCode() }
                        }
                        pill(sent ? "Carrying on…" : handoff.kind == .code ? "I've entered it, continue" : "Done, continue", primary: true) {
                            session.continueAfterHandoff()
                        }
                        Spacer(minLength: 0)
                    }
                    .disabled(sent)
                    .opacity(sent ? 0.55 : 1)
                    Text(handoff.acceptsSpokenCode
                         ? "Type it on the page, or say it and Bibbles types it · say “stop” to end"
                         : "or say “continue” when it's done · “stop” to end")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The last few plan steps: done ticked, the user's own step in amber.
    @ViewBuilder private var handoffSteps: some View {
        let checklist = session.checklist
        if !checklist.isEmpty {
            let start = max(0, checklist.items.count - 4)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(start..<checklist.items.count, id: \.self) { index in
                    let state = checklist.state(of: index)
                    let mine = index == checklist.userStepIndex && state == .now
                    HStack(spacing: 7) {
                        Image(systemName: state == .done ? "checkmark.circle.fill" : (mine ? "person.crop.circle.fill" : "circle"))
                            .font(.system(size: 11))
                            .foregroundStyle(state == .done ? Self.green : (mine ? Self.amber : Color.white.opacity(0.3)))
                        Text(checklist.items[index])
                            .font(.system(size: 12, weight: mine ? .semibold : .regular))
                            .foregroundStyle(mine ? Self.amber : Color.white.opacity(state == .done ? 0.6 : 0.8))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private static func icon(for kind: ScreenHandoff.Kind) -> String {
        switch kind {
        case .code: return "number"
        case .captcha: return "checkmark.shield.fill"
        case .password: return "lock.fill"
        case .approve: return "iphone"
        case .emailLink: return "envelope.fill"
        case .other: return "hand.raised.fill"
        case .question: return "questionmark.bubble.fill"
        }
    }

    /// The answer to what was asked, made the thing to read: a highlighted quote
    /// with Copy, then what was done, smaller.
    private func answered(_ answer: String, card: AgentTaskCard) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                AgentAppIcon(card: card, size: 26)
                Text(card.title.isEmpty ? "Answer" : card.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                Spacer(minLength: 6)
                pill("Copy", primary: false) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(answer, forType: .string)
                }
            }
            HStack(alignment: .top, spacing: 10) {
                Capsule().fill(gradient).frame(width: 3)
                Text(answer)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(BibblesStyle.accent.opacity(0.16)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(BibblesStyle.accent.opacity(0.35)))
            .accessibilityLabel("Answer: " + answer)
            if !card.detail.isEmpty {
                Text(card.detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(2)
            }
            if card.model != nil { IslandModelLine() }
            HStack(spacing: 8) {
                if session.undoAvailable {
                    pill("↶ " + session.strings.undo, primary: false) { session.undo() }
                }
                Spacer()
                if let reveal = card.revealTitle {
                    pill(session.strings.close, primary: false, action: onClose)
                    pill(reveal, primary: true) { card.reveal(); onClose() }
                } else {
                    pill(session.strings.close, primary: true, action: onClose)
                }
            }
        }
    }

    /// "5 rows" in a small box.
    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(.white)
            Text(label).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.07)))
    }

    private func question(_ title: String, detail: String, no: String, yes: String,
                          onNo: @escaping () -> Void, onYes: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 14.5, weight: .bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                pill(no, primary: false, action: onNo)
                pill(yes, primary: true, action: onYes)
                Spacer()
            }
            .padding(.top, 2)
        }
    }

    private func message(_ text: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(text, systemImage: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); pill(session.strings.close, primary: true, action: onClose) }
        }
    }

    @ViewBuilder private func notes(_ lines: [String], color: Color) -> some View {
        if !lines.isEmpty {
            Text(lines.joined(separator: "\n"))
                .font(.system(size: 11))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var gradient: LinearGradient {
        LinearGradient(colors: [BibblesStyle.accent, BibblesStyle.accentSecondary], startPoint: .leading, endPoint: .trailing)
    }

    private func pill(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(primary ? Color(red: 0.07, green: 0.06, blue: 0.14) : Color.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 6.5)
                .background(Capsule().fill(primary ? AnyShapeStyle(gradient) : AnyShapeStyle(Color.white.opacity(0.13))))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// The island's window: it takes the keyboard only while the task box is shown.
final class IslandPanel: NSPanel {
    var allowsKeyboard = false
    override var canBecomeKey: Bool { allowsKeyboard }
}

/// "What should I do?" in the notch: type a task and press Return, or tap the mic and say it.
private struct TaskBoxIslandView: View {
    @ObservedObject var entry: AgentTaskEntry
    let topInset: CGFloat
    let notchWidth: CGFloat
    let onClose: () -> Void
    let onHover: (Bool) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            IslandHeader(tint: BibblesStyle.accent, word: entry.listening ? "Listening" : "New task",
                         counter: LocalMode.isOn ? "Agent · Local mode" : "Agent", notchWidth: notchWidth)
                .frame(height: topInset)
            Text("What should I do? I can click, type, fill, export, organise files and arrange apps for you.")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("", text: $text, prompt: Text("e.g. Export this to PDF on my Desktop").foregroundColor(.white.opacity(0.35)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit(submit)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.14)))
                Button(action: entry.onToggleVoice) {
                    Image(systemName: entry.listening ? "stop.circle.fill" : "mic.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(entry.listening ? AgentIslandView.red : .white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .help(entry.listening ? "Stop listening and start the task" : "Say the task")
                .accessibilityLabel(entry.listening ? "Stop listening" : "Say the task")
                #if BIBBLES_WEBRTC
                IslandLiveButton(live: entry.realtime, action: entry.onToggleLive)
                #endif
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(trimmed.isEmpty ? AnyShapeStyle(Color.white.opacity(0.3)) : AnyShapeStyle(IslandPill.gradient))
                }
                .buttonStyle(.plain)
                .disabled(trimmed.isEmpty)
                .help("Start the task")
                .accessibilityLabel("Start the task")
            }
            #if BIBBLES_WEBRTC
            IslandLiveStatus(live: entry.realtime)
            #endif
            HStack {
                if entry.listening {
                    Text("Listening… tap the red button when you're done.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                IslandPill(title: "Close", primary: false, action: onClose)
            }
        }
        .modifier(IslandChrome(onHover: onHover))
        .onAppear { focused = true }
        .onExitCommand(perform: onClose)
    }

    private func submit() {
        let task = trimmed
        guard !task.isEmpty else { return }
        text = ""
        entry.onTask(task)
    }
}

/// Bibbles' question in the notch: its likely answers as one-tap pills, a box for the answer with Send under it
/// (Return sends too), and Stop here. It sends once: the moment one is pressed, the box and every button close,
/// so the task gets one answer (the session takes only the first one too). The task waits with no looks meanwhile.
/// Under "other" (something to do on the page), a reply is one tap away ("Reply"), for a turn that was really a
/// question; a code or a password never gets a box: those are typed on the page.
private struct IslandAnswerBox: View {
    let options: [String]
    /// A question: Send needs an answer, and there's no "Done, continue".
    let needsAnswer: Bool
    /// The task has it (an answer, Continue or Stop): nothing more goes.
    let sent: Bool
    /// false: the task didn't take it (already answered), so nothing was sent.
    let onSend: (String) -> Bool
    let onContinue: () -> Void
    let onStop: () -> Void
    @State private var text = ""
    @State private var pressed = false
    @State private var replying = false
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var closed: Bool { sent || pressed }
    private var showsBox: Bool { needsAnswer || replying }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if needsAnswer, !options.isEmpty {
                IslandFlow {
                    ForEach(options, id: \.self) { option in
                        Button { send(option) } label: {
                            Text(option)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(0.1)))
                                .overlay(Capsule().strokeBorder(AgentIslandView.amber.opacity(0.45)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Answer: \(option)")
                    }
                }
            }
            if showsBox {
                TextField("", text: $text, prompt: Text(needsAnswer ? "Type your answer…" : "Reply to Bibbles…")
                    .foregroundColor(.white.opacity(0.35)))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit { send(text) }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(focused ? AgentIslandView.amber.opacity(0.6) : Color.white.opacity(0.14)))
                    .accessibilityLabel(needsAnswer ? "Your answer" : "Your reply")
            }
            HStack(spacing: 8) {
                IslandPill(title: "Stop here", primary: false) { press(onStop) }
                if !needsAnswer, !replying, !closed {
                    IslandPill(title: "Reply", primary: false) { replying = true }
                }
                Spacer(minLength: 0)
                if closed {
                    ProgressView().controlSize(.small).tint(AgentIslandView.green)
                    Text("Sent · carrying on…")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                } else if showsBox, needsAnswer || !trimmed.isEmpty {
                    IslandPill(title: "Send", primary: true) { send(text) }
                        .disabled(trimmed.isEmpty)
                        .opacity(trimmed.isEmpty ? 0.45 : 1)
                } else {
                    IslandPill(title: "Done, continue", primary: true) { press(onContinue) }
                }
            }
            Text(needsAnswer ? "Type it, tap one, or say it · “stop” to end" : "or say “continue” when it's done · “stop” to end")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(closed)
        .onAppear { if needsAnswer { focusSoon() } }
        .onChange(of: replying) { if $0 { focusSoon() } }
    }

    /// Again a moment later: the island becomes the key window just after the box appears.
    private func focusSoon() {
        focused = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            focused = true
        }
    }

    private func send(_ answer: String) {
        guard !closed, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        pressed = true
        if !onSend(answer) { pressed = false }
    }

    private func press(_ action: () -> Void) {
        guard !closed else { return }
        pressed = true
        action()
    }
}

/// Pills left to right, wrapping onto new lines; a pill wider than the line wraps its own text.
private struct IslandFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

#if BIBBLES_WEBRTC
/// Live mode on/off, next to the mic.
private struct IslandLiveButton: View {
    @ObservedObject var live: RealtimeSession
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: live.active ? "stop.circle.fill" : CompanionMode.doppio.symbol)
                .font(.system(size: live.active ? 18 : 15, weight: .medium))
                .foregroundStyle(live.active ? AnyShapeStyle(IslandPill.gradient) : AnyShapeStyle(CompanionMode.doppio.accent))
        }
        .buttonStyle(.plain)
        .help(live.active ? "End Doppio" : "Start Doppio: keep listening and do each task you say")
        .accessibilityLabel(live.active ? "End Doppio" : "Start Doppio")
    }
}

/// Task history's header: Live on/off, the same size and look as Quit and Settings.
struct HistoryLiveButton: View {
    @ObservedObject var live: RealtimeSession
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: live.active ? "stop.circle.fill" : CompanionMode.doppio.symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(live.active ? AnyShapeStyle(IslandPill.gradient) : AnyShapeStyle(CompanionMode.doppio.accent))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(live.active ? "End Doppio" : "Start Doppio: keep listening and do each task you say")
        .accessibilityLabel(live.active ? "End Doppio" : "Start Doppio")
    }
}

/// While Live listens: what it heard and what it is doing.
private struct IslandLiveStatus: View {
    @ObservedObject var live: RealtimeSession

    private var line: String {
        if let rest = live.restStatus { return rest }
        if let privacy = live.privacyStatus { return privacy }
        if !live.words.isEmpty { return live.words }
        return live.status
    }

    var body: some View {
        if live.active || (!live.status.isEmpty && live.status != "Live stopped.") {
            HStack(spacing: 7) {
                Circle()
                    // Asleep: nothing is heard by the cloud or sent; the dot is dimmed.
                    .fill(live.active ? (live.restStatus == nil ? AgentIslandView.red : Color.white.opacity(0.55)) : Color.white.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(line)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif

private struct IslandModelLine: View {
    var body: some View {
        Label("Bibbles", systemImage: "cpu")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.5))
            .lineLimit(1)
    }
}

/// What the island shows for a Files task: what Bibbles is looking at, the plan
/// (Start), progress (Stop), then the result with Undo.
private struct FilesIslandView: View {
    @ObservedObject var session: FilesAgentSession
    let topInset: CGFloat
    let notchWidth: CGFloat
    let onClose: () -> Void
    let onHover: (Bool) -> Void
    @State private var showList = false

    private var strings: FilesAgentStrings { session.strings }

    private enum Mood { case working, needsYou, done, failed }

    private var mood: Mood {
        switch session.phase {
        case .preview: return .needsYou
        case .done, .undone: return .done
        case .failed: return .failed
        default: return .working
        }
    }

    private var tint: Color {
        switch mood {
        case .working: return CompanionMode.espresso.accent
        case .needsYou: return AgentIslandView.amber
        case .done: return AgentIslandView.green
        case .failed: return AgentIslandView.red
        }
    }

    private var moodWord: String {
        switch mood {
        case .working: return "Working"
        case .needsYou: return "Needs you"
        case .done: return session.phase == .undone ? "Undone" : "Done"
        case .failed: return "Problem"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            IslandHeader(tint: tint, word: moodWord, counter: counter, notchWidth: notchWidth).frame(height: topInset)
            content
        }
        .modifier(IslandChrome(onHover: onHover))
        .animation(.easeOut(duration: 0.2), value: mood)
    }

    private var counter: String {
        if case let .running(done, total) = session.phase { return "\(done) / \(total)" }
        return strings.label
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .scanning:
            IslandWorking(title: strings.looking, tint: tint)
        case .planning:
            IslandWorking(title: strings.planning, tint: tint)
        case .preview:
            approval
        case .running(let done, let total):
            IslandWorking(title: session.progressText, tint: tint, done: done, total: total,
                          stop: (strings.stop, { session.stop() }))
        case .stopping:
            IslandWorking(title: strings.stop + "…", tint: tint)
        case .undoing:
            IslandWorking(title: strings.undo + "…", tint: tint)
        case .done:
            VStack(alignment: .leading, spacing: 10) {
                Label(session.resultSummary, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if session.modelNote != nil { IslandModelLine() }
                HStack(spacing: 8) {
                    Spacer()
                    if session.undoAvailable { IslandPill(title: strings.undo, primary: false) { session.undo() } }
                    IslandPill(title: strings.close, primary: true, action: onClose)
                }
            }
        case .undone:
            IslandMessage(text: strings.undone, icon: "arrow.uturn.backward.circle.fill", close: strings.close, onClose: onClose)
        case .failed(let problem):
            IslandMessage(text: problem, icon: "exclamationmark.triangle.fill", close: strings.close, onClose: onClose)
        }
    }

    /// The plan, waiting for Start: nothing changes on disk before it.
    private var approval: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !session.planSummary.isEmpty {
                Text(session.planSummary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(strings.previewLine(session.preview))
                .font(.system(size: 14.5, weight: .bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            if !session.preview.lines.isEmpty {
                Button { showList.toggle() } label: {
                    Label("\(session.preview.lines.count) files", systemImage: showList ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
                if showList {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(session.preview.lines) { line in
                                HStack(spacing: 6) {
                                    Image(systemName: line.isTrash ? "trash.fill" : "doc").font(.system(size: 10))
                                    Text(line.name).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 6)
                                    Text(line.detail).lineLimit(1).truncationMode(.head).foregroundStyle(.white.opacity(0.45))
                                }
                                .font(.system(size: 11))
                                .foregroundStyle(line.isTrash ? AgentIslandView.red : .white.opacity(0.85))
                            }
                        }
                    }
                    .frame(maxHeight: 140)
                }
            }
            if !session.preview.dropped.isEmpty {
                Text(session.preview.dropped.map { "Step \($0.index + 1) not used: \($0.reason)" }.joined(separator: "\n"))
                    .font(.system(size: 11)).foregroundStyle(AgentIslandView.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                IslandPill(title: session.preview.isEmpty ? strings.close : strings.cancel, primary: false, action: onClose)
                if !session.preview.isEmpty { IslandPill(title: strings.start, primary: true) { session.confirm() } }
                Spacer()
            }
            .padding(.top, 2)
        }
    }
}

/// The island's header row beside the camera: the Bibbles mark, the mood and a counter.
private struct IslandHeader: View {
    let tint: Color
    let word: String
    let counter: String
    let notchWidth: CGFloat

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: BibblesBrandIcon.menuBarImage())
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 14)
                .foregroundStyle(.white)
                .shadow(color: tint.opacity(0.7), radius: 4)
            Text(word)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
            Spacer(minLength: notchWidth + 12)
            Text(counter)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
        }
    }
}

/// The island's black shape hanging from the notch.
private struct IslandChrome: ViewModifier {
    let onHover: (Bool) -> Void

    func body(content: Content) -> some View {
        let screen = NotchGeometry.preferredScreen()
        let bridgeWidth = screen.map { NotchGeometry.bridgeWidth(on: $0) } ?? 156
        let bridgeHeight = screen.map { NotchGeometry.bridgeHeight(on: $0) } ?? NSStatusBar.system.thickness
        let shape = HardwareNotchShape(attached: true, bridgeWidth: bridgeWidth, bridgeHeight: bridgeHeight)
        content
            .padding(.horizontal, 24)
            .padding(.top, bridgeHeight + 15)
            .padding(.bottom, 20)
            .frame(width: AgentIslandController.islandWidth, alignment: .leading)
            .background {
                LinearGradient(colors: [NotchDesign.obsidian.opacity(0.9), NotchDesign.obsidian.opacity(0.57)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [CompanionMode.espresso.accent.opacity(0.07), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 220)
            }
            .background(NotchGlass(attached: true, bridgeWidth: bridgeWidth, bridgeHeight: bridgeHeight))
            .clipShape(shape)
            .contentShape(shape)
            .onHover(perform: onHover)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Bibbles agent")
    }
}

private struct EspressoActivityIcon: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let icon = Image(systemName: "gearshape.2.fill").foregroundStyle(tint)
        if #available(macOS 14, *) {
            icon.symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
        } else {
            icon
        }
    }
}

private struct IslandWorking: View {
    let title: String
    let tint: Color
    var done = 0
    var total = 0
    var stop: (String, () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                EspressoActivityIcon(tint: tint)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if let stop { IslandPill(title: stop.0, primary: false, action: stop.1) }
            }
            if total > 0 {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(IslandPill.gradient)
                            .frame(width: proxy.size.width * CGFloat(done) / CGFloat(max(1, total)))
                    }
                }
                .frame(height: 4)
            }
        }
    }
}

private struct IslandMessage: View {
    let text: String
    let icon: String
    let close: String
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(text, systemImage: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); IslandPill(title: close, primary: true, action: onClose) }
        }
    }
}

private struct IslandPill: View {
    static let gradient = LinearGradient(colors: [BibblesStyle.accent, BibblesStyle.accentSecondary],
                                         startPoint: .leading, endPoint: .trailing)
    let title: String
    let primary: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(primary ? Color(red: 0.07, green: 0.06, blue: 0.14) : Color.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 6.5)
                .background(Capsule().fill(primary ? AnyShapeStyle(Self.gradient) : AnyShapeStyle(Color.white.opacity(0.13))))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// What the island shows for an Apps & windows task: the plan (Start), progress
/// (Stop), then the result with Undo. Same look as the Screen agent's island.
private struct AppsIslandView: View {
    @ObservedObject var session: AppsAgentSession
    let topInset: CGFloat
    let notchWidth: CGFloat
    let onClose: () -> Void
    let onHover: (Bool) -> Void

    private enum Mood { case working, needsYou, done, failed }

    private var mood: Mood {
        switch session.phase {
        case .preview: return .needsYou
        case .done: return session.resultSummary.hasPrefix("Stopped") || session.resultSummary.hasPrefix("Did ") ? .failed : .done
        case .undone: return .done
        case .failed: return .failed
        default: return .working
        }
    }

    private var tint: Color {
        switch mood {
        case .working: return CompanionMode.espresso.accent
        case .needsYou: return AgentIslandView.amber
        case .done: return AgentIslandView.green
        case .failed: return AgentIslandView.red
        }
    }

    private var moodWord: String {
        switch mood {
        case .working: return "Working"
        case .needsYou: return "Needs you"
        case .done: return session.phase == .undone ? "Undone" : "Done"
        case .failed: return "Problem"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header.frame(height: topInset)
            content
        }
        .modifier(IslandChrome(onHover: onHover))
        .animation(.easeOut(duration: 0.2), value: mood)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bibbles agent")
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(nsImage: BibblesBrandIcon.menuBarImage())
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 14)
                .foregroundStyle(.white)
                .shadow(color: tint.opacity(0.7), radius: 4)
            Text(moodWord)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
            Spacer(minLength: notchWidth + 12)
            Text(counter)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
        }
    }

    private var counter: String {
        if case let .running(done, total) = session.phase { return "\(done) / \(total)" }
        return AppsAgentSession.label
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .planning:
            working("Planning…", stoppable: false)
        case .preview:
            approval
        case .running(let done, let total):
            let operations = session.preview.operations
            let line = operations.isEmpty ? session.progressText : operations[min(done, operations.count - 1)].description
            working(line, done: done, total: total)
        case .stopping:
            working("Stopping…", stoppable: false)
        case .undoing:
            working("Undo…", stoppable: false)
        case .done:
            VStack(alignment: .leading, spacing: 10) {
                Label(session.resultSummary, systemImage: mood == .done ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if session.modelNote != nil { IslandModelLine() }
                HStack(spacing: 8) {
                    Spacer()
                    if session.undoAvailable { pill("Undo", primary: false) { session.undo() } }
                    pill("Close", primary: true, action: onClose)
                }
            }
        case .undone:
            message("Put your apps and windows back.", icon: "arrow.uturn.backward.circle.fill")
        case .failed(let problem):
            message(problem, icon: "exclamationmark.triangle.fill")
        }
    }

    private func working(_ title: String, done: Int = 0, total: Int = 0, stoppable: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                EspressoActivityIcon(tint: tint)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if stoppable { pill("Stop", primary: false) { session.stop() } }
            }
            if total > 0 {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(gradient)
                            .frame(width: proxy.size.width * CGFloat(done) / CGFloat(max(1, total)))
                    }
                }
                .frame(height: 4)
            }
        }
    }

    /// The plan, waiting for Start (quitting apps always asks first).
    private var approval: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !session.planSummary.isEmpty {
                Text(session.planSummary)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(session.preview.operations) { operation in
                HStack(spacing: 8) {
                    Image(systemName: operation.symbol)
                        .font(.system(size: 11.5))
                        .frame(width: 16)
                        .foregroundStyle(operation.action == .quit ? AgentIslandView.red : .white.opacity(0.7))
                    Text(operation.description)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let warning = session.accessibilityWarning {
                Text(warning).font(.system(size: 11)).foregroundStyle(AgentIslandView.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !session.preview.dropped.isEmpty {
                Text(session.preview.dropped.map { "Step \($0.index + 1) not used: \($0.reason)" }.joined(separator: "\n"))
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                pill("Cancel", primary: false, action: onClose)
                if !session.preview.isEmpty { pill("Start", primary: true) { session.confirm() } }
                Spacer()
            }
            .padding(.top, 2)
        }
    }

    private func message(_ text: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(text, systemImage: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); pill("Close", primary: true, action: onClose) }
        }
    }

    private var gradient: LinearGradient {
        LinearGradient(colors: [BibblesStyle.accent, BibblesStyle.accentSecondary], startPoint: .leading, endPoint: .trailing)
    }

    private func pill(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(primary ? Color(red: 0.07, green: 0.06, blue: 0.14) : Color.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 6.5)
                .background(Capsule().fill(primary ? AnyShapeStyle(gradient) : AnyShapeStyle(Color.white.opacity(0.13))))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
#endif

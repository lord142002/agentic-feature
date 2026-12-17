#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import SwiftUI

/// User controls for Files and Screen Agent tasks.
@MainActor
final class AgentPanelController {
    static let width: CGFloat = 440
    /// Room for the tallest card; the panel shrinks to fit what the card shows.
    static let maxHeight: CGFloat = 560
    private let panel: NSPanel
    private(set) var session: FilesAgentSession?
    private(set) var screenSession: ScreenAgentSession?
    private(set) var appsSession: AppsAgentSession?
    /// The card's height right now (it changes with what the agent shows).
    private var cardHeight: CGFloat = 200
    /// The task box: what to do with a typed or spoken task, and whether the mic is listening.
    let entry = AgentTaskEntry()

    init() {
        panel = DraggableCardPanel(contentRect: NSRect(origin: .zero, size: NSSize(width: Self.width, height: 200)),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovable = true
        (panel as? DraggableCardPanel)?.allowsKeyboard = true
        (panel as? DraggableCardPanel)?.dragHeaderHeight = 52
    }

    var isVisible: Bool { panel.isVisible }
    var onVisibilityChanged: (() -> Void)?

    #if BIBBLES_WEBRTC
    func pressLiveButtonForTest() -> Bool {
        guard let point = LiveButtonProbe.point(in: panel) else { return false }
        ScreenAX.click(at: point)
        return true
    }
    #endif

    /// A new Files agent task.
    func attach(_ session: FilesAgentSession) {
        if let previous = self.session, previous !== session, previous.phase != .done { previous.cancel() }
        self.session = session
        screenSession = nil
        appsSession = nil
        setContent(AgentCardView(session: session, entry: entry, onClose: { [weak self] in self?.close() }))
    }

    /// A Screen agent task (shown in the notch island; the card is used only if asked for).
    func attach(_ session: ScreenAgentSession) {
        screenSession = session
        self.session = nil
        appsSession = nil
        setContent(ScreenAgentCardView(session: session, entry: entry, onClose: { [weak self] in self?.close() }))
    }

    /// A new Apps & windows agent task.
    func attach(_ session: AppsAgentSession) {
        if let previous = appsSession, previous !== session, [.planning, .preview].contains(previous.phase) { previous.cancel() }
        appsSession = session
        self.session = nil
        screenSession = nil
        setContent(AppsAgentCardView(session: session, entry: entry, onClose: { [weak self] in self?.close() }))
    }

    /// Opens the card now (task history, Undo).
    func show(_ session: FilesAgentSession) {
        attach(session)
        present()
    }

    /// Open or close the card.
    func toggle() {
        if panel.isVisible { close() } else { present() }
    }

    func present(passive: Bool = false) {
        if !hasInstalledCard {
            setContent(AgentIdleCardView(entry: entry, onClose: { [weak self] in self?.close() }))
        }
        place()
        // Keyboard for the task box, without bringing Bibbles to the front: the
        // user's app stays the one the Screen agent works in.
        if passive { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
        onVisibilityChanged?()
        if screenSession?.isActive != true, !entry.listening {
            #if BIBBLES_WEBRTC
            if !entry.realtime.active { LiveCompanion.shared.idle() }
            #else
            LiveCompanion.shared.idle()
            #endif
        }
    }

    /// Close: before Start it cancels (a question waiting for an OK is answered no);
    /// a running task keeps going.
    func close() {
        entry.cancelVoice()
        #if BIBBLES_WEBRTC
        if entry.realtime.active, entry.realtime.automaticCommands {
            panel.orderOut(nil)
            onVisibilityChanged?()
            return
        }
        entry.realtime.cancel()
        #endif
        if let session, [.scanning, .planning, .preview].contains(session.phase) { session.cancel() }
        if let screenSession {
            if screenSession.pendingConfirmation != nil { screenSession.answerConfirmation(false) }
            if [.looking, .planning, .preview].contains(screenSession.phase) { screenSession.cancel() }
        }
        if let appsSession {
            if [.planning, .preview].contains(appsSession.phase) { appsSession.cancel() }
        }
        if screenSession?.isActive != true { LiveCompanion.shared.hide() }
        panel.orderOut(nil)
        onVisibilityChanged?()
    }

    /// Just hides the card; the task itself is not touched.
    func hideCard(keepingLive: Bool = false) {
        entry.cancelVoice()
        if LiveCompanion.shared.phase == .idle { LiveCompanion.shared.hide() }
        #if BIBBLES_WEBRTC
        if !keepingLive && !entry.realtime.automaticCommands { entry.realtime.cancel() }
        #endif
        panel.orderOut(nil)
        onVisibilityChanged?()
    }

    func clear() {
        #if BIBBLES_WEBRTC
        entry.realtime.clear()
        #endif
        hideCard()
        session = nil
        screenSession = nil
        appsSession = nil
        panel.contentView = nil
        hasInstalledCard = false
    }

    private var hasInstalledCard = false
    private func setContent<Content: View>(_ card: Content) {
        if hasInstalledCard { entry.cancelVoice() }
        hasInstalledCard = true
        let root = card
            .background(GeometryReader { proxy in
                Color.clear.preference(key: AgentCardHeightKey.self, value: proxy.size.height)
            })
            .onPreferenceChange(AgentCardHeightKey.self) { [weak self] height in
                Task { @MainActor in self?.resize(to: height) }
            }
            .frame(width: Self.width, alignment: .top)
        panel.contentView = NSHostingView(rootView: root)
    }

    /// Fits the panel to the card, keeping its top edge where it is.
    private func resize(to height: CGFloat) {
        let height = min(Self.maxHeight, max(80, height.rounded(.up)))
        guard abs(height - cardHeight) > 0.5 || panel.frame.height != height else { return }
        cardHeight = height
        panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.minY, width: Self.width, height: height), display: true)
    }

    /// Keep the card near the bottom edge, away from browser toolbars.
    private func place() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrame(NSRect(x: (frame.maxX - Self.width - 16).rounded(),
                              y: (frame.minY + 16).rounded(), width: Self.width, height: cardHeight), display: true)
    }
}

private struct AgentCardHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The title stays in place when a long plan or result needs scrolling.
private struct AgentCardChrome<Content: View>: View {
    let chip: String
    let closeLabel: String
    let onClose: () -> Void
    var isComposer = false
    var nextTask: AgentTaskEntry? = nil
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        let palette = AgentPalette(scheme)
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
        VStack(spacing: 15) {
            HStack(spacing: 6) {
                Image(nsImage: BibblesBrandIcon.menuBarImage())
                    .renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 26, height: 21).foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text("Bibbles").font(.system(size: 16, weight: .semibold))
                Text(chip).font(.system(size: 16)).foregroundStyle(palette.muted)
                    .lineLimit(1).truncationMode(.tail)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.muted).frame(width: 25, height: 25)
                        .background(palette.tray, in: Circle())
                }
                .buttonStyle(AgentPressStyle()).help(closeLabel).accessibilityLabel(closeLabel)
            }
            .help("Drag to move Bibbles")
            if isComposer {
                content
            } else {
                let limit: CGFloat = nextTask == nil ? AgentPanelController.maxHeight - 80 : 125
                ViewThatFits(in: .vertical) {
                    details
                    ScrollView { details }.frame(height: limit)
                }
                .frame(maxHeight: limit)
                if let nextTask {
                    Rectangle().fill(palette.edge).frame(height: 1)
                    AgentTaskBox(entry: nextTask, prompt: "Next task")
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(width: AgentPanelController.width, alignment: .topLeading)
        .foregroundStyle(palette.text).tint(palette.accent)
        .background(palette.background, in: shape)
        .overlay(shape.strokeBorder(palette.edge, lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the task box does: start a task from typed or spoken words.
@MainActor
final class AgentTaskEntry: ObservableObject {
    /// The mic is listening for a spoken task.
    @Published var listening = false
    enum Mode { case act, dryRun, teach }
    @Published var mode = Mode.act {
        didSet {
            #if BIBBLES_WEBRTC
            if mode != .act { realtime.quickScrollEnabled = false }
            #endif
        }
    }
    var teaching: Bool {
        get { mode == .teach }
        set { mode = newValue ? .teach : .act }
    }
    var onPreview: (String) -> Void = { _ in }
    var onReview: (WindowReview) -> Void = { _ in }
    #if BIBBLES_WEBRTC
    let realtime = RealtimeSession()
    #endif
    var onTeach: (String) -> Void = { _ in }

    func submit(_ text: String) {
        switch mode {
        case .act: onTask(text)
        case .dryRun: onPreview(text)
        case .teach: onTeach(text)
        }
    }
    var onTask: (String) -> Void = { _ in }
    var onToggleVoice: () -> Void = {}
    var onCancelVoice: () -> Void = {}

    func cancelVoice() {
        guard listening else { return }
        listening = false
        onCancelVoice()
    }

    var allowsDictation: Bool {
        #if BIBBLES_WEBRTC
        return !realtime.deviceVoiceOnly && !realtime.active
        #else
        return true
        #endif
    }
}

#if BIBBLES_WEBRTC
private struct LiveWave: View {
    @ObservedObject var meter: VoiceActivityMeter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4)
            AgentVoiceRibbon(levels: meter.bars, phase: elapsed * .pi / 2)
        }
        .frame(height: 76)
    }
}

/// Reports the rendered button's position without calling Accessibility on our own process.
private struct LiveButtonProbe: NSViewRepresentable {
    private static weak var marker: NSView?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Self.marker = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func point(in panel: NSPanel) -> CGPoint? {
        guard let marker, marker.window === panel, !marker.bounds.isEmpty,
              let primaryTop = NSScreen.screens.first?.frame.maxY else { return nil }
        let rect = panel.convertToScreen(marker.convert(marker.bounds, to: nil))
        return CGPoint(x: rect.midX, y: primaryTop - rect.midY)
    }
}

private struct LivePanel: View {
    @ObservedObject var live: RealtimeSession
    @AppStorage(AgentSettings.googleScreenKey) private var directGoogleScreen = false
    let hasDraft: Bool
    let dryRun: Bool

    @Environment(\.colorScheme) private var scheme
    private var palette: AgentPalette { AgentPalette(scheme) }

    private var heading: String {
        switch live.phase {
        case .idle: return dryRun ? "Live preview" : "Live"
        case .connecting: return "Getting ready…"
        case .draining: return "Finishing…"
        case .listening: return dryRun ? "Listening in preview" : "Listening"
        }
    }

    private var detail: String {
        if let privacy = live.privacyStatus { return privacy }
        if live.phase == .idle { return live.status == "Live stopped." ? "" : live.status }
        if live.microphoneQuiet && live.phase == .listening {
            return "No speech detected. Check your microphone in Live settings."
        }
        if live.phase != .listening { return live.status }
        if live.quickReady { return "Say “Down” or “Up” to scroll once." }
        if live.status.hasPrefix("Listening · Say") || live.status == "OpenRouter connected" ||
            live.status.hasPrefix("On-device voice ·") {
            return live.words.isEmpty ? (dryRun ? "Try “Find Next” to preview a target." : "Say “Click Next” or describe a task. It starts when you pause.") : ""
        }
        return live.status
    }

    private var control: some View {
        AgentLiveButton(title: !live.active ? "Go live" : live.phase == .listening ? (live.automaticCommands ? "Stop Live" : "Finish") : "Cancel",
                        symbol: live.active ? "stop.fill" : "waveform") {
            if live.active { live.finish() } else { live.start(dryRun: dryRun, automaticCommands: !dryRun) }
        }
        .background {
            if CommandLine.arguments.contains("--test-go-live-button") {
                LiveButtonProbe().allowsHitTesting(false)
            }
        }
    }

    private var settings: some View {
        Menu {
            Picker("Microphone", selection: $live.useBuiltInMicrophone) {
                Text("System default").tag(false)
                Text("Built-in microphone").tag(true)
            }
            Divider()
            Toggle("On-device voice", isOn: $live.deviceVoiceOnly)
            if !dryRun {
                Toggle("Gemini Live via Bibbles (beta)", isOn: $live.managedGeminiPreferred)
                    .disabled(live.deviceVoiceOnly || live.active)
                if (live.managedGeminiPreferred || live.nativeAudioPreferred) && !live.deviceVoiceOnly {
                    Toggle(live.nativeAudioPreferred && !live.managedGeminiPreferred ? "Share entire main display with Gemini" : "Share active window with Gemini", isOn: $live.managedGeminiShareScreen)
                        .disabled(live.active)
                }
                Toggle("Gemini 3.8 Live direct", isOn: $live.nativeAudioPreferred)
                    .disabled(live.deviceVoiceOnly || live.active || live.managedGeminiPreferred)
                Toggle("Gemini direct screen planner", isOn: $directGoogleScreen)
                    .disabled(live.active)
                Toggle("Quick scroll", isOn: $live.quickScrollEnabled)
                    .disabled(live.nativeAudioPreferred && !live.deviceVoiceOnly)
            }
        } label: {
            Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .medium))
                .foregroundStyle(palette.muted).frame(width: 28, height: 30)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Live settings").accessibilityLabel("Live settings")
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(heading).font(.system(size: 14, weight: .semibold))
                    Text(live.deviceVoiceOnly ? "Voice stays on this Mac" :
                        (!dryRun && (live.managedGeminiPreferred || live.nativeAudioPreferred)
                            ? (live.managedGeminiShareScreen ? (live.managedGeminiPreferred ? "Shares mic and active window with Gemini" : "Shares mic and entire main display with Gemini") : "Shares mic with Gemini")
                            : "Shares window and mic with OpenRouter"))
                        .font(.system(size: 11.5)).foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                settings
                control
            }
            Group {
                if live.deviceVoiceOnly { Text("Submitted tasks may still use an AI model.") }
                if !dryRun && directGoogleScreen { Text("Screen tasks can send a window snapshot to Google.") }
                if !dryRun && live.quickScrollEnabled && (!live.nativeAudioPreferred || live.deviceVoiceOnly) && !live.managedGeminiPreferred {
                    Text("Start with “Down” or “Up” to scroll once.")
                }
                if hasDraft && dryRun && live.draft.isEmpty { Text("New speech will be added to your draft.") }
                if !detail.isEmpty {
                    Text(detail).textSelection(.enabled)
                }
            }
            .font(.system(size: 12)).foregroundStyle(palette.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var listening: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: dryRun ? "scope" : "mic.fill").foregroundStyle(palette.accent)
                Text(heading).fontWeight(.semibold)
                if !live.targetName.isEmpty {
                    Text("·").foregroundStyle(palette.muted)
                    Text(live.targetName).foregroundStyle(palette.muted).lineLimit(1)
                }
            }
            .font(.system(size: 14))
            LiveWave(meter: live.meter)
            if !live.words.isEmpty {
                Text(live.words).font(.system(size: 19, weight: .medium))
                    .lineSpacing(3).lineLimit(4).truncationMode(.head).textSelection(.enabled)
            }
            if !detail.isEmpty {
                Text(detail).font(.system(size: 12.5)).foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(palette.edge).frame(height: 1).padding(.top, 6)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(live.usingManagedGemini ? live.status :
                         live.localOnly || live.deviceVoiceOnly ? "On-device voice" :
                            live.connected ? "\(live.cloudProvider.name) · \(live.desktopVoice ? "Mic only" : "Window and mic")"
                                : "Connecting to \(live.cloudProvider.name)")
                        .font(.system(size: 12, weight: .medium))
                    Text(live.automaticCommands ? "Esc or Notch Stop to end Live" : "Esc to cancel")
                        .font(.system(size: 11.5)).foregroundStyle(palette.muted)
                }
                Spacer()
                if !live.automaticCommands { control }
            }
            .padding(.top, 3)
        }
        .multilineTextAlignment(.center)
    }

    var body: some View {
        Group {
            if live.active { listening } else { ready }
        }
        .onChange(of: live.voiceDetected) { detected in
            if detected { live.feedbackPresented() }
        }
    }
}
#endif

/// "What should I do?": type a task and press Return, or tap the mic and say it.
private struct AgentTaskBox: View {
    @ObservedObject var entry: AgentTaskEntry
    let prompt: String
    #if BIBBLES_WEBRTC
    @ObservedObject private var live: RealtimeSession

    init(entry: AgentTaskEntry, prompt: String) {
        self.entry = entry
        self.prompt = prompt
        live = entry.realtime
    }
    #endif
    @State private var text = CommandLine.arguments.contains("--test-go-live-button") ? "Keep this draft." : ""
    @FocusState private var focused: Bool

    private var showComposer: Bool {
        #if BIBBLES_WEBRTC
        return !live.active
        #else
        return true
        #endif
    }

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    @Environment(\.colorScheme) private var scheme
    private var palette: AgentPalette { AgentPalette(scheme) }

    private func mode(_ value: AgentTaskEntry.Mode, _ title: String) -> some View {
        let selected = entry.mode == value
        return Button { entry.mode = value } label: {
            Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? palette.accent : palette.muted)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(selected ? palette.raised : .clear, in: Capsule())
                .shadow(color: selected ? AgentPalette.ink.opacity(0.06) : .clear, radius: 1.5, y: 1)
        }
        .buttonStyle(AgentPressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var modes: some View {
        HStack(spacing: 18) {
            HStack(spacing: 0) {
                mode(.act, "Act")
                mode(.dryRun, "Dry Run")
            }
            .padding(3).background(palette.tray, in: Capsule())
            .accessibilityElement(children: .contain).accessibilityLabel("Agent mode")
            Menu {
                Text("Shares this window with your screen model")
                ForEach(WindowReview.allCases, id: \.rawValue) { review in
                    Button { entry.onReview(review) } label: { Label(review.rawValue, systemImage: review.icon) }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "viewfinder")
                    Text("Review")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(palette.accent)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(!trimmed.isEmpty)
            .help(trimmed.isEmpty ? "Read-only AI review of this window" : "Clear the draft to review this window")
        }
        .disabled(entry.listening)
    }

    private var submitTitle: String {
        entry.teaching ? "Highlight control" : entry.mode == .dryRun ? "Preview task" : "Start the task"
    }

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let placeholder = entry.teaching ? "Name a control to highlight" : entry.mode == .dryRun ? "Describe a task to preview" : prompt
        return VStack(alignment: .leading, spacing: 12) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...3).textFieldStyle(.plain).font(.system(size: 15))
                .focused($focused).onSubmit(submit)
                .disabled(entry.listening)
                .padding(.horizontal, 4).padding(.top, 3)
            HStack(spacing: 9) {
                if entry.listening {
                    Text("Cloud dictation · Tap stop to submit")
                } else if entry.teaching {
                    Text("You control the mouse.")
                } else if entry.mode == .dryRun {
                    Text("Preview only. AI may see this window.")
                }
                Spacer(minLength: 0)
                if entry.allowsDictation || entry.listening {
                    Button(action: entry.onToggleVoice) {
                        Image(systemName: entry.listening ? "stop.fill" : "mic")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(entry.listening ? palette.accent : palette.muted)
                            .frame(width: 30, height: 30).background(palette.tray, in: Circle())
                    }
                    .buttonStyle(AgentPressStyle())
                    .help(entry.listening ? "Stop listening and submit" : "Use cloud dictation and submit the task")
                    .accessibilityLabel(entry.listening ? "Stop listening" : "Use cloud dictation and submit the task")
                }
                Button(action: submit) {
                    Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold))
                        .foregroundStyle(trimmed.isEmpty || entry.listening ? palette.muted : AgentPalette.ink)
                        .frame(width: 30, height: 30)
                        .background(trimmed.isEmpty || entry.listening ? palette.tray : AgentPalette.lavender, in: Circle())
                }
                .buttonStyle(AgentPressStyle()).disabled(trimmed.isEmpty || entry.listening)
                .help(submitTitle).accessibilityLabel(submitTitle)
            }
            .font(.system(size: 11.5)).foregroundStyle(palette.muted)
        }
        .padding(12)
        .background(palette.field, in: shape)
        .overlay(shape.strokeBorder(focused ? palette.accent.opacity(0.55) : palette.edge, lineWidth: 1))

    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if showComposer {
                modes
                composer
            }
            #if BIBBLES_WEBRTC
            if !entry.teaching && !entry.listening {
                LivePanel(live: live, hasDraft: !trimmed.isEmpty, dryRun: entry.mode == .dryRun)
            }
            #endif
        }
        .onAppear { focused = true }
        #if BIBBLES_WEBRTC
        .onChange(of: live.draft) { draft in
            guard !draft.isEmpty else { return }
            text = trimmed.isEmpty ? draft : trimmed + "\n" + draft
            focused = true
            if CommandLine.arguments.contains("--test-go-live-button") {
                Diagnostics.log("realtimeHardware", ["existingDraftPreserved": text.hasPrefix("Keep this draft.\n")])
            }
        }
        #endif
    }

    private func submit() {
        let task = trimmed
        guard !task.isEmpty, !entry.listening else { return }
        #if BIBBLES_WEBRTC
        guard !live.active else { return }
        live.clear()
        #endif
        text = ""
        entry.submit(task)
    }
}

/// No task yet (New Agent Task…): just the task box.
private struct AgentIdleCardView: View {
    @ObservedObject var entry: AgentTaskEntry
    let onClose: () -> Void
    #if BIBBLES_WEBRTC
    @ObservedObject private var live: RealtimeSession
    init(entry: AgentTaskEntry, onClose: @escaping () -> Void) {
        self.entry = entry
        self.onClose = onClose
        self.live = entry.realtime
    }
    #endif

    private var title: String {
        #if BIBBLES_WEBRTC
        return live.active ? "Live" : "Agent"
        #else
        return "Agent"
        #endif
    }

    var body: some View {
        AgentCardChrome(chip: title,
                        closeLabel: "Close", onClose: onClose, isComposer: true) {
            AgentTaskBox(entry: entry, prompt: "What would you like me to do?")
        }
    }
}

/// A button like Bibbles' cards: the main action in the accent colour, others quiet.
private func agentCardButton(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(prominent ? AgentPalette.ink : Color.primary.opacity(0.9))
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(prominent ? AgentPalette.lavender : Color.primary.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(prominent ? 0 : 0.14), lineWidth: 1))
    }
    .buttonStyle(AgentPressStyle())
}

private struct AgentCardView: View {
    @ObservedObject var session: FilesAgentSession
    let entry: AgentTaskEntry
    let onClose: () -> Void
    @State private var showList = false

    private var strings: FilesAgentStrings { session.strings }

    var body: some View {
        AgentCardChrome(chip: strings.label,
                        closeLabel: strings.close, onClose: onClose, nextTask: isFinished ? entry : nil) {
            content
        }
    }

    private var isFinished: Bool {
        switch session.phase {
        case .done, .undone, .failed: return true
        default: return false
        }
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .scanning:
            working(strings.looking)
        case .planning:
            working(strings.planning)
        case .preview:
            previewContent
        case .running, .stopping:
            VStack(alignment: .leading, spacing: 10) {
                if case let .running(done, total) = session.phase {
                    ProgressView(value: Double(done), total: Double(max(1, total)))
                    Text(session.progressText).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.8))
                } else {
                    ProgressView()
                }
                HStack {
                    Spacer()
                    agentCardButton(strings.stop, prominent: false) { session.stop() }
                        .disabled(session.phase == .stopping)
                }
            }
        case .done:
            VStack(alignment: .leading, spacing: 14) {
                Label(session.resultSummary, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let model = session.modelNote {
                    Label(model, systemImage: "cpu").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    if session.undoAvailable {
                        agentCardButton(strings.undo, prominent: false) { session.undo() }
                    }
                    agentCardButton(strings.close, prominent: true, action: onClose)
                }
            }
        case .undoing:
            working(strings.undo + "…")
        case .undone:
            VStack(alignment: .leading, spacing: 14) {
                Label(session.resultSummary, systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
                HStack { Spacer(); agentCardButton(strings.close, prominent: true, action: onClose) }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 14) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); agentCardButton(strings.close, prominent: true, action: onClose) }
            }
        }
    }

    private var previewContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !session.planSummary.isEmpty {
                Text(session.planSummary).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(strings.previewLine(session.preview))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !session.preview.lines.isEmpty {
                DisclosureGroup(isExpanded: $showList) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(session.preview.lines) { line in
                                HStack(spacing: 6) {
                                    Image(systemName: line.isTrash ? "trash.fill" : "doc")
                                        .font(.system(size: 10))
                                    Text(line.name).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 6)
                                    Text(line.detail).lineLimit(1).truncationMode(.head)
                                        .foregroundStyle(line.isTrash ? Color.red.opacity(0.9) : Color.primary.opacity(0.5))
                                }
                                .font(.system(size: 11.5))
                                .foregroundStyle(line.isTrash ? Color.red : Color.primary.opacity(0.85))
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                } label: {
                    Text("\(session.preview.lines.count)").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.6))
                }
            }
            if !session.preview.dropped.isEmpty {
                Text(session.preview.dropped.map { "Step \($0.index + 1) not used: \($0.reason)" }.joined(separator: "\n"))
                    .font(.system(size: 11)).foregroundStyle(Color.orange.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                agentCardButton(session.preview.isEmpty ? strings.close : strings.cancel, prominent: false) {
                    session.cancel()
                    onClose()
                }
                if !session.preview.isEmpty {
                    agentCardButton(strings.start, prominent: true) { session.confirm() }
                }
            }
        }
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13.5)).foregroundStyle(.primary.opacity(0.85))
        }
    }

}
/// The Apps & windows agent: preview of the steps with Start / Cancel,
/// progress with Stop, then Done · Undo.
private struct AppsAgentCardView: View {
    @ObservedObject var session: AppsAgentSession
    let entry: AgentTaskEntry
    let onClose: () -> Void

    var body: some View {
        AgentCardChrome(chip: AppsAgentSession.label,
                        closeLabel: "Close", onClose: onClose, nextTask: isFinished ? entry : nil) {
            content
        }
    }

    private var isFinished: Bool {
        switch session.phase {
        case .done, .undone, .failed: return true
        default: return false
        }
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .planning:
            working("Planning…")
        case .preview:
            previewContent
        case .running, .stopping:
            VStack(alignment: .leading, spacing: 10) {
                if case let .running(done, total) = session.phase {
                    ProgressView(value: Double(done), total: Double(max(1, total)))
                    Text(session.progressText).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.8))
                } else {
                    ProgressView()
                }
                HStack {
                    Spacer()
                    agentCardButton("Stop", prominent: false) { session.stop() }
                        .disabled(session.phase == .stopping)
                }
            }
        case .done:
            VStack(alignment: .leading, spacing: 14) {
                Label(session.resultSummary, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let model = session.modelNote {
                    Label(model, systemImage: "cpu").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    if session.undoAvailable {
                        agentCardButton("Undo", prominent: false) { session.undo() }
                    }
                    agentCardButton("Close", prominent: true, action: onClose)
                }
            }
        case .undoing:
            working("Undo…")
        case .undone:
            VStack(alignment: .leading, spacing: 14) {
                Label("Put your apps and windows back.", systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
                HStack { Spacer(); agentCardButton("Close", prominent: true, action: onClose) }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 14) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); agentCardButton("Close", prominent: true, action: onClose) }
            }
        }
    }

    private var previewContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !session.planSummary.isEmpty {
                Text(session.planSummary).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if session.preview.isEmpty {
                Text("Nothing to do.").font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(session.preview.operations) { operation in
                        HStack(spacing: 8) {
                            Image(systemName: operation.symbol)
                                .font(.system(size: 12))
                                .frame(width: 18)
                                .foregroundStyle(operation.action == .quit ? Color.red.opacity(0.9) : Color.primary.opacity(0.7))
                            Text(operation.description)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary.opacity(0.9))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if let warning = session.accessibilityWarning {
                Text(warning)
                    .font(.system(size: 11.5)).foregroundStyle(Color.orange.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !session.preview.dropped.isEmpty {
                Text(session.preview.dropped.map { "Step \($0.index + 1) not used: \($0.reason)" }.joined(separator: "\n"))
                    .font(.system(size: 11)).foregroundStyle(Color.orange.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                agentCardButton(session.preview.isEmpty ? "Close" : "Cancel", prominent: false) {
                    session.cancel()
                    onClose()
                }
                if !session.preview.isEmpty {
                    agentCardButton("Start", prominent: true) { session.confirm() }
                }
            }
        }
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13.5)).foregroundStyle(.primary.opacity(0.85))
        }
    }
}

/// The task plan: big steps ticked off as Bibbles goes.
private struct ScreenChecklistView: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let checklist: ScreenChecklist
    /// Still running: the current item spins.
    let working: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("PLAN").font(.system(size: 10.5, weight: .bold)).tracking(0.8).foregroundStyle(.primary.opacity(0.5))
                Spacer()
                Text("\(checklist.doneCount) of \(checklist.items.count)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit()).foregroundStyle(.primary.opacity(0.5))
            }
            ForEach(Array(checklist.items.enumerated()), id: \.offset) { index, item in
                let state = checklist.state(of: index)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    mark(state).frame(width: 14)
                    Text(item)
                        .font(.system(size: 12.5, weight: state == .now ? .semibold : .regular))
                        .foregroundStyle(state == .waiting ? Color.primary.opacity(0.45) : Color.primary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.045)))
        .animation(reduced ? nil : .easeInOut(duration: 0.2), value: checklist)
    }

    @ViewBuilder private func mark(_ state: ScreenChecklist.State) -> some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.tint)
        case .now:
            if working {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "circle.dotted").font(.system(size: 12)).foregroundStyle(.tint)
            }
        case .failed:
            Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color.orange)
        case .waiting:
            Image(systemName: "circle").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.3))
        }
    }
}

/// Preview of the screen steps with Start / Cancel, progress with Stop, then Done · Undo.
private struct ScreenAgentCardView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var session: ScreenAgentSession
    let entry: AgentTaskEntry
    let onClose: () -> Void

    private var strings: FilesAgentStrings { session.strings }

    var body: some View {
        AgentCardChrome(chip: strings.label + (session.madeOnMac ? " · On this Mac" : ""),
                        closeLabel: strings.close, onClose: onClose, nextTask: isFinished ? entry : nil) {
            if !session.checklist.isEmpty, session.pendingConfirmation == nil {
                ScreenChecklistView(checklist: session.checklist, working: !isFinished)
            }
            if let ask = session.pendingConfirmation {
                confirmation(ask)
            } else {
                content
            }
        }
    }

    private var isFinished: Bool {
        switch session.phase {
        case .done, .undone, .failed: return true
        default: return false
        }
    }

    /// A final action (Send, Buy…) waiting for the user's OK.
    private func confirmation(_ action: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Bibbles needs your OK", systemImage: "hand.raised.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AgentPalette(scheme).amber)
            if !session.pendingFiles.isEmpty { AgentFileThumbnails(files: session.pendingFiles) }
            Text(action + "?")
                .font(.system(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text("It may not be possible to undo this. You can also say “continue” or “stop”.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                agentCardButton("Stop", prominent: false) { session.answerConfirmation(false) }
                agentCardButton("Do it", prominent: true) { session.answerConfirmation(true) }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .looking, .planning:
            VStack(alignment: .leading, spacing: 12) {
                working(session.phase == .looking ? (session.round > 1 ? "Looking again…" : "Looking at the app…") : strings.planning)
                if session.round > 1 {
                    Text("Part \(session.round) · \(session.history.count) steps done").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.55))
                    HStack { Spacer(); agentCardButton(strings.stop, prominent: false) { session.stop() } }
                }
            }
        case .preview:
            previewContent
        case .running, .stopping:
            VStack(alignment: .leading, spacing: 10) {
                if case let .running(done, total) = session.phase {
                    ProgressView(value: Double(done), total: Double(max(1, total)))
                    Text(session.progressText).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.8))
                } else {
                    ProgressView()
                }
                HStack { Spacer(); agentCardButton(strings.stop, prominent: false) { session.stop() } }
            }
        case .done:
            VStack(alignment: .leading, spacing: 14) {
                ScrollView {
                    Text(session.resultSummary)
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: 88)
                HStack {
                    if let file = session.savedFile {
                        agentCardButton("Show in Finder", prominent: false) {
                            NSWorkspace.shared.activateFileViewerSelecting([file])
                        }
                    }
                    Spacer()
                    if session.undoAvailable { agentCardButton(strings.undo, prominent: false) { session.undo() } }
                    agentCardButton(strings.close, prominent: true, action: onClose)
                }
            }
        case .undoing:
            working(strings.undo + "…")
        case .needsYou:
            VStack(alignment: .leading, spacing: 12) {
                Label("Almost done: " + (session.handoff?.ask ?? "your turn"), systemImage: "hand.raised.fill")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    agentCardButton("Stop here", prominent: false) { session.stopAtHandoff() }
                    agentCardButton("Continue", prominent: true) { session.continueAfterHandoff() }
                }
            }
        case .undone:
            VStack(alignment: .leading, spacing: 14) {
                Label("Undone. Typed fields, dark mode and files are back as they were.", systemImage: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); agentCardButton(strings.close, prominent: true, action: onClose) }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 14) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13.5, weight: .medium)).foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); agentCardButton(strings.close, prominent: true, action: onClose) }
            }
        }
    }

    private var previewContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !session.planSummary.isEmpty {
                Text((session.round > 1 ? "Part \(session.round): " : "") + session.planSummary)
                    .font(.system(size: 13)).foregroundStyle(.primary.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if session.preview.isEmpty {
                Text("Nothing Bibbles can do safely here.").font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(session.preview.lines) { line in
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(line.id + 1).").foregroundStyle(.primary.opacity(0.5))
                                Text(line.text).foregroundStyle(.primary.opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                if line.asksFirst {
                                    Image(systemName: "hand.raised.fill").font(.system(size: 10)).foregroundStyle(Color.orange)
                                } else if !line.undoable {
                                    Text("no undo").font(.system(size: 10)).foregroundStyle(Color.orange.opacity(0.8))
                                }
                            }
                            .font(.system(size: 12.5))
                        }
                    }
                }
                .frame(maxHeight: 170)
            }
            if !session.preview.notes.isEmpty {
                Text(session.preview.notes.map { "Note: \($0)" }.joined(separator: "\n"))
                    .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !session.preview.dropped.isEmpty {
                Text(session.preview.dropped.map { "Skipped: \($0.reason)" }.joined(separator: "\n"))
                    .font(.system(size: 11)).foregroundStyle(Color.orange.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                agentCardButton(session.preview.isEmpty ? strings.close : strings.cancel, prominent: false) {
                    session.cancel()
                    onClose()
                }
                if !session.preview.isEmpty {
                    agentCardButton(session.startTitle, prominent: true) { session.confirm() }
                }
            }
        }
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13.5)).foregroundStyle(.primary.opacity(0.85))
        }
    }

}
#endif

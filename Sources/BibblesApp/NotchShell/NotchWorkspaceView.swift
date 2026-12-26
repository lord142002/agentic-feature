#if BIBBLES_DEVELOPER
import AppKit
import SwiftUI

struct NotchWorkspaceActions {
    let submitAssistant: (String) -> Void
    let cancelAssistant: () -> Void
    let submitEspresso: (String) -> Void
    let showAgentDetails: () -> Void
    let openChat: () -> Void
    let openHistory: () -> Void
    let openSettings: () -> Void
    let focusInput: (Bool) -> Void
    let close: () -> Void
}

/// Expanded shell. Only the selected mode observes its high-frequency data.
struct NotchWorkspaceView: View {
    @ObservedObject var state: NotchShellState
    let interaction: InteractionModel
    let store: ChatConversationStore
    let island: AgentIslandController
    let entry: AgentTaskEntry
    let actions: NotchWorkspaceActions
    let preview: Bool
    @StateObject private var demo = NotchDesignDemo()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                NotchModeSwitcher(selection: state.mode) { mode in
                    actions.focusInput(false)
                    state.mode = mode
                }
                Spacer()
                if preview {
                    Text("Preview").font(.caption).foregroundStyle(NotchDesign.secondary)
                } else {
                    NotchIconButton(symbol: "clock.arrow.circlepath", title: "Task history", action: actions.openHistory)
                }
                NotchIconButton(symbol: state.pinned ? "pin.fill" : "pin", title: state.pinned ? "Unpin notch" : "Pin notch", selected: state.pinned) {
                    state.pinned.toggle()
                }
                Menu {
                    Button(state.expanded ? "Compact view" : "Expand view") {
                        withAnimation(reduceMotion ? nil : NotchDesign.expansion) { state.expanded.toggle() }
                    }
                    if !preview {
                        Button("Open chat", action: actions.openChat)
                        Button("Settings", action: actions.openSettings)
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 26, height: 30).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More options")
                NotchIconButton(symbol: "chevron.up", title: "Collapse notch", action: actions.close)
            }
            modeBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(state.mode)
                .transition(.asymmetric(insertion: .modifier(active: NotchRevealModifier(hidden: true), identity: NotchRevealModifier(hidden: false)), removal: .opacity))
        }
        .padding(.horizontal, 20)
        .padding(.top, state.bridgeHeight + 14)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(state.contentVisible ? 1 : 0)
        .offset(y: state.contentVisible || reduceMotion ? 0 : -7)
        .scaleEffect(state.contentVisible || reduceMotion ? 1 : 0.98, anchor: .top)
        .allowsHitTesting(state.contentVisible)
        .animation(reduceMotion ? nil : (state.contentVisible
            ? .easeOut(duration: 0.24).delay(0.15) : .easeOut(duration: 0.12)), value: state.contentVisible)
        .overlay(alignment: .top) {
            NotchLens(hovering: true)
                .frame(width: NotchGeometry.BarMode.idle.size.width)
                .frame(height: NotchGeometry.BarMode.idle.size.height)
                .padding(.top, state.cameraInset)
                .opacity(state.contentVisible ? 0 : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16).delay(state.contentVisible ? 0.04 : 0.12), value: state.contentVisible)
                .allowsHitTesting(false)
        }
        .lensPanel(NotchExpansionShape(progress: state.contentVisible ? 1 : 0, cameraInset: state.cameraInset,
                                       bridgeWidth: state.bridgeWidth, bridgeHeight: state.bridgeHeight), tint: state.mode.accent)
        .animation(reduceMotion ? nil : (state.contentVisible
            ? .timingCurve(0.28, 0.04, 0.16, 1, duration: 0.42)
            : .timingCurve(0.42, 0, 0.22, 1, duration: 0.30)), value: state.contentVisible)
        .contentShape(HardwareNotchShape(attached: state.attached, bridgeWidth: state.bridgeWidth, bridgeHeight: state.bridgeHeight))
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : NotchDesign.switching, value: state.mode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bibbles notch workspace")
    }

    @ViewBuilder private var modeBody: some View {
        if preview {
            switch state.mode {
            case .assistant: AssistantNotchDemo(demo: demo, onFocus: actions.focusInput)
            case .espresso: EspressoNotchDemo(demo: demo, onFocus: actions.focusInput)
            case .doppio: DoppioNotchDemo(demo: demo)
            }
        } else {
            switch state.mode {
            case .assistant:
                AssistantNotchMode(interaction: interaction, store: store, actions: actions)
            case .espresso:
                EspressoNotchMode(island: island, entry: entry, actions: actions)
            case .doppio:
                #if BIBBLES_WEBRTC
                DoppioNotchMode(live: entry.realtime, toggleLive: entry.onToggleLive)
                #else
                Text("Doppio requires a Live-enabled build.")
                    .font(.system(size: 13)).foregroundStyle(NotchDesign.secondary)
                #endif
            }
        }
    }

}

/// Keep the workspace at its final layout size while its visible outline grows from the tab.
struct NotchExpansionShape: Shape {
    var progress: CGFloat
    let cameraInset: CGFloat
    let bridgeWidth: CGFloat
    let bridgeHeight: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let tab = NotchGeometry.BarMode.idle.size
        let width = tab.width + (rect.width - tab.width) * progress
        let top = cameraInset * (1 - progress)
        let height = tab.height + (rect.height - tab.height) * progress
        let bounds = CGRect(x: rect.midX - width / 2, y: top, width: width, height: height)
        let radius = tab.height / 2
        let stem = tab.width - tab.height
        let shape = HardwareNotchShape(attached: true,
                                       radius: radius + (25 - radius) * progress,
                                       shoulder: radius + (13 - radius) * progress,
                                       bridgeWidth: stem + (bridgeWidth - stem) * progress,
                                       bridgeHeight: bridgeHeight * progress,
                                       lensFraction: 1 - progress)
        return shape.path(in: bounds)
    }
}

private struct NotchRevealModifier: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).scaleEffect(hidden ? 0.97 : 1).blur(radius: hidden ? 4 : 0)
    }
}

struct NotchInput: View {
    let placeholder: String
    let symbol: String
    var accent = NotchDesign.lavender
    var suggestion: String?
    var disabled = false
    var onFocus: (Bool) -> Void = { _ in }
    let onSubmit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).foregroundStyle(accent)
                .font(.system(size: 13, weight: .medium))
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(NotchDesign.primary)
                .focused($focused)
                .onTapGesture { onFocus(true); focused = true }
                .onChange(of: focused) { onFocus($0) }
                .onChange(of: suggestion) { value in
                    guard let value else { return }
                    text = value
                    onFocus(true)
                    focused = true
                }
                .onSubmit(submit)
            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(canSubmit ? NotchDesign.obsidian : NotchDesign.tertiary)
                    .frame(width: 26, height: 26)
                    .background(canSubmit ? accent : NotchDesign.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .accessibilityLabel("Submit request")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .lensInset(Capsule(), tint: accent, selected: focused)
        .overlay(Capsule().strokeBorder(focused ? accent.opacity(0.65) : .clear, lineWidth: 0.8).allowsHitTesting(false))
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    private var canSubmit: Bool { !disabled && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private func submit() {
        guard canSubmit else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        focused = false
        onFocus(false)
        onSubmit(value)
    }
}

private struct AssistantNotchMode: View {
    @ObservedObject var interaction: InteractionModel
    @ObservedObject var store: ChatConversationStore
    let actions: NotchWorkspaceActions
    private var busy: Bool { store.isSending || store.isRouting || store.activityMessage != nil || interaction.state.isBusy }
    private var answer: String? {
        if let last = store.selectedConversation?.messages.last, last.role == .assistant, !last.text.isEmpty { return last.text }
        return interaction.state.answerText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotchInput(placeholder: "Ask about anything…", symbol: CompanionMode.assistant.symbol, disabled: busy,
                       onFocus: actions.focusInput, onSubmit: actions.submitAssistant)
            NotchAnswerCard(answer: answer, status: store.statusMessage ?? (busy ? store.activityMessage ?? "Thinking…" : nil), busy: busy,
                            onCancel: actions.cancelAssistant, onOpen: actions.openChat)
        }
    }
}

struct NotchAnswerCard: View {
    let answer: String?
    let status: String?
    let busy: Bool
    let onCancel: () -> Void
    let onOpen: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: busy ? "sparkle" : "text.bubble")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(NotchDesign.lavender)
                Text(busy ? status ?? "Thinking…" : answer == nil ? "Ready" : "Response")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(NotchDesign.primary)
                    .lineLimit(1)
                Spacer()
                if busy { NotchIconButton(symbol: "stop.fill", title: "Stop response", action: onCancel) }
                else if let answer {
                    HStack(spacing: 0) {
                        NotchIconButton(symbol: "doc.on.doc", title: "Copy response") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(answer, forType: .string)
                        }
                        NotchIconButton(symbol: "arrow.up.right", title: "Open conversation", action: onOpen)
                    }
                    .opacity(hovered ? 1 : 0)
                    .allowsHitTesting(hovered)
                }
            }
            if let answer, !answer.isEmpty {
                ScrollView {
                    Text(answer).font(.system(size: 13)).foregroundStyle(NotchDesign.primary)
                        .lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            } else if let status, !busy {
                Text(status).font(.system(size: 12)).foregroundStyle(NotchDesign.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
            } else {
                Text(busy ? "Preparing your answer…" : "Ask a question or get context about your screen.")
                    .font(.system(size: 12)).foregroundStyle(NotchDesign.secondary)
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .lensInset(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
    }
}

private struct EspressoNotchMode: View {
    @ObservedObject var island: AgentIslandController
    @ObservedObject var entry: AgentTaskEntry
    let actions: NotchWorkspaceActions
    @State private var suggestion: String?
    @State private var hoveredDraft: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NotchInput(placeholder: "Give Espresso a task…", symbol: CompanionMode.espresso.symbol,
                       accent: CompanionMode.espresso.accent, suggestion: suggestion,
                       disabled: !island.canStartAnotherTask, onFocus: actions.focusInput) { task in
                suggestion = nil
                actions.submitEspresso(task)
            }
            if !island.canStartAnotherTask {
                HStack(spacing: 6) {
                    Image(systemName: "hourglass")
                    Text("Finish or stop the current task to send another.")
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11))
                .foregroundStyle(NotchDesign.secondary)
            }
            if let session = island.session { EspressoScreenTimeline(session: session, onDetails: actions.showAgentDetails) }
            else if island.appsSession != nil || island.filesSession != nil {
                HStack {
                    Label("Espresso task", systemImage: CompanionMode.espresso.symbol).foregroundStyle(CompanionMode.espresso.accent)
                    Spacer()
                    Button("View execution", action: actions.showAgentDetails).buttonStyle(.plain)
                }
                .font(.system(size: 13, weight: .medium))
                .padding(12)
                .lensInset(RoundedRectangle(cornerRadius: 16), tint: CompanionMode.espresso.accent)
                Spacer(minLength: 0)
            } else {
                HStack {
                    Text("Suggestions").font(.system(size: 12, weight: .medium)).foregroundStyle(NotchDesign.secondary)
                    Spacer()
                    Button(action: entry.onToggleVoice) {
                        Label(entry.listening ? "Finish speaking" : "Speak a task",
                              systemImage: entry.listening ? "stop.fill" : "mic.fill")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).frame(height: 30)
                            .islandGlass(CompanionMode.espresso.accent, in: Capsule())
                    }.buttonStyle(.plain)
                }
                VStack(spacing: 0) {
                    taskDraft("Arrange windows side by side", icon: "rectangle.split.2x1")
                    taskDraft("Organise Downloads by file type", icon: "folder.badge.gearshape")
                    taskDraft("Export this document as a PDF", icon: "doc.richtext")
                }
                .lensInset(RoundedRectangle(cornerRadius: 16), tint: CompanionMode.espresso.accent)
                Spacer(minLength: 0)
            }
        }
    }

    private func taskDraft(_ title: String, icon: String) -> some View {
        Button { suggestion = title } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 20).foregroundStyle(CompanionMode.espresso.accent)
                Text(title).font(.system(size: 13))
                Spacer()
                Image(systemName: "arrow.up.left")
                    .foregroundStyle(hoveredDraft == title ? CompanionMode.espresso.accent : NotchDesign.tertiary)
                    .offset(x: hoveredDraft == title && !reduceMotion ? -2 : 0)
            }
            .frame(height: 36).padding(.horizontal, 8)
            .background(hoveredDraft == title ? CompanionMode.espresso.accent.opacity(0.1) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(reduceMotion ? nil : NotchDesign.switching) {
                if inside { hoveredDraft = title } else if hoveredDraft == title { hoveredDraft = nil }
            }
        }
        .help("Put this task in the input for review")
    }

}

struct EspressoActionStyle: ButtonStyle {
    var primary = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(primary ? NotchDesign.obsidian : NotchDesign.primary)
            .padding(.horizontal, 15).frame(height: 31)
            .lensButton(primary ? CompanionMode.espresso.accent : Color.white.opacity(0.09))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : NotchDesign.switching, value: configuration.isPressed)
    }
}

private struct EspressoScreenTimeline: View {
    @ObservedObject var session: ScreenAgentSession
    let onDetails: () -> Void

    private var steps: [EspressoStep] {
        if !session.checklist.isEmpty {
            return session.checklist.items.enumerated().map { index, text in
                let state = session.checklist.state(of: index)
                return EspressoStep(id: index, title: text, detail: state == .now ? session.progressText : "",
                                    state: state == .done ? .done : state == .now ? .active : state == .failed ? .failed : .waiting)
            }
        }
        if !session.preview.lines.isEmpty {
            let completed: Int
            if case let .running(done, _) = session.phase { completed = done }
            else if session.phase == .done { completed = session.preview.lines.count }
            else { completed = 0 }
            return session.preview.lines.enumerated().map { index, line in
                EspressoStep(id: index, title: line.text, detail: "", state: index < completed ? .done : index == completed && session.isActive ? .active : .waiting)
            }
        }
        if case .failed(let message) = session.phase {
            return [EspressoStep(id: 0, title: "Task failed", detail: message, state: .failed)]
        }
        return [EspressoStep(id: 0, title: session.phase == .done ? "Completed" : "Inspecting context and planning", detail: session.planSummary,
                             state: session.phase == .done ? .done : .active)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label(session.app?.localizedName ?? "Mac", systemImage: "macwindow")
                    .font(.system(size: 10.5, weight: .medium)).foregroundStyle(NotchDesign.secondary)
                    .padding(5).background(NotchDesign.surface, in: Capsule())
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(AgentTaskCard.duration(session.elapsedSeconds ?? 0))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .monospacedDigit().foregroundStyle(NotchDesign.secondary)
                }
            }
            Text(session.pendingConfirmation ?? session.request.text).font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchDesign.primary).lineLimit(2)
            EspressoTimeline(steps: steps)
            HStack(spacing: 8) {
                if let ask = session.pendingConfirmation {
                    Button("Approve") { session.answerConfirmation(true) }.buttonStyle(EspressoActionStyle(primary: true)).help(ask)
                    Button("Stop") { _ = session.handle(.stop) }.buttonStyle(EspressoActionStyle())
                } else if session.phase == .preview {
                    Button(session.startTitle) { session.confirm() }.buttonStyle(EspressoActionStyle(primary: true))
                    Button("Cancel") { _ = session.handle(.stop) }.buttonStyle(EspressoActionStyle())
                } else if session.isActive {
                    Button("Stop") { session.stop() }.buttonStyle(EspressoActionStyle())
                }
                Spacer()
                Button("Details", action: onDetails).buttonStyle(.plain).foregroundStyle(CompanionMode.espresso.accent)
            }
            .controlSize(.small).font(.system(size: 12, weight: .medium))
        }
    }
}

struct EspressoStep: Identifiable {
    enum State: Equatable { case waiting, active, done, failed }
    let id: Int
    let title: String
    let detail: String
    let state: State
}

struct EspressoTimeline: View {
    let steps: [EspressoStep]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(steps) { step in
                        EspressoStepRow(step: step)
                            .background(alignment: .leading) {
                                if step.id != steps.last?.id {
                                    Rectangle().fill(CompanionMode.espresso.accent.opacity(0.24))
                                        .frame(width: 1, height: 14).offset(x: 18, y: 18)
                                }
                            }
                    }
                }
            }
            .onChange(of: steps.first(where: { $0.state == .active })?.id) { id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : NotchDesign.switching) { reader.scrollTo(id, anchor: .center) }
            }
        }
    }
}

struct EspressoStepRow: View {
    let step: EspressoStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                stateIcon.frame(width: 16)
                Text(step.title).font(.system(size: 12, weight: step.state == .active ? .semibold : .regular))
                    .foregroundStyle(step.state == .waiting ? NotchDesign.secondary : NotchDesign.primary).lineLimit(expanded ? 4 : 2)
                Spacer(minLength: 0)
                if !step.detail.isEmpty {
                    Button { withAnimation(reduceMotion ? nil : NotchDesign.switching) { expanded.toggle() } } label: {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(NotchDesign.secondary).frame(width: 20, height: 20)
                    }.buttonStyle(.plain).accessibilityLabel(expanded ? "Collapse step" : "Expand step")
                }
            }
            if expanded { Text(step.detail).font(.system(size: 11)).foregroundStyle(NotchDesign.secondary).padding(.leading, 25) }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background {
            if step.state == .active {
                Color.clear.lensInset(RoundedRectangle(cornerRadius: 12, style: .continuous),
                                      tint: CompanionMode.espresso.accent, selected: true)
                    .opacity(pulse ? 1 : 0.68)
            }
        }
        .onAppear { updatePulse() }.onChange(of: step.state) { _ in updatePulse() }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var stateIcon: some View {
        if step.state == .active {
            if #available(macOS 14.0, *) {
                Image(systemName: "gearshape.2.fill").symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                    .foregroundStyle(CompanionMode.espresso.accent)
            } else { Image(systemName: "bolt.fill").foregroundStyle(CompanionMode.espresso.accent) }
        } else {
            Image(systemName: step.state == .done ? "checkmark.circle.fill" : step.state == .failed ? "exclamationmark.circle" : "circle")
                .foregroundStyle(step.state == .done ? CompanionMode.espresso.accent : step.state == .failed ? Color.red : NotchDesign.tertiary)
        }
    }

    private func updatePulse() {
        guard step.state == .active, !reduceMotion else { pulse = false; return }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
    }
}
#endif

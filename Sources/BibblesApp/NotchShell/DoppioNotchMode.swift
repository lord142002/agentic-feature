#if BIBBLES_DEVELOPER
import SwiftUI

/// Presentation reflects transport and voice events, without involving the network in rendering.
enum DoppioPresentation: String, CaseIterable {
    case idle = "Ready", connecting = "Connecting", listening = "Listening", thinking = "Thinking", writing = "Writing", paused = "Paused"
}

struct DoppioPresentationView: View {
    let phase: DoppioPresentation
    let level: CGFloat
    let status: String
    let caption: String
    let muted: Bool
    let simulated: Bool
    let onMute: () -> Void
    let onPause: () -> Void
    let onToggle: () -> Void
    var meter: DoppioMeter?
    var sharing: Binding<Bool>?
    var previewTurn: (() -> Void)?
    @AppStorage(DoppioBrain.key) private var brain = DoppioBrain.haiku
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool { phase != .idle && phase != .paused }
    private var title: String {
        if muted && phase == .listening { return "Muted" }
        return phase == .idle ? "Talk with me" : phase.rawValue
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                DoppioBloom(phase: phase, level: level, muted: muted, simulated: simulated, meter: meter ?? DoppioMeter.preview)
                    .frame(width: caption.isEmpty ? 112 : 76, height: caption.isEmpty ? 112 : 76)
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.system(size: 21, weight: .medium)).tracking(-0.7)
                        .foregroundStyle(NotchDesign.primary).id(title)
                        .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 4)))
                    Text(status).font(.system(size: 12.5)).lineSpacing(2)
                        .foregroundStyle(NotchDesign.mist.opacity(0.77)).lineLimit(caption.isEmpty ? 5 : 3).help(status)
                    if let previewTurn, phase == .listening, !muted {
                        Button("Simulate a reply", action: previewTurn)
                            .buttonStyle(.plain).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CompanionMode.doppio.accent)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            if !caption.isEmpty {
                ScrollViewReader { reader in
                    ScrollView {
                        Text(caption.trimmingCharacters(in: .whitespacesAndNewlines))
                            .textSelection(.enabled)
                            .font(.system(size: 14)).lineSpacing(3)
                            .foregroundStyle(NotchDesign.primary)
                            .frame(maxWidth: .infinity, alignment: .leading).id("reply")
                    }
                    .frame(minHeight: 40, maxHeight: .infinity)
                    .onChange(of: caption) { _ in reader.scrollTo("reply", anchor: .bottom) }
                }
            }
            HStack(spacing: 8) {
                if active {
                    control(muted ? "mic.slash.fill" : "mic.fill", muted ? "Unmute" : "Mute",
                            tint: muted ? .orange : NotchDesign.mist, action: onMute)
                    control("pause.fill", "Pause", tint: NotchDesign.mist, action: onPause)
                } else if let sharing {
                    Toggle(isOn: sharing) {
                        Label("Share window", systemImage: "macwindow")
                    }
                    .toggleStyle(.switch).controlSize(.small).font(.system(size: 12))
                    .tint(CompanionMode.doppio.accent)
                }
                Spacer(minLength: 0)
                if !simulated, sharing?.wrappedValue == true {
                    brainButton
                }
                Button(action: onToggle) {
                    Label(active ? "End" : phase == .paused ? "Resume" : "Start Doppio",
                          systemImage: active ? "phone.down.fill" : CompanionMode.doppio.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(active ? Color.white : NotchDesign.obsidian)
                        .padding(.horizontal, 17).frame(height: 36)
                        .lensButton(active ? Color(red: 0.78, green: 0.21, blue: 0.26) : CompanionMode.doppio.accent)
                }.buttonStyle(.plain)
            }
        }
        .animation(reduceMotion ? nil : NotchDesign.switching, value: phase)
        .animation(reduceMotion ? nil : NotchDesign.expansion, value: caption.isEmpty)
    }

    private var brainButton: some View {
        let enabled = brain == .sonnet
        let accent = CompanionMode.doppio.accent
        return Button {
            brain = enabled ? .haiku : .sonnet
        } label: {
            Text("🧠")
                .font(.system(size: 14))
                .opacity(enabled ? 1 : 0.78)
                .frame(width: 36, height: 36)
                .background(Circle().fill(enabled ? accent : Color.white.opacity(0.06)))
                .overlay(Circle().strokeBorder(enabled ? accent : NotchDesign.mist.opacity(0.18), lineWidth: 1))
                .contentShape(Circle())
                .animation(reduceMotion ? nil : NotchDesign.switching, value: enabled)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Bibbles deep thinking")
        .accessibilityValue(enabled ? "On" : "Off")
        .accessibilityAddTraits(enabled ? .isSelected : [])
        .help(enabled ? "Bibbles · Turn off deep thinking for the next task"
                      : "Bibbles · Use deep thinking for the next task. Uses more credits.")
    }

    private func control(_ symbol: String, _ text: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(NotchDesign.primary)
                .padding(.horizontal, 14).frame(height: 36)
                .islandGlass(tint, in: Capsule())
        }.buttonStyle(.plain)
    }
}

#if BIBBLES_WEBRTC
struct DoppioNotchMode: View {
    @ObservedObject var live: RealtimeSession
    let toggleLive: () -> Void
    private var presentation: DoppioPresentation {
        if live.phase == .idle { return live.presentationPaused ? .paused : .idle }
        if live.phase == .connecting { return .connecting }
        if live.presentationWriting { return .writing }
        if live.presentationThinking { return .thinking }
        return .listening
    }
    var body: some View {
        DoppioPresentationView(phase: presentation, level: 0, status: status,
                        caption: live.active ? live.replyCaption : "", muted: live.microphoneMuted, simulated: false,
                        onMute: { live.setMicrophoneMuted(!live.microphoneMuted) },
                        onPause: live.pause, onToggle: toggleLive,
                        meter: live.inputMeter, sharing: $live.sharesWindow)
    }

    private var status: String {
        if live.active {
            if let rest = live.restStatus { return rest }
            if live.presentationThinking { return live.status }
            return live.privacyStatus ?? live.status
        }
        if live.presentationPaused { return "Voice and screen sharing paused" }
        if !live.status.isEmpty && live.status != "Live stopped." { return live.status }
        return live.sharesWindow
            ? "Speak about your screen. Read the reply here." : "Speak freely. Replies appear as text."
    }
}

#endif
#endif

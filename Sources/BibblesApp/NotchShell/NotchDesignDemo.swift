#if BIBBLES_DEVELOPER
import SwiftUI

/// Explicitly opted-in design preview, with cancellable local state transitions.
@MainActor
final class NotchDesignDemo: ObservableObject {
    @Published var answer = ""
    @Published var answering = false
    @Published var taskTitle = ""
    @Published var steps = [EspressoStep]()
    @Published var approval = false
    @Published var running = false
    @Published var began: Date?
    @Published var ended: Date?
    @Published var doppio = DoppioPresentation.idle
    @Published var muted = false
    @Published var caption = ""
    private var assistantWork: Task<Void, Never>?
    private var espressoWork: Task<Void, Never>?
    private var doppioWork: Task<Void, Never>?

    func ask(_ question: String) {
        assistantWork?.cancel()
        answering = true
        answer = ""
        let reply = "Here’s a concise explanation of \(question). Start with the main idea, connect it to what you already know, then explore a concrete example. You can ask a follow-up at any time."
        assistantWork = Task { [weak self] in
            for word in reply.split(separator: " ") {
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                guard let self else { return }
                answer += (answer.isEmpty ? "" : " ") + word
            }
            self?.answering = false
        }
    }
    func stopAnswer() { assistantWork?.cancel(); answering = false }

    func startEspresso(_ request: String) {
        espressoWork?.cancel()
        taskTitle = request
        began = .now
        ended = nil
        running = true
        approval = false
        steps = [EspressoStep(id: 0, title: "Inspect workspace", detail: request, state: .active),
                 EspressoStep(id: 1, title: "Prepare the execution plan", detail: "Read app context and verify available controls.", state: .waiting),
                 EspressoStep(id: 2, title: "Apply and verify changes", detail: "Waiting for your approval.", state: .waiting)]
        espressoWork = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.setStep(0, .done); self?.setStep(1, .active)
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.setStep(1, .done); self?.approval = true
        }
    }
    func approve() {
        approval = false
        setStep(2, .active)
        espressoWork = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.setStep(2, .done); self?.running = false; self?.ended = .now
        }
    }
    func stopEspresso() {
        espressoWork?.cancel(); approval = false; running = false; ended = .now
        if let index = steps.firstIndex(where: { $0.state == .active }) { setStep(index, .failed) }
    }
    private func setStep(_ index: Int, _ state: EspressoStep.State) {
        guard steps.indices.contains(index) else { return }
        let current = steps[index]
        steps[index] = EspressoStep(id: current.id, title: current.title, detail: current.detail, state: state)
    }
    func toggleDoppio() {
        doppioWork?.cancel()
        if doppio != .idle && doppio != .paused { doppio = .idle; caption = ""; muted = false; return }
        doppio = .connecting
        caption = ""
        doppioWork = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            self?.doppio = .listening
        }
    }
    func pauseDoppio() { doppioWork?.cancel(); doppio = .paused }
    func simulateTurn() {
        guard doppio == .listening else { return }
        doppio = .thinking
        doppioWork = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            self?.doppio = .writing
            self?.caption = "I can see the context and follow your questions in real time."
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.doppio = .listening
        }
    }
}

struct AssistantNotchDemo: View {
    @ObservedObject var demo: NotchDesignDemo
    var onFocus: (Bool) -> Void = { _ in }
    var body: some View {
        VStack(spacing: 12) {
            NotchInput(placeholder: "Try a question…", symbol: CompanionMode.assistant.symbol, disabled: demo.answering, onFocus: onFocus, onSubmit: demo.ask)
            NotchAnswerCard(answer: demo.answer.isEmpty ? nil : demo.answer, status: nil, busy: demo.answering, onCancel: demo.stopAnswer, onOpen: {})
        }.onAppear { if demo.answer.isEmpty { demo.ask("how a solar eclipse works") } }
    }
}
struct EspressoNotchDemo: View {
    @ObservedObject var demo: NotchDesignDemo
    var onFocus: (Bool) -> Void = { _ in }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if demo.running {
                Text(demo.taskTitle).font(.system(size: 18, weight: .semibold)).lineLimit(1)
            } else {
                NotchInput(placeholder: "Try an Espresso task…", symbol: CompanionMode.espresso.symbol,
                           accent: CompanionMode.espresso.accent, onFocus: onFocus, onSubmit: demo.startEspresso)
            }
            HStack {
                Label("Finder", systemImage: "macwindow").font(.system(size: 11)).foregroundStyle(NotchDesign.secondary)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { time in
                    Text(AgentTaskCard.duration(Int(demo.began.map { (demo.ended ?? time.date).timeIntervalSince($0) } ?? 0))).font(.system(size: 11, design: .monospaced)).monospacedDigit().foregroundStyle(NotchDesign.secondary)
                }
            }
            EspressoTimeline(steps: demo.steps)
            HStack {
                if demo.approval { Button("Approve", action: demo.approve).buttonStyle(EspressoActionStyle(primary: true)) }
                if demo.running { Button("Stop", action: demo.stopEspresso).buttonStyle(EspressoActionStyle()) }
                Spacer()
            }.controlSize(.small)
        }.onAppear { if demo.steps.isEmpty { demo.startEspresso("Organise selected files") } }
    }
}
struct DoppioNotchDemo: View {
    @ObservedObject var demo: NotchDesignDemo
    var body: some View {
        VStack(spacing: 6) {
            DoppioPresentationView(phase: demo.doppio, level: 0, status: "Window sharing preview", caption: demo.caption, muted: demo.muted, simulated: true,
                                   onMute: { demo.muted.toggle() }, onPause: demo.pauseDoppio, onToggle: demo.toggleDoppio, previewTurn: demo.simulateTurn)
        }.onAppear { if demo.doppio == .idle { demo.toggleDoppio() } }
    }
}
#endif

import AppKit
import ApplicationServices

/// The keys and clicks Bibbles sends itself (a step that closes a menu with Escape) carry this mark in their source
/// data, so nothing that listens for the user's own keys acts on them (`ScreenAX.postedMarker`).
enum BibblesEvents {
    static let marker: Int64 = 0x4242_4C53

    /// Sent by Bibbles itself: its mark, or this process as the sender.
    static func isOwn(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == marker
            || event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(ProcessInfo.processInfo.processIdentifier)
    }
}

#if BIBBLES_DEVELOPER
/// What one Esc key event does (a rule of its own, tested on its own). 23 Dec, asked for: Esc stops any Bibbles task
/// at once, wherever it is pressed, so a request typed or said wrong can be stopped halfway.
struct EscapeRule: Equatable {
    enum Outcome: Equatable {
        /// The app in front gets it, as usual.
        case pass
        /// Bibbles takes it: a repeat, or the key-up, of an Esc it took.
        case take
        /// Bibbles takes it and stops what is working.
        case stop
    }

    /// A task works: the user's Esc is Bibbles'.
    var armed = false
    /// An Esc Bibbles took is still held down: its repeats and its key-up are taken too, so no app gets half a press
    /// (also once the task has stopped and Esc is no longer Bibbles').
    private(set) var holding = false

    /// `down`: a key-down (else the key-up); `isRepeat`: a key-down the keyboard repeats while the key is held;
    /// `withCommandKeys`: ⌘, ⌥ or ⌃ is held (⌘⌥Esc opens Force Quit: always the system's).
    mutating func event(down: Bool, isRepeat: Bool, withCommandKeys: Bool) -> Outcome {
        guard down else {
            defer { holding = false }
            return holding ? .take : .pass
        }
        if isRepeat { return holding ? .take : .pass }
        guard armed, !withCommandKeys else {
            holding = false
            return .pass
        }
        holding = true
        return .stop
    }
}

/// Esc stops what Bibbles is doing, wherever it is pressed: in any app, a browser, the notch. While a task works (an
/// agent task, Live), a keyboard tap on its own thread takes the user's Esc for Bibbles. The app in front never gets
/// it, so the screen stays as the task left it, and the executor presses and types nothing more (`taken`), even
/// before the stop reaches the task. The thread means a busy Bibbles never slows anyone's typing.
///
/// Bibbles' own Escape (a step that closes a menu) carries its mark and goes through untouched, and so do ⌘⌥Esc
/// (Force Quit) and every other key. When nothing works, the tap is off and every app has its own Esc.
///
/// The tap needs the Accessibility access the agent already has. Without it, or if macOS doesn't make the tap, Esc
/// works as before (the key monitors and the hotkey), without taking the key from the app.
final class EscapeTap: @unchecked Sendable {
    static let shared = EscapeTap()
    static let escapeKey: Int64 = 53

    private let lock = NSLock()
    private var rule = EscapeRule()
    private var count = 0
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// macOS didn't make the tap: tried again a minute later at the soonest (Accessibility may have just been given).
    private var failedAt: Date?

    /// On the main actor after Bibbles took an Esc: stop what works (BibblesMain).
    var onStop: (@MainActor () -> Void)?

    private init() {}

    /// How many Escs Bibbles has taken so far: the executor compares it with the count when its steps began.
    var taken: Int { locked { count } }

    /// The tap takes Esc now (a task works, and macOS let Bibbles make the tap).
    var isOn: Bool { locked { rule.armed && tap != nil } }

    /// On while a task works, off when none does. Returns whether the tap takes Esc now: false when it is off, or when
    /// it can't be made (no Accessibility access), and Bibbles then keeps its old Esc (the key monitors and the hotkey).
    @discardableResult
    func arm(_ on: Bool) -> Bool {
        // An active tap without Accessibility access can stall the keyboard (macOS): never then.
        let allowed = on && AXIsProcessTrusted()
        if allowed, locked({ self.tap == nil && (failedAt.map { Date().timeIntervalSince($0) > 60 } ?? true) }) { makeTap() }
        let (tap, enable, armed) = locked { () -> (CFMachPort?, Bool, Bool) in
            rule.armed = allowed && self.tap != nil
            return (self.tap, rule.armed || rule.holding, rule.armed)
        }
        if let tap, CGEvent.tapIsEnabled(tap: tap) != enable { CGEvent.tapEnable(tap: tap, enable: enable) }
        return armed
    }

    private func makeTap() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: Self.callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            let first = locked { () -> Bool in
                defer { failedAt = Date() }
                return failedAt == nil
            }
            if first { Diagnostics.log("escape", ["event": "tapFailed", "trusted": AXIsProcessTrusted()]) }
            return
        }
        CGEvent.tapEnable(tap: tap, enable: false)
        locked {
            self.tap = tap
            self.source = source
        }
        // Its own thread and run loop: the keyboard never waits for Bibbles' main thread (busy with a step or a look).
        let thread = Thread { EscapeTap.shared.runLoop() }
        thread.name = "Bibbles Esc"
        thread.qualityOfService = .userInteractive
        thread.start()
        Diagnostics.log("escape", ["event": "tapMade"])
    }

    /// The tap's thread: its events, and a check each second that Accessibility access is still there.
    private func runLoop() {
        guard let source = locked({ self.source }) else { return }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        let check = Timer(timeInterval: 1, repeats: true) { _ in EscapeTap.shared.checkAccess() }
        RunLoop.current.add(check, forMode: .common)
        CFRunLoopRun()
    }

    /// Accessibility taken away while the tap is on can stall the keyboard (macOS): the tap goes off at once.
    private func checkAccess() {
        guard isOn, !AXIsProcessTrusted() else { return }
        let tap = locked { () -> CFMachPort? in
            rule.armed = false
            return self.tap
        }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        Diagnostics.log("escape", ["event": "tapOffNoAccess"])
    }

    private static let callback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let me = Unmanaged<EscapeTap>.fromOpaque(userInfo).takeUnretainedValue()
        return me.takes(type, event) ? nil : Unmanaged.passUnretained(event)
    }

    /// true: Bibbles takes the event, and the app in front never gets it. On the tap's own thread: quick, no waiting.
    private func takes(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout {
            // macOS turned the tap off (it answered late): back on while it is wanted.
            let (tap, wanted) = locked { (self.tap, rule.armed || rule.holding) }
            if let tap, wanted { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type == .keyDown || type == .keyUp,
              event.getIntegerValueField(.keyboardEventKeycode) == Self.escapeKey,
              !BibblesEvents.isOwn(event) else { return false }
        let commandKeys = !event.flags.intersection([.maskCommand, .maskAlternate, .maskControl]).isEmpty
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let (outcome, tap, keepOn) = locked { () -> (EscapeRule.Outcome, CFMachPort?, Bool) in
            let outcome = rule.event(down: type == .keyDown, isRepeat: isRepeat, withCommandKeys: commandKeys)
            if outcome == .stop { count += 1 }
            return (outcome, self.tap, rule.armed || rule.holding)
        }
        if outcome == .stop {
            Task { @MainActor in EscapeTap.shared.onStop?() }
        }
        // The key-up of an Esc taken as the task stopped: nothing more to take, so the tap goes off.
        if !keepOn, let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        return outcome != .pass
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

/// An agent task started, changed phase or was closed: Bibbles arms Esc while one works (`EscapeTap`).
@MainActor
enum AgentActivity {
    static var changed: @MainActor () -> Void = {}
}
#endif

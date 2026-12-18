#if BIBBLES_DEVELOPER
import AppKit

/// Keeps the front app's control list current while Live works, so get_screen answers
/// at once and an id the model saw a moment ago still names the same element.
/// Accessibility notifications mark the list stale; a short debounce re-reads it.
@MainActor
final class LiveControlCache {
    struct Entry {
        let id: String
        let control: ScreenControl
        let element: AXUIElement
        let line: String
    }

    private(set) var app: NSRunningApplication?
    private(set) var entries: [Entry] = []
    /// When Accessibility last reported a change in the app.
    private(set) var lastChange = Date.distantPast
    private(set) var menuOpen = false

    private var ids = LiveControlIDs<AXUIElement>()
    private var observer: AXObserver?
    private var stale = true
    private var refreshTask: Task<Void, Never>?

    static let limit = 60
    private static let debounce: TimeInterval = 0.05
    /// Apps that change all the time (a video, a progress bar) are re-read at most this often in the background.
    private static let minimumGap: TimeInterval = 0.25
    private var lastRefresh = Date.distantPast

    deinit {
        // A released cache must never get another notification.
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
    }

    private static let notifications = [
        kAXFocusedUIElementChangedNotification, kAXValueChangedNotification, kAXWindowCreatedNotification,
        kAXWindowMovedNotification, kAXUIElementDestroyedNotification, kAXMenuOpenedNotification,
        kAXMenuClosedNotification, kAXFocusedWindowChangedNotification, kAXSheetCreatedNotification,
        kAXTitleChangedNotification, kAXLayoutChangedNotification,
    ]

    /// Watches this app (a no-op when already watching it).
    func attach(_ target: NSRunningApplication) {
        guard target.processIdentifier != app?.processIdentifier || observer == nil else { return }
        detach()
        app = target
        ids.reset()
        stale = true
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let cache = Unmanaged<LiveControlCache>.fromOpaque(refcon).takeUnretainedValue()
            let name = notification as String
            Task { @MainActor in cache.changed(name) }
        }
        guard AXObserverCreate(target.processIdentifier, callback, &created) == .success, let created else { return }
        let element = AXUIElementCreateApplication(target.processIdentifier)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.notifications {
            AXObserverAddNotification(created, element, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
    }

    func detach() {
        refreshTask?.cancel()
        refreshTask = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        app = nil
        entries = []
        menuOpen = false
        stale = true
    }

    /// Something changed: read again shortly (bursts of notifications cost one read).
    private func changed(_ name: String) {
        lastChange = Date()
        if name == kAXMenuOpenedNotification as String { menuOpen = true }
        if name == kAXMenuClosedNotification as String { menuOpen = false }
        stale = true
        guard refreshTask == nil else { return }
        let wait = max(Self.debounce, Self.minimumGap - Date().timeIntervalSince(lastRefresh))
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.refreshTask = nil
            if self.stale { self.refresh() }
        }
    }

    /// The app's controls now: from the cache when nothing changed, otherwise read directly.
    func current(for target: NSRunningApplication) -> [Entry] {
        attach(target)
        if stale || entries.isEmpty { refresh() }
        return entries
    }

    func entry(_ id: String) -> Entry? {
        guard let element = ids.key(for: id) else { return nil }
        return entries.first { CFEqual($0.element, element) }
    }

    /// Reads the focused window's controls and keeps the ids of elements still there.
    func refresh() {
        guard let app, !app.isTerminated else { entries = []; return }
        stale = false
        lastRefresh = Date()
        let found = ScreenAX.controls(of: app, deadline: Date().addingTimeInterval(0.4),
                                      roles: ScreenAX.controlRoles.union(ScreenAX.textRoles), limit: 120, budget: 8000)
        var listed: [(control: ScreenControl, element: AXUIElement)] = []
        var labels = Set<String>()
        for item in found where listed.count < Self.limit {
            let isText = ScreenAX.textRoles.contains(item.control.role)
            guard let key = LiveScreenLines.listingKey(role: item.control.role, title: item.control.title, isText: isText),
                  labels.insert(key).inserted else { continue }
            listed.append(item)
        }
        let assigned = ids.assign(listed.map(\.element))
        entries = zip(assigned, listed).map { id, item in
            Entry(id: id, control: item.control, element: item.element,
                  line: LiveScreenLines.line(id: id, role: item.control.role, title: item.control.title, isOn: item.control.isOn))
        }
    }

    /// The app, window, focus, open popups and controls now: what an action's result compares.
    func state(for target: NSRunningApplication) -> LiveScreenState {
        let lines = current(for: target).map(\.line)
        let appElement = AXUIElementCreateApplication(target.processIdentifier)
        let window = ScreenAX.element(appElement, kAXFocusedWindowAttribute)
        var popups: [String] = []
        if menuOpen { popups.append("menu open") }
        if let window {
            for child in ScreenAX.children(window) {
                switch ScreenAX.string(child, kAXRoleAttribute) {
                case "AXSheet": popups.append(Self.named("sheet", child))
                case "AXPopover": popups.append(Self.named("popover", child))
                default: break
                }
            }
        }
        for other in ScreenAX.value(appElement, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            let subrole = ScreenAX.string(other, kAXSubroleAttribute) ?? ""
            if subrole == "AXDialog" || subrole == "AXSystemDialog" { popups.append(Self.named("dialog", other)) }
        }
        var focused: String?
        if let element = ScreenAX.element(appElement, kAXFocusedUIElementAttribute) {
            if let known = entries.first(where: { CFEqual($0.element, element) }) {
                focused = known.line
            } else {
                // Its label only, never its value (it may be a password box).
                let role = ScreenAX.string(element, kAXRoleAttribute) ?? ""
                let title = String(ScreenAX.title(element).prefix(60))
                focused = LiveScreenLines.kind(of: role) + (title.isEmpty ? "" : " \"\(title)\"")
            }
        }
        return LiveScreenState(app: target.localizedName ?? "App",
                               window: window.map { String(ScreenAX.title($0).prefix(80)) },
                               focused: focused, popups: popups, lines: lines)
    }

    private static func named(_ kind: String, _ element: AXUIElement) -> String {
        let title = String(ScreenAX.title(element).prefix(60))
        return title.isEmpty ? kind : "\(kind) \"\(title)\""
    }

    /// Returns once Accessibility has been quiet for 150 ms after `started` (1 s at most).
    func waitUntilSettled(since started: Date) async {
        while !Task.isCancelled, !LiveSettle.isSettled(now: Date(), started: started, lastChange: lastChange) {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }
}
#endif

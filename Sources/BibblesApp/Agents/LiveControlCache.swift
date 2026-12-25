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
    /// Things read from the web page in front (0 outside a browser): a loading page has few.
    private(set) var pageItems = 0

    /// The step it is on began on a page that was already changing by itself (a video, moving ads): it won't get quiet.
    private var restless: (title: String?, isOn: Bool) = (nil, false)
    /// Each app's menu shortcuts, read once while it runs.
    private var knownShortcuts: [pid_t: [LiveShortcut]] = [:]
    private var shortcutReads: [pid_t: Int] = [:]

    /// Nameless tiles that stand in rows and columns are listed by their place (MiniMax's steps).
    var namesTiles = false

    private var ids = LiveControlIDs<AXUIElement>()
    private var observer: AXObserver?
    private var stale = true
    private var refreshTask: Task<Void, Never>?

    static let limit = 60
    /// In a browser: the page's visible items, and the browser's own controls after them.
    static let pageLimit = 110
    static let browserLimit = 20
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

    /// Another app came to the front (MiniMax's steps): what the last one's page did says nothing about it.
    func turn(to target: NSRunningApplication) {
        guard target.processIdentifier != app?.processIdentifier else { return }
        attach(target)
        pageItems = 0
        restless = (nil, false)
    }

    /// The next read takes the controls afresh (their places moved: a display changed), keeping their ids.
    func markStale() {
        stale = true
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
        // Web pages change all the time (ads, animations): read them only when asked, never in the background.
        guard refreshTask == nil, pageItems == 0 else { return }
        let wait = max(Self.debounce, Self.minimumGap - Date().timeIntervalSince(lastRefresh))
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.refreshTask = nil
            if self.stale { self.refresh() }
        }
    }

    /// Something changed since the last read (or nothing was read yet).
    var isStale: Bool { stale || entries.isEmpty }

    /// The app's controls now: from the cache when nothing changed, otherwise read directly.
    func current(for target: NSRunningApplication) -> [Entry] {
        attach(target)
        if stale || entries.isEmpty { refresh() }
        return entries
    }

    func entry(_ id: String) -> Entry? {
        // As it is written on the picture, or its number alone.
        guard let element = ids.key(for: id) ?? (namesTiles && !id.isEmpty && id.allSatisfy(\.isNumber) ? ids.key(for: "c" + id) : nil) else { return nil }
        return entries.first { CFEqual($0.element, element) }
    }

    /// Reads the focused window's controls and keeps the ids of elements still there.
    func refresh() {
        guard let app, !app.isTerminated else { entries = []; return }
        stale = false
        lastRefresh = Date()
        var webArea: AXUIElement?
        let found = Self.read(app, deadline: Date().addingTimeInterval(0.4), limit: 120, budget: 8000, webArea: &webArea,
                              tiles: namesTiles)
        var listed: [(control: ScreenControl, element: AXUIElement)] = []
        var labels = Set<String>()
        var chromeLimit = Self.limit
        if let webArea {
            // The page first, everything visible on it (repeats too: two "11"s are two days); then the
            // browser's own buttons, a few.
            let page = Self.readPage(webArea, deadline: Date().addingTimeInterval(0.8), budget: 5000, limit: Self.pageLimit,
                                     tiles: namesTiles)
            listed = page
            pageItems = page.count
            chromeLimit = page.count + Self.browserLimit
        } else {
            pageItems = 0
        }
        for item in found where listed.count < chromeLimit {
            let isText = ScreenAX.textRoles.contains(item.control.role)
            guard let key = LiveScreenLines.listingKey(role: item.control.role, title: item.control.title, isText: isText),
                  labels.insert(key).inserted || (namesTiles && LiveIcons.isUnnamed(item.control.title)) else { continue }
            listed.append(item)
        }
        let assigned = ids.assign(listed.map(\.element))
        entries = zip(assigned, listed).map { id, item in
            Entry(id: id, control: item.control, element: item.element,
                  line: LiveScreenLines.line(id: id, role: namesTiles && LiveIcons.isUnnamed(item.control.title) ? "AXButton" : item.control.role,
                                             title: item.control.title, isOn: item.control.isOn))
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
                               focused: focused, popups: popups, lines: lines, isPage: pageItems > 0)
    }

    private static func named(_ kind: String, _ element: AXUIElement) -> String {
        let title = String(ScreenAX.title(element).prefix(60))
        return title.isEmpty ? kind : "\(kind) \"\(title)\""
    }

    private var windowTitle: String? {
        app.flatMap { ScreenAX.element(AXUIElementCreateApplication($0.processIdentifier), kAXFocusedWindowAttribute) }.map { ScreenAX.title($0) }
    }

    /// A step begins (MiniMax's only): notes whether the page was changing by itself already.
    func stepBegins() {
        let moving = pageItems > 0 && Date().timeIntervalSince(lastChange) < 0.4
        restless = (moving ? windowTitle : nil, moving)
    }

    /// Returns once Accessibility has been quiet for 150 ms after `started` (1 s at most).
    /// On a web page: quiet for 400 ms (a page fills in bit by bit), 2.5 s at most.
    func waitUntilSettled(since started: Date) async {
        let page = pageItems > 0
        let quiet = page ? 0.4 : 0.15
        let deadline = started.addingTimeInterval(page ? 2.5 : 1)
        while !Task.isCancelled {
            if restless.isOn, page, Date().timeIntervalSince(started) >= LivePageReady.restless, windowTitle == restless.title { return }
            let next = min(deadline, max(started, lastChange).addingTimeInterval(quiet))
            var remaining = next.timeIntervalSinceNow
            guard remaining > 0 else { return }
            if restless.isOn, page { remaining = min(remaining, 0.2) }
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
        }
    }

    /// The app's menu commands that have a shortcut. Read once; an app that was still starting, or was too slow to be
    /// read whole, once more.
    func shortcuts(of target: NSRunningApplication) -> [LiveShortcut] {
        let pid = target.processIdentifier
        if let known = knownShortcuts[pid] { return known }
        let read = Self.readShortcuts(target, deadline: Date().addingTimeInterval(0.25))
        shortcutReads[pid, default: 0] += 1
        if (read.whole && !read.list.isEmpty) || shortcutReads[pid, default: 0] >= 3 { knownShortcuts[pid] = read.list }
        return read.list
    }

    private static func readShortcuts(_ target: NSRunningApplication, deadline: Date) -> (list: [LiveShortcut], whole: Bool) {
        let appElement = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.2)
        guard let bar = ScreenAX.element(appElement, kAXMenuBarAttribute) else { return ([], false) }
        var list: [LiveShortcut] = []
        var whole = true
        func visit(_ menu: AXUIElement, path: [String]) {
            // Commands come first; a long menu goes on with pages visited or files opened.
            for item in ScreenAX.children(menu).prefix(60) {
                guard Date() < deadline else { whole = false; return }
                if path.count < 2, let inner = ScreenAX.children(item).first {
                    visit(inner, path: path + [ScreenAX.string(item, kAXTitleAttribute) ?? ""])
                    continue
                }
                let character = ScreenAX.string(item, "AXMenuItemCmdChar")
                let glyph = (ScreenAX.value(item, "AXMenuItemCmdGlyph") as? NSNumber)?.intValue
                guard character?.isEmpty == false || (glyph ?? 0) > 0,
                      let keys = LiveShortcuts.keys(character: character, glyph: glyph,
                                                    modifiers: (ScreenAX.value(item, "AXMenuItemCmdModifiers") as? NSNumber)?.intValue),
                      let title = ScreenAX.string(item, kAXTitleAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                      ScreenSafety.neverWord(in: title) == nil else { continue }
                list.append(LiveShortcut(path: path + [title], keys: keys))
            }
        }
        // The first menu is Apple's own (Restart, Log Out).
        for top in ScreenAX.children(bar).dropFirst() {
            guard whole, let menu = ScreenAX.children(top).first else { continue }
            visit(menu, path: [ScreenAX.string(top, kAXTitleAttribute) ?? ""])
        }
        return (list, whole)
    }

    /// Nameless small buttons, by what the app or page calls them in its code.
    private static func listed(_ icons: LiveIconList<AXUIElement>, besides tiles: [CGRect]) -> [(control: ScreenControl, element: AXUIElement, frame: CGRect)] {
        let deadline = Date().addingTimeInterval(0.2)
        return icons.listed(besides: tiles, name: { Date() < deadline ? ScreenAX.title($0) : "" }, called: { node in
            guard Date() < deadline else { return [] }
            return ((ScreenAX.value(node, "AXDOMClassList") as? [String]) ?? [])
                + ["AXDOMIdentifier", "AXIdentifier"].compactMap { ScreenAX.string(node, $0) }
        }, takesClicks: { node in
            var names: CFArray?
            return Date() < deadline && AXUIElementCopyActionNames(node, &names) == .success && (names as? [String])?.contains(kAXPressAction as String) == true
        }).map { icon, title in
            (ScreenControl(role: icon.role, title: title, isOn: nil, options: [], center: CGPoint(x: icon.frame.midX, y: icon.frame.midY)),
             icon.key, icon.frame)
        }
    }

    /// The window's own three buttons have no names either.
    private static func isWindowButton(_ node: AXUIElement) -> Bool {
        ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(ScreenAX.string(node, kAXSubroleAttribute) ?? "")
    }

    /// Live's own read of the focused window: buttons, links, toggles, text boxes, and also the rows of
    /// sidebars and lists (System Settings' Wi-Fi, Notion's pages, Mail's mailboxes), which the Screen
    /// agent's reader skips. Only rows on screen are read, so long tables stay cheap.
    static func read(_ app: NSRunningApplication, deadline: Date, limit: Int, budget start: Int,
                     webArea: inout AXUIElement?, tiles: Bool = false) -> [(control: ScreenControl, element: AXUIElement)] {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = ScreenAX.element(appElement, kAXFocusedWindowAttribute) else { return [] }
        let roles = ScreenAX.controlRoles.union(ScreenAX.textRoles)
        var found: [(control: ScreenControl, element: AXUIElement)] = []
        var cells = LiveTiles<AXUIElement>()
        var icons = LiveIconList<AXUIElement>()
        var budget = start
        var largestPage: CGFloat = 0
        func visit(_ node: AXUIElement, depth: Int) {
            guard budget > 0, depth < 60, found.count < limit, Date() < deadline else { return }
            budget -= 1
            let role = ScreenAX.string(node, kAXRoleAttribute) ?? ""
            if role == "AXWebArea" {
                // The page is read on its own (readPage): only what is in view, with its text.
                if let frame = ScreenAX.frame(of: node), frame.width * frame.height > largestPage {
                    largestPage = frame.width * frame.height
                    webArea = node
                }
                return
            }
            let enabled = (ScreenAX.value(node, kAXEnabledAttribute) as? Bool) ?? true
            if roles.contains(role) {
                var name = ScreenAX.title(node)
                if name.isEmpty, ScreenAX.textRoles.contains(role) {
                    name = ScreenAX.string(node, kAXPlaceholderValueAttribute) ?? ""
                }
                if enabled, !name.isEmpty || ScreenAX.textRoles.contains(role) {
                    let isOn = role == "AXCheckBox" || role == "AXRadioButton"
                        ? (ScreenAX.value(node, kAXValueAttribute) as? NSNumber).map { $0.intValue == 1 } : nil
                    found.append((ScreenControl(role: role, title: name, isOn: isOn, options: [],
                                                center: ScreenAX.center(of: node)), node))
                    if tiles, !ScreenAX.textRoles.contains(role), let frame = ScreenAX.frame(of: node) { cells.named(found.count - 1, frame) }
                } else if tiles, name.isEmpty, let frame = ScreenAX.frame(of: node) {
                    cells.nameless(node, role: role, frame, enabled: enabled)
                    if enabled, LiveIcons.canBe(frame, role: role), !isWindowButton(node) {
                        icons.add(node, role: role, frame: frame, since: icons.count)
                    }
                }
                if role != "AXPopUpButton" { return }
            }
            if tiles, role == "AXImage", let frame = ScreenAX.frame(of: node), LiveGrid.canBeCell(frame), ScreenAX.title(node).isEmpty {
                cells.nameless(node, role: role, frame, enabled: enabled)
                if enabled, LiveIcons.canBe(frame, role: role) { icons.add(node, role: role, frame: frame, since: icons.count) }
                return
            }
            if role == "AXRow" {
                let title = ScreenAX.title(node)
                let name = title.isEmpty ? rowText(node) : title
                if !name.isEmpty {
                    found.append((ScreenControl(role: role, title: name, isOn: nil, options: [],
                                                center: ScreenAX.center(of: node)), node))
                }
                // A row can hold its own buttons ("Details…", "…"): look inside too.
            }
            if ["AXScrollBar", "AXMenuBar"].contains(role) { return }
            var next = ScreenAX.children(node)
            if role == "AXOutline" || role == "AXTable" || role == "AXList",
               let visible = ScreenAX.value(node, kAXVisibleRowsAttribute) as? [AXUIElement], !visible.isEmpty {
                // Only the rows on screen; their headers and columns aren't controls.
                next = visible
            }
            for child in next { visit(child, depth: depth + 1) }
        }
        visit(window, depth: 0)
        guard tiles else { return found }
        let places = cells.places()
        for (index, words) in places.named {
            let control = found[index].control
            found[index].control = ScreenControl(role: control.role, title: words + ": " + control.title, isOn: control.isOn, options: [],
                                                 center: control.center)
        }
        return found + places.nameless.map { tile in
            (ScreenControl(role: tile.role, title: tile.words, isOn: nil, options: [], center: CGPoint(x: tile.frame.midX, y: tile.frame.midY)), tile.key)
        } + listed(icons, besides: places.nameless.map(\.frame)).map { ($0.control, $0.element) }
    }

    /// The web page as the user sees it: links, buttons, boxes, tabs, days and options, and the text
    /// (prices, times, names: a text can be clicked too, as sites make anything clickable), only what is
    /// in view, top to bottom. Parts of the page that are off screen aren't walked at all.
    static func readPage(_ area: AXUIElement, deadline: Date, budget start: Int, limit: Int, tiles: Bool = false)
        -> [(control: ScreenControl, element: AXUIElement)] {
        guard var view = ScreenAX.frame(of: area), view.width > 0, view.height > 0 else { return [] }
        if tiles {
            let parent = ScreenAX.element(area, kAXParentAttribute)
            let scrolls = parent.flatMap { ScreenAX.string($0, kAXRoleAttribute) == "AXScrollArea" ? ScreenAX.frame(of: $0) : nil }
            view = LiveSpots.seen(of: view, within: [scrolls, ScreenAX.element(area, kAXWindowAttribute).flatMap { ScreenAX.frame(of: $0) }])
        }
        let roles = ScreenAX.controlRoles.union(ScreenAX.textRoles).union(["AXTab", "AXMenuItem", "AXSwitch", "AXCell"])
        var found: [(control: ScreenControl, element: AXUIElement, top: CGFloat, left: CGFloat)] = []
        var cells = LiveTiles<AXUIElement>()
        var icons = LiveIconList<AXUIElement>()
        var peeks = 12
        var budget = start
        func visit(_ node: AXUIElement, depth: Int, inTile: Bool = false, view: CGRect) {
            guard budget > 0, depth < 80, found.count < limit * 2, Date() < deadline else { return }
            budget -= 1
            let frame = ScreenAX.frame(of: node)
            if let frame, frame.width > 0, frame.height > 0, !frame.intersects(view) {
                if tiles, !inTile {
                    cells.beyond(frame)
                    // A row of a board that is just out of view counts too: else the first row in view is taken for the first.
                    if peeks > 0, (12...260).contains(frame.height), frame.width > frame.height * 2, frame.insetBy(dx: 0, dy: -600).intersects(view) {
                        peeks -= 1
                        for child in ScreenAX.children(node).prefix(30) { if let tile = ScreenAX.frame(of: child) { cells.beyond(tile) } }
                    }
                }
                return
            }
            let visible = frame.map { view.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false
            let role = ScreenAX.string(node, kAXRoleAttribute) ?? ""
            if role == "AXStaticText" {
                if visible, let frame,
                   let text = ScreenAX.string(node, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    found.append((ScreenControl(role: role, title: String(text.prefix(80)), isOn: nil, options: [],
                                                center: CGPoint(x: frame.midX, y: frame.midY)), node, frame.minY, frame.minX))
                }
                return
            }
            var isEnabled = true
            if roles.contains(role) {
                let isText = ScreenAX.textRoles.contains(role)
                var name = ScreenAX.title(node).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                if name.isEmpty, isText { name = ScreenAX.string(node, kAXPlaceholderValueAttribute) ?? "" }
                let enabled = (ScreenAX.value(node, kAXEnabledAttribute) as? Bool) ?? true
                isEnabled = enabled
                if visible, enabled, let frame, !name.isEmpty || isText {
                    let isOn = ["AXCheckBox", "AXRadioButton", "AXSwitch", "AXTab"].contains(role)
                        ? (ScreenAX.value(node, kAXValueAttribute) as? NSNumber).map { $0.intValue != 0 } : nil
                    found.append((ScreenControl(role: role, title: String(name.prefix(80)), isOn: isOn, options: [],
                                                center: CGPoint(x: frame.midX, y: frame.midY)), node, frame.minY, frame.minX))
                    if tiles, !inTile, !isText { cells.named(found.count - 1, frame) }
                    // Its text is its name; a pop-up or box can hold more.
                    if !isText, role != "AXPopUpButton" { return }
                }
            }
            let children = ScreenAX.children(node)
            let foundBefore = found.count, iconsBefore = icons.count
            defer {
                if tiles, visible, isEnabled, found.count == foundBefore, let frame, LiveIcons.roles.contains(role), LiveIcons.canBe(frame, role: role) {
                    icons.add(node, role: role, frame: frame, since: iconsBefore)
                }
            }
            // A page in the page (an ad, a payment box) shows only as much as its own frame.
            let inner = tiles && role == "AXScrollArea" ? LiveSpots.seen(of: view, within: [frame]) : view
            // A tile of a board or a seat plan: a button, a picture or a small box without a name.
            guard tiles, !inTile, let frame, LiveGrid.canBeCell(frame), LiveTiles<AXUIElement>.roles.contains(role),
                  role != "AXGroup" || children.count <= 2 else {
                for child in children { visit(child, depth: depth + 1, inTile: inTile, view: inner) }
                return
            }
            let before = found.count
            for child in children { visit(child, depth: depth + 1, inTile: true, view: inner) }
            if !visible {
                cells.beyond(frame)
            } else {
                let enabled = (ScreenAX.value(node, kAXEnabledAttribute) as? Bool) ?? true
                let named = found.count > before || (role == "AXImage" && !ScreenAX.title(node).isEmpty)
                cells.nameless(node, role: role, frame, enabled: enabled && !named)
            }
        }
        visit(area, depth: 0, view: view)
        if tiles {
            let places = cells.places()
            for (index, words) in places.named {
                let control = found[index].control
                found[index].control = ScreenControl(role: control.role, title: words + ": " + control.title, isOn: control.isOn, options: [],
                                                     center: control.center)
            }
            found += places.nameless.map { tile in
                (ScreenControl(role: tile.role, title: tile.words, isOn: nil, options: [], center: CGPoint(x: tile.frame.midX, y: tile.frame.midY)),
                 tile.key, tile.frame.minY, tile.frame.minX)
            }
            found += listed(icons, besides: places.nameless.map(\.frame)).map { ($0.control, $0.element, $0.frame.minY, $0.frame.minX) }
        }
        found.sort { abs($0.top - $1.top) > 6 ? $0.top < $1.top : $0.left < $1.left }
        // 25 Dec: a shop's page was longer than the list, and its "Buy Now" wasn't in it.
        if tiles { found = LivePageCut.kept(found.map { $0.control.role == "AXStaticText" }, limit: limit).map { found[$0] } }
        return found.prefix(limit).map { (control: $0.control, element: $0.element) }
    }

    /// A row's first two lines of text: "Wi-Fi · Menu Bar" tells search results apart.
    private static func rowText(_ row: AXUIElement) -> String {
        var lines: [String] = []
        func visit(_ node: AXUIElement, depth: Int) {
            guard depth < 4, lines.count < 2 else { return }
            for child in ScreenAX.children(node).prefix(8) where lines.count < 2 {
                if ScreenAX.string(child, kAXRoleAttribute) == "AXStaticText",
                   let text = ScreenAX.string(child, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty, !lines.contains(text) {
                    lines.append(text)
                } else {
                    visit(child, depth: depth + 1)
                }
            }
        }
        visit(row, depth: 0)
        return lines.joined(separator: " · ")
    }
}
#endif

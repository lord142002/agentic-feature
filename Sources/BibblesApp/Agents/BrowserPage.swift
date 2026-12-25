import AppKit
import Foundation

/// The web page in the front browser, read by the browser itself (as a browser extension
/// would): every clickable thing with its exact place, and the text that is visible.
/// Exact where the screenshot is a guess: a flight card, a calendar day, a list option.
struct BrowserPage: Equatable {
    struct Item: Equatable {
        /// link, button, day, option, tab, checkbox, radio, pop-up…
        var kind: String
        var title: String
        /// Where it is in the page's visible area (CSS pixels from its top left).
        var rect: CGRect
        /// Checkboxes, switches, selected tabs and days.
        var checked: Bool?
    }

    var viewport: CGSize
    var items: [Item]
    var text: String

    static let maxItems = 120
    static let maxText = 3_000
    static let kinds: Set<String> = ["link", "button", "day", "option", "tab", "checkbox", "radio", "switch",
                                     "pop-up", "combobox", "item"]

    /// The browser's answer (JSON from `script`). nil when it isn't one.
    static func parse(_ json: String) -> BrowserPage? {
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let width = (object["w"] as? NSNumber)?.doubleValue, let height = (object["h"] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let raw = object["items"] as? [[String: Any]] ?? []
        let items = raw.compactMap { entry -> Item? in
            guard let title = (entry["t"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let x = (entry["x"] as? NSNumber)?.doubleValue, let y = (entry["y"] as? NSNumber)?.doubleValue,
                  let w = (entry["w"] as? NSNumber)?.doubleValue, let h = (entry["h"] as? NSNumber)?.doubleValue else { return nil }
            let kind = (entry["k"] as? String ?? "").lowercased()
            return Item(kind: kinds.contains(kind) ? kind : "item", title: String(title.prefix(80)),
                        rect: CGRect(x: x, y: y, width: w, height: h), checked: entry["c"] as? Bool)
        }
        let text = (object["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return BrowserPage(viewport: CGSize(width: width, height: height), items: Array(items.prefix(maxItems)),
                           text: String(text.prefix(maxText)))
    }

    /// The items as controls on screen. `webArea` is where the page is shown (points, top-left origin);
    /// page zoom is taken care of by comparing its width with the page's.
    func controls(in webArea: CGRect) -> [ScreenControl] {
        guard viewport.width > 0, webArea.width > 0 else { return [] }
        let scale = webArea.width / viewport.width
        return items.compactMap { item in
            let center = CGPoint(x: webArea.minX + item.rect.midX * scale, y: webArea.minY + item.rect.midY * scale)
            guard webArea.insetBy(dx: -1, dy: -1).contains(center) else { return nil }
            return ScreenControl(role: "web:" + item.kind, title: item.title, isOn: item.checked, options: [], center: center)
        }
    }

    /// Runs in the page: clickable things in view (by role, or a pointer cursor: sites build buttons
    /// out of anything), then the visible text, top to bottom. One line: it goes inside AppleScript.
    static let script = [
        "(function(){var W=innerWidth,H=innerHeight,out=[],seen=new Set();",
        "var sel='a[href],button,select,summary,[role=button],[role=link],[role=option],[role=tab],[role=menuitem],[role=gridcell],",
        "[role=checkbox],[role=radio],[role=switch],[role=combobox],[onclick],input[type=checkbox],input[type=radio],",
        "input[type=submit],input[type=button]';",
        "function inView(r){return r.width>=4&&r.height>=4&&r.bottom>0&&r.right>0&&r.top<H&&r.left<W;}",
        "function shown(e){var s=getComputedStyle(e);return s.visibility!=='hidden'&&s.display!=='none'&&parseFloat(s.opacity)>0.05;}",
        "function under(e){for(var p=e.parentElement,i=0;p&&i<8;p=p.parentElement,i++){if(seen.has(p))return true;}return false;}",
        "function name(e){var t=e.getAttribute('aria-label')||'';if(!t&&e.labels&&e.labels.length)t=e.labels[0].innerText;",
        "var box=e.type==='checkbox'||e.type==='radio';if(!t)t=e.innerText||(box?'':e.value)||e.title||'';",
        "if(!t){var i=e.querySelector&&e.querySelector('img[alt]');if(i)t=i.alt;}return String(t).replace(/\\s+/g,' ').trim().slice(0,80);}",
        "function kind(e){var r=(e.getAttribute('role')||'').toLowerCase(),n=e.tagName.toLowerCase();",
        "if(r==='gridcell')return 'day';if(r==='menuitem')return 'option';if(r)return r;if(n==='a')return 'link';",
        "if(n==='select')return 'pop-up';if(n==='input'&&(e.type==='checkbox'||e.type==='radio'))return e.type;return 'button';}",
        "function add(e){if(seen.has(e)||under(e))return;var r=e.getBoundingClientRect();if(!inView(r)||!shown(e))return;",
        "var t=name(e);if(!t)return;seen.add(e);var c=null;",
        "if(e.type==='checkbox'||e.type==='radio')c=e.checked;else if(e.hasAttribute('aria-checked'))c=e.getAttribute('aria-checked')==='true';",
        "else if(e.hasAttribute('aria-selected'))c=e.getAttribute('aria-selected')==='true';",
        "out.push({k:kind(e),t:t,x:r.left,y:r.top,w:r.width,h:r.height,c:c});}",
        "document.querySelectorAll(sel).forEach(add);",
        "var all=document.body?document.body.getElementsByTagName('*'):[];",
        "for(var i=0;i<all.length&&out.length<300;i++){var e=all[i];if(seen.has(e))continue;var r=e.getBoundingClientRect();",
        "if(!inView(r))continue;if(getComputedStyle(e).cursor!=='pointer')continue;",
        "var p=e.parentElement;if(p&&getComputedStyle(p).cursor==='pointer')continue;add(e);}",
        "out.sort(function(a,b){return Math.abs(a.y-b.y)>6?a.y-b.y:a.x-b.x;});",
        "var txt='',last=null,rg=document.createRange(),n;",
        "var tw=document.createTreeWalker(document.body||document.documentElement,NodeFilter.SHOW_TEXT);",
        "while((n=tw.nextNode())&&txt.length<3000){var v=n.nodeValue.replace(/\\s+/g,' ').trim();if(!v)continue;",
        "var pe=n.parentElement;if(!pe||/^(SCRIPT|STYLE|NOSCRIPT)$/.test(pe.tagName))continue;",
        "rg.selectNodeContents(n);var b=rg.getBoundingClientRect();if(b.width<1||b.bottom<0||b.top>H||b.right<0||b.left>W)continue;",
        "txt+=(last!==null&&Math.abs(b.top-last)>4?'\\n':(txt?' ':''))+v;last=b.top;}",
        "return JSON.stringify({w:W,h:H,items:out.slice(0,120),text:txt});})()"
    ].joined()
}

/// Asks Safari or a Chrome-family browser to run `BrowserPage.script` in the front tab.
/// The user turns this on once ("Allow JavaScript from Apple Events"); until then Bibbles
/// works from the screenshot and Accessibility as before.
@MainActor
enum BrowserPageReader {
    enum Outcome {
        case page(BrowserPage, webArea: CGRect)
        /// The browser said no: the setting is off. `howTo` says where to turn it on.
        case notAllowed(howTo: String)
        case unavailable
    }

    static let safariIDs: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    static let chromiumIDs: Set<String> = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi",
                                           "company.thebrowser.Browser"]

    static func read(_ app: NSRunningApplication) -> Outcome {
        guard let id = app.bundleIdentifier, safariIDs.contains(id) || chromiumIDs.contains(id),
              let webArea = webAreaFrame(of: app) else { return .unavailable }
        let js = ScreenExecutor.appleScriptString(BrowserPage.script)
        let command = safariIDs.contains(id)
            ? "do JavaScript \"\(js)\" in current tab of front window"
            : "execute active tab of front window javascript \"\(js)\""
        let source = "with timeout of 4 seconds\ntell application id \"\(id)\" to \(command)\nend timeout"
        guard let script = NSAppleScript(source: source) else { return .unavailable }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let message = (error[NSAppleScript.errorMessage] as? String ?? "").lowercased()
            if message.contains("javascript"), message.contains("allow") || message.contains("turned off") {
                return .notAllowed(howTo: safariIDs.contains(id)
                    ? "in Safari: Settings → Advanced → turn on “Show features for web developers”, then Develop menu → “Allow JavaScript from Apple Events”"
                    : "in \(app.localizedName ?? "the browser"): View → Developer → “Allow JavaScript from Apple Events”")
            }
            return .unavailable
        }
        guard let json = result.stringValue, let page = BrowserPage.parse(json) else { return .unavailable }
        return .page(page, webArea: webArea)
    }

    /// Where the page itself is shown (the largest web area of the front window), top-left origin.
    static func webAreaFrame(of app: NSRunningApplication) -> CGRect? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        guard let window = ScreenAX.element(appElement, kAXFocusedWindowAttribute) else { return nil }
        var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
        var best: CGRect?
        var visited = 0
        while !queue.isEmpty, visited < 800 {
            let (element, depth) = queue.removeFirst()
            visited += 1
            if ScreenAX.string(element, kAXRoleAttribute as String) == "AXWebArea" {
                if let frame = ScreenAX.frame(of: element), frame.width * frame.height > (best.map { $0.width * $0.height } ?? 0) {
                    best = frame
                }
                continue
            }
            if depth < 14 { queue += ScreenAX.children(element).map { ($0, depth + 1) } }
        }
        return best
    }
}

/// The page read through Accessibility, the way screen readers (and apps like it) read it:
/// no browser setting to turn on, no "control Safari" prompt. Links, buttons, boxes and
/// the visible text, each with its place on screen. Used first; the browser's own
/// JavaScript reading only when a user happens to have it on and this finds little.
@MainActor
enum BrowserPageAX {
    static let roles: [String: String] = [
        "AXLink": "link", "AXButton": "button", "AXMenuButton": "button", "AXDisclosureTriangle": "button",
        "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXPopUpButton": "pop-up", "AXComboBox": "combobox",
        "AXTab": "tab", "AXMenuItem": "option", "AXSwitch": "switch"
    ]

    /// nil when there's no web area, or nothing could be read from it.
    static func read(_ app: NSRunningApplication) -> (page: BrowserPage, webArea: CGRect)? {
        ScreenWebElements.clear()
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = ScreenAX.element(appElement, kAXFocusedWindowAttribute),
              let found = largestWebArea(in: window) else { return nil }
        let (webArea, area) = found
        var items: [BrowserPage.Item] = []
        var words: [(rect: CGRect, text: String)] = []
        var queue: [(AXUIElement, Int)] = [(area, 0)]
        var visited = 0
        let deadline = Date().addingTimeInterval(1.5)
        let view = webArea.insetBy(dx: -1, dy: -1)
        while !queue.isEmpty, visited < 3_000, Date() < deadline {
            let (element, depth) = queue.removeFirst()
            visited += 1
            let role = ScreenAX.string(element, kAXRoleAttribute) ?? ""
            if role == "AXStaticText" {
                if let text = ScreenAX.string(element, kAXValueAttribute)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty, let rect = ScreenAX.frame(of: element), rect.width >= 1, view.intersects(rect) {
                    words.append((rect, String(text.prefix(300))))
                }
                continue
            }
            if var kind = roles[role], items.count < 300,
               let rect = ScreenAX.frame(of: element), rect.width >= 4, rect.height >= 4, view.contains(CGPoint(x: rect.midX, y: rect.midY)) {
                let subrole = ScreenAX.string(element, kAXSubroleAttribute) ?? ""
                if subrole == "AXTabButton" { kind = "tab" }
                let title = ScreenAX.title(element).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                if !title.isEmpty {
                    var checked: Bool?
                    if kind == "checkbox" || kind == "radio" || kind == "switch" || kind == "tab" {
                        checked = (ScreenAX.value(element, kAXValueAttribute) as? NSNumber).map { $0.intValue != 0 }
                    }
                    items.append(BrowserPage.Item(kind: kind, title: String(title.prefix(80)),
                                                  rect: rect.offsetBy(dx: -webArea.minX, dy: -webArea.minY), checked: checked))
                    ScreenWebElements.remember(element, title: String(title.prefix(80)), at: CGPoint(x: rect.midX, y: rect.midY))
                }
            }
            if depth < 60 { queue += ScreenAX.children(element).map { ($0, depth + 1) } }
        }
        items.sort { abs($0.rect.minY - $1.rect.minY) > 6 ? $0.rect.minY < $1.rect.minY : $0.rect.minX < $1.rect.minX }
        words.sort { abs($0.rect.minY - $1.rect.minY) > 4 ? $0.rect.minY < $1.rect.minY : $0.rect.minX < $1.rect.minX }
        var text = ""
        var lastTop: CGFloat?
        for word in words where text.count < BrowserPage.maxText {
            if let lastTop { text += abs(word.rect.minY - lastTop) > 4 ? "\n" : " " }
            text += word.text
            lastTop = word.rect.minY
        }
        guard !items.isEmpty || !text.isEmpty else { return nil }
        let page = BrowserPage(viewport: webArea.size, items: Array(items.prefix(BrowserPage.maxItems)),
                               text: String(text.prefix(BrowserPage.maxText)))
        return (page, webArea)
    }

    /// Enough to work from: the JavaScript reading isn't needed.
    static func isUseful(_ page: BrowserPage) -> Bool { page.items.count >= 5 || page.text.count >= 200 }

    private static func largestWebArea(in window: AXUIElement) -> (CGRect, AXUIElement)? {
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var best: (CGRect, AXUIElement)?
        var visited = 0
        while !queue.isEmpty, visited < 800 {
            let (element, depth) = queue.removeFirst()
            visited += 1
            if ScreenAX.string(element, kAXRoleAttribute) == "AXWebArea" {
                if let frame = ScreenAX.frame(of: element), frame.width * frame.height > (best.map { $0.0.width * $0.0.height } ?? 0) {
                    best = (frame, element)
                }
                continue
            }
            if depth < 14 { queue += ScreenAX.children(element).map { ($0, depth + 1) } }
        }
        return best
    }
}

/// The page items Accessibility found on the last look, by where they were. A click
/// planned at one of those spots goes to the item itself: scrolled into view and
/// clicked where it is now (the page may have moved), or pressed directly when
/// something covers it (a banner, a pop-up). Never a stale spot on the screenshot.
@MainActor
enum ScreenWebElements {
    private static var items: [String: (element: AXUIElement, title: String)] = [:]

    static func key(_ point: CGPoint) -> String { "\(Int(point.x.rounded())),\(Int(point.y.rounded()))" }

    static func clear() { items = [:] }

    static func remember(_ element: AXUIElement, title: String, at point: CGPoint) {
        guard items.count < 400 else { return }
        items[key(point)] = (element, title)
    }

    /// The item planned at this spot (within a point either way).
    static func item(at point: CGPoint) -> (element: AXUIElement, title: String)? {
        for dx in -1...1 {
            for dy in -1...1 {
                if let found = items[key(CGPoint(x: point.x + CGFloat(dx), y: point.y + CGFloat(dy)))] { return found }
            }
        }
        return nil
    }

    /// The element (or something inside it) is what a click at `point` would hit.
    static func isOnTop(_ element: AXUIElement, at point: CGPoint) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              var current = hit else { return false }
        for _ in 0..<6 {
            if CFEqual(current, element) { return true }
            guard let parent = ScreenAX.element(current, kAXParentAttribute) else { return false }
            current = parent
        }
        return false
    }

    /// As good as on top, for apps whose hit test doesn't name exactly this element: what is hit lies wholly inside it (the
    /// name or icon in a row), or holds it (the list, the window) at a place that isn't scrolled out of view.
    static func isAsGoodAsOnTop(_ element: AXUIElement, at point: CGPoint) -> Bool {
        var found: AXUIElement?, owner: pid_t = 0, hitOwner: pid_t = 0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found) == .success,
              let hit = found, AXUIElementGetPid(element, &owner) == .success, AXUIElementGetPid(hit, &hitOwner) == .success,
              owner == hitOwner, let frame = ScreenAX.frame(of: element) else { return false }
        if let inner = ScreenAX.frame(of: hit), frame.insetBy(dx: -2, dy: -2).contains(inner) {
            // A small button of its own on it (the cross on a tab) is something else.
            let role = ScreenAX.string(hit, kAXRoleAttribute) ?? ""
            return ["AXStaticText", "AXImage", "AXTextField", "AXCell", "AXGroup", "AXUnknown"].contains(role)
                || ScreenAX.title(hit) == ScreenAX.title(element)
        }
        var holder = ScreenAX.element(element, kAXParentAttribute)
        for _ in 0..<12 {
            guard let current = holder else { return false }
            let role = ScreenAX.string(current, kAXRoleAttribute) ?? ""
            if role == "AXApplication" { return false }
            if ["AXScrollArea", "AXSheet", "AXWindow"].contains(role), ScreenAX.frame(of: current)?.contains(point) != true { return false }
            if CFEqual(current, hit) { return true }
            holder = ScreenAX.element(current, kAXParentAttribute)
        }
        return false
    }
}

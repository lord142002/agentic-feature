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
    static let chromiumIDs: Set<String> = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "com.vivaldi.Vivaldi"]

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

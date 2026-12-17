import AppKit
import SwiftUI

/// A native editor keeps selection, keyboard navigation and IME on macOS.
struct CodingSourceEditor: NSViewRepresentable {
    @Binding var text: String
    let filename: String
    let onSave: () -> Void
    let onRun: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, filename: filename) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let view = SourceTextView(frame: .zero)
        view.onSave = onSave
        view.onRun = onRun
        scroll.documentView = view
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = view.maxSize
        view.textContainer?.widthTracksTextView = false
        view.textContainerInset = NSSize(width: 11, height: 12)
        view.insertionPointColor = Coordinator.caret
        view.selectedTextAttributes = [.backgroundColor: Coordinator.selection]
        view.setAccessibilityLabel("Source for \(filename)")
        view.typingAttributes = context.coordinator.baseAttributes
        view.string = text
        view.delegate = context.coordinator

        let ruler = LineNumbers(scrollView: scroll, orientation: .verticalRuler)
        ruler.clientView = view
        ruler.ruleThickness = 43
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        context.coordinator.ruler = ruler
        context.coordinator.updatePresentation(view, immediate: true)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let view = scroll.documentView as? SourceTextView else { return }
        view.onSave = onSave
        view.onRun = onRun
        guard !view.hasMarkedText(), !view.string.utf8.elementsEqual(text.utf8) else { return }
        let oldSelection = view.selectedRange()
        context.coordinator.syncing = true
        view.string = text
        let length = (text as NSString).length
        let location = min(oldSelection.location, length)
        view.setSelectedRange(NSRange(location: location, length: min(oldSelection.length, length - location)))
        context.coordinator.syncing = false
        context.coordinator.updatePresentation(view, immediate: true)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        static let caret = NSColor(srgbRed: 0.77, green: 0.72, blue: 1, alpha: 1)
        static let selection = NSColor(srgbRed: 0.24, green: 0.22, blue: 0.42, alpha: 1)
        private static let ink = NSColor(srgbRed: 0.88, green: 0.88, blue: 0.95, alpha: 1)
        private static let type = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        private static let paragraph: NSParagraphStyle = {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 3
            style.defaultTabInterval = 28
            return style
        }()

        var text: Binding<String>
        var syncing = false
        fileprivate weak var ruler: LineNumbers?
        private let mode: String
        private var highlight: Task<Void, Never>?

        var baseAttributes: [NSAttributedString.Key: Any] {
            [.font: Self.type, .foregroundColor: Self.ink, .paragraphStyle: Self.paragraph]
        }

        init(text: Binding<String>, filename: String) {
            self.text = text
            mode = (filename as NSString).pathExtension.lowercased()
        }

        func textDidChange(_ notification: Notification) {
            guard !syncing, let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            text.wrappedValue = view.string
            updatePresentation(view, immediate: false)
        }

        func updatePresentation(_ view: NSTextView, immediate: Bool) {
            ruler?.updateLines(view.string)
            highlight?.cancel()
            if immediate {
                color(view)
            } else {
                highlight = Task { @MainActor [weak self, weak view] in
                    do { try await Task.sleep(nanoseconds: 85_000_000) } catch { return }
                    guard let view, !view.hasMarkedText() else { return }
                    self?.color(view)
                }
            }
        }

        private func color(_ view: NSTextView) {
            guard let storage = view.textStorage else { return }
            let source = storage.string
            let range = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.setAttributes(baseAttributes, range: range)
            if range.length <= 64 * 1024 {
                let spans = mode == "html" ? Self.html : mode == "css" ? Self.css : Self.script
                for (pattern, color) in spans {
                    pattern.enumerateMatches(in: source, range: range) { match, _, _ in
                        if let match { storage.addAttribute(.foregroundColor, value: color, range: match.range) }
                    }
                }
            }
            storage.endEditing()
            view.typingAttributes = baseAttributes
            ruler?.needsDisplay = true
        }

        private typealias Span = (NSRegularExpression, NSColor)
        private static let keyword = NSColor(srgbRed: 0.76, green: 0.65, blue: 1, alpha: 1)
        private static let literal = NSColor(srgbRed: 0.64, green: 0.83, blue: 1, alpha: 1)
        private static let string = NSColor(srgbRed: 0.57, green: 0.84, blue: 0.72, alpha: 1)
        private static let comment = NSColor(srgbRed: 0.52, green: 0.55, blue: 0.66, alpha: 1)

        private static func spans(_ patterns: [(String, NSColor)]) -> [Span] {
            patterns.compactMap { pattern, color in
                (try? NSRegularExpression(pattern: pattern)).map { ($0, color) }
            }
        }

        private static let quoted = #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"#
        private static let script = spans([
            (#"\b(?:async|await|break|case|class|const|continue|default|else|export|extends|for|from|function|if|import|interface|let|new|private|public|return|switch|throw|try|type|var|while)\b"#, keyword),
            (#"\b(?:true|false|null|undefined|string|number|boolean|void|\d+(?:\.\d+)?)\b"#, literal),
            (quoted + #"|`[^`]*`"#, string),
            (#"(?m)^\s*//[^\n]*|/\*[\s\S]*?\*/"#, comment)
        ])
        private static let css = spans([
            (#"[\w-]+(?=\s*:)"#, literal), (#"#[0-9a-fA-F]{3,8}\b|\b\d+(?:\.\d+)?[a-zA-Z%]*"#, keyword),
            (quoted, string), (#"/\*[\s\S]*?\*/"#, comment)
        ])
        private static let html = spans([
            (#"</?[a-zA-Z][\w:-]*|/?>"#, keyword), (#"[\w:-]+(?=\s*=)"#, literal),
            (quoted, string), (#"<!--[\s\S]*?-->"#, comment)
        ])
    }
}

/// Bibbles is a menu bar app, so the source editor supplies these editing
/// equivalents directly when the window has no standard Edit menu.
private final class SourceTextView: NSTextView {
    var onSave: (() -> Void)?
    var onRun: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, performEditingShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !performEditingShortcut(event) { super.keyDown(with: event) }
    }

    private func performEditingShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard flags == .command || flags == [.command, .shift],
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if key == "r", flags == [.command, .shift], let onRun {
            onRun()
            return true
        }
        if key == "z" {
            if flags.contains(.shift) { undoManager?.redo() }
            else { undoManager?.undo() }
            return true
        }
        guard flags == .command else { return false }
        switch key {
        case "a": selectAll(nil)
        case "c": copy(nil)
        case "s": onSave?()
        case "v": pasteAsPlainText(nil)
        case "x": cut(nil)
        default: return false
        }
        return true
    }
}

private final class LineNumbers: NSRulerView {
    private var starts = [0]
    private let attributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.52, green: 0.54, blue: 0.64, alpha: 1)
    ]

    func updateLines(_ text: String) {
        starts = [0]
        var previousCR = false
        for (index, unit) in text.utf16.enumerated() {
            if unit == 13 || unit == 10 || unit == 0x2028 || unit == 0x2029 {
                if previousCR, unit == 10 { starts[starts.count - 1] = index + 1 }
                else { starts.append(index + 1) }
            }
            previousCR = unit == 13
        }
        ruleThickness = max(43, CGFloat(String(starts.count).count) * 8 + 17)
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let view = clientView as? NSTextView, let layout = view.layoutManager,
              let container = view.textContainer else { return }
        let origin = view.textContainerOrigin
        let visible = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let range = layout.glyphRange(forBoundingRect: visible, in: container)
        layout.enumerateLineFragments(forGlyphRange: range) { lineRect, _, _, glyphs, _ in
            let index = layout.characterIndexForGlyph(at: glyphs.location)
            guard let row = self.row(startingAt: index) else { return }
            self.draw(row, at: lineRect, in: view)
        }
        if let extra = layout.extraLineFragmentTextContainer, extra === container,
           layout.extraLineFragmentRect.intersects(visible) {
            draw(starts.count, at: layout.extraLineFragmentRect, in: view)
        }
    }

    private func row(startingAt index: Int) -> Int? {
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < index { low = middle + 1 } else { high = middle }
        }
        return low < starts.count && starts[low] == index ? low + 1 : nil
    }

    private func draw(_ row: Int, at rect: NSRect, in view: NSTextView) {
        let position = convert(NSPoint(x: 0, y: rect.minY + view.textContainerOrigin.y), from: view)
        let value = NSAttributedString(string: String(row), attributes: attributes)
        value.draw(at: NSPoint(x: ruleThickness - value.size().width - 7, y: position.y + 1))
    }
}

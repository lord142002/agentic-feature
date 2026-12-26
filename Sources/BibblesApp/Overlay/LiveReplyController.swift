#if BIBBLES_WEBRTC && BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import SwiftUI

@MainActor
final class LiveReplyController {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private var dismissal: Task<Void, Never>?
    private let hosting = NSHostingView(rootView: LiveReplyCard(message: ""))

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = hosting
    }

    func show(_ message: String) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let cursor = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        hosting.rootView = LiveReplyCard(message: text)
        let size = hosting.fittingSize
        let gap: CGFloat = 22
        let x = cursor.x + gap + size.width <= bounds.maxX ? cursor.x + gap : cursor.x - gap - size.width
        let y = cursor.y - gap - size.height >= bounds.minY ? cursor.y - gap - size.height : cursor.y + gap
        panel.setFrame(CGRect(x: min(max(x, bounds.minX), max(bounds.minX, bounds.maxX - size.width)),
                              y: min(max(y, bounds.minY), max(bounds.minY, bounds.maxY - size.height)),
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        dismissal?.cancel()
        let readingTime = min(45.0, max(6.0, Double(text.count) / 16))
        dismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(readingTime))
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }

    func hide() {
        dismissal?.cancel()
        panel.orderOut(nil)
    }
}

private struct LiveReplyCard: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 15, weight: .medium, design: .rounded))
            .foregroundStyle(Color(red: 0.22, green: 0.16, blue: 0.21))
            .lineSpacing(4)
            .lineLimit(7)
            .truncationMode(.head)
            .frame(width: 290, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(15)
            .background(
                LinearGradient(colors: [Color(red: 1, green: 0.99, blue: 0.97), Color(red: 1, green: 0.91, blue: 0.94)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 17)
            )
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white, lineWidth: 1))
    }
}
#endif

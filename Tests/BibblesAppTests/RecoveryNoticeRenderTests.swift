import AppKit
import SwiftUI
import XCTest
@testable import BibblesApp

/// Offscreen, synthetic-only visual harness; never opens an app or captures the desktop.
@MainActor
final class RecoveryNoticeRenderTests: XCTestCase {
    func testRecoveryNoticesRenderInBothAppearances() throws {
        for dark in [false, true] {
            let content = VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Bibbles").font(.system(size: 19, weight: .semibold))
                    Spacer()
                    Text("Recovery, without the noise").font(.system(size: 11)).foregroundStyle(.secondary)
                }.padding(.bottom, 4)
                RecoveryNotice(issue: .present(URLError(.notConnectedToInternet)), canRetry: true, onAction: { _ in })
                RecoveryNotice(issue: .present(WorkerError.signInRequired), onAction: { _ in })
                RecoveryNotice(issue: .present(WorkerError.incompleteResponse), canRetry: true, onAction: { _ in })
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your saved text").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Text("Start with the simplest reliable path, then build on what works.").font(.system(size: 13))
                }.padding(.horizontal, 12)
                RecoveryNotice(issue: .stopped)
                Text("Nothing is retried automatically.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(24).frame(width: 510)
            .background(dark ? Color(red: 0.11, green: 0.12, blue: 0.13) : Color(red: 0.98, green: 0.98, blue: 0.98))
            .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: content)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let size = host.fittingSize
            XCTAssertGreaterThan(size.height, 300)
            XCTAssertLessThan(size.height, 900, "Bounded copy must fit a compact recovery surface")
            host.setFrameSize(size)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            defer { window.close() }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(data.count, 1000)
            let name = dark ? "dark" : "light"
            try data.write(to: URL(fileURLWithPath: "/private/tmp/BibblesRecoveryPreview-\(name).png"))
        }
    }
}

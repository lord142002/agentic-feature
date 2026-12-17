#!/bin/bash
# Regenerate the contact sheet locally with AppKit. No app launch, capture or API calls.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/assets .build/companion-module-cache

# Include the production view, layout and its two small dependencies without
# building the rest of the app or initializing any of its input services.
{
    cat Sources/BibblesApp/Overlay/LiveCompanion{,Art}.swift
    echo 'enum CursorMotion {'
    grep 'static func progress(' Sources/BibblesApp/Agents/AgentCursor.swift
    echo '}'
    sed -n '/^enum BibblesCursor {/,$p' Sources/BibblesApp/Overlay/DesktopActionMarker.swift
    cat <<'SWIFT'
let samples: [(LiveCompanion.Phase, String, String, String)] = [
    (.idle,      "",                     "Idle",      "Follows your pointer"),
    (.listening, "",                     "Listening", "Rings respond to your voice"),
    (.thinking,  "Thinking",             "Thinking",  "Shimmers while planning"),
    (.working,   "Working",              "Working",   "Moves to the verified target"),
    (.paused,    "Waiting for approval", "Paused",    "Waits for your decision"),
    (.failed,    "The window moved.",    "Error",     "Shakes once and explains why"),
    (.done,      "Done",                 "Done",      "Marks the result with a check"),
    (.preview,   "Dry run · Next",       "Dry run",   "Shows the target without clicking")
]
let width = 1184, height = 580
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2 * width, pixelsHigh: 2 * height,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = NSSize(width: width, height: height)
let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = graphics
let context = graphics.cgContext
context.scaleBy(x: 2 / context.ctm.a, y: 2 / context.ctm.d)

func rgb(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}
func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight,
          _ color: NSColor, centered: Bool = false) {
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
    let dimensions = (value as NSString).size(withAttributes: attrs)
    let origin = CGPoint(x: centered ? x - dimensions.width / 2 : x, y: y - dimensions.height / 2)
    (value as NSString).draw(at: origin, withAttributes: attrs)
}
let white = rgb(0xf7f5ff), muted = rgb(0xbeb7cd)
let full = CGRect(x: 0, y: 0, width: width, height: height)
rgb(0x100d17).setFill()
NSBezierPath(rect: full).fill()
let brand = NSImage(contentsOfFile: "Resources/Bibbles.iconset/icon_128x128.png")!
brand.draw(in: CGRect(x: 33, y: 505, width: 45, height: 45))
text("Bibbles Live", 89, 528, 27, .semibold, white)
text("Companion states", 254, 528, 27, .regular, BibblesCursor.accent)
let key = NSBezierPath(roundedRect: CGRect(x: 977, y: 515, width: 39, height: 24), xRadius: 6, yRadius: 6)
rgb(0x282136).setFill()
key.fill()
rgb(0x574b70).setStroke()
key.stroke()
text("Esc", 996.5, 527, 12, .medium, white, centered: true)
text("Stop a running task", 1024, 527, 13, .medium, muted)

let art = CompanionArt()
for (index, item) in samples.enumerated() {
    let (state, message, name, caption) = item
    let rect = CGRect(x: 36 + 281 * (index % 4), y: 261 - 225 * (index / 4), width: 269, height: 213)
    let surface = NSBezierPath(roundedRect: rect, xRadius: 18, yRadius: 18)
    NSGradient(starting: rgb(0x241f30), ending: rgb(0x1b1724))?.draw(in: surface, angle: -90)
    rgb(0x3a324a).setStroke()
    surface.stroke()
    text(name, rect.midX, rect.minY + 56, 18, .semibold, white, centered: true)
    text(caption, rect.midX, rect.minY + 30, 13, .regular, muted, centered: true)
    art.phase = state
    art.text = message
    art.voice = 0.78
    art.elapsed = 0.67
    let center = CGPoint(x: rect.midX, y: rect.minY + 143)
    let local = CGRect(x: -260, y: -150, width: 520, height: 300)
    graphics.saveGraphicsState()
    context.translateBy(x: center.x, y: center.y)
    context.scaleBy(x: 1.25, y: 1.25)
    var anchor = CGPoint(x: 0, y: state.hasTarget ? -18 : 0)
    if state == .idle {
        let pointer = CGPoint(x: -14, y: 14)
        // NSCursor.arrow can have an empty image outside an app's window server.
        let pointerShape = NSBezierPath()
        pointerShape.move(to: pointer)
        for (dx, dy) in [(0.0, 16.5), (4.0, 12.7), (7.1, 19.0),
                         (10.0, 17.6), (7.1, 11.5), (12.7, 11.5)] {
            pointerShape.line(to: CGPoint(x: pointer.x + dx, y: pointer.y - dy))
        }
        pointerShape.close()
        pointerShape.lineJoinStyle = .round
        pointerShape.lineWidth = 1.2
        NSColor.black.setFill()
        pointerShape.fill()
        white.setStroke()
        pointerShape.stroke()
        anchor = LiveCompanionLayout.rest(near: pointer, in: local)
    }
    let layout = LiveCompanionLayout(point: anchor, screen: local, width: art.textWidth, targeted: state.hasTarget)
    art.layoutInfo = layout
    context.translateBy(x: layout.frame.minX, y: layout.frame.minY)
    art.draw(CGRect(origin: .zero, size: layout.frame.size))
    graphics.restoreGraphicsState()
}
let output = URL(fileURLWithPath: "docs/assets/bibbles-companion-states.png")
try bitmap.representation(using: .png, properties: [:])!.write(to: output, options: .atomic)
print(output.path)
SWIFT
} | xcrun swift -D BIBBLES_DEVELOPER -module-cache-path .build/companion-module-cache -

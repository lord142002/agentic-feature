#!/bin/bash
# Render the real Agent and Live views offscreen with synthetic session data.
# No permission requests, window captures, input events or model calls.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/companion-module-cache docs/assets
{
    cat Sources/BibblesApp/Overlay/AgentAppearance.swift
    sed -n '/^enum BibblesBrandIcon/,$p' Sources/BibblesApp/Overlay/BibblesBrand.swift |
        sed 's/Bundle.main.url(forResource: "BrandMark", withExtension: "png")/Optional(URL(fileURLWithPath:"Resources\/BrandMark.png"))/'
    sed -n '/^enum WindowReview:/,/^    var instruction: String {/p' Sources/BibblesApp/Agents/ScreenDecider.swift | sed '$d'
    echo '}'
    cat <<'SWIFT'
import AppKit
enum AgentPanelController { static let width: CGFloat = 440, maxHeight: CGFloat = 560 }
enum Diagnostics { static func log(_ scope: String, _ data:[String:Bool]) {} }
final class VoiceActivityMeter: ObservableObject { let bars: [CGFloat] = [0.42, 0.9, 0.83, 0.52] }
final class RealtimeSession: ObservableObject {
    enum Phase { case idle, connecting, listening, draining }
    var phase = Phase.idle
    var active: Bool { phase != .idle }
    var deviceVoiceOnly = false, useBuiltInMicrophone = false, quickScrollEnabled = false
    var voiceDetected = true, quickReady = false, microphoneQuiet = false, localOnly = false, connected = true
    var privacyStatus: String?
    var status = "", targetName = "Safari", words = "", draft = ""
    let meter = VoiceActivityMeter()
    func feedbackPresented() {}
    func start(dryRun: Bool) {}
    func cancel() {}
    func finish() {}
    func clear() {}
}
SWIFT
    sed -n '/^private struct AgentCardChrome/,/^\/\/\/ A button like Bibbles/p' Sources/BibblesApp/Overlay/AgentPanelController.swift |
        sed 's/let elapsed = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4)/let elapsed = 0.7/'
    cat <<'SWIFT'
@MainActor func makePanel(_ scheme: ColorScheme, voice: Bool, mode: AgentTaskEntry.Mode = .act) -> NSImage {
    let entry = AgentTaskEntry()
    entry.mode = mode
    if voice {
        entry.realtime.phase = .listening
        entry.realtime.words = "Find the export settings and show me where to change the format."
        entry.realtime.status = "OpenRouter connected"
    }
    let host = NSHostingView(rootView: AgentIdleCardView(entry: entry, onClose: {}).environment(\.colorScheme, scheme))
    host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    for _ in 0..<5 {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.035))
        host.frame = NSRect(origin:.zero, size:host.fittingSize)
    }
    let size = host.bounds.size
    print("Scheme \(scheme) live \(voice) mode \(mode) \(size)")
    precondition(size.width == 440 && size.height >= (voice ? 300 : 258) && size.height <= 320)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width*2), pixelsHigh: Int(size.height*2),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0)!
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    let image = NSImage(size:size)
    image.addRepresentation(rep)
    return image
}
// A long result must scroll independently of the next task. The editor
// and live controls keep their identity if the transcript changes length.
@MainActor func checkHeight(voice: Bool, mode: AgentTaskEntry.Mode) {
    let entry = AgentTaskEntry()
    entry.mode = mode
    let live = entry.realtime
    live.deviceVoiceOnly = true
    live.quickScrollEnabled = mode == .act
    live.phase = voice ? .listening : .idle
    live.words = voice ? String(repeating: "An extended spoken request for several actions. ", count: 12) : ""
    live.status = "No speech detected. Check your microphone in Live settings."
    let view = AgentCardChrome(chip:"Screen", closeLabel:"Close", onClose:{}, nextTask:entry) {
        Text(String(repeating: "Long read-only result. ", count:140))
    }
    let host = NSHostingView(rootView:view)
    let size = host.fittingSize
    print("Long result, voice \(voice), mode \(mode), size \(size)")
    precondition(size.width == 440 && size.height <= 560 && size.height > 300)
}
MainActor.assumeIsolated {
    checkHeight(voice:false, mode:.teach)
    checkHeight(voice:false, mode:.act)
    checkHeight(voice:true, mode:.dryRun)
}
let samples = MainActor.assumeIsolated { [makePanel(.light,voice:false), makePanel(.dark,voice:false,mode:.dryRun),
               makePanel(.light,voice:true), makePanel(.dark,voice:true)] }
let width = 996, height = 692
let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:2*width, pixelsHigh:2*height,
                              bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false,
                              colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0)!
bitmap.size = NSSize(width:width,height:height)
let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = graphics
let context = graphics.cgContext
context.scaleBy(x:2/context.ctm.a,y:2/context.ctm.d)
for i in 0...1 {
    let rect = NSRect(x:i*width/2, y:0, width:width/2, height:height)
    (i == 0 ? NSColor(srgbRed:0.875, green:0.856, blue:0.945, alpha:1)
            : NSColor(srgbRed:0.075, green:0.063, blue:0.108, alpha:1)).setFill()
    rect.fill()
}
for (index, sample) in samples.enumerated() {
    let x = CGFloat(index % 2) * CGFloat(width/2) + 29
    let y = CGFloat(index < 2 ? 514 : 184) - (sample.size.height/2).rounded()
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = CGSize(width:0, height:-6)
    shadow.shadowBlurRadius = 17
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.15)
    shadow.set()
    sample.draw(in:NSRect(origin:CGPoint(x:x,y:y),size:sample.size))
    NSGraphicsContext.restoreGraphicsState()
}
try bitmap.representation(using:.png, properties:[:])!.write(to:URL(fileURLWithPath:"docs/assets/bibbles-agent-live.png"))
SWIFT
} > .build/render-agent-panels.swift
DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} xcrun swiftc -target "$(uname -m)-apple-macosx14.2" -module-cache-path "$PWD/.build/companion-module-cache" -DBIBBLES_DEVELOPER -DBIBBLES_WEBRTC .build/render-agent-panels.swift -o .build/render-agent-panels
.build/render-agent-panels

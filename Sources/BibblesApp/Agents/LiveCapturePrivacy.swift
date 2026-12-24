#if BIBBLES_DEVELOPER && !BIBBLES_DISTRIBUTION
import AppKit
import ApplicationServices
import CoreVideo

/// One instance per selected window. Live probes run on the serial ScreenCaptureKit
/// queue. Only roles, geometry and hierarchy are requested, never field values.
final class LiveCapturePrivacy {
    enum Focus: Equatable {
        case ordinary, password, unknown
    }

    enum Mask: Equatable {
        case visible, fields([CGRect]), hidden(Focus)

        var message: String? {
            switch self {
            case .visible: return nil
            case .fields: return "Password fields hidden"
            case .hidden(.password): return "Video hidden while entering a password"
            case .hidden: return "Video hidden · Can't verify the focused field"
            }
        }
    }

    private let app: AXUIElement
    private let bounds: CGRect
    /// How long an app may take to answer. One picture can wait for a busy page to say where its password boxes are; a video can't.
    private let patience: Double
    private var cache: (window: AXUIElement, until: TimeInterval, fields: [CGRect])?
    private var blank: CVPixelBuffer?
    private var lastMessage: String?

    init(pid: pid_t, bounds: CGRect, patience: Double = 1) {
        app = AXUIElementCreateApplication(pid)
        self.bounds = bounds
        self.patience = patience
        AXUIElementSetMessagingTimeout(app, Float(0.035 * patience))
    }

    /// Nothing of the window is in the picture then: it is black.
    static func hidesAll(_ message: String?) -> Bool { message?.hasPrefix("Video hidden") == true }

    func protect(_ input: CVPixelBuffer) -> (pixels: CVPixelBuffer?, message: String?) {
        let mask: Mask
        do {
            mask = try inspect(size: Self.size(input))
        } catch {
            cache = nil
            mask = .hidden(.unknown)
        }
        if mask.message != lastMessage {
            lastMessage = mask.message
            Diagnostics.log("livePrivacy", ["state": mask.message == nil ? "visible" :
                mask == .hidden(.unknown) ? "unverified" : "protected"])
        }
        if case .hidden = mask {
            // There is no need to copy or repeatedly encode private pixels. Keep
            // sending a neutral frame so the independent voice stream can start.
            if blank.map(Self.size) != Self.size(input) {
                blank = Self.render(mask, over: input)
            }
            return (blank, mask.message)
        }
        return (Self.render(mask, over: input), mask.message)
    }

    static func classify(role: String?, subrole: String?) -> Focus {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return .password }
        guard let role, !role.isEmpty, role != "AXUnknown" else { return .unknown }
        return .ordinary
    }

    /// Prune a sensitive subtree before reading its value, labels or descendants.
    /// Most controls can't be text fields, so avoid an extra AX round trip for them.
    static func mayInspect(_ element: AXUIElement, role: String) -> Bool {
        guard classify(role: role, subrole: nil) == .ordinary else { return false }
        guard ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) else { return true }
        // Keep the caller's AX timeout and reuse the role it already read.
        return (try? classify(role: role, subrole: subrole(of: element))) == .ordinary
    }

    /// The planner also has a still-capture fallback. Protect both image paths
    /// at their common boundary and refuse planning when the image is unverified.
    @MainActor
    static func protect(_ image: CGImage, window: ScreenTaskWindow, bounds: CGRect) async throws -> CGImage {
        try Task.checkCancellation()
        guard ScreenTaskWindow.capture() == window, window.bounds() == bounds else {
            throw ScreenTaskGuideError.changedWindow
        }
        let safe = try await Task.detached(priority: .userInitiated) {
            let probe = LiveCapturePrivacy(pid: window.pid, bounds: bounds)
            let mask = try probe.inspect(size: CGSize(width: image.width, height: image.height))
            return try render(mask, over: image)
        }.value
        try Task.checkCancellation()
        guard ScreenTaskWindow.capture() == window, window.bounds() == bounds else {
            throw ScreenTaskGuideError.changedWindow
        }
        return safe
    }

    static func render(_ mask: Mask, over image: CGImage) throws -> CGImage {
        switch mask {
        case .visible: return image
        case .hidden(.password): throw InspectionError.password
        case .hidden: throw InspectionError.unknown
        case .fields(let fields):
            let canvas = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            guard !fields.isEmpty,
                  let output = CGContext(data: nil, width: image.width, height: image.height,
                                         bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw InspectionError.unknown
            }
            output.draw(image, in: canvas)
            output.setFillColor(CGColor(gray: 0, alpha: 1))
            for field in fields {
                guard AnnotationGeometry.isValid(field), canvas.contains(field), field == field.integral else {
                    throw InspectionError.unknown
                }
                // CGBitmapContext's default origin is the lower left.
                output.fill(ScreenTaskWindow.flipped(field, primaryTop: canvas.height))
            }
            guard let safe = output.makeImage() else { throw InspectionError.unknown }
            return safe
        }
    }

    /// Window-server and AX bounds are both in top-left global points. Convert to
    /// top-left BGRA pixels, expanding outwards before clipping at the window edge.
    static func plan(focus: Focus, fields: [CGRect], window: CGRect, pixels: CGSize) -> Mask {
        guard focus == .ordinary else { return .hidden(focus) }
        guard AnnotationGeometry.isValid(window), pixels.width.isFinite, pixels.height.isFinite,
              pixels.width > 0, pixels.height > 0 else { return .hidden(.unknown) }
        let sx = pixels.width / window.width, sy = pixels.height / window.height
        guard sx.isFinite, sy.isFinite,
              abs(sx - sy) * min(window.width, window.height) <= 2 else { return .hidden(.unknown) }
        var regions: [CGRect] = []
        for field in fields {
            guard AnnotationGeometry.isValid(field), field.maxX.isFinite, field.maxY.isFinite else {
                return .hidden(.unknown)
            }
            let clipped = field.insetBy(dx: -5, dy: -5).intersection(window)
            if clipped.isEmpty { continue }
            let rect = CGRect(x: (clipped.minX - window.minX) * sx, y: (clipped.minY - window.minY) * sy,
                              width: clipped.width * sx, height: clipped.height * sy)
                .integral.intersection(CGRect(origin: .zero, size: pixels))
            guard AnnotationGeometry.isValid(rect) else { return .hidden(.unknown) }
            regions.append(rect)
        }
        return regions.isEmpty ? .visible : .fields(regions)
    }

    private static func size(_ pixels: CVPixelBuffer) -> CGSize {
        CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
    }

    /// Clean frames are zero-copy. A masked image is a private, opaque BGRA copy.
    /// If allocation or locking fails, discard the frame. Never return the original.
    static func render(_ mask: Mask, over input: CVPixelBuffer) -> CVPixelBuffer? {
        guard CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_32BGRA else { return nil }
        if mask == .visible { return input }
        let width = CVPixelBufferGetWidth(input), height = CVPixelBufferGetHeight(input)
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &output) == kCVReturnSuccess,
              let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let base = CVPixelBufferGetBaseAddress(output) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(output)
        let canvas = CGRect(origin: .zero, size: size(input))
        let regions: [CGRect]
        switch mask {
        case .visible: return input
        case .hidden: regions = [canvas]
        case .fields(let fields):
            guard !fields.isEmpty, CVPixelBufferLockBaseAddress(input, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(input, .readOnly) }
            guard let source = CVPixelBufferGetBaseAddress(input) else { return nil }
            let sourceStride = CVPixelBufferGetBytesPerRow(input)
            for row in 0..<height {
                memcpy(base + row * stride, source + row * sourceStride, width * 4)
            }
            regions = fields
        }
        for rect in regions {
            guard AnnotationGeometry.isValid(rect), canvas.contains(rect), rect == rect.integral else { return nil }
            for row in Int(rect.minY)..<Int(rect.maxY) {
                let line = (base + row * stride).assumingMemoryBound(to: UInt32.self)
                (line + Int(rect.minX)).initialize(repeating: 0xff000000, count: Int(rect.width))
            }
        }
        return output
    }

    // MARK: Accessibility

    private enum InspectionError: LocalizedError {
        case unknown, password

        var errorDescription: String? {
            switch self {
            case .unknown: return "Bibbles couldn't check this window for password fields. Focus a visible control and try again."
            case .password: return "A password field is focused. Finish signing in before asking Bibbles to continue."
            }
        }
    }

    private func inspect(size: CGSize) throws -> Mask {
        guard !LiveSecurity.secureInput() else { return .hidden(.password) }
        guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), let window = FormFieldScanner.element(app, kAXFocusedWindowAttribute) else {
            throw InspectionError.unknown
        }
        AXUIElementSetMessagingTimeout(window, Float(0.035 * patience))
        if let title = FormFieldScanner.string(window, kAXTitleAttribute), LiveSecurity.sensitiveTitle(title) {
            return .hidden(.password)
        }
        guard let frame = ScreenControlAnchor.frame(of: window),
              abs(bounds.minX - frame.minX) <= 1, abs(bounds.minY - frame.minY) <= 1,
              abs(bounds.maxX - frame.maxX) <= 1, abs(bounds.maxY - frame.maxY) <= 1 else {
            throw InspectionError.unknown
        }
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
        var pageFields: [CGRect] = []
        if status == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let node = unsafeBitCast(focused, to: AXUIElement.self)
            let (role, focus) = try Self.kind(node, patience: patience)
            if focus != .ordinary {
                cache = nil
                return .hidden(focus)
            }
            if role == "AXWebArea" {
                // Browsers sometimes report the page itself as the focused field.
                // Check its inputs afresh on each new frame. Never infer that an
                // inaccessible, empty or partially checked page is safe.
                pageFields = try Self.scan(node, requirePage: true, patience: patience)
            }
        } else if status != .noValue {
            throw InspectionError.unknown
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let cache, now < cache.until, CFEqual(cache.window, window) {
            pageFields += cache.fields
        } else {
            // Other controls are best effort. Keep the walk bounded, local to
            // this AX window and separate from the mandatory per-frame focus check.
            let fields = try Self.scan(window, requirePage: false, patience: patience)
            cache = (window, now + 0.4, fields)
            pageFields += fields
        }
        return Self.plan(focus: .ordinary, fields: pageFields, window: bounds, pixels: size)
    }

    private static func kind(_ element: AXUIElement, patience: Double) throws -> (String, Focus) {
        AXUIElementSetMessagingTimeout(element, Float(0.035 * patience))
        guard let role = FormFieldScanner.string(element, kAXRoleAttribute), !role.isEmpty else {
            throw InspectionError.unknown
        }
        if role == "AXSecureTextField" { return (role, .password) }
        return (role, classify(role: role, subrole: try subrole(of: element)))
    }

    private static func subrole(of element: AXUIElement) throws -> String? {
        var raw: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &raw)
        if result == .attributeUnsupported || result == .noValue { return nil }
        guard result == .success, let name = raw as? String else { throw InspectionError.unknown }
        return name
    }

    private static func scan(_ root: AXUIElement, requirePage: Bool, patience: Double) throws -> [CGRect] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.055 * patience
        var stack = [root], fields: [CGRect] = []
        var visited = Set<AXUIElement>()
        let limit = 384
        while let element = stack.popLast() {
            if visited.count >= limit || ProcessInfo.processInfo.systemUptime >= deadline {
                if requirePage { throw InspectionError.unknown }
                break
            }
            guard visited.insert(element).inserted else { continue }
            guard let (role, type) = try? kind(element, patience: patience) else {
                if requirePage { throw InspectionError.unknown }
                continue
            }
            if type == .password {
                guard let rect = ScreenControlAnchor.frame(of: element) else { throw InspectionError.unknown }
                fields.append(rect)
                continue
            }
            if role == "AXWebArea" {
                var count: CFIndex = 0
                guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success,
                      count > 0 else { throw InspectionError.unknown }
                // A native text-field query avoids traversing long documents.
                let query: [String: Any] = ["AXSearchKey": "AXTextFieldSearchKey", "AXResultsLimit": limit,
                                            "AXDirection": "AXDirectionNext", "AXVisibleOnly": false]
                var result: CFTypeRef?
                let status = AXUIElementCopyParameterizedAttributeValue(element, "AXUIElementsForSearchPredicate" as CFString,
                                                                         query as CFDictionary, &result)
                if status == .success, let inputs = result as? [AXUIElement] {
                    guard inputs.count < limit else { throw InspectionError.unknown }
                    for input in inputs {
                        guard ProcessInfo.processInfo.systemUptime < deadline else { throw InspectionError.unknown }
                        let (_, type) = try kind(input, patience: patience)
                        if type == .unknown { throw InspectionError.unknown }
                        if type == .password {
                            guard let rect = ScreenControlAnchor.frame(of: input) else { throw InspectionError.unknown }
                            fields.append(rect)
                        }
                    }
                    continue
                }
                if requirePage && ![.parameterizedAttributeUnsupported, .attributeUnsupported, .illegalArgument, .noValue].contains(status) {
                    throw InspectionError.unknown
                }
            }
            var children: CFArray?
            let remaining = limit - visited.count - stack.count
            let status = AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0,
                                                        max(1, remaining + 1), &children)
            if status == .attributeUnsupported || status == .noValue { continue }
            guard status == .success, let nodes = children as? [AXUIElement] else {
                if requirePage { throw InspectionError.unknown }
                continue
            }
            if nodes.count > remaining && requirePage { throw InspectionError.unknown }
            stack.append(contentsOf: nodes.prefix(max(0, remaining)))
        }
        return fields
    }
}
#endif

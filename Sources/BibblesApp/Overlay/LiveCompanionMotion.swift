#if BIBBLES_DEVELOPER
import AppKit

/// Easing for the Live companion's glide.
enum CursorMotion {
    static func progress(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }
}

/// Live companion accent colour.
enum BibblesCursor {
    static var accent: NSColor { NSColor(srgbRed: 0.778, green: 0.708, blue: 1.0, alpha: 1) }
}
#endif

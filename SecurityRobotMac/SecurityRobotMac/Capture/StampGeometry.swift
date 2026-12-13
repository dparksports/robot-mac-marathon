import CoreGraphics
import Foundation

/// Burned-in timestamp geometry. Single source of truth for both the recorder
/// (`PixelBufferAnnotator`) and the verifier (`Verifier.stampCheck`).
///
/// The formulas are byte-identical to the CLI recorders
/// (`timelapse_security.swift drawTimestamp`) and to `detect_gaps.py`
/// `stamp_region()` (lines 153-169), so recordings made by this app stay
/// fully compatible with the existing Python watermark tools.
enum StampGeometry {
    /// `yyyy-MM-dd HH:mm:ss` — 19 characters, 18 visible glyphs.
    static let textLength = 19
    /// Advance width of a monospaced digit glyph relative to the font size.
    static let glyphAdvanceFraction: CGFloat = 0.62
    /// Stamp height relative to the font size.
    static let textHeightFraction: CGFloat = 1.35
    /// Ink padding around the text box, relative to the font size.
    static let padFraction: CGFloat = 0.35

    static func fontSize(forWidth width: CGFloat) -> CGFloat {
        max(16.0, width / 48.0)
    }

    static func margin(forWidth width: CGFloat) -> CGFloat {
        max(12.0, width / 48.0)
    }

    /// The stamp's expected bounding box with y measured from the top of the
    /// frame (same convention as `detect_gaps.py stamp_region`).
    static func region(width: CGFloat, height: CGFloat) -> (x0: CGFloat, y0: CGFloat, x1: CGFloat, y1: CGFloat) {
        let font = fontSize(forWidth: width)
        let margin = margin(forWidth: width)
        let pad = padFraction * font
        let textWidth = CGFloat(textLength) * glyphAdvanceFraction * font
        let textHeight = textHeightFraction * font
        return (width - margin - textWidth - pad,
                margin - pad,
                width - margin + pad,
                margin + textHeight + pad)
    }
}

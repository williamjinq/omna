import AppKit

/// Omna's mark in one color: three rings, each in front of the last. The app
/// icon (tools/icon/make_icon.py) shows the same shape in translucent acrylic.
enum RingsGlyph {
    /// Draws the mark centred in an 18 pt box, in the current graphics context.
    static func draw(in rect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let radius: CGFloat = 4.3, line: CGFloat = 1.6, gap: CGFloat = 1.1
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        for step in [-1.0, 0, 1] as [CGFloat] {
            let center = CGPoint(x: rect.midX + step * 3.7, y: rect.midY + step * 3.2)
            let ring = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            // Clear a margin first, so the ring behind stops short of this one.
            context.setBlendMode(.clear)
            context.fillEllipse(in: ring.insetBy(dx: -(line / 2 + gap), dy: -(line / 2 + gap)))
            context.setBlendMode(.normal)
            context.setStrokeColor(.black)
            context.setLineWidth(line)
            context.strokeEllipse(in: ring)
        }
        context.endTransparencyLayer()
    }

    /// Template image for the menu bar.
    static let menuBarImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            draw(in: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Omna"
        return image
    }()
}

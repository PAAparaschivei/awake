import AppKit

/// The menu bar mark is the dial in miniature: an empty ring when off, a ring with a centre when
/// on, and an arc that shortens as a timed session runs down.
enum StatusIcon {
    enum State: Hashable {
        case off, on
        /// Twenty-fourths of the four-hour face still to run, so it redraws every ten minutes.
        case timed(Int)
    }

    static func state(active: Bool, remainingSeconds: Int?) -> State {
        guard active else { return .off }
        guard let remainingSeconds else { return .on }
        return .timed(max(1, min(24, Int((Double(remainingSeconds) / 600).rounded(.up)))))
    }

    static func image(_ state: State) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let radius: CGFloat = 6.5
            func ring(from start: CGFloat, to end: CGFloat, alpha: CGFloat) {
                let path = NSBezierPath()
                // Clockwise from twelve o'clock.
                path.appendArc(withCenter: center, radius: radius, startAngle: 90 - start, endAngle: 90 - end, clockwise: true)
                path.lineWidth = 1.6
                path.lineCapStyle = .round
                NSColor.black.withAlphaComponent(alpha).setStroke()
                path.stroke()
            }
            func centre() {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: center.x - 2.6, y: center.y - 2.6, width: 5.2, height: 5.2)).fill()
            }
            switch state {
            case .off:
                ring(from: 0, to: 360, alpha: 0.85)
            case .on:
                ring(from: 0, to: 360, alpha: 1)
                centre()
            case .timed(let parts):
                ring(from: 0, to: 360, alpha: 0.3)
                ring(from: 0, to: CGFloat(parts) / 24 * 360, alpha: 1)
                centre()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Awake"
        return image
    }
}

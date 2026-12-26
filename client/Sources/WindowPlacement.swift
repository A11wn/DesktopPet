import Foundation
import CoreGraphics

enum WindowPlacement {
    /// AppKit otherwise rounds fractional window edges independently, which
    /// can lose one point of ground position on each differently sized canvas.
    static func pixelAligned(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX.rounded(), y: frame.minY.rounded(),
               width: ceil(frame.width), height: ceil(frame.height))
    }
    static func replacingCanvas(_ frame: CGRect, oldFoot: CGPoint, newSize: CGSize, newFoot: CGPoint) -> CGRect {
        CGRect(x: frame.minX + oldFoot.x - newFoot.x,
               y: frame.minY + oldFoot.y - newFoot.y,
               width: newSize.width, height: newSize.height)
    }

    /// Keep a complete pet canvas on the closest available display, including displays
    /// with negative origins and display removal. No assumption about the main screen.
    static func constrained(_ frame: CGRect, to screens: [CGRect], preferredPoint: CGPoint? = nil) -> CGRect {
        guard !screens.isEmpty else { return frame }
        // During a drag the pointer selects the display. Using the canvas center
        // would trap a pet against a seam until half its canvas crossed over.
        let center = preferredPoint ?? CGPoint(x: frame.midX, y: frame.midY)
        let screen = screens.first(where: { $0.contains(center) }) ?? screens.min {
            distance(center, to: $0) < distance(center, to: $1)
        }!
        return CGRect(x: min(max(frame.minX, screen.minX), max(screen.minX, screen.maxX - frame.width)),
                      y: min(max(frame.minY, screen.minY), max(screen.minY, screen.maxY - frame.height)),
                      width: frame.width, height: frame.height)
    }

    private static func distance(_ point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

/// A walking panel encloses the full footage on both sides of its authored foot.
/// Both orientations share a single stationary panel and screen-space ground point.
struct PetVideoGeometry {
    let nativeFrame: CGRect
    let foot: CGPoint
    let panelSize: CGSize

    init(canvas: CGSize, footOffset: CGPoint, supportsMirroring: Bool) {
        let reflectedOriginX = supportsMirroring ? 2 * footOffset.x - canvas.width : 0
        let leftPadding = max(0, -reflectedOriginX)
        nativeFrame = CGRect(origin: CGPoint(x: leftPadding, y: 0), size: canvas)
        foot = CGPoint(x: leftPadding + footOffset.x, y: footOffset.y)
        panelSize = CGSize(width: canvas.width + abs(reflectedOriginX), height: canvas.height)
    }

    func frame(mirrored: Bool) -> CGRect {
        nativeFrame.offsetBy(dx: mirrored ? 2 * (foot.x - nativeFrame.midX) : 0, dy: 0)
    }

    /// Convert a point in the scaled, unpadded footage into panel coordinates.
    func displayedPoint(_ local: CGPoint, mirrored: Bool) -> CGPoint {
        let x = nativeFrame.minX + local.x
        return CGPoint(x: mirrored ? 2 * foot.x - x : x, y: nativeFrame.minY + local.y)
    }
}

enum VideoHitGeometry {
    /// Match AVPlayerLayer.resizeAspect, including its transparent letterbox.
    static func pixel(at point: CGPoint, bounds: CGRect, width: Int, height: Int,
                      mirrored: Bool = false) -> (x: Int, y: Int)? {
        guard width > 0, height > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(bounds.width / CGFloat(width), bounds.height / CGFloat(height))
        let rect = CGRect(x: bounds.midX - CGFloat(width) * scale / 2,
                          y: bounds.midY - CGFloat(height) * scale / 2,
                          width: CGFloat(width) * scale, height: CGFloat(height) * scale)
        guard rect.contains(point) else { return nil }
        let x = min(width - 1, Int((point.x - rect.minX) / scale))
        return (mirrored ? width - 1 - x : x,
                min(height - 1, Int((rect.maxY - point.y) / scale)))
    }
}

import Foundation
import CoreGraphics

var count = 0
func check(_ condition: @autoclosure () -> Bool, _ description: String) {
    guard condition() else { fatalError("FAIL: \(description)") }
    count += 1
}
let screen = CGRect(x: 0, y: 30, width: 1000, height: 700)
check(WindowPlacement.constrained(CGRect(x: 1100, y: -100, width: 160, height: 120), to: [screen]) == CGRect(x: 840, y: 30, width: 160, height: 120), "clamp to dock and screen edges")
let left = CGRect(x: -1200, y: 0, width: 1200, height: 900)
let secondaryFrame = CGRect(x: -900, y: 200, width: 160, height: 120)
check(WindowPlacement.constrained(secondaryFrame, to: [screen, left]) == secondaryFrame, "negative display origin")
check(WindowPlacement.constrained(secondaryFrame, to: [screen]).minX == 0, "recover disconnected monitor")
check(WindowPlacement.constrained(secondaryFrame, to: []) == secondaryFrame, "temporary no-display state")
check(WindowPlacement.constrained(CGRect(x: 100, y: 100, width: 2000, height: 1000), to: [screen]).origin == screen.origin, "oversized canvas")
let above = CGRect(x: 0, y: 730, width: 1000, height: 700)
let upperFrame = CGRect(x: 200, y: 1000, width: 160, height: 120)
check(WindowPlacement.constrained(upperFrame, to: [screen, above]) == upperFrame, "vertically arranged displays")
let right = CGRect(x: 1000, y: 30, width: 1000, height: 700)
let seamFrame = CGRect(x: 890, y: 200, width: 160, height: 120)
check(WindowPlacement.constrained(seamFrame, to: [screen, right], preferredPoint: CGPoint(x: 1001, y: 250)).minX == 1000, "pointer carries pet across display seam")
check(WindowPlacement.constrained(CGRect(x: -100, y: 200, width: 160, height: 120), to: [screen, left], preferredPoint: CGPoint(x: -1, y: 250)).maxX == 0, "drag across negative display seam")
check(WindowPlacement.constrained(upperFrame, to: [screen, above], preferredPoint: CGPoint(x: 200, y: 200)).maxY <= screen.maxY, "drag back from upper monitor")
let square = CGRect(x: 0, y: 0, width: 200, height: 200)
check(VideoHitGeometry.pixel(at: CGPoint(x: 100, y: 10), bounds: square, width: 400, height: 200) == nil, "letterbox does not intercept clicks")
let centerPixel = VideoHitGeometry.pixel(at: CGPoint(x: 100, y: 100), bounds: square, width: 400, height: 200)
check(centerPixel?.x == 200 && centerPixel?.y == 100, "aspect-fit center maps to video center")
let topPixel = VideoHitGeometry.pixel(at: CGPoint(x: 0, y: 149.9), bounds: square, width: 400, height: 200)
check(topPixel?.x == 0 && topPixel?.y == 0, "AppKit bottom-up coordinates map to top-down video")
check(VideoHitGeometry.pixel(at: CGPoint(x: 201, y: 100), bounds: square, width: 400, height: 200) == nil, "outside canvas passes through")
check(VideoHitGeometry.pixel(at: .zero, bounds: .zero, width: 400, height: 200) == nil, "zero view cannot divide by zero")
check(VideoHitGeometry.pixel(at: .zero, bounds: square, width: 0, height: 0) == nil, "empty video cannot divide by zero")
let oldFrame = CGRect(x: 200, y: 250, width: 156, height: 117)
let oldFoot = CGPoint(x: 77, y: 13)
let adultFoot = CGPoint(x: 128, y: 27)
let grown = WindowPlacement.replacingCanvas(oldFrame, oldFoot: oldFoot, newSize: CGSize(width: 271, height: 203), newFoot: adultFoot)
check(grown.minX + adultFoot.x == oldFrame.minX + oldFoot.x && grown.minY + adultFoot.y == oldFrame.minY + oldFoot.y, "growth preserves ground anchor")
check(WindowPlacement.replacingCanvas(grown, oldFoot: adultFoot, newSize: oldFrame.size, newFoot: oldFoot) == oldFrame, "appearance reversal has no cumulative anchor drift")
check(WindowPlacement.constrained(grown, to: [screen]).size == grown.size, "screen clamping preserves grown body size")
let aligned = WindowPlacement.pixelAligned(CGRect(x: 10.8, y: 20.00000000001, width: 202.2728, height: 151.7046))
check(aligned == CGRect(x: 11, y: 20, width: 203, height: 152), "explicit integral canvas avoids AppKit edge rounding drift")
check(WindowPlacement.pixelAligned(aligned) == aligned, "pixel alignment does not accumulate drift")

let footage = CGSize(width: 200, height: 100)
for footX in [CGFloat(40), 100, 150] {
    let foot = CGPoint(x: footX, y: 20)
    let walk = PetVideoGeometry(canvas: footage, footOffset: foot, supportsMirroring: true)
    let leftFacing = walk.frame(mirrored: false)
    let rightFacing = walk.frame(mirrored: true)
    check(leftFacing.union(rightFacing) == CGRect(origin: .zero, size: walk.panelSize),
          "both walk facings fit a single panel for foot x=\(footX)")
    check(walk.displayedPoint(foot, mirrored: false) == walk.foot &&
          walk.displayedPoint(foot, mirrored: true) == walk.foot,
          "turning preserves the foot position for foot x=\(footX)")
    let nose = CGPoint(x: 10.25, y: 50.25)
    let leftNose = walk.displayedPoint(nose, mirrored: false)
    let rightNose = walk.displayedPoint(nose, mirrored: true)
    check(rightNose.x - walk.foot.x == walk.foot.x - leftNose.x && rightNose.y == leftNose.y,
          "nose reflects at the configured foot x=\(footX)")
    for (point, frame, mirror) in [(leftNose, leftFacing, false), (rightNose, rightFacing, true)] {
        let pixel = VideoHitGeometry.pixel(at: point, bounds: frame, width: 200, height: 100, mirrored: mirror)
        check(pixel?.x == 10 && pixel?.y == 49, "alpha sample tracks displayed nose at foot x=\(footX)")
    }
    let padding = CGPoint(x: rightFacing.minX - 0.1, y: rightFacing.midY)
    check(VideoHitGeometry.pixel(at: padding, bounds: rightFacing, width: 200, height: 100, mirrored: true) == nil,
          "mirrored outer margin remains click-through")
}
let frontal = PetVideoGeometry(canvas: footage, footOffset: CGPoint(x: 150, y: 10), supportsMirroring: false)
check(frontal.nativeFrame.origin == .zero && frontal.panelSize == footage, "frontal clips retain their original canvas")
print("PASS: \(count) placement and hit-geometry checks")

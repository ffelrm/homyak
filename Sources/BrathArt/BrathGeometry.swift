import AppKit

public struct BrathGeometry {
    public static let wingWidth: CGFloat = 41.5
    public static let spriteOffsetTowardNotch: CGFloat = 2.25

    public static func shadePath(notch: CGRect, extent: CGFloat) -> CGPath {
        let left = notch.width < 100 ? notch.midX : notch.maxX - 56
        let right = notch.maxX + extent
        let h = notch.height
        let radius = min(14, max(0, (right - left) / 2), h / 2)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: left, y: 0))
        path.addLine(to: CGPoint(x: left, y: h - radius))
        path.addQuadCurve(to: CGPoint(x: left + radius, y: h), control: CGPoint(x: left, y: h))
        path.addLine(to: CGPoint(x: right - radius, y: h))
        path.addQuadCurve(to: CGPoint(x: right, y: h - radius), control: CGPoint(x: right, y: h))
        path.addLine(to: CGPoint(x: right, y: 6))
        path.addQuadCurve(to: CGPoint(x: right + 6, y: 0), control: CGPoint(x: right, y: 0))
        path.closeSubpath()
        return path
    }
}

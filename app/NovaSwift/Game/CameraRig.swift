import CoreGraphics
import QuartzCore

/// Presentation only. `classic` is the original camera and the default.
enum CameraView: String, Codable, CaseIterable, Identifiable {
    case classic
    case lookAhead
    case shipUp
    /// Falls back to `shipUp` without live 3D.
    case chase

    var id: String { rawValue }
    var label: String {
        switch self {
        case .classic: return "Classic"
        case .lookAhead: return "Look ahead"
        case .shipUp: return "Ship up"
        case .chase: return "Chase (3D)"
        }
    }

    static func available(live3D: Bool) -> [CameraView] {
        live3D ? allCases : allCases.filter { $0 != .chase }
    }

    func effective(live3D: Bool) -> CameraView { self == .chase && !live3D ? .shipUp : self }

    var rotatesWithShip: Bool { self == .shipUp || self == .chase }
}

/// 3D transform on the view layer. Points relative to view centre, y up;
/// a point at height y sits y·sin t behind the screen.
struct CameraTilt: Equatable {
    /// Radians; 0 = flat.
    var angle: Double
    /// Eye distance as a multiple of view height.
    static let eyeFactor = 1.2
    /// Degrees. Past ~40 the far edge needs too much overscan.
    static let range: ClosedRange<Double> = 15...40

    var isFlat: Bool { abs(angle) < 1e-4 }

    var overscan: CGSize {
        guard !isFlat else { return CGSize(width: 1, height: 1) }
        let k2 = 2 * Self.eyeFactor, s = sin(angle), c = cos(angle)
        return CGSize(width: (k2 + s) / k2, height: (k2 + s) / (k2 * c))
    }

    func project(_ p: CGPoint, viewHeight h: CGFloat) -> CGPoint {
        guard !isFlat else { return p }
        let d = Self.eyeFactor * Double(h), y = Double(p.y)
        let k = d / (d + y * sin(angle))
        return CGPoint(x: Double(p.x) * k, y: y * cos(angle) * k)
    }

    func unproject(_ q: CGPoint, viewHeight h: CGFloat) -> CGPoint {
        guard !isFlat else { return q }
        let d = Self.eyeFactor * Double(h), yq = Double(q.y)
        let denom = d * cos(angle) - yq * sin(angle)
        guard denom > 1e-6 else { return CGPoint(x: q.x, y: .greatestFiniteMagnitude) }   // above the horizon
        let y = yq * d / denom
        let k = d / (d + y * sin(angle))
        return CGPoint(x: Double(q.x) / k, y: y)
    }

    /// `anchorOffset`: layer centre minus anchor (AppKit anchors at a corner). `yUp`: macOS true, iOS false.
    func layerTransform(bounds: CGSize, anchorOffset: CGPoint, yUp: Bool) -> CATransform3D {
        guard !isFlat else { return CATransform3DIdentity }
        var persp = CATransform3DIdentity
        persp.m34 = -1 / (CGFloat(Self.eyeFactor) * bounds.height)
        // Top of screen recedes (−z).
        let r = CATransform3DMakeRotation(CGFloat(yUp ? -angle : angle), 1, 0, 0)
        let toCentre = CATransform3DMakeTranslation(-anchorOffset.x, -anchorOffset.y, 0)
        let back = CATransform3DMakeTranslation(anchorOffset.x, anchorOffset.y, 0)
        return CATransform3DConcat(CATransform3DConcat(CATransform3DConcat(toCentre, r), persp), back)
    }
}

struct CameraRig {
    /// Radians.
    private(set) var rotation: Double = 0
    /// World units from the ship.
    private(set) var offset: CGVector = .zero
    /// Radians.
    private(set) var tilt: Double = 0

    /// `heading` radians clockwise from north; `viewSize` in world units.
    mutating func update(view: CameraView, heading: Double, velocity: CGVector, maxSpeed: Double,
                         viewSize: CGSize, tiltAngle: Double, dt: Double) {
        let dt = max(0, min(dt, 0.1))
        let targetRot = view.rotatesWithShip ? -heading : 0
        var dr = (targetRot - rotation).truncatingRemainder(dividingBy: 2 * .pi)
        if dr > .pi { dr -= 2 * .pi }
        if dr < -.pi { dr += 2 * .pi }
        rotation += dr * min(1, dt * 7)
        rotation = rotation.truncatingRemainder(dividingBy: 2 * .pi)

        let short = Double(min(viewSize.width, viewSize.height))
        var target = CGVector.zero
        switch view {
        case .classic, .shipUp:
            break
        case .lookAhead:
            let lead = 0.3 * short
            let frac = maxSpeed > 0 ? min(1, hypot(Double(velocity.dx), Double(velocity.dy)) / maxSpeed) : 0
            let len = hypot(Double(velocity.dx), Double(velocity.dy))
            if len > 1e-3 {
                target = CGVector(dx: Double(velocity.dx) / len * lead * frac, dy: Double(velocity.dy) / len * lead * frac)
            }
        case .chase:
            let lead = 0.24 * Double(viewSize.height)
            target = CGVector(dx: sin(heading) * lead, dy: cos(heading) * lead)
        }
        let follow = min(1, dt * (view == .chase ? 8 : 2.5))
        offset.dx += (target.dx - offset.dx) * follow
        offset.dy += (target.dy - offset.dy) * follow
        if view == .classic, abs(offset.dx) < 0.05, abs(offset.dy) < 0.05 { offset = .zero }
        if view == .classic, abs(rotation) < 1e-4 { rotation = 0 }

        let targetTilt = view == .chase ? tiltAngle : 0
        tilt += (targetTilt - tilt) * min(1, dt * 5)
        if abs(tilt - targetTilt) < 1e-4 { tilt = targetTilt }
    }

    mutating func snap(view: CameraView, heading: Double, viewSize: CGSize, tiltAngle: Double) {
        rotation = 0; offset = .zero; tilt = 0
        // A long step settles every eased value at once.
        for _ in 0..<40 { update(view: view, heading: heading, velocity: .zero, maxSpeed: 0,
                                 viewSize: viewSize, tiltAngle: tiltAngle, dt: 0.1) }
    }
}

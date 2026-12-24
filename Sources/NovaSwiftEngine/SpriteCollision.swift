import Foundation
import NovaSwiftKit

/// Shared with the renderer so collision uses the on-screen frame (WP-17).
public enum SpriteFrames {
    /// 0 = up, clockwise: `trunc(deg × frames / 360)` (0x00428340, 0x00435830).
    public static func headingFrame(angle: Double, frames: Int) -> Int {
        headingFrame(degrees: angle * 180 / .pi, frames: frames)
    }

    public static func headingFrame(degrees: Double, frames: Int) -> Int {
        guard frames > 1 else { return 0 }
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d < 0 { d += 360 }
        // Epsilon keeps a heading like 89.99999° on its own frame.
        let f = Int((d * Double(frames) / 360 + 1e-9).rounded(.down))
        return min(max(0, f), frames - 1)
    }
}

/// Integer screen pixels, y down.
public struct ContactSprite {
    /// nil = a single opaque pixel.
    public let mask: SpriteMaskSet?
    public let frame: Int
    public let left: Int
    public let top: Int
    public var width: Int { mask?.width ?? 1 }
    public var height: Int { mask?.height ?? 1 }

    public init(mask: SpriteMaskSet?, frame: Int, left: Int, top: Int) {
        self.mask = mask; self.frame = frame; self.left = left; self.top = top
    }

    @inline(__always) static func pixel(_ v: Double) -> Int { Int(v.rounded(.down)) }

    /// Top-left is half width and height up-left of position (0x00428340).
    public static func hull(_ mask: SpriteMaskSet, frame: Int, at p: Vec2) -> ContactSprite {
        ContactSprite(mask: mask, frame: frame,
                      left: pixel(p.x) - mask.width / 2, top: pixel(-p.y) - mask.height / 2)
    }

    /// 0x00435830: offsets by half the frame width on both axes.
    public static func shot(_ mask: SpriteMaskSet?, frame: Int, at p: Vec2) -> ContactSprite {
        let half = (mask?.width ?? 0) / 2
        return ContactSprite(mask: mask, frame: frame, left: pixel(p.x) - half, top: pixel(-p.y) - half)
    }
}

public enum SpriteContact {
    /// 0x00475be0: radius and centre offset are half the frame width; strict `<`.
    public static func circlesOverlap(_ a: ContactSprite, _ b: ContactSprite) -> Bool {
        let ha = a.width / 2, hb = b.width / 2
        let dx = (a.left + ha) - (b.left + hb)
        let dy = (a.top + ha) - (b.top + hb)
        let r = ha + hb
        return dx * dx + dy * dy < r * r
    }

    /// 0x00475c80
    public static func masksOverlap(_ a: ContactSprite, _ b: ContactSprite) -> Bool {
        switch (a.mask, b.mask) {
        case let (ma?, mb?):
            return ma.overlaps(frame: a.frame, left: a.left, top: a.top,
                               mb, otherFrame: b.frame, otherLeft: b.left, otherTop: b.top)
        case let (ma?, nil):
            return ma.isOpaque(frame: a.frame, x: b.left - a.left, y: b.top - a.top)
        case let (nil, mb?):
            return mb.isOpaque(frame: b.frame, x: a.left - b.left, y: a.top - b.top)
        case (nil, nil):
            return a.left == b.left && a.top == b.top
        }
    }

    /// 0x004374f0: hulls <= 32 px wide use circles, wider use pixels.
    public static func shotTouchesShip(ship: ContactSprite, shot: ContactSprite) -> Bool {
        if ship.width <= 0x20 { return circlesOverlap(ship, shot) }
        return masksOverlap(ship, shot)
    }

    @inline(__always)
    public static func boundsOverlap(_ a: ContactSprite, _ b: ContactSprite) -> Bool {
        a.left < b.left + b.width && b.left < a.left + a.width
            && a.top < b.top + max(b.height, b.width) && b.top < a.top + max(a.height, a.width)
    }
}

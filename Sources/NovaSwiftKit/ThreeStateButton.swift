import Foundation

/// Original three-state button (0x004a2f50, 0x004a3340). PICT 7500+3s left, 7501+3s middle, 7502+3s right (s: 0 normal, 1 pressed, 2 grey), masks 7600+.
/// Caps keep their width; the middle is stretched, unmasked. param4: 0 normal/pressed, -1 grey, -3 caller PICT, else hidden.
public enum ThreeStateButton {
    public static let missingSlotWidth = 12
    public static let missingSlotHeight = 24

    public enum State: Int { case normal = 0, pressed = 1, grey = 2 }

    public enum Visibility: Equatable { case art, customPict, hidden }
    public static func visibility(param4: Int) -> Visibility {
        switch param4 {
        case 0, -1: return .art
        case -3:    return .customPict
        default:    return .hidden
        }
    }

    public static func artID(state: State, slice: Int) -> Int { 7500 + 3 * state.rawValue + slice }
    public static func maskID(state: State, slice: Int) -> Int { 7600 + 3 * state.rawValue + slice }

    public struct Layout: Equatable {
        public var leftCapWidth: Int
        public var rightCapX: Int                    // x of the right cap
        public var rightCapWidth: Int
        public var middleX: Int                      // middle span start
        public var middleWidth: Int                  // may be 0 (caps meet or overlap)
    }

    public static func layout(width: Int, leftCapWidth: Int?, rightCapWidth: Int?) -> Layout {
        let lw = leftCapWidth ?? missingSlotWidth
        let rw = rightCapWidth ?? missingSlotWidth
        let rx = width - rw
        return Layout(leftCapWidth: lw, rightCapX: rx, rightCapWidth: rw,
                      middleX: lw, middleWidth: max(0, rx - lw))
    }

    /// Button-local QuickDraw coords (y down), 2×2 pen.
    public struct Segment: Equatable {
        public var fromX: Int, fromY: Int, toX: Int, toY: Int
        public init(_ fx: Int, _ fy: Int, _ tx: Int, _ ty: Int) {
            fromX = fx; fromY = fy; toX = tx; toY = ty
        }
    }

    /// Vector glyph for labels `^ & + -` (up, down, plus, minus). Sizes: h/10 arrows, h/8 plus, h/9 minus.
    public static func glyph(_ label: String, width: Int, height: Int) -> [Segment]? {
        guard label.count == 1, let c = label.first else { return nil }
        let cx = width / 2, cy = height / 2
        switch c {
        case "^":
            let s = height / 10
            return [Segment(cx, cy - s, cx - 2 * s, cy + s), Segment(cx, cy - s, cx + 2 * s, cy + s)]
        case "&":
            let s = height / 10
            return [Segment(cx, cy + s, cx - 2 * s, cy - s), Segment(cx, cy + s, cx + 2 * s, cy - s)]
        case "+":
            let s = height / 8
            return [Segment(cx - s, cy, cx + s, cy), Segment(cx, cy - s, cx, cy + s)]
        case "-":
            let s = height / 9
            return [Segment(cx - s, cy, cx + s, cy)]
        default:
            return nil
        }
    }

    /// Baseline = vertical centre + 5.
    public static func labelOrigin(buttonWidth: Int, buttonHeight: Int, textWidth: Int) -> (x: Int, baseline: Int) {
        (buttonWidth / 2 - textWidth / 2, buttonHeight / 2 + 5)
    }

    /// QuickDraw mask: dark pixels are copied, white are not.
    public static func maskOpaque(r: UInt8, g: UInt8, b: UInt8) -> Bool {
        (Int(r) + Int(g) + Int(b)) / 3 < 128
    }
}

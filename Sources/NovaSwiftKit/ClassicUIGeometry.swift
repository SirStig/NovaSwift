import Foundation

/// Framework-free so Godot and Linux/Windows can share it; the Apple app still has its own copies.
public enum ClassicUIGeometry {


    public static let referenceScreen = (width: 1024.0, height: 768.0)

    /// Grows only as the viewport outgrows 1024×768 (min 1×, max `maxScale`), snapped down to 0.5 for even pixels; oversized frames shrink unsnapped.
    public static func crispScale(frameWidth: Int, frameHeight: Int,
                                  viewportWidth: Double, viewportHeight: Double,
                                  maxScale: Double = 2.6, step: Double = 0.5) -> Double {
        guard frameWidth > 0, frameHeight > 0, viewportWidth > 0, viewportHeight > 0 else { return 1 }
        let frameFit = min(viewportWidth / Double(frameWidth), viewportHeight / Double(frameHeight))
        let screenFit = min(viewportWidth / referenceScreen.width, viewportHeight / referenceScreen.height)
        let scale = min(frameFit, maxScale, max(screenFit, 1))
        guard scale >= 1 else { return scale }
        return max(1, (scale / step).rounded(.down) * step)
    }

    /// Integer halves, as `UiWindow_CreateFromDialogResource`.
    public static func centredOrigin(width w: Int, height h: Int,
                                     screenWidth: Int, screenHeight: Int) -> (x: Int, y: Int) {
        ((screenWidth - w) / 2, (screenHeight - h) / 2)
    }

    // MARK: Status bars (ïntf)

    public struct PixelRect: Equatable {
        public var x: Int, y: Int, w: Int, h: Int
        public init(x: Int, y: Int, w: Int, h: Int) { self.x = x; self.y = y; self.w = w; self.h = h }
    }

    /// Wide bars fill from the left, tall ones (h >= w) from the bottom, in whole pixels (0x0045ea66 / 0x0045ebe8).
    public static func barSegment(left: Int, top: Int, width: Int, height: Int,
                                  from a: Double, to b: Double) -> PixelRect {
        let tall = height >= width
        let len = Double(tall ? height : width)
        let start = (len * a).rounded(.down), end = (len * b).rounded(.down)
        let size = Int(max(0, end - start))
        return tall
            ? PixelRect(x: left, y: top + height - Int(end), w: width, h: size)
            : PixelRect(x: left + Int(start), y: top, w: size, h: height)
    }

    /// `partial` spans `full...full+partial`.
    public static func fuelSplit(fuelFraction: Double, jumps: Int, maxFuelUnits: Double)
        -> (full: Double, partial: Double) {
        let frac = min(1, max(0, fuelFraction))
        let full = maxFuelUnits > 0 ? min(frac, Double(jumps) * 100 / maxFuelUnits) : frac
        return (full, max(0, frac - full))
    }


    /// DITL pixel coordinates.
    public struct FocusRect: Equatable {
        public var left: Int, top: Int, right: Int, bottom: Int
        public init(left: Int, top: Int, right: Int, bottom: Int) {
            self.left = left; self.top = top; self.right = right; self.bottom = bottom
        }
        var cx: Double { Double(left + right) / 2 }
        var cy: Double { Double(top + bottom) / 2 }
    }

    /// `[up, down, left, right]`, -1 = none; score is primary distance plus 2× off-axis.
    public static func focusNeighbours(_ rects: [FocusRect]) -> [[Int]] {
        rects.indices.map { i in
            let r = rects[i]
            var best: [Int] = [-1, -1, -1, -1]
            var score: [Double] = [.infinity, .infinity, .infinity, .infinity]
            for j in rects.indices where j != i {
                let o = rects[j]
                let dx = o.cx - r.cx, dy = o.cy - r.cy
                let cands: [(Double, Double)] = [(-dy, abs(dx)), (dy, abs(dx)), (-dx, abs(dy)), (dx, abs(dy))]
                for d in 0..<4 {
                    let (primary, off) = cands[d]
                    guard primary > 0.5, off <= primary * 2 + 1 else { continue }   // ±~63° cone
                    let s = primary + 2 * off
                    if s < score[d] { score[d] = s; best[d] = j }
                }
            }
            return best
        }
    }
}

public enum ThreeStateButtonRaster {
    /// RGBA8, row-major, top-left origin.
    public struct Image: Equatable {
        public var width: Int, height: Int
        public var rgba: [UInt8]
        public init(width: Int, height: Int, rgba: [UInt8]) {
            self.width = width; self.height = height; self.rgba = rgba
        }
        /// The original leaves a black slot for a missing button PICT.
        public static var missingSlot: Image {
            let w = ThreeStateButton.missingSlotWidth, h = ThreeStateButton.missingSlotHeight
            var px = [UInt8](repeating: 0, count: w * h * 4)
            for i in stride(from: 3, to: px.count, by: 4) { px[i] = 255 }
            return Image(width: w, height: h, rgba: px)
        }
    }

    /// Mask is nearest-sampled to the art size, as `nv_DrawPict` scales it.
    public static func applyMask(_ mask: Image, to art: Image) -> Image {
        var out = art
        guard art.width > 0, art.height > 0, mask.width > 0, mask.height > 0 else { return out }
        for y in 0..<art.height {
            let my = min(mask.height - 1, y * mask.height / art.height)
            for x in 0..<art.width {
                let mx = min(mask.width - 1, x * mask.width / art.width)
                let m = (my * mask.width + mx) * 4
                if !ThreeStateButton.maskOpaque(r: mask.rgba[m], g: mask.rgba[m + 1], b: mask.rgba[m + 2]) {
                    let p = (y * art.width + x) * 4
                    out.rgba[p] = 0; out.rgba[p + 1] = 0; out.rgba[p + 2] = 0; out.rgba[p + 3] = 0
                }
            }
        }
        return out
    }

    /// `NovaUi_DrawThreeStateButton`: middle stretched between the caps. Caps must already be masked.
    public static func compose(width: Int, height: Int,
                               left: Image?, middle: Image?, right: Image?) -> Image {
        let w = max(1, width), h = max(1, height)
        var out = Image(width: w, height: h, rgba: [UInt8](repeating: 0, count: w * h * 4))
        let lay = ThreeStateButton.layout(width: w, leftCapWidth: left?.width, rightCapWidth: right?.width)
        let mid = middle ?? .missingSlot, l = left ?? .missingSlot, r = right ?? .missingSlot
        blit(mid, into: &out, x: lay.middleX, width: lay.middleWidth, overwrite: true)
        blit(l, into: &out, x: 0, width: lay.leftCapWidth, overwrite: false)
        blit(r, into: &out, x: lay.rightCapX, width: lay.rightCapWidth, overwrite: false)
        return out
    }

    private static func blit(_ src: Image, into dst: inout Image, x: Int, width: Int, overwrite: Bool) {
        guard width > 0, src.width > 0, src.height > 0 else { return }
        for dy in 0..<dst.height {
            let sy = min(src.height - 1, dy * src.height / dst.height)
            for ox in 0..<width {
                let dx = x + ox
                guard dx >= 0, dx < dst.width else { continue }
                let sx = min(src.width - 1, ox * src.width / width)
                let s = (sy * src.width + sx) * 4
                if !overwrite && src.rgba[s + 3] == 0 { continue }
                let d = (dy * dst.width + dx) * 4
                dst.rgba[d] = src.rgba[s]; dst.rgba[d + 1] = src.rgba[s + 1]
                dst.rgba[d + 2] = src.rgba[s + 2]; dst.rgba[d + 3] = src.rgba[s + 3]
            }
        }
    }
}

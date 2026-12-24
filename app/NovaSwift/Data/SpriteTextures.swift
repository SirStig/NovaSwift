import Foundation
import SpriteKit
import NovaSwiftKit

enum SpriteTextures {
    /// Frame 0 points up, clockwise. Sheets may pack several sets; only the first `rotationFrames` are used.
    static func rotationFrames(from sheet: SpriteSheet, rotationCount: Int = 36) -> [SKTexture] {
        let count = min(rotationCount, sheet.frameCount)
        guard count > 0 else { return [] }
        if let hd = HDGraphics.shared.frames(for: sheet) { return Array(hd.prefix(count)) }
        // `frameCGImage` per frame rebuilds the whole surface each time.
        return sheet.frameCGImages(0..<count).map { frame in
            let tex = SKTexture(cgImage: frame.image)
            tex.filteringMode = .nearest
            return tex
        }
    }
}

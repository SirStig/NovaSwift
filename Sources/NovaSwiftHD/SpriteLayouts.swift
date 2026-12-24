import Foundation
import NovaSwiftKit
#if canImport(SceneKit)

/// Hulls use `shän` FramesPer × sets; others one rotation set or a single frame.
public struct SpriteLayouts: Sendable {
    private struct Hull: Sendable { let framesPerSet: Int; let sets: Int; let banking: Bool }
    private var hulls: [Int: Hull] = [:]
    private var overlayIDs: [Int: [GraphicsEnhancement.EffectLayer: Int]] = [:]

    public init(game: NovaGame) {
        for r in game.resources.resources(of: NovaType.shan) {
            let shan = ShanRes(r)
            let hull = Hull(framesPerSet: max(1, shan.framesPerSet), sets: max(1, shan.baseSetCount),
                            banking: shan.extraFrames == .banking)
            for id in [shan.baseSpriteID, shan.engineSpriteID, shan.lightSpriteID, shan.weaponGlowSpriteID]
            where id > 0 && hulls[id] == nil {
                hulls[id] = hull
            }
            if shan.baseSpriteID > 0, overlayIDs[shan.baseSpriteID] == nil {
                var o: [GraphicsEnhancement.EffectLayer: Int] = [:]
                if shan.engineSpriteID > 0 { o[.engine] = shan.engineSpriteID }
                if shan.lightSpriteID > 0 { o[.lights] = shan.lightSpriteID }
                if shan.weaponGlowSpriteID > 0 { o[.weapons] = shan.weaponGlowSpriteID }
                overlayIDs[shan.baseSpriteID] = o
            }
        }
    }

    public func isHull(_ spriteID: Int) -> Bool { overlayIDs[spriteID] != nil }

    public func overlays(forBase baseSpriteID: Int) -> [GraphicsEnhancement.EffectLayer: Int] {
        overlayIDs[baseSpriteID] ?? [:]
    }

    public func layout(for sheet: SpriteSheet) -> BakeLayout {
        let id = sheet.sourceSpriteID ?? -1
        if let h = hulls[id], h.framesPerSet <= sheet.frameCount {
            return BakeLayout(frameWidth: sheet.frameWidth, frameHeight: sheet.frameHeight, frameCount: sheet.frameCount,
                              framesPerSet: h.framesPerSet, sets: SetPose.poses(setCount: h.sets, banking: h.banking))
        }
        return BakeLayout(frameWidth: sheet.frameWidth, frameHeight: sheet.frameHeight, frameCount: sheet.frameCount,
                          framesPerSet: sheet.frameCount, sets: [.level])
    }
}
#endif

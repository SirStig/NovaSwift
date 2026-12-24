import Foundation
import NovaSwiftKit
import Crypto
#if canImport(Compression)
import Compression
#endif
#if canImport(SceneKit)
import SceneKit
import simd
import Metal
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

public struct BakeLayout: Hashable, Sendable {
    public var frameWidth: Int
    public var frameHeight: Int
    public var frameCount: Int
    /// shän FramesPer; 1 for a planet.
    public var framesPerSet: Int
    /// Frames past the last set draw level.
    public var sets: [SetPose]

    public init(frameWidth: Int, frameHeight: Int, frameCount: Int, framesPerSet: Int, sets: [SetPose]) {
        self.frameWidth = frameWidth; self.frameHeight = frameHeight; self.frameCount = frameCount
        self.framesPerSet = max(1, framesPerSet); self.sets = sets
    }

    public var columns: Int { min(SpriteSheet.framesPerRow, frameCount) }
    public var rows: Int { (frameCount + columns - 1) / columns }

    public func pose(frame i: Int) -> (set: SetPose, heading: Double) {
        let set = i / framesPerSet
        return (set < sets.count ? sets[set] : .level, Double(i % framesPerSet) * 2 * .pi / Double(framesPerSet))
    }
}

/// Fixed camera and lights; only the model turns. Auto-fitted to the classic opaque extents so the collision mask still matches.
public final class ModelBaker {
    public struct Stats: Sendable {
        public var frames = 0
        public var seconds = 0.0
        public init() {}
    }

    private let renderer: SCNRenderer

    public init?() {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        renderer = SCNRenderer(device: device, options: nil)
        renderer.autoenablesDefaultLighting = false
    }

    /// Fit from projected vertices: no render needed, deterministic.
    public func fit(stage: ModelStage, layout: BakeLayout, classic: SpriteSheet?, scale s: Double) {
        let fit = stage.settings.fit ?? 1
        let n = layout.framesPerSet
        let samples = Array(Set([0, n / 4, n / 2, 3 * n / 4])).filter { $0 < layout.frameCount }.sorted()
        let classicExtents = classic.map { ClassicFootprint.extents(of: $0, frames: samples) } ?? [:]
        let fallback = Double(min(layout.frameWidth, layout.frameHeight)) * 0.9
        let target = classicExtents.isEmpty ? fallback : classicExtents.values.reduce(0, +) / Double(classicExtents.count)
        // `units` covers units·H / (2·ortho) pixels.
        let height = Double(layout.frameHeight)
        var scales: [Double] = []
        for f in samples {
            let pose = layout.pose(frame: f)
            stage.pose(pose.set, heading: pose.heading)
            guard let units = ModelBaker.projectedExtent(of: stage.scene.rootNode, camera: stage.camera), units > 0 else { continue }
            let wanted = (classicExtents[f] ?? target) * fit
            guard wanted > 0 else { continue }
            // Fit the atmosphere shell, or its rim gets clipped.
            let silhouette = stage.settings.atmosphere?.count == 3 ? units * ModelStage.atmosphereScale : units
            scales.append(silhouette * height / (2 * wanted))
        }
        guard !scales.isEmpty else {
            stage.orthographicScale = height / (target * fit)
            return
        }
        stage.orthographicScale = scales.reduce(0, +) / Double(scales.count)
    }

    static func projectedExtent(of root: SCNNode, camera: SCNNode) -> Double? {
        let view = simd_inverse(camera.simdWorldTransform)
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        var any = false
        func visit(_ node: SCNNode) {
            guard !node.isHidden else { return }   // hidden emitters and layers aren't in the hull's silhouette
            if let g = node.geometry, g.materials.first?.blendMode != .add,   // additive glow shells aren't solid
               let src = g.sources(for: .vertex).first, src.componentsPerVector >= 3,
               src.bytesPerComponent == 4 || src.bytesPerComponent == 8 {
                let model = node.simdWorldTransform
                let m = view * model
                let wide = src.bytesPerComponent == 8
                src.data.withUnsafeBytes { raw in
                    for i in 0..<src.vectorCount {
                        let base = src.dataOffset + i * src.dataStride
                        let x, y, z: Float
                        if wide {
                            x = Float(raw.loadUnaligned(fromByteOffset: base, as: Double.self))
                            y = Float(raw.loadUnaligned(fromByteOffset: base + 8, as: Double.self))
                            z = Float(raw.loadUnaligned(fromByteOffset: base + 16, as: Double.self))
                        } else {
                            x = raw.loadUnaligned(fromByteOffset: base, as: Float.self)
                            y = raw.loadUnaligned(fromByteOffset: base + 4, as: Float.self)
                            z = raw.loadUnaligned(fromByteOffset: base + 8, as: Float.self)
                        }
                        let c = m * SIMD4<Float>(x, y, z, 1)
                        lo = simd_min(lo, SIMD2(c.x, c.y)); hi = simd_max(hi, SIMD2(c.x, c.y))
                        any = true
                    }
                }
            }
            for child in node.childNodes { visit(child) }
        }
        visit(root)
        guard any else { return nil }
        return Double(max(hi.x - lo.x, hi.y - lo.y))
    }

    @discardableResult
    private func matchBrightness(stage: ModelStage, layout: BakeLayout, classic: SpriteSheet, scale s: Double) -> Double {
        // Without this the snapshot has no scene and the match is always 1.
        renderer.scene = stage.scene
        renderer.pointOfView = stage.camera
        let n = layout.framesPerSet
        let samples = Array(Set((0..<8).map { $0 * n / 8 })).filter { $0 < layout.frameCount && $0 < classic.frameCount }.sorted()
        guard let target = ClassicFootprint.tones(of: classic, frames: samples), target.mid > 0.02 else { return 1 }
        let size = CGSize(width: Double(layout.frameWidth) * s, height: Double(layout.frameHeight) * s)
        var total = 1.0
        for _ in 0..<2 {   // lighting isn't linear through the tone curve; a second pass settles it
            let frames = samples.compactMap { f -> CGImage? in
                let pose = layout.pose(frame: f)
                stage.pose(pose.set, heading: pose.heading)
                return snapshot(size)
            }
            guard let got = ClassicFootprint.tones(of: frames), got.mid > 0.01 else { return total }
            let ratio = (target.mid / got.mid + target.high / max(got.high, 0.01)) / 2
            let k = min(3.0, max(0.6, total * ratio)) / total
            if abs(k - 1) < 0.04 { return total }
            stage.scaleLights(by: k)
            total *= k
        }
        return total
    }

    public struct LayerTarget {
        public let layer: GraphicsEnhancement.EffectLayer
        public let frameWidth: Int
        public let frameHeight: Int
        public let frameCount: Int
        /// Used to derive glows when the model lacks this layer.
        public let classic: SpriteSheet?
        public init(layer: GraphicsEnhancement.EffectLayer, frameWidth: Int, frameHeight: Int, frameCount: Int,
                    classic: SpriteSheet? = nil) {
            self.layer = layer; self.frameWidth = frameWidth; self.frameHeight = frameHeight; self.frameCount = frameCount
            self.classic = classic
        }
    }

    public struct Result {
        public let base: HDAtlas
        public let layers: [GraphicsEnhancement.EffectLayer: HDAtlas]
    }

    /// Layers the model has go into the classic overlay, else into the hull, always lit.
    public func bake(model: SCNNode, descriptor: GraphicsEnhancement, layout: BakeLayout, classic: SpriteSheet?,
                     overlays: [LayerTarget], scale: Double, stats: inout Stats) -> Result? {
        let start = Date()
        let stage = ModelStage(model: model, settings: descriptor.bake ?? .init())
        stage.prepareEffects(for: descriptor)
        stage.setPass(.hull(baked: []))
        let s = HDAtlas.clampScale(scale, logicalWidth: layout.columns * layout.frameWidth,
                                   logicalHeight: layout.rows * layout.frameHeight)
        fit(stage: stage, layout: layout, classic: classic, scale: s)
        if let classic, descriptor.bake?.exposure == nil, descriptor.bake?.atmosphere == nil {
            matchBrightness(stage: stage, layout: layout, classic: classic, scale: s)
        }
        for t in overlays where !stage.layersPresent.contains(t.layer) {
            if let sheet = t.classic {
                stage.addEmitters(derivedEffects(stage: stage, layer: t.layer, overlay: sheet, layout: layout, scale: s))
            }
        }
        let separate = Set(overlays.map(\.layer)).intersection(stage.layersPresent)
        stage.setPass(.hull(baked: stage.layersPresent.subtracting(separate)))
        defer { renderer.scene = nil }
        guard let base = render(stage, layout: layout, scale: s, stats: &stats) else { return nil }

        var layers: [GraphicsEnhancement.EffectLayer: HDAtlas] = [:]
        let baseOrtho = stage.orthographicScale
        for t in overlays where separate.contains(t.layer) {
            stage.setPass(.layer(t.layer))
            stage.orthographicScale = baseOrtho * Double(t.frameHeight) / Double(layout.frameHeight)
            let l = BakeLayout(frameWidth: t.frameWidth, frameHeight: t.frameHeight, frameCount: t.frameCount,
                               framesPerSet: layout.framesPerSet, sets: layout.sets)
            // Half resolution: glows are soft.
            if let atlas = render(stage, layout: l, scale: max(1, (s / 2).rounded(.down)), stats: &stats) { layers[t.layer] = atlas }
        }
        stats.seconds += Date().timeIntervalSince(start)
        return Result(base: base, layers: layers)
    }

    /// Ray-casts frame 0 glow blobs onto the model at heading 0; large blobs are capped and dimmed.
    private func derivedEffects(stage: ModelStage, layer: GraphicsEnhancement.EffectLayer, overlay: SpriteSheet,
                                layout: BakeLayout, scale s: Double) -> [GraphicsEnhancement.Effect] {
        let blobs = ModelStage.glowBlobs(in: overlay, hullFrameWidth: layout.frameWidth, hullFrameHeight: layout.frameHeight)
        guard !blobs.isEmpty else { return [] }
        stage.pose(.level, heading: 0)
        let unit = 2 * stage.orthographicScale / Double(layout.frameHeight)   // world units per classic pixel
        // World space, avoiding screen-coordinate conventions.
        let cam = stage.camera
        let right = cam.simdWorldRight, up = cam.simdWorldUp, front = cam.simdWorldFront, eye = cam.simdWorldPosition
        func ray(_ px: Double, _ py: Double) -> SCNVector3? {
            let sx = Float((px - Double(layout.frameWidth) / 2) * unit)
            let sy = Float((Double(layout.frameHeight) / 2 - py) * unit)
            let from = eye + right * sx + up * sy, to = from + front * 400
            let hits = stage.scene.rootNode.hitTestWithSegment(from: SCNVector3(from), to: SCNVector3(to),
                                                               options: [SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.all.rawValue])
            return hits.filter { !($0.node.geometry is SCNPlane) }
                .min { simd_distance(SIMD3<Float>($0.worldCoordinates), from) < simd_distance(SIMD3<Float>($1.worldCoordinates), from) }?
                .worldCoordinates
        }
        /// Rays cast toward +Z from behind; rearmost hit is the nozzle.
        func tail(atX x: Float) -> SIMD3<Float>? {
            var best: SIMD3<Float>?
            for y in stride(from: Float(-0.35), through: 0.35, by: 0.05) {
                let from = stage.roll.simdConvertPosition(SIMD3(x, y, -3), to: nil)
                let to = stage.roll.simdConvertPosition(SIMD3(x, y, 3), to: nil)
                let hits = stage.scene.rootNode.hitTestWithSegment(from: SCNVector3(from), to: SCNVector3(to),
                                                                   options: [SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.all.rawValue])
                for h in hits where !(h.node.geometry is SCNPlane) {
                    let local = stage.roll.simdConvertPosition(SIMD3<Float>(h.worldCoordinates), from: nil)
                    if best == nil || local.z < best!.z { best = local }
                }
            }
            return best
        }
        var out: [GraphicsEnhancement.Effect] = []
        for b in blobs {
            if layer == .engine {
                // Frame 0 faces up, so screen right = ship's right = -x.
                let x = -Float((b.x - Double(layout.frameWidth) / 2) * unit)
                if let t = tail(atX: x) ?? tail(atX: x * 0.7) ?? tail(atX: 0) {
                    let radius = min(0.12, max(0.07, b.radius * unit * 1.2))
                    out.append(.init(layer: layer, at: [Double(t.x), Double(t.y), Double(t.z) - 0.02],
                                     radius: radius, color: b.color))
                }
                continue
            }
            var hit: SCNVector3?
            search: for r in [0.0, 1, 2, 3, 4, 6] {
                for (ox, oy) in r == 0 ? [(0.0, 0.0)] : [(r, 0), (-r, 0), (0, r), (0, -r), (r, r), (-r, r), (r, -r), (-r, -r)] {
                    if let h = ray(b.x + ox, b.y + oy) { hit = h; break search }
                }
            }
            guard let world = hit else { continue }
            let local = stage.roll.convertPosition(world, from: nil)
            let big = b.coverage > 0.02
            let floor = layer == .engine ? 0.07 : 0.03     // an engine glow has to read as thrust
            let radius = min(big ? 0.10 : 0.14, max(floor, b.radius * unit * 1.2))
            let k = big ? 0.6 : 1.0
            out.append(.init(layer: layer, at: [Double(local.x), Double(local.y), Double(local.z)],
                             radius: radius, color: b.color.map { $0 * k }))
        }
        return out
    }

    /// Front three-quarter from slightly above, transparent, about 85% of `size`².
    public func portrait(model: SCNNode, descriptor: GraphicsEnhancement, size: Int) -> CGImage? {
        var settings = descriptor.bake ?? .init()
        settings.pitch = 35   // the shipyard pictures look down a little more steeply than flight
        let stage = ModelStage(model: model, settings: settings, studio: true)
        stage.prepareEffects(for: descriptor)
        stage.setPass(.hull(baked: stage.layersPresent.subtracting([.engine])))
        renderer.scene = stage.scene
        renderer.pointOfView = stage.camera
        defer { renderer.scene = nil }
        stage.pose(heading: 225 * .pi / 180, bank: 0)
        return framed(stage, size: size)
    }

    /// Starts zoomed out so the first measurement isn't clipped.
    private func framed(_ stage: ModelStage, size: Int) -> CGImage? {
        let px = CGSize(width: size, height: size)
        stage.orthographicScale = 3
        for _ in 0..<2 {
            guard let img = snapshot(px), let b = ClassicFootprint.bounds(of: img) else { break }
            let unit = 2 * stage.orthographicScale / Double(size)   // world units per pixel
            let dx = Float((b.midX - Double(size) / 2) * unit), dy = Float((Double(size) / 2 - b.midY) * unit)
            stage.camera.simdWorldPosition += stage.camera.simdWorldRight * dx + stage.camera.simdWorldUp * dy
            stage.orthographicScale *= Double(max(b.width, b.height)) / (Double(size) * 0.85)
        }
        return snapshot(px)
    }

    public func view(model: SCNNode, settings base: GraphicsEnhancement.BakeSettings,
                     heading: Double, pitch: Double, size: Int) -> CGImage? {
        var settings = base
        settings.pitch = pitch
        let stage = ModelStage(model: model, settings: settings)
        stage.setPass(.hull(baked: []))
        renderer.scene = stage.scene
        renderer.pointOfView = stage.camera
        defer { renderer.scene = nil }
        stage.pose(heading: heading * .pi / 180, bank: 0)
        return framed(stage, size: size)
    }

    public func calibrateLive(model: SCNNode, descriptor: GraphicsEnhancement, layout: BakeLayout,
                              classic: SpriteSheet?) -> LiveHullCalibration {
        let stage = ModelStage(model: model, settings: descriptor.bake ?? .init())
        stage.prepareEffects(for: descriptor)
        stage.setPass(.hull(baked: []))
        defer { renderer.scene = nil }
        let s = 2.0   // the fit compares ratios, so any scale measures the same; 2 rounds less
        fit(stage: stage, layout: layout, classic: classic, scale: s)
        var light = 1.0
        if let classic, descriptor.bake?.exposure == nil, descriptor.bake?.atmosphere == nil {
            light = matchBrightness(stage: stage, layout: layout, classic: classic, scale: s)
        }
        return LiveHullCalibration(orthographicScale: stage.orthographicScale, lightScale: light)
    }

    public func bake(model: SCNNode, settings: GraphicsEnhancement.BakeSettings, layout: BakeLayout,
                     classic: SpriteSheet?, scale: Double, stats: inout Stats) -> HDAtlas? {
        bake(model: model, descriptor: GraphicsEnhancement(kind: .model, bake: settings), layout: layout,
             classic: classic, overlays: [], scale: scale, stats: &stats)?.base
    }

    private func render(_ stage: ModelStage, layout: BakeLayout, scale s: Double, stats: inout Stats) -> HDAtlas? {
        renderer.scene = stage.scene
        renderer.pointOfView = stage.camera
        let fw = Int((Double(layout.frameWidth) * s).rounded()), fh = Int((Double(layout.frameHeight) * s).rounded())
        let size = CGSize(width: fw, height: fh)
        guard let ctx = HDAtlas.makeContext(width: layout.columns * fw, height: layout.rows * fh) else { return nil }
        for i in 0..<layout.frameCount {
            let pose = layout.pose(frame: i)
            stage.pose(pose.set, heading: pose.heading)
            guard let img = snapshot(size) else { continue }
            let col = i % layout.columns, row = i / layout.columns
            ctx.draw(img, in: CGRect(x: col * fw, y: (layout.rows - 1 - row) * fh, width: fw, height: fh))
            stats.frames += 1
        }
        guard let image = ctx.makeImage() else { return nil }
        return HDAtlas(image: image, frameWidth: layout.frameWidth, frameHeight: layout.frameHeight,
                       frameCount: layout.frameCount, columns: layout.columns, pixelScale: s)
    }

    func snapshot(_ size: CGSize) -> CGImage? {
        let image = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        #if canImport(AppKit)
        var rect = CGRect(origin: .zero, size: size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        #else
        return image.cgImage
        #endif
    }
}

/// Keyed by model bytes, settings, layout and scale.
public final class HDBakeCache: @unchecked Sendable {
    public let directory: URL
    /// Bump when renderer output changes.
    public static let version = 13   // 13: planets fit to their atmosphere shell

    public convenience init?(subdirectory: String = "NovaSwift/HDBakes") {
        guard let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true) else { return nil }
        self.init(directory: caches.appendingPathComponent(subdirectory, isDirectory: true))
    }

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func key(contentKey: String, settings: GraphicsEnhancement.BakeSettings, layout: BakeLayout,
                           scale: Double) -> String {
        key(contentKey: contentKey, descriptor: GraphicsEnhancement(kind: .model, bake: settings),
            layout: layout, scale: scale, part: "hull")
    }

    public static func key(contentKey: String, descriptor: GraphicsEnhancement, layout: BakeLayout,
                           scale: Double, part: String) -> String {
        var d = descriptor
        d.file = nil; d.blob = nil; d.sprite = nil
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        let s = ((try? enc.encode(d)).map { String(decoding: $0, as: UTF8.self) } ?? "") + "|" + part
        let l = (try? enc.encode(layout.sets)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let text = "v\(version)|\(contentKey)|\(s)|\(layout.frameWidth)x\(layout.frameHeight)x\(layout.frameCount)/\(layout.framesPerSet)|\(l)|\(scale)"
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func load(_ key: String, layout: BakeLayout, scale: Double) -> HDAtlas? {
        guard let image = loadImage(key) else { return nil }
        return HDAtlas(image: image, frameWidth: layout.frameWidth, frameHeight: layout.frameHeight,
                       frameCount: layout.frameCount, columns: layout.columns, pixelScale: scale)
    }

    /// Raw form, or an older PNG rewritten as raw.
    public func loadImage(_ key: String) -> CGImage? {
        #if canImport(Compression)
        if let data = try? Data(contentsOf: directory.appendingPathComponent(key + ".nsa"), options: .mappedIfSafe),
           let image = HDAtlas.decodeRaw(data) {
            return image
        }
        #endif
        let png = directory.appendingPathComponent(key + ".png")
        guard let data = try? Data(contentsOf: png), let image = HDAtlas.decodePNG(data) else { return nil }
        #if canImport(Compression)
        if let raw = HDAtlas.encodeRaw(image),
           (try? raw.write(to: directory.appendingPathComponent(key + ".nsa"), options: .atomic)) != nil {
            try? FileManager.default.removeItem(at: png)
        }
        #endif
        return image
    }

    public func store(_ key: String, _ atlas: HDAtlas) {
        store(key, image: atlas.image)
    }

    public func store(_ key: String, image: CGImage) {
        #if canImport(Compression)
        if let data = HDAtlas.encodeRaw(image) {
            try? data.write(to: directory.appendingPathComponent(key + ".nsa"), options: .atomic)
            return
        }
        #endif
        guard let data = HDAtlas.encodePNG(image) else { return }
        try? data.write(to: directory.appendingPathComponent(key + ".png"), options: .atomic)
    }

    public func loadList(_ key: String) -> [String]? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(key + ".layers.json")) else { return nil }
        return try? JSONDecoder().decode([String].self, from: data)
    }

    public func storeList(_ key: String, _ list: [String]) {
        guard let data = try? JSONEncoder().encode(list.sorted()) else { return }
        try? data.write(to: directory.appendingPathComponent(key + ".layers.json"), options: .atomic)
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}

public enum HDAssetPipeline {
    public enum PipelineError: Error, CustomStringConvertible {
        case unreadable
        case noRenderer
        case bakeFailed
        public var description: String {
            switch self {
            case .unreadable: return "asset could not be read"
            case .noRenderer: return "no Metal device for model rendering"
            case .bakeFailed: return "model rendering failed"
            }
        }
    }

    private static let bakeLock = NSLock()
    nonisolated(unsafe) private static var sharedBaker: ModelBaker?

    public static func bakeScale(_ e: ResolvedGraphicsEnhancement, layout: BakeLayout, maxScale: Double) -> Double {
        let wanted = min(maxScale, e.descriptor.bake?.scale ?? maxScale)
        return HDAtlas.clampScale(wanted, logicalWidth: layout.columns * layout.frameWidth,
                                  logicalHeight: layout.rows * layout.frameHeight)
    }

    public struct OverlayTarget {
        public let spriteID: Int
        public let target: ModelBaker.LayerTarget
        public init(spriteID: Int, target: ModelBaker.LayerTarget) { self.spriteID = spriteID; self.target = target }
    }

    public static func portrait(for e: ResolvedGraphicsEnhancement, size: Int = 512,
                                cache: HDBakeCache?) throws -> CGImage? {
        guard e.descriptor.kind == .model else { return nil }
        guard let content = e.source.contentKey() else { throw PipelineError.unreadable }
        let layout = BakeLayout(frameWidth: size, frameHeight: size, frameCount: 1, framesPerSet: 1, sets: [.level])
        let key = HDBakeCache.key(contentKey: content, descriptor: e.descriptor, layout: layout, scale: 1, part: "portrait-v2")   // v2: studio light, centred, 225°/35°
        if let hit = cache?.load(key, layout: layout, scale: 1) { return hit.image }
        let model = try ModelLoader.load(e.source)
        bakeLock.lock(); defer { bakeLock.unlock() }
        if sharedBaker == nil { sharedBaker = ModelBaker() }
        guard let baker = sharedBaker, let image = baker.portrait(model: model, descriptor: e.descriptor, size: size)
        else { throw PipelineError.bakeFailed }
        cache?.store(key, HDAtlas(image: image, frameWidth: size, frameHeight: size, frameCount: 1, columns: 1, pixelScale: 1))
        return image
    }

    /// Older bakes of light-matched models measured an empty scene; this invalidates them.
    static func matchedPart(_ d: GraphicsEnhancement) -> String {
        d.kind == .model && d.bake?.exposure == nil && d.bake?.atmosphere == nil ? "matched-" : ""
    }

    /// A passed `model` is cloned, never placed.
    public static func liveCalibration(for e: ResolvedGraphicsEnhancement, classic: SpriteSheet, layout: BakeLayout,
                                       model loaded: SCNNode? = nil, cache: HDBakeCache?) throws -> LiveHullCalibration {
        guard e.descriptor.kind == .model, let key = liveCacheKey(for: e, layout: layout) else { throw PipelineError.unreadable }
        if let list = cache?.loadList(key), list.count == 2, let o = Double(list[0]), let l = Double(list[1]) {
            return LiveHullCalibration(orthographicScale: o, lightScale: l)
        }
        let model = try loaded.map(ModelLoader.instance(of:)) ?? ModelLoader.load(e.source)
        bakeLock.lock(); defer { bakeLock.unlock() }
        if sharedBaker == nil { sharedBaker = ModelBaker() }
        guard let baker = sharedBaker else { throw PipelineError.noRenderer }
        let c = baker.calibrateLive(model: model, descriptor: e.descriptor, layout: layout, classic: classic)
        cache?.storeList(key, [String(c.orthographicScale), String(c.lightScale)])
        return c
    }

    public static func liveCacheKey(for e: ResolvedGraphicsEnhancement, layout: BakeLayout) -> String? {
        guard let content = e.source.contentKey() else { return nil }
        return HDBakeCache.key(contentKey: content, descriptor: e.descriptor, layout: layout, scale: 1, part: "live-v5")   // v5: light match measures the model
    }

    public static func atlas(for e: ResolvedGraphicsEnhancement, classic: SpriteSheet, layout: BakeLayout,
                             maxScale: Double, cache: HDBakeCache?) throws -> HDAtlas {
        let all = try atlases(for: e, classic: classic, layout: layout, overlays: [], maxScale: maxScale, cache: cache)
        guard let base = all[e.spriteID] else { throw PipelineError.bakeFailed }
        return base
    }

    public static func shield(for e: ResolvedGraphicsEnhancement, hull: HDAtlas, frames: Int,
                              color: [Double], cache: HDBakeCache?) -> HDAtlas? {
        let n = min(frames, hull.frameCount)
        guard n > 0, color.count == 3 else { return nil }
        let fw = Int((Double(hull.frameWidth) * HDShield.frameGrowth).rounded())
        let fh = Int((Double(hull.frameHeight) * HDShield.frameGrowth).rounded())
        let layout = BakeLayout(frameWidth: fw, frameHeight: fh, frameCount: n, framesPerSet: n, sets: [.level])
        let content = e.source.contentKey()
        let key = content.map {
            HDBakeCache.key(contentKey: $0, descriptor: e.descriptor, layout: layout, scale: hull.pixelScale,
                            part: matchedPart(e.descriptor) + "shield-v1-" + color.map { String(format: "%.3f", $0) }.joined(separator: ","))
        }
        if let cache, let key, let hit = cache.load(key, layout: layout, scale: hull.pixelScale) { return hit }
        guard let made = HDShield.make(from: hull, frames: n, color: color) else { return nil }
        if let cache, let key { cache.store(key, made) }
        return made
    }

    public static func atlases(for e: ResolvedGraphicsEnhancement, classic: SpriteSheet, layout: BakeLayout,
                               overlays: [OverlayTarget], maxScale: Double,
                               cache: HDBakeCache?) throws -> [Int: HDAtlas] {
        switch e.descriptor.kind {
        case .sprite:
            // So PNG decode isn't repeated every launch.
            let key = e.source.contentKey().map {
                HDBakeCache.key(contentKey: $0, descriptor: e.descriptor, layout: layout, scale: maxScale, part: "sprite-v1")
            }
            if let cache, let key, let image = cache.loadImage(key) {
                let columns = min(e.descriptor.effectiveColumns, classic.frameCount)
                let rows = (classic.frameCount + columns - 1) / columns
                let cap = HDAtlas.clampScale(maxScale, logicalWidth: columns * classic.frameWidth,
                                             logicalHeight: rows * classic.frameHeight)
                let atlas = HDAtlas(image: image, frameWidth: classic.frameWidth, frameHeight: classic.frameHeight,
                                    frameCount: classic.frameCount, columns: columns,
                                    pixelScale: min(e.descriptor.effectiveScale, cap))
                return [e.spriteID: atlas]
            }
            guard let data = e.source.loadData() else { throw PipelineError.unreadable }
            let atlas = try HDAtlas.load(data, descriptor: e.descriptor, classic: classic, maxScale: maxScale)
            if let cache, let key { cache.store(key, atlas) }
            return [e.spriteID: atlas]
        case .model:
            let scale = bakeScale(e, layout: layout, maxScale: maxScale)
            guard let content = e.source.contentKey() else { throw PipelineError.unreadable }
            func layerLayout(_ t: ModelBaker.LayerTarget) -> BakeLayout {
                BakeLayout(frameWidth: t.frameWidth, frameHeight: t.frameHeight, frameCount: t.frameCount,
                           framesPerSet: layout.framesPerSet, sets: layout.sets)
            }
            // A manifest of produced overlays is cached so warm loads don't re-render.
            let hullKey = HDBakeCache.key(contentKey: content, descriptor: e.descriptor, layout: layout,
                                          scale: scale, part: matchedPart(e.descriptor) + "hull+" + overlays.map { "\($0.target.layer.rawValue)\($0.target.frameWidth)x\($0.target.frameHeight)x\($0.target.frameCount)" }.joined(separator: ","))
            if let cache, let hull = cache.load(hullKey, layout: layout, scale: scale), let made = cache.loadList(hullKey) {
                var out = [e.spriteID: hull]
                for o in overlays where made.contains(o.target.layer.rawValue) {
                    let k = HDBakeCache.key(contentKey: content, descriptor: e.descriptor, layout: layerLayout(o.target),
                                            scale: scale, part: o.target.layer.rawValue)
                    if let a = cache.load(k, layout: layerLayout(o.target), scale: scale) { out[o.spriteID] = a }
                }
                return out
            }
            let model = try ModelLoader.load(e.source)
            bakeLock.lock(); defer { bakeLock.unlock() }
            if sharedBaker == nil { sharedBaker = ModelBaker() }
            guard let baker = sharedBaker else { throw PipelineError.noRenderer }
            var stats = ModelBaker.Stats()
            guard let result = baker.bake(model: model, descriptor: e.descriptor, layout: layout, classic: classic,
                                          overlays: overlays.map(\.target), scale: scale, stats: &stats)
            else { throw PipelineError.bakeFailed }
            var out = [e.spriteID: result.base]
            cache?.store(hullKey, result.base)
            for o in overlays {
                guard let a = result.layers[o.target.layer] else { continue }
                out[o.spriteID] = a
                cache?.store(HDBakeCache.key(contentKey: content, descriptor: e.descriptor, layout: layerLayout(o.target),
                                             scale: scale, part: o.target.layer.rawValue), a)
            }
            cache?.storeList(hullKey, result.layers.keys.map(\.rawValue))
            Log.graphics.info("HD: baked sprite \(e.spriteID, privacy: .public) + \(result.layers.count, privacy: .public) effect layer(s) — \(stats.frames, privacy: .public) frames at \(scale, privacy: .public)x in \(Int(stats.seconds * 1000), privacy: .public) ms")
            return out
        }
    }
}
#endif

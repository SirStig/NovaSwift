import Foundation
import NovaSwiftKit

#if canImport(NovaSwiftHD) && os(macOS)
import NovaSwiftHD
import SceneKit
import simd
import ImageIO
import UniformTypeIdentifiers
#endif

/// Same catalog as `GameLibrary.graphicsCatalog`. USDZ hulls go through NovaSwiftHD (SceneKit, macOS only; elsewhere sprites); glTF is loaded by Godot.
enum HDFlight {
    /// Median and upper-quartile luma of opaque pixels; what `matchBrightness` targets.
    static func tones(of sheet: SpriteSheet, frames: [Int]) -> (mid: Double, high: Double)? {
        var hist = [Int](repeating: 0, count: 256)
        let stride = sheet.surfaceWidth * 4
        for f in frames where f >= 0 && f < sheet.frameCount {
            let ox = (f % SpriteSheet.framesPerRow) * sheet.frameWidth
            let oy = (f / SpriteSheet.framesPerRow) * sheet.frameHeight
            for y in 0..<sheet.frameHeight {
                let row = (oy + y) * stride
                for x in 0..<sheet.frameWidth {
                    let i = row + (ox + x) * 4
                    guard i + 3 < sheet.rgba.count, sheet.rgba[i + 3] > 200 else { continue }
                    hist[(Int(sheet.rgba[i]) * 54 + Int(sheet.rgba[i + 1]) * 183 + Int(sheet.rgba[i + 2]) * 19) >> 8] += 1
                }
            }
        }
        let total = hist.reduce(0, +)
        guard total > 0 else { return nil }
        func at(_ q: Double) -> Double {
            var seen = 0
            for (v, c) in hist.enumerated() { seen += c; if Double(seen) >= q * Double(total) { return Double(v) / 255 } }
            return 1
        }
        return (at(0.5), at(0.75))
    }

    static func pngBytes(_ source: GraphicsAssetSource) -> [UInt8]? {
        guard let data = source.loadData(), isPNG(data) else { return nil }
        return [UInt8](data)
    }

    static func isPNG(_ data: Data) -> Bool {
        data.starts(with: [0x89, 0x50, 0x4E, 0x47])
    }

    static let gltfExtensions: Set<String> = ["glb", "gltf"]
    static let sceneKitExtensions: Set<String> = ["usdz", "usd", "usda", "usdc", "scn", "dae", "obj"]

    static func gltfFile(_ source: GraphicsAssetSource, spriteID: Int) -> (ext: String, url: URL)? {
        guard let ext = source.fileExtension, gltfExtensions.contains(ext) else { return nil }
        switch source {
        case .file(let url):
            return (ext, url)
        case .blob(let data):
            guard let url = writeBlob(data, key: source.contentKey(), spriteID: spriteID, ext: ext) else { return nil }
            return (ext, url)
        }
    }

    static func isSceneKitModel(_ source: GraphicsAssetSource) -> Bool {
        guard let ext = source.fileExtension else { return false }
        return sceneKitExtensions.contains(ext)
    }

    static func baseDescription(_ e: ResolvedGraphicsEnhancement, banks: Bool, framesPerSet: Int,
                                overlayLayers: [String]) -> [String: Any] {
        let d = e.descriptor
        let bake = d.bake
        var obj: [String: Any] = [
            "hides": d.hidesClassicOverlays,
            "yaw": bake?.yaw ?? 0,
            "tilt": bake?.tilt ?? 0,
            "fit": bake?.fit ?? 1,
            "rotate": bake?.rotate ?? [],
            "orientation": bake?.orientation ?? [],
            "pitch": bake?.pitch ?? 38,
            "bankRoll": bake?.bankRoll ?? 30,
            "exposure": bake?.exposure ?? 1,
            "atmosphere": bake?.atmosphere != nil,
            // Light-matched unless the pack sets exposure or the model is a planet.
            "matchLight": bake?.exposure == nil && bake?.atmosphere == nil,
            "banks": banks,
            "framesPerSet": framesPerSet,
            "overlayLayers": overlayLayers,
        ]
        if let l = bake?.light, l.count == 3 { obj["light"] = l }
        var names: [String: [String]] = [:]
        for layer in GraphicsEnhancement.EffectLayer.allCases { names[layer.rawValue] = d.nameMatches(layer) }
        obj["layerNames"] = names
        obj["effects"] = (d.effects ?? []).filter { $0.at.count == 3 }.map { fx -> [String: Any] in
            var o: [String: Any] = ["layer": fx.layer.rawValue, "at": fx.at, "radius": fx.radius ?? 0.06]
            o["color"] = fx.color.flatMap { $0.count == 3 ? $0 : nil } ?? [0.55, 0.78, 1.0]
            return o
        }
        return obj
    }

    static func json(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: data, encoding: .utf8) else { return "" }
        return s
    }

    private static func writeBlob(_ data: Data, key: String?, spriteID: Int, ext: String) -> URL? {
        let dir = cacheDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fallback = "sprite-\(spriteID)-\(data.count)-" + data.prefix(8).map { String(format: "%02x", $0) }.joined()
        let safe = String((key ?? fallback).unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
        }.map(Character.init).prefix(120))
        let url = dir.appendingPathComponent("\(safe.isEmpty ? fallback : safe).\(ext)")
        if !FileManager.default.fileExists(atPath: url.path) {
            do { try data.write(to: url, options: .atomic) } catch { return nil }
        }
        return url
    }

    private static func cacheDirectory() -> URL {
        let caches = (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("NovaSwift/GodotHD", isDirectory: true)
    }
}

/// `cells` nil = untouched. Menu index 0 Full, 1 High, 2 Medium, 3 Low.
struct LiveModelDetail: Hashable {
    let cells: Int?
    let texturePixels: Int
    init(index: Int) {
        switch index {
        case 1: cells = 96; texturePixels = 1024
        case 2: cells = 56; texturePixels = 512
        case 3: cells = 32; texturePixels = 512
        default: cells = nil; texturePixels = 1024
        }
    }
}

#if canImport(NovaSwiftHD) && os(macOS)
final class LiveModelStore: @unchecked Sendable {
    struct Ready {
        let json: [String: Any]
        let mesh: [UInt8]
    }
    enum State { case ready(Ready), pending, unavailable }

    private let lock = NSLock()
    private var ready: [String: Ready] = [:]
    private var loading: Set<String> = []
    private var failed: Set<String> = []
    private var generation = 0
    private let bakeCache = HDBakeCache()
    private let modelCache = LiveModelCache()

    func reset() {
        lock.lock(); generation += 1; ready = [:]; loading = []; failed = []; lock.unlock()
    }

    func state(_ e: ResolvedGraphicsEnhancement, classic: SpriteSheet, layout: BakeLayout,
               detail: LiveModelDetail, simple: Bool, base: [String: Any]) -> State {
        let key = "\(e.spriteID)|\(detail.cells ?? 0)|\(detail.texturePixels)|\(simple)"
        lock.lock()
        if let r = ready[key] { lock.unlock(); return .ready(r) }
        if failed.contains(key) { lock.unlock(); return .unavailable }
        if !loading.contains(key) {
            loading.insert(key)
            let gen = generation
            lock.unlock()
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                let made = Self.prepare(e, classic: classic, layout: layout, detail: detail, simple: simple,
                                        base: base, bakeCache: bakeCache, modelCache: modelCache)
                lock.lock(); defer { lock.unlock() }
                loading.remove(key)
                guard gen == generation else { return }
                if let made { ready[key] = made } else { failed.insert(key) }
            }
            return .pending
        }
        lock.unlock()
        return .pending
    }

    private static func prepare(_ e: ResolvedGraphicsEnhancement, classic: SpriteSheet, layout: BakeLayout,
                                detail: LiveModelDetail, simple: Bool, base: [String: Any],
                                bakeCache: HDBakeCache?, modelCache: LiveModelCache?) -> Ready? {
        do {
            let calibration: LiveHullCalibration
            let node: SCNNode
            let key = modelKey(e, detail: detail)
            if let key, let cached = modelCache?.load(key) {
                calibration = try HDAssetPipeline.liveCalibration(for: e, classic: classic, layout: layout, cache: bakeCache)
                node = cached
            } else {
                let loaded = try ModelLoader.load(e.source)
                // Must be measured on the full model, before simplifying.
                calibration = try HDAssetPipeline.liveCalibration(for: e, classic: classic, layout: layout,
                                                                  model: loaded, cache: bakeCache)
                if let cells = detail.cells { MeshSimplifier.simplify(loaded, cells: cells) }
                LiveModelCache.capTextures(loaded, maxPixels: detail.texturePixels)
                if let key { modelCache?.store(loaded, key: key) }
                node = loaded
            }
            guard let dump = LiveModelExport.dump(node, descriptor: e.descriptor, simple: simple) else { return nil }
            var json = base
            json["ext"] = "nvm"
            json["space"] = "roll"
            json["ortho"] = calibration.orthographicScale
            json["lightScale"] = calibration.lightScale
            json["layersPresent"] = dump.layers
            json["simple"] = simple
            NovaSwiftKit.Log.graphics.info("Godot HD: live model \(e.spriteID, privacy: .public) ready")
            return Ready(json: json, mesh: dump.bytes)
        } catch {
            NovaSwiftKit.Log.graphics.error("Godot HD: live model \(e.spriteID, privacy: .public) unavailable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Same disk cache key as the Apple app.
    private static func modelKey(_ e: ResolvedGraphicsEnhancement, detail: LiveModelDetail) -> String? {
        guard let content = e.source.contentKey() else { return nil }
        let layout = BakeLayout(frameWidth: 1, frameHeight: 1, frameCount: 1, framesPerSet: 1, sets: [.level])
        return HDBakeCache.key(contentKey: content, descriptor: e.descriptor, layout: layout, scale: 1,
                               part: "live-model-v\(LiveModelCache.version)-\(detail.cells ?? 0)-\(detail.texturePixels)")
    }
}

/// Little-endian: `NVM2`, texture count, geometry count; textures as size + PNG; geometry as vertex count, flags (1 normals, 2 uvs), arrays, element count; per element layer (0 none, 1 engine, 2 lights, 3 weapons), material, index count, UInt32 indices (clockwise).
enum LiveModelExport {
    static let magic: UInt32 = 0x4E564D32
    private static let layers: [GraphicsEnhancement.EffectLayer] = [.engine, .lights, .weapons]

    static func dump(_ model: SCNNode, descriptor: GraphicsEnhancement, simple: Bool) -> (bytes: [UInt8], layers: [String])? {
        let stage = ModelStage(model: ModelLoader.instance(of: model), settings: descriptor.bake ?? .init())
        var textures: [Data] = []
        var textureIndex: [ObjectIdentifier: Int32] = [:]
        var urlIndex: [URL: Int32] = [:]
        var geos = Data()
        var geoCount: UInt32 = 0
        var present: Set<String> = []
        for fx in descriptor.effects ?? [] where fx.at.count == 3 { present.insert(fx.layer.rawValue) }

        func texture(_ p: SCNMaterialProperty) -> Int32 {
            let c = p.contents
            if let url = c as? URL ?? (c as? String).map({ URL(fileURLWithPath: $0) }) {
                if let i = urlIndex[url] { return i }
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let img = CGImageSourceCreateImageAtIndex(src, 0, nil), let png = pngData(img) else { return -1 }
                textures.append(png); let i = Int32(textures.count - 1); urlIndex[url] = i
                return i
            }
            var image: CGImage?
            if let any = c as AnyObject?, CFGetTypeID(any) == CGImage.typeID { image = (any as! CGImage) }
            if image == nil, let ns = c as? NSImage { image = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            guard let img = image, let obj = c as AnyObject? else { return -1 }
            if let i = textureIndex[ObjectIdentifier(obj)] { return i }
            guard let png = pngData(img) else { return -1 }
            textures.append(png); let i = Int32(textures.count - 1); textureIndex[ObjectIdentifier(obj)] = i
            return i
        }

        stage.roll.enumerateHierarchy { node, _ in
            guard let g = node.geometry else { return }
            let srcs = g.sources
            guard let pk = srcs.firstIndex(where: { $0.semantic == .vertex }) else { return }
            let pos = readVectors(srcs[pk], components: 3)
            guard !pos.isEmpty else { return }
            let nk = srcs.firstIndex(where: { $0.semantic == .normal })
            let tk = srcs.firstIndex(where: { $0.semantic == .texcoord })
            let nrm = nk.map { readVectors(srcs[$0], components: 3) } ?? []
            let uv = tk.map { readVectors(srcs[$0], components: 2) } ?? []
            // SceneKit corners share one index, or (USD face-varying) one channel per source; Godot wants one per vertex.
            var remap: [SIMD3<Int32>: UInt32] = [:]
            var corners: [SIMD3<Int32>] = []
            var hasN = !nrm.isEmpty, hasUV = !uv.isEmpty
            var elementIndices: [(Int, [UInt32])] = []
            for (i, el) in g.elements.enumerated() {
                let tris = cornerIndices(el, sources: srcs.count)
                guard !tris.idx.isEmpty else { continue }
                let ch = tris.channels
                var out: [UInt32] = []
                out.reserveCapacity(tris.idx.count / ch)
                var tri = [UInt32](repeating: 0, count: 3)
                for t in 0..<(tris.idx.count / (3 * ch)) {
                    var whole = true
                    for v in 0..<3 {
                        let c = (t * 3 + v) * ch
                        let pi = Int(tris.idx[c + (ch == 1 ? 0 : pk)])
                        guard pi < pos.count else { whole = false; break }
                        var ni = -1, ti = -1
                        if let nk, hasN {
                            ni = Int(tris.idx[c + (ch == 1 ? 0 : nk)])
                            if ni >= nrm.count { hasN = false; ni = -1 }
                        }
                        if let tk, hasUV {
                            ti = Int(tris.idx[c + (ch == 1 ? 0 : tk)])
                            if ti >= uv.count { hasUV = false; ti = -1 }
                        }
                        let key = SIMD3<Int32>(Int32(pi), Int32(ni), Int32(ti))
                        if let found = remap[key] {
                            tri[v] = found
                        } else {
                            let id = UInt32(corners.count)
                            remap[key] = id
                            corners.append(key)
                            tri[v] = id
                        }
                    }
                    // SceneKit winds front faces counter-clockwise, Godot clockwise: unswapped, the hull renders inside out.
                    if whole { out.append(tri[0]); out.append(tri[2]); out.append(tri[1]) }
                }
                if !out.isEmpty { elementIndices.append((i, out)) }
            }
            guard !corners.isEmpty, !elementIndices.isEmpty else { return }
            let m = node.simdConvertTransform(matrix_identity_float4x4, to: stage.roll)
            let nm = simd_inverse(simd_transpose(m))
            let layer = classify(node, stop: stage.roll, descriptor: descriptor)
            if let layer { present.insert(layer.rawValue) }

            var block = Data()
            put(&block, UInt32(corners.count))
            put(&block, UInt32((hasN ? 1 : 0) | (hasUV ? 2 : 0)))
            for k in corners {
                let p = pos[Int(k.x)]
                let w = m * SIMD4<Float>(p[0], p[1], p[2], 1)
                put(&block, w.x); put(&block, w.y); put(&block, w.z)
            }
            if hasN {
                for k in corners {
                    // Short normals: point up.
                    let n = k.y >= 0 ? nrm[Int(k.y)] : [0, 1, 0]
                    let t = nm * SIMD4<Float>(n[0], n[1], n[2], 0)
                    let v = SIMD3(t.x, t.y, t.z)
                    let len = simd_length(v)
                    let u = len > 1e-6 ? v / len : SIMD3<Float>(0, 1, 0)
                    put(&block, u.x); put(&block, u.y); put(&block, u.z)
                }
            }
            if hasUV {
                for k in corners {
                    let t = k.z >= 0 ? uv[Int(k.z)] : [0, 0]
                    put(&block, t[0]); put(&block, t[1])
                }
            }
            var elements = Data()
            var elementCount: UInt32 = 0
            for (i, idx) in elementIndices {
                let mat = g.materials.isEmpty ? SCNMaterial() : g.materials[i % g.materials.count]
                put(&elements, UInt32(layer.flatMap { layers.firstIndex(of: $0).map { $0 + 1 } } ?? 0))
                putMaterial(&elements, mat, simple: simple, texture: texture)
                put(&elements, UInt32(idx.count))
                for v in idx { put(&elements, v) }
                elementCount += 1
            }
            guard elementCount > 0 else { return }
            put(&block, elementCount)
            block.append(elements)
            geos.append(block)
            geoCount += 1
        }
        guard geoCount > 0 else { return nil }
        var out = Data()
        put(&out, magic)
        put(&out, UInt32(textures.count))
        put(&out, geoCount)
        for t in textures { put(&out, UInt32(t.count)); out.append(t) }
        out.append(geos)
        return ([UInt8](out), present.sorted())
    }

    static func writeProbe(to url: URL) -> Bool {
        let root = SCNNode()
        let cone = SCNNode(geometry: SCNCone(topRadius: 0, bottomRadius: 0.5, height: 2))
        cone.eulerAngles.x = .pi / 2
        cone.name = "hull"
        root.addChildNode(cone)
        for (x, c, name) in [(Float(0.9), NSColor.red, "engine_pod"), (Float(-0.9), NSColor.green, "wing")] {
            let wing = SCNNode(geometry: SCNBox(width: 0.8, height: 0.15, length: 0.5, chamferRadius: 0))
            let m = SCNMaterial()
            m.diffuse.contents = c
            m.metalness.contents = NSNumber(value: 0.25)
            m.roughness.contents = NSNumber(value: 0.6)
            m.lightingModel = .physicallyBased
            wing.geometry?.materials = [m]
            wing.position = SCNVector3(x, 0, -0.6)
            wing.name = name
            root.addChildNode(wing)
        }
        let scene = SCNScene()
        scene.rootNode.addChildNode(root)
        // SceneKit's USD writer throws if elements outnumber materials, so pad them.
        scene.rootNode.enumerateHierarchy { node, _ in
            guard let g = node.geometry, g.elementCount > g.materials.count else { return }
            let m = g.firstMaterial ?? SCNMaterial()
            g.materials = (0..<g.elementCount).map { i in i < g.materials.count ? g.materials[i] : m }
        }
        return scene.write(to: url, options: nil, delegate: nil, progressHandler: nil)
    }

    private static func classify(_ node: SCNNode, stop: SCNNode, descriptor: GraphicsEnhancement) -> GraphicsEnhancement.EffectLayer? {
        var names: [String] = node.geometry?.materials.compactMap(\.name) ?? []
        var n: SCNNode? = node
        while let cur = n, cur !== stop { if let nm = cur.name { names.append(nm) }; n = cur.parent }
        let lower = names.map { $0.lowercased() }
        for layer in GraphicsEnhancement.EffectLayer.allCases {
            let keys = descriptor.nameMatches(layer)
            if lower.contains(where: { name in keys.contains { name.contains($0) } }) { return layer }
        }
        return nil
    }

    /// 76 bytes: diffuse rgba, diffuse tex, metalness, metal tex, roughness, rough tex, emission rgb, emission tex, normal tex, lighting (0 PBR, 1 blinn/phong, 2 lambert, 3 constant), double sided, opacity, metal channel, rough channel.
    private static func putMaterial(_ out: inout Data, _ m: SCNMaterial, simple: Bool,
                                    texture: (SCNMaterialProperty) -> Int32) {
        let diffuse = color(m.diffuse) ?? SIMD4<Float>(1, 1, 1, 1)
        put(&out, diffuse.x); put(&out, diffuse.y); put(&out, diffuse.z); put(&out, diffuse.w)
        put(&out, texture(m.diffuse))
        put(&out, scalar(m.metalness) ?? 0); put(&out, texture(m.metalness))
        put(&out, scalar(m.roughness) ?? 0.5); put(&out, texture(m.roughness))
        let e = color(m.emission) ?? SIMD4<Float>(0, 0, 0, 1)
        put(&out, e.x); put(&out, e.y); put(&out, e.z); put(&out, texture(m.emission))
        put(&out, texture(m.normal))
        var model: UInt32 = 0
        switch m.lightingModel {
        case .blinn, .phong: model = 1
        case .lambert: model = 2
        case .constant, .shadowOnly: model = 3
        default: model = 0
        }
        if simple, model != 3 { model = 2 }
        put(&out, model)
        put(&out, UInt32(m.isDoubleSided ? 1 : 0))
        put(&out, Float(m.transparency))
        // ORM maps keep metalness in blue, roughness in green. 0 red to 3 alpha.
        put(&out, channel(m.metalness.textureComponents))
        put(&out, channel(m.roughness.textureComponents))
    }

    private static func channel(_ mask: SCNColorMask) -> UInt32 {
        switch mask {
        case .green: return 1
        case .blue: return 2
        case .alpha: return 3
        default: return 0
        }
    }

    private static func color(_ p: SCNMaterialProperty) -> SIMD4<Float>? {
        let k = Float(p.intensity)
        if let c = p.contents as? NSColor, let s = c.usingColorSpace(.sRGB) {
            return SIMD4(Float(s.redComponent) * k, Float(s.greenComponent) * k, Float(s.blueComponent) * k, Float(s.alphaComponent))
        }
        if let any = p.contents as AnyObject?, CFGetTypeID(any) == CGColor.typeID {
            let cg = any as! CGColor
            if let s = cg.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
               let c = s.components, c.count >= 3 {
                return SIMD4(Float(c[0]) * k, Float(c[1]) * k, Float(c[2]) * k, c.count > 3 ? Float(c[3]) : 1)
            }
        }
        if let n = p.contents as? NSNumber { let v = n.floatValue * k; return SIMD4(v, v, v, 1) }
        // SceneKit multiplies an image by white; intensity still scales it.
        if p.contents != nil { return SIMD4(k, k, k, 1) }
        return nil
    }

    private static func scalar(_ p: SCNMaterialProperty) -> Float? {
        if let n = p.contents as? NSNumber { return n.floatValue * Float(p.intensity) }
        if let c = color(p) { return c.x }
        return nil
    }

    private static func pngData(_ img: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Float or double, never assume alignment.
    private static func readVectors(_ src: SCNGeometrySource, components want: Int) -> [[Float]] {
        let count = src.vectorCount
        let bpc = src.bytesPerComponent
        guard count > 0, src.usesFloatComponents, bpc == 4 || bpc == 8,
              src.componentsPerVector >= min(want, 2) else { return [] }
        let stride = src.dataStride, offset = src.dataOffset, comps = src.componentsPerVector
        let need = (count - 1) * stride + offset + min(comps, want) * bpc
        var out: [[Float]] = []
        out.reserveCapacity(count)
        src.data.withUnsafeBytes { raw in
            guard raw.count >= need else { return }
            for i in 0..<count {
                let at = i * stride + offset
                var v = [Float](repeating: 0, count: want)
                for c in 0..<min(comps, want) {
                    v[c] = bpc == 8 ? Float(raw.loadUnaligned(fromByteOffset: at + c * 8, as: Double.self))
                                    : raw.loadUnaligned(fromByteOffset: at + c * 4, as: Float.self)
                }
                out.append(v)
            }
        }
        return out
    }

    /// `channels` per corner is 1 (shared) or one per source in order; empty if unreadable.
    private static func cornerIndices(_ element: SCNGeometryElement, sources: Int) -> (idx: [UInt32], channels: Int) {
        guard element.primitiveType == .triangles else { return ([], 1) }
        let bpi = element.bytesPerIndex
        guard bpi == 1 || bpi == 2 || bpi == 4 else { return ([], 1) }
        let ch = max(1, element.indicesChannelCount)
        guard ch == 1 || ch == sources else { return ([], 1) }
        let n = element.primitiveCount * 3 * ch
        var out: [UInt32] = []
        element.data.withUnsafeBytes { raw in
            guard n > 0, raw.count >= n * bpi else { return }
            out.reserveCapacity(n)
            for i in 0..<n {
                let off = i * bpi
                switch bpi {
                case 1: out.append(UInt32(raw.load(fromByteOffset: off, as: UInt8.self)))
                case 2: out.append(UInt32(raw.loadUnaligned(fromByteOffset: off, as: UInt16.self)))
                default: out.append(raw.loadUnaligned(fromByteOffset: off, as: UInt32.self))
                }
            }
        }
        return (out, ch)
    }

    private static func put(_ out: inout Data, _ v: UInt32) {
        var x = v.littleEndian
        withUnsafeBytes(of: &x) { out.append(contentsOf: $0) }
    }
    private static func put(_ out: inout Data, _ v: Int32) { put(&out, UInt32(bitPattern: v)) }
    private static func put(_ out: inout Data, _ v: Float) { put(&out, v.bitPattern) }
}
#endif

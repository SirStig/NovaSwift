import Foundation
import SpriteKit
import SceneKit
import Metal
import NovaSwiftKit
import NovaSwiftHD
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// The live HD layer: the graphics packs' HD sprites and 3D models, ready to
/// draw in place of the original sprites (docs/development/HD_PACKS.md).
///
/// Everything expensive — decoding HD atlases, baking 3D models — happens in
/// `prewarm`, on the loading screen, and bakes persist across launches. In
/// flight, `frames(for:)` only ever hands back finished textures: a sprite
/// whose HD art isn't ready simply draws classic and is prepared in the
/// background, so HD never costs a frame.
///
/// HD textures report the original frame size (their pixels are `pixelScale`
/// times denser), so every node size, radius, exit point and hit-box is the
/// original's; collision always uses the classic masks.
final class HDGraphics: @unchecked Sendable {
    static let shared = HDGraphics()

    private let lock = NSLock()
    private var catalog = GraphicsEnhancementCatalog()
    private var game: NovaGame?
    private var layouts: SpriteLayouts?
    private var enabled = false
    private var maxScale = 2.0
    private var presentation: GameSettings.HullPresentation = .sprites
    private var modelDetail: GameSettings.ModelDetail = .full
    private var simpleLighting = false
    private var liveSheets: [Int: SpriteSheet] = [:]
    /// Kept when a model is evicted, so reload measures nothing.
    private var liveFits: [Int: LiveFit] = [:]
    /// Least recently used first in `liveModelOrder`, capped at `liveModelCap`.
    private var liveModels: [Int: LiveModel] = [:]
    private var liveModelOrder: [Int] = []
    private var liveLoading: Set<Int> = []
    private var liveFailed: Set<Int> = []
    private var generation = 0
    private var readyRevision = 0
    var revision: Int { lock.lock(); defer { lock.unlock() }; return readyRevision }
    private var atlases: [Int: HDAtlas] = [:]
    private var textures: [Int: [SKTexture]] = [:]
    private var shieldAtlases: [Int: HDAtlas] = [:]
    private var shieldTextures: [Int: [SKTexture]] = [:]
    private var pending: Set<Int> = []
    private var failed: Set<Int> = []
    /// Value: whether it replaces the classic overlays (`overlays: hide`, the model default).
    private var modelHulls: [Int: Bool] = [:]
    private var portraits: [Int: CGImage] = [:]
    private var portraitsOnBlack: [Int: CGImage] = [:]
    private var portraitsOnBackdrop: [String: CGImage] = [:]
    private var tintedPortraits: [Int: CGImage] = [:]
    private let hdTextures = NSHashTable<SKTexture>.weakObjects()
    private let bakeCache = HDBakeCache()
    private let liveModelCache = LiveModelCache()

    private(set) var lastSearch: (dirs: [URL], packs: [URL], at: Date)?

    func noteSearch(dirs: [URL], packs: [URL]) {
        lock.lock(); lastSearch = (dirs, packs, Date()); lock.unlock()
    }

    func install(catalog: GraphicsEnhancementCatalog, game: NovaGame, settings: GameSettings) {
        lock.lock(); defer { lock.unlock() }
        self.catalog = catalog
        self.game = game
        layouts = nil
        generation += 1
        atlases = [:]; textures = [:]; pending = []; failed = []; modelHulls = [:]; portraits = [:]; portraitsOnBlack = [:]; portraitsOnBackdrop = [:]; tintedPortraits = [:]
        shieldAtlases = [:]; shieldTextures = [:]
        dropLiveState()
        apply(settings)
        for p in catalog.problems { NovaSwiftKit.Log.graphics.error("HD pack: \(p, privacy: .public)") }
        if !catalog.isEmpty {
            NovaSwiftKit.Log.graphics.info("HD: \(catalog.bySprite.count, privacy: .public) enhanced sprite(s) available")
        }
    }

    func update(settings: GameSettings) {
        lock.lock(); defer { lock.unlock() }
        let oldScale = maxScale, oldDetail = modelDetail
        apply(settings)
        if oldScale != maxScale { atlases = [:]; textures = [:]; failed = []; modelHulls = [:]; shieldAtlases = [:]; shieldTextures = [:]; generation += 1 }
        if oldDetail != modelDetail { liveModels = [:]; liveModelOrder = [] }
    }

    private func apply(_ s: GameSettings) {
        enabled = s.hdGraphics
        maxScale = Double(min(4, max(1, s.hdDetail)))
        presentation = s.hullPresentation
        modelDetail = s.modelDetail
        simpleLighting = s.liveLighting == .simple
    }

    private func dropLiveState() {
        liveSheets = [:]; liveFits = [:]; liveModels = [:]; liveModelOrder = []; liveLoading = []; liveFailed = []
    }

    var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return enabled && !catalog.isEmpty
    }

    /// Prepares `rlëD` enhancements to GPU textures; PICT-sheet sprites are built on first sight. `first` ids go first.
    /// Call off the main thread.
    func prewarm(first: Set<Int> = [], progress: (_ done: Int, _ total: Int) -> Void) {
        lock.lock()
        guard enabled, let game else { lock.unlock(); return }
        // Worker w takes entries w, w+n, ...: front entries start at once.
        let entries = catalog.bySprite.values.sorted {
            (first.contains($0.spriteID) ? 0 : 1, $0.spriteID) < (first.contains($1.spriteID) ? 0 : 1, $1.spriteID)
        }
        let gen = generation
        lock.unlock()
        let start = Date()
        progress(0, entries.count)
        var uploads: [SKTexture] = []
        var done = 0
        let gather = NSLock()
        let workers = max(1, ProcessInfo.processInfo.activeProcessorCount - 1)
        DispatchQueue.concurrentPerform(iterations: workers) { w in
            for i in stride(from: w, to: entries.count, by: workers) {
                let e = entries[i]
                var mine: [SKTexture] = []
                if game.resources.resource(NovaType.rleD, e.spriteID) != nil,
                   let sheet = game.spriteSheet(spriteID: e.spriteID, maskID: 0, frameWidth: 0, frameHeight: 0, frameCount: 0) {
                    prepare(e, classic: sheet, generation: gen)
                    mine += texturesIfReady(id: e.spriteID, frameCount: sheet.frameCount)
                    if let shield = shieldFrames(baseSpriteID: e.spriteID) { mine += shield.prefix(1) }
                }
                gather.lock()
                uploads += mine; done += 1
                progress(done, entries.count)
                gather.unlock()
            }
        }
        for id in first.sorted() { preloadLiveModel(baseSpriteID: id) }
        // Effect layers need building too, or the first ship of a type builds them mid-frame (30-140 ms).
        lock.lock()
        let layerSheets = atlases.filter { textures[$0.key] == nil }
        lock.unlock()
        for (id, atlas) in layerSheets { uploads += texturesIfReady(id: id, frameCount: atlas.frameCount) }
        if !uploads.isEmpty {
            let done = DispatchSemaphore(value: 0)
            SKTexture.preload(uploads) { done.signal() }
            // Time out: if SpriteKit never calls back, textures still upload on first use.
            if done.wait(timeout: .now() + 10) == .timedOut {
                NovaSwiftKit.Log.graphics.error("HD: GPU preload didn't report back in 10 s — continuing")
            }
        }
        let s = stats()
        NovaSwiftKit.Log.graphics.notice("HD: ready — \(s.sheets, privacy: .public) sheet(s), \(s.atlasMB, privacy: .public) MB, \(s.textureSheets, privacy: .public) on GPU, in \(Int(Date().timeIntervalSince(start) * 1000), privacy: .public) ms")
    }

    private func texturesIfReady(id: Int, frameCount: Int) -> [SKTexture] {
        lock.lock()
        if let built = textures[id] { lock.unlock(); return Array(built.prefix(1)) }
        guard let atlas = atlases[id], atlas.frameCount == frameCount else { lock.unlock(); return [] }
        lock.unlock()
        let built = makeTextures(atlas)
        lock.lock()
        textures[id] = built
        for t in built { hdTextures.add(t) }
        lock.unlock()
        return Array(built.prefix(1))
    }

    func stats() -> (enabled: Bool, sheets: Int, atlasMB: Int, textureSheets: Int) {
        lock.lock(); defer { lock.unlock() }
        let bytes = atlases.values.reduce(0) { $0 + $1.byteCount } + shieldAtlases.values.reduce(0) { $0 + $1.byteCount }
        return (enabled && !catalog.isEmpty, atlases.count, bytes / 1_048_576, textures.count)
    }


    private func noteLiveSheet(_ e: ResolvedGraphicsEnhancement, classic: SpriteSheet) {
        guard e.descriptor.kind == .model, e.descriptor.live != false else { return }
        lock.lock(); liveSheets[e.spriteID] = classic; lock.unlock()
    }

    /// nil means draw the sprite (a missing model may still be loading). Main thread only.
    func makeLiveHull(baseSpriteID id: Int) -> LiveHull? {
        lock.lock()
        guard enabled, presentation == .live, let e = catalog.bySprite[id], let classic = liveSheets[id] else {
            lock.unlock(); return nil
        }
        guard let model = liveModels[id], let fit = liveFits[id] else {
            if !liveLoading.contains(id), !liveFailed.contains(id) {
                liveLoading.insert(id)
                let gen = generation, detail = modelDetail
                if layouts == nil, let game { layouts = SpriteLayouts(game: game) }
                let layout = layouts?.layout(for: classic)
                lock.unlock()
                loadLiveModel(e, classic: classic, layout: layout, detail: detail, generation: gen)
            } else {
                lock.unlock()
            }
            return nil
        }
        if let i = liveModelOrder.firstIndex(of: id) { liveModelOrder.remove(at: i) }
        liveModelOrder.append(id)
        let simple = simpleLighting
        lock.unlock()
        return LiveHull(template: model.node, descriptor: e.descriptor, calibration: fit.calibration,
                        overlayLayers: model.overlayLayers, size: fit.size, simpleLighting: simple)
    }

    private func loadLiveModel(_ e: ResolvedGraphicsEnhancement, classic: SpriteSheet, layout: BakeLayout?,
                               detail: GameSettings.ModelDetail, generation gen: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            loadLiveModelNow(e, classic: classic, layout: layout, detail: detail, generation: gen)
        }
    }

    /// The caller has put the hull in `liveLoading`.
    private func loadLiveModelNow(_ e: ResolvedGraphicsEnhancement, classic: SpriteSheet, layout: BakeLayout?,
                                  detail: GameSettings.ModelDetail, generation gen: Int) {
        let layers = Set(overlayTargets(forBase: e.spriteID).map(\.target.layer))
        let start = Date()
        lock.lock(); var fit = liveFits[e.spriteID]; lock.unlock()
        var loaded: SCNNode?
        do {
            guard let layout else { throw HDAssetPipeline.PipelineError.unreadable }
            let key = liveModelKey(e, detail: detail)
            if let key, let cached = liveModelCache?.load(key) {
                if fit == nil {   // no model passed: on a miss the full model is opened for it
                    let c = try HDAssetPipeline.liveCalibration(for: e, classic: classic, layout: layout, cache: bakeCache)
                    fit = LiveFit(calibration: c, size: CGSize(width: layout.frameWidth, height: layout.frameHeight))
                }
                loaded = cached
            } else {
                let node = try ModelLoader.load(e.source)
                if fit == nil {   // measured on the full model, before any simplifying
                    let c = try HDAssetPipeline.liveCalibration(for: e, classic: classic, layout: layout,
                                                                model: node, cache: bakeCache)
                    fit = LiveFit(calibration: c, size: CGSize(width: layout.frameWidth, height: layout.frameHeight))
                }
                if let cells = detail.cells {
                    let t = MeshSimplifier.simplify(node, cells: cells)
                    NovaSwiftKit.Log.graphics.info("HD: live model \(e.spriteID, privacy: .public) simplified \(t.before, privacy: .public) → \(t.after, privacy: .public) triangles")
                }
                LiveModelCache.capTextures(node, maxPixels: detail.texturePixels)
                if let key { liveModelCache?.store(node, key: key) }
                loaded = node
            }
        } catch {
            NovaSwiftKit.Log.graphics.error("HD: live model \(e.spriteID, privacy: .public) unavailable: \(String(describing: error), privacy: .public)")
        }
        lock.lock(); defer { lock.unlock() }
        liveLoading.remove(e.spriteID)
        guard gen == generation else { return }
        guard let loaded, let fit else { liveFailed.insert(e.spriteID); return }
        liveFits[e.spriteID] = fit
        guard detail == modelDetail else { return }   // detail changed meanwhile: the next ask reloads
        liveModels[e.spriteID] = LiveModel(node: loaded, overlayLayers: layers)
        liveModelOrder.append(e.spriteID)
        while liveModelOrder.count > Self.liveModelCap { liveModels[liveModelOrder.removeFirst()] = nil }
        NovaSwiftKit.Log.graphics.info("HD: live model \(e.spriteID, privacy: .public) ready in \(Int(Date().timeIntervalSince(start) * 1000), privacy: .public) ms")
    }

    func preloadLiveModel(baseSpriteID id: Int) {
        lock.lock()
        guard enabled, presentation == .live, let e = catalog.bySprite[id], let classic = liveSheets[id],
              liveModels[id] == nil, !liveLoading.contains(id), !liveFailed.contains(id) else { lock.unlock(); return }
        liveLoading.insert(id)
        let gen = generation, detail = modelDetail
        if layouts == nil, let game { layouts = SpriteLayouts(game: game) }
        let layout = layouts?.layout(for: classic)
        lock.unlock()
        loadLiveModelNow(e, classic: classic, layout: layout, detail: detail, generation: gen)
    }

    private func liveModelKey(_ e: ResolvedGraphicsEnhancement, detail: GameSettings.ModelDetail) -> String? {
        guard let content = e.source.contentKey() else { return nil }
        let layout = BakeLayout(frameWidth: 1, frameHeight: 1, frameCount: 1, framesPerSet: 1, sets: [.level])
        return HDBakeCache.key(contentKey: content, descriptor: e.descriptor, layout: layout, scale: 1,
                               part: "live-model-v\(LiveModelCache.version)-\(detail.cells ?? 0)-\(detail.texturePixels)")
    }

    func liveStatus() -> (fitted: Int, loaded: Int, failed: Int) {
        lock.lock(); defer { lock.unlock() }
        return (liveFits.count, liveModels.count, liveFailed.count)   // fitted = measured at least once
    }

    static let liveCeiling: Int = {
        let memoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        #if os(macOS)
        let device = MTLCreateSystemDefaultDevice()
        return LiveHullBudget.ceiling(mobile: false, appleGPU: device?.supportsFamily(.apple7) ?? false,
                                      lowPowerGPU: device?.isLowPower ?? true, memoryGB: memoryGB)
        #else
        return LiveHullBudget.ceiling(mobile: true, appleGPU: true, lowPowerGPU: false, memoryGB: memoryGB)
        #endif
    }()

    /// Ships already flying keep their own clone after eviction.
    static let liveModelCap: Int = {
        #if os(macOS)
        return liveCeiling >= 10 ? 16 : 8
        #else
        return 6
        #endif
    }()

    private func prepare(_ e: ResolvedGraphicsEnhancement, classic: SpriteSheet, generation gen: Int) {
        noteLiveSheet(e, classic: classic)
        lock.lock()
        if atlases[e.spriteID] != nil || failed.contains(e.spriteID) { lock.unlock(); return }
        let signpost = PerfMonitor.signposter.beginInterval("HD prepare", id: PerfMonitor.signposter.makeSignpostID(), "sprite \(e.spriteID)")
        defer { PerfMonitor.signposter.endInterval("HD prepare", signpost) }
        if layouts == nil, let game { layouts = SpriteLayouts(game: game) }
        let layout = layouts?.layout(for: classic)
        let scale = maxScale
        lock.unlock()
        guard let layout else { return }
        let overlays = overlayTargets(forBase: e.spriteID)
        let start = Date()
        do {
            let made = try HDAssetPipeline.atlases(for: e, classic: classic, layout: layout, overlays: overlays,
                                                   maxScale: scale, cache: bakeCache)
            lock.lock()
            if gen == generation {
                for (id, atlas) in made { atlases[id] = atlas }
                readyRevision += 1
                modelHulls[e.spriteID] = e.descriptor.kind == .model ? e.descriptor.hidesClassicOverlays : nil
            }
            lock.unlock()
            if let color = e.descriptor.shield, let base = made[e.spriteID],
               let shield = HDAssetPipeline.shield(for: e, hull: base, frames: layout.framesPerSet, color: color, cache: bakeCache) {
                lock.lock()
                if gen == generation { shieldAtlases[e.spriteID] = shield }
                lock.unlock()
            }
            let isHull = layouts?.isHull(e.spriteID) ?? false
            if isHull, let portrait = try? HDAssetPipeline.portrait(for: e, cache: bakeCache) {
                lock.lock()
                if gen == generation { portraits[e.spriteID] = portrait }
                lock.unlock()
            }
            let bytes = made.values.reduce(0) { $0 + $1.byteCount }
            NovaSwiftKit.Log.graphics.debug("HD: sprite \(e.spriteID, privacy: .public) ready (\(made.count, privacy: .public) sheet(s), \(bytes / 1024, privacy: .public) KB) in \(Int(Date().timeIntervalSince(start) * 1000), privacy: .public) ms")
        } catch {
            lock.lock()
            if gen == generation { failed.insert(e.spriteID) }
            lock.unlock()
            NovaSwiftKit.Log.graphics.error("HD: sprite \(e.spriteID, privacy: .public) from \(e.origin, privacy: .public) unusable — \(String(describing: error), privacy: .public); drawing the original")
        }
    }

    private func overlayTargets(forBase baseSpriteID: Int) -> [HDAssetPipeline.OverlayTarget] {
        lock.lock()
        let ids = layouts?.overlays(forBase: baseSpriteID) ?? [:]
        let game = self.game
        lock.unlock()
        guard let game else { return [] }
        return ids.compactMap { layer, id in
            guard game.resources.resource(NovaType.rleD, id) != nil,
                  let sheet = game.spriteSheet(spriteID: id, maskID: 0, frameWidth: 0, frameHeight: 0, frameCount: 0)
            else { return nil }
            return HDAssetPipeline.OverlayTarget(spriteID: id, target: ModelBaker.LayerTarget(
                layer: layer, frameWidth: sheet.frameWidth, frameHeight: sheet.frameHeight, frameCount: sheet.frameCount,
                classic: sheet))
        }.sorted { $0.spriteID < $1.spriteID }
    }

    /// Same order and count as the classic frames; nil = draw classic.
    func frames(for sheet: SpriteSheet) -> [SKTexture]? {
        guard let id = sheet.sourceSpriteID else { return nil }
        lock.lock()
        guard enabled, !failed.contains(id) else { lock.unlock(); return nil }
        if let built = textures[id] { lock.unlock(); return built }
        guard let atlas = atlases[id] else {
            guard let entry = catalog[id] else { lock.unlock(); return nil }
            if !pending.contains(id) {
                pending.insert(id)
                NovaSwiftKit.Log.graphics.warning("HD: sprite \(id, privacy: .public) wasn't prepared on the loading screen — building it now (classic art shows until it's ready)")
                PerfMonitor.shared.noteHDOnDemand(spriteID: id)
                let gen = generation
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    self?.prepare(entry, classic: sheet, generation: gen)
                    self?.lock.lock(); self?.pending.remove(id); self?.lock.unlock()
                }
            }
            lock.unlock()
            return nil
        }
        lock.unlock()
        guard atlas.frameCount == sheet.frameCount else { return nil }
        let built = makeTextures(atlas)
        lock.lock()
        textures[id] = built
        for t in built { hdTextures.add(t) }
        lock.unlock()
        return built
    }

    func shieldFrames(baseSpriteID id: Int) -> [SKTexture]? {
        lock.lock()
        guard enabled else { lock.unlock(); return nil }
        if let built = shieldTextures[id] { lock.unlock(); return built }
        guard let atlas = shieldAtlases[id] else { lock.unlock(); return nil }
        lock.unlock()
        let built = makeTextures(atlas)
        lock.lock()
        shieldTextures[id] = built
        for t in built { hdTextures.add(t) }
        lock.unlock()
        return built
    }

    private func makeTextures(_ atlas: HDAtlas) -> [SKTexture] {
        let logical = CGSize(width: atlas.logicalWidth, height: atlas.logicalHeight)
        #if canImport(UIKit)
        let image = UIImage(cgImage: atlas.image, scale: CGFloat(atlas.image.width) / logical.width, orientation: .up)
        #else
        let image = NSImage(cgImage: atlas.image, size: logical)
        #endif
        let parent = SKTexture(image: image)
        parent.filteringMode = .linear
        return (0..<atlas.frameCount).map { i in
            let t = SKTexture(rect: atlas.normalizedRect(frame: i), in: parent)
            t.filteringMode = .linear
            return t
        }
    }

    /// Classic overlays are pixel-matched to classic art, so model hulls drop those they don't replace.
    func hidesOverlay(baseSpriteID: Int, overlaySpriteID: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard enabled, modelHulls[baseSpriteID] == true else { return false }
        return atlases[overlaySpriteID] == nil
    }

    func isHD(_ texture: SKTexture?) -> Bool {
        guard let texture else { return false }
        lock.lock(); defer { lock.unlock() }
        return hdTextures.contains(texture)
    }


    struct EntryStatus: Identifiable {
        enum State: String { case ready, pending, failed, notPrepared = "not prepared" }
        var id: Int { spriteID }
        let spriteID: Int
        let origin: String
        let kind: GraphicsEnhancement.Kind
        let state: State
        /// Bytes.
        let bytes: Int
        let pixelScale: Double?
        let layers: [String]
    }

    struct Status {
        let enabled: Bool
        let maxScale: Double
        let entries: [EntryStatus]
        let problems: [String]
        var totalBytes: Int { entries.reduce(0) { $0 + $1.bytes } }
    }

    func status() -> Status {
        lock.lock(); defer { lock.unlock() }
        let entries = catalog.bySprite.values.sorted { $0.spriteID < $1.spriteID }.map { e -> EntryStatus in
            let overlayIDs = layouts?.overlays(forBase: e.spriteID) ?? [:]
            let layerIDs = overlayIDs.filter { atlases[$0.value] != nil }
            let bytes = (atlases[e.spriteID]?.byteCount ?? 0) + layerIDs.values.reduce(0) { $0 + (atlases[$1]?.byteCount ?? 0) }
            let state: EntryStatus.State = atlases[e.spriteID] != nil ? .ready
                : failed.contains(e.spriteID) ? .failed : pending.contains(e.spriteID) ? .pending : .notPrepared
            return EntryStatus(spriteID: e.spriteID, origin: e.origin, kind: e.descriptor.kind, state: state,
                               bytes: bytes, pixelScale: atlases[e.spriteID]?.pixelScale,
                               layers: layerIDs.keys.map(\.rawValue).sorted())
        }
        return Status(enabled: enabled, maxScale: maxScale, entries: entries, problems: catalog.problems)
    }

    func overlayIDs(forBase baseSpriteID: Int) -> [GraphicsEnhancement.EffectLayer: Int] {
        lock.lock(); defer { lock.unlock() }
        if layouts == nil, let game { layouts = SpriteLayouts(game: game) }
        return layouts?.overlays(forBase: baseSpriteID) ?? [:]
    }

    /// Larger than the classic frame by `pixelScale`.
    func frameImage(for sheet: SpriteSheet, frame: Int) -> CGImage? {
        guard let id = sheet.sourceSpriteID else { return nil }
        lock.lock(); defer { lock.unlock() }
        guard enabled, let atlas = atlases[id], frame >= 0, frame < atlas.frameCount else { return nil }
        return atlas.frameImage(frame)
    }

    /// `onBlack: false` is for the red target silhouette.
    func portrait(baseSpriteID: Int, onBlack: Bool) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        guard enabled, let p = portraits[baseSpriteID] else { return nil }
        guard onBlack else { return p }
        if let cached = portraitsOnBlack[baseSpriteID] { return cached }
        guard let ctx = HDAtlas.makeContext(width: p.width, height: p.height) else { return p }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: p.width, height: p.height))
        ctx.draw(p, in: CGRect(x: 0, y: 0, width: p.width, height: p.height))
        let out = ctx.makeImage() ?? p
        portraitsOnBlack[baseSpriteID] = out
        return out
    }

    func portrait(baseSpriteID: Int, over classic: CGImage, key: Int) -> CGImage? {
        let cacheKey = "\(baseSpriteID)-\(key)"
        lock.lock()
        let cached = portraitsOnBackdrop[cacheKey]
        lock.unlock()
        if let cached { return cached }
        guard let p = portrait(baseSpriteID: baseSpriteID, onBlack: false),
              let out = PortraitBackdrop.composite(p, over: classic) else { return nil }
        lock.lock(); portraitsOnBackdrop[cacheKey] = out; lock.unlock()
        return out
    }

    /// Recoloured to the classic PICT's average lit colour on black, so it composites additively.
    func tintedPortrait(baseSpriteID: Int, like classic: CGImage) -> CGImage? {
        lock.lock()
        let cached = tintedPortraits[baseSpriteID]
        lock.unlock()
        if let cached { return cached }
        guard let p = portrait(baseSpriteID: baseSpriteID, onBlack: false) else { return nil }
        func pixels(_ img: CGImage) -> (CGContext, UnsafeMutablePointer<UInt8>)? {
            guard let ctx = HDAtlas.makeContext(width: img.width, height: img.height), let d = ctx.data else { return nil }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return (ctx, d.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * img.height))
        }
        guard let (cctx, cp) = pixels(classic), let (pctx, pp) = pixels(p) else { return nil }
        var sum = SIMD3<Double>(0, 0, 0), n = 0.0
        for y in 0..<classic.height {
            for x in 0..<classic.width {
                let i = y * cctx.bytesPerRow + x * 4
                let c = SIMD3(Double(cp[i]), Double(cp[i + 1]), Double(cp[i + 2])) / 255
                let l = max(c.x, c.y, c.z)
                if l > 0.2 { sum += c; n += 1 }
            }
        }
        var tint = n > 0 ? sum / n : SIMD3(1, 0.25, 0.2)
        tint /= max(tint.x, tint.y, tint.z, 0.01)
        for y in 0..<p.height {
            for x in 0..<p.width {
                let i = y * pctx.bytesPerRow + x * 4
                // Premultiplied, so luminance already carries coverage.
                let l = (0.3 * Double(pp[i]) + 0.59 * Double(pp[i + 1]) + 0.11 * Double(pp[i + 2])) / 255
                let v = min(1, l * 1.35)
                pp[i] = UInt8(v * tint.x * 255); pp[i + 1] = UInt8(v * tint.y * 255)
                pp[i + 2] = UInt8(v * tint.z * 255); pp[i + 3] = 255
            }
        }
        guard let out = pctx.makeImage() else { return nil }
        lock.lock(); tintedPortraits[baseSpriteID] = out; lock.unlock()
        return out
    }

    func isReady(_ spriteID: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return enabled && atlases[spriteID] != nil
    }

    func reset(clearDiskCache disk: Bool) {
        lock.lock()
        atlases = [:]; textures = [:]; failed = []; pending = []; modelHulls = [:]; shieldAtlases = [:]; shieldTextures = [:]; generation += 1
        dropLiveState()
        lock.unlock()
        if disk { bakeCache?.removeAll(); liveModelCache?.removeAll() }
    }

    func evictTextures() {
        lock.lock(); defer { lock.unlock() }
        if !textures.isEmpty { PerfMonitor.shared.noteEviction("HD textures (\(textures.count) sheets)") }
        textures = [:]; shieldTextures = [:]
    }
}

private struct LiveFit {
    let calibration: LiveHullCalibration
    let size: CGSize
}

private struct LiveModel {
    let node: SCNNode
    let overlayLayers: Set<GraphicsEnhancement.EffectLayer>
}

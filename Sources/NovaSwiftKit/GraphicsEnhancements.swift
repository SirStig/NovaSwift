import Foundation
import Crypto

//
// An optional layer that upgrades how a plug-in's (or the base game's) art
// looks, without changing a single gameplay byte. Spec: docs/development/HD_PACKS.md.
//
// Every enhancement is keyed to a **sprite id**: the id the original sprite
// loader resolves (`Sprite_CreateFromSpriteSheetResources` 0x00474ab0) — the
// `rlëD` with that id, or the PICT sprite sheet of that id. Wherever the game
// draws that sprite (a hull, a planet, an asteroid, a shot, an explosion),
// the enhancement draws instead. Collision keeps using the classic masks.
//
// Two ways to ship one:
//
// 1. In the plug-in file itself, as two resource types the original game
//    never asks for (it only ever looks up the types it knows, so the file
//    still loads unchanged in EV Nova):
//    - `NSgx` #<sprite id>: a UTF-8 JSON `GraphicsEnhancement`.
//    - `NSbl` #<any id>:    raw bytes (PNG atlas, USDZ model) a descriptor
//                           points at with `"blob": <id>`.
//    Being ordinary resources, they follow the plug-in override chain.
// 2. A sidecar folder `<name>.nsx/` with a `manifest.json` (a
//    `GraphicsPackManifest`) and its asset files — for content too big for a
//    resource file. The original game never descends into folders. A sidecar
//    sitting next to a plug-in (inside the plug-in's folder, or beside a loose
//    `<name>.rez`) belongs to that plug-in and follows its enable switch; one
//    on its own is a standalone HD pack.

public enum GraphicsEnhancementType {
    /// id = sprite id.
    public static let descriptor = FourCharCode("NSgx")!
    public static let blob = FourCharCode("NSbl")!
}

public struct GraphicsEnhancement: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case sprite
        case model
    }

    /// Models hide classic overlays by default since those are pixel-matched to classic art.
    public enum Overlays: String, Codable, Sendable { case keep, hide }

    public var kind: Kind
    /// Manifest entries only; in-file the `NSgx` id is the sprite id.
    public var sprite: Int?
    /// Relative to the `.nsx` folder.
    public var file: String?
    public var blob: Int?
    /// Pixels per classic pixel. Default 2.
    public var scale: Double?
    /// Default 6.
    public var columns: Int?
    /// Must match the classic sheet.
    public var frameCount: Int?
    public var overlays: Overlays?
    public var bake: BakeSettings?
    /// Default true.
    public var live: Bool?
    /// Case-insensitive name substrings. Defaults: `engine`, `light`, `weapon`/`muzzle`.
    public var layers: [String: [String]]?
    /// For models with no separate glowing parts.
    public var effects: [Effect]?
    /// `[r, g, b]` 0...1; ignored if the hull has a classic shield layer.
    public var shield: [Double]?

    public init(kind: Kind, sprite: Int? = nil, file: String? = nil, blob: Int? = nil,
                scale: Double? = nil, columns: Int? = nil, frameCount: Int? = nil,
                overlays: Overlays? = nil, bake: BakeSettings? = nil, live: Bool? = nil,
                layers: [String: [String]]? = nil, effects: [Effect]? = nil) {
        self.kind = kind; self.sprite = sprite; self.file = file; self.blob = blob
        self.scale = scale; self.columns = columns; self.frameCount = frameCount
        self.overlays = overlays; self.bake = bake; self.live = live
        self.layers = layers; self.effects = effects
    }

    /// Rendered into the classic shän overlay sprite, so the game drives it as before.
    public enum EffectLayer: String, Codable, Sendable, CaseIterable {
        case engine, lights, weapons

        public var defaultNameMatches: [String] {
            switch self {
            case .engine: return ["engine", "thruster", "exhaust"]
            case .lights: return ["light", "beacon", "nav_"]
            case .weapons: return ["weapon", "muzzle"]
            }
        }
    }

    /// Fitted model space: nose +Z, Y up, widest horizontal extent -1...1 after `bake.yaw`.
    public struct Effect: Codable, Hashable, Sendable {
        public var layer: EffectLayer
        public var at: [Double]
        /// Default 0.06.
        public var radius: Double?
        /// 0...1; default blue-white.
        public var color: [Double]?

        public init(layer: EffectLayer, at: [Double], radius: Double? = nil, color: [Double]? = nil) {
            self.layer = layer; self.at = at; self.radius = radius; self.color = color
        }
    }

    public func nameMatches(_ layer: EffectLayer) -> [String] {
        (layers?[layer.rawValue] ?? layer.defaultNameMatches).map { $0.lowercased() }
    }

    public var effectiveScale: Double { max(1, scale ?? 2) }
    public var effectiveColumns: Int { max(1, columns ?? SpriteSheet.framesPerRow) }
    public var hidesClassicOverlays: Bool { (overlays ?? (kind == .model ? .hide : .keep)) == .hide }
    public var allowsLive: Bool { kind == .model && (live ?? true) }

    /// Y up, nose +Z (glTF/USD), any units.
    public struct BakeSettings: Codable, Hashable, Sendable {
        /// Degrees; 90 = straight down.
        public var pitch: Double?
        /// Degrees about +Y, before posing.
        public var yaw: Double?
        /// Degrees about X, before `yaw`; ±90 for Z-up.
        public var tilt: Double?
        /// Degrees [x, y, z] in order, before `yaw`; overrides `tilt`.
        public var rotate: [Double]?
        /// Row-major 3×3 onto (wingspan, height, nose); overrides `rotate`/`tilt`. Written by `novaswift-hd orient`.
        public var orientation: [Double]?
        /// Degrees.
        public var bankRoll: Double?
        /// 1 = classic size.
        public var fit: Double?
        /// Screen space: x right, y up, z toward viewer.
        public var light: [Double]?
        public var exposure: Double?
        /// Capped by the HD-detail setting.
        public var scale: Double?
        /// Degrees per second; planets and stations.
        public var spin: Double?
        /// [r, g, b] 0...1.
        public var atmosphere: [Double]?

        public init(pitch: Double? = nil, yaw: Double? = nil, bankRoll: Double? = nil, fit: Double? = nil,
                    light: [Double]? = nil, exposure: Double? = nil, scale: Double? = nil, spin: Double? = nil,
                    atmosphere: [Double]? = nil) {
            self.pitch = pitch; self.yaw = yaw; self.bankRoll = bankRoll; self.fit = fit
            self.light = light; self.exposure = exposure; self.scale = scale; self.spin = spin
            self.atmosphere = atmosphere
        }
    }
}

public struct GraphicsPackManifest: Codable, Hashable, Sendable {
    /// Readers accept `<= currentFormat`.
    public var format: Int
    public var name: String?
    public var author: String?
    public var license: String?
    public var graphics: [GraphicsEnhancement]

    public static let currentFormat = 1
    public static let fileName = "manifest.json"
    public static let folderExtension = "nsx"

    public init(format: Int = GraphicsPackManifest.currentFormat, name: String? = nil, author: String? = nil,
                license: String? = nil, graphics: [GraphicsEnhancement]) {
        self.format = format; self.name = name; self.author = author; self.license = license
        self.graphics = graphics
    }
}

/// Persisted: hashing gigabyte packs every launch cost seconds.
private enum ContentKeyMemo {
    static let lock = NSLock()
    nonisolated(unsafe) static var loaded = false
    nonisolated(unsafe) static var keys: [String: String] = [:]
    nonisolated(unsafe) static var saveScheduled = false

    static let file: URL? = (try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true))?
        .appendingPathComponent("NovaSwift/ContentKeys.json")

    /// Call with `lock` held.
    static func lookup(_ memoKey: String) -> String? {
        if !loaded {
            loaded = true
            if let file, let data = try? Data(contentsOf: file),
               let stored = try? JSONDecoder().decode([String: String].self, from: data) {
                keys.merge(stored) { mine, _ in mine }
            }
        }
        return keys[memoKey]
    }

    /// Call with `lock` held.
    static func remember(_ memoKey: String, _ key: String) {
        keys[memoKey] = key
        guard !saveScheduled, file != nil else { return }
        saveScheduled = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            lock.lock()
            let snapshot = keys
            saveScheduled = false
            lock.unlock()
            guard let file, let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
}

public enum GraphicsAssetSource: Hashable, Sendable {
    case blob(Data)
    case file(URL)

    public func loadData() -> Data? {
        switch self {
        case .blob(let d): return d
        case .file(let url): return try? Data(contentsOf: url, options: .mappedIfSafe)
        }
    }

    /// SHA-256 of the bytes.
    public func contentKey() -> String? {
        // File hashes are memoised by path, size and mtime.
        var memoKey: String?
        if case .file(let url) = self,
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int, let date = attrs[.modificationDate] as? Date {
            memoKey = "\(url.path)|\(size)|\(date.timeIntervalSinceReferenceDate)"
            ContentKeyMemo.lock.lock()
            let known = ContentKeyMemo.lookup(memoKey!)
            ContentKeyMemo.lock.unlock()
            if let known { return known }
        }
        guard let data = loadData() else { return nil }
        let key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let memoKey {
            ContentKeyMemo.lock.lock(); ContentKeyMemo.remember(memoKey, key); ContentKeyMemo.lock.unlock()
        }
        return key
    }

    public var fileExtension: String? {
        switch self {
        case .file(let url): return url.pathExtension.lowercased()
        case .blob(let d):
            if d.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
            if d.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return "usdz" }   // USDZ is a zip
            return nil
        }
    }
}

public struct ResolvedGraphicsEnhancement: Hashable, Sendable {
    public let spriteID: Int
    public let descriptor: GraphicsEnhancement
    public let source: GraphicsAssetSource
    /// "" = base data.
    public let origin: String
}

public struct GraphicsEnhancementCatalog: Sendable {
    public private(set) var bySprite: [Int: ResolvedGraphicsEnhancement] = [:]
    public private(set) var problems: [String] = []

    public init() {}

    public var isEmpty: Bool { bySprite.isEmpty }
    public subscript(spriteID: Int) -> ResolvedGraphicsEnhancement? { bySprite[spriteID] }

    mutating func set(_ e: ResolvedGraphicsEnhancement) { bySprite[e.spriteID] = e }
    mutating func problem(_ s: String) { problems.append(s) }

    /// `NSbl` comes from the same merged collection, so plug-ins can override others' assets.
    public mutating func addInFile(from resources: ResourceCollection) {
        for r in resources.resources(of: GraphicsEnhancementType.descriptor) {
            let label = "NSgx #\(r.id)" + (r.pluginID.isEmpty ? "" : " (\(r.pluginID))")
            guard var d = try? JSONDecoder().decode(GraphicsEnhancement.self, from: r.data) else {
                problem("\(label): not a valid graphics descriptor (JSON)"); continue
            }
            d.sprite = r.id
            guard let blobID = d.blob else { problem("\(label): no \"blob\" given"); continue }
            guard let blob = resources.resource(GraphicsEnhancementType.blob, blobID) else {
                problem("\(label): NSbl #\(blobID) not found"); continue
            }
            set(ResolvedGraphicsEnhancement(spriteID: r.id, descriptor: d, source: .blob(blob.data),
                                            origin: r.pluginID))
        }
    }

    public mutating func addSidecar(_ pack: URL, origin: String) {
        let name = pack.lastPathComponent
        let manifestURL = pack.appendingPathComponent(GraphicsPackManifest.fileName)
        guard let data = try? Data(contentsOf: manifestURL) else {
            problem("\(name): no \(GraphicsPackManifest.fileName)"); return
        }
        let manifest: GraphicsPackManifest
        do { manifest = try JSONDecoder().decode(GraphicsPackManifest.self, from: data) } catch {
            problem("\(name): \(GraphicsPackManifest.fileName) is not valid (\(error))"); return
        }
        guard manifest.format <= GraphicsPackManifest.currentFormat else {
            problem("\(name): format \(manifest.format) is newer than this version understands"); return
        }
        let root = pack.standardizedFileURL.resolvingSymlinksInPath()
        for d in manifest.graphics {
            guard let sprite = d.sprite else { problem("\(name): an entry has no \"sprite\" id"); continue }
            guard let path = d.file, !path.isEmpty else { problem("\(name): sprite \(sprite) has no \"file\""); continue }
            let url = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
            // Assets must stay inside the pack.
            guard url.path.hasPrefix(root.path + "/") else {
                problem("\(name): sprite \(sprite) file \"\(path)\" is outside the pack"); continue
            }
            guard FileManager.default.fileExists(atPath: url.path) else {
                problem("\(name): sprite \(sprite) file \"\(path)\" not found"); continue
            }
            set(ResolvedGraphicsEnhancement(spriteID: sprite, descriptor: d, source: .file(url), origin: origin))
        }
    }
}


extension GameLibrary {
    /// Directly in a plug-in folder or one level down.
    public static func discoverGraphicsPacks(in directories: [URL]) -> [URL] {
        let fm = FileManager.default
        func subfolders(_ dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                          options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false }
                .sorted(by: nameOrder)
        }
        func isPack(_ url: URL) -> Bool { url.pathExtension.lowercased() == GraphicsPackManifest.folderExtension }
        // Also searches the download's wrapper folder; never inside a pack.
        var out: [URL] = []
        func search(_ dir: URL, depth: Int) {
            for child in subfolders(dir) {
                if isPack(child) { out.append(child) } else if depth > 1 { search(child, depth: depth - 1) }
            }
        }
        for dir in directories { search(dir, depth: 4) }
        return out
    }

    /// Folder plug-ins own packs inside them; loose files own the same-named pack. nil = standalone.
    static func owner(ofGraphicsPack pack: URL, in plugins: [PluginBundle]) -> PluginBundle? {
        let packPath = pack.standardizedFileURL.path
        let parent = pack.deletingLastPathComponent().standardizedFileURL.path
        let base = pack.deletingPathExtension().lastPathComponent.uppercased()
        // Innermost folder wins.
        var best: (bundle: PluginBundle, depth: Int)?
        for p in plugins {
            if let folder = p.folderURL?.standardizedFileURL.path, packPath.hasPrefix(folder + "/"),
               folder.count > (best?.depth ?? -1) {
                best = (p, folder.count)   // a graphics-only plug-in owns the packs in its folder
            }
            // TC packs may sit beside `Nova Files/`.
            let tcRoots = p.novaFilesURLs.map { $0.deletingLastPathComponent().deletingLastPathComponent() }
            for f in p.allFileURLs + tcRoots.map({ $0.appendingPathComponent(".tc-root") }) {
                let folder = f.deletingLastPathComponent().standardizedFileURL.path
                if p.id == f.lastPathComponent {
                    if folder == parent, f.deletingPathExtension().lastPathComponent.uppercased() == base {
                        return p
                    }
                } else if packPath.hasPrefix(folder + "/") {
                    let depth = folder.count
                    if depth > (best?.depth ?? -1) { best = (p, depth) }
                }
            }
        }
        return best?.bundle
    }

    /// Sidecars apply over in-file descriptors in load order, then standalone packs by name.
    public static func graphicsCatalog(resources: ResourceCollection, plugins: [PluginBundle],
                                       graphicsPacks: [URL], flatPluginOrder: Bool = true)
        -> GraphicsEnhancementCatalog {
        var catalog = GraphicsEnhancementCatalog()
        catalog.addInFile(from: resources)

        let layers = resolveLayers(baseFiles: [], plugins: plugins, flat: flatPluginOrder)
        var rank: [String: Int] = [:]
        for (i, layer) in layers.plugins.enumerated() { rank[layer.id] = i }
        // Graphics-only packs layer last; under a TC only if on its add-on list.
        var next = (rank.values.max() ?? -1) + 1
        if let tc = plugins.last(where: { $0.isEnabled && $0.isTotalConversion }) {
            let allowed = Set(tc.addOnIDs)
            for p in plugins where p.isEnabled && p.folderURL != nil && allowed.contains(p.id) && rank[p.id] == nil {
                rank[p.id] = next
                next += 1
            }
        } else {
            for p in plugins where p.isEnabled && p.folderURL != nil && rank[p.id] == nil {
                rank[p.id] = next
                next += 1
            }
        }

        var owned: [(rank: Int, pack: URL, origin: String)] = []
        var standalone: [URL] = []
        for pack in graphicsPacks {
            if let p = owner(ofGraphicsPack: pack, in: plugins) {
                guard let r = rank[p.id] else { continue }   // its plug-in isn't loaded
                owned.append((r, pack, p.id))
            } else {
                standalone.append(pack)
            }
        }
        for o in owned.sorted(by: { $0.rank != $1.rank ? $0.rank < $1.rank : nameOrder($0.pack, $1.pack) }) {
            catalog.addSidecar(o.pack, origin: o.origin)
        }
        for pack in standalone.sorted(by: nameOrder) {
            catalog.addSidecar(pack, origin: pack.lastPathComponent)
        }
        return catalog
    }
}

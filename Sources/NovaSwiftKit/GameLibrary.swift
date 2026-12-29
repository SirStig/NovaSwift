import Foundation
import Crypto

/// How a plug-in relates to the base scenario. Drives load order and mutual
/// exclusivity in the launcher (you play at most one total conversion at a time;
/// small gameplay plug-ins can stack).
public enum PluginKind: String, Codable, Sendable {
    case base
    case totalConversion
    case gameplay
    case patch
    /// `.nsx` only, no game data.
    case graphics
    case unknown

    public var label: String {
        switch self {
        case .base: return "Base"
        case .totalConversion: return "Total conversion"
        case .patch: return "Content patch"
        case .gameplay: return "Gameplay tweak"
        case .graphics: return "HD graphics"
        case .unknown: return "Plug-in"
        }
    }

    /// SF Symbol placeholder.
    public var symbolName: String {
        switch self {
        case .base: return "globe"
        case .totalConversion: return "sparkles"
        case .patch: return "paintbrush.fill"
        case .gameplay: return "slider.horizontal.3"
        case .graphics: return "photo.stack"
        case .unknown: return "puzzlepiece.extension.fill"
        }
    }
}

public struct PluginLoadFailure: Identifiable, Hashable, Sendable {
    public var id: String { pluginID + "|" + fileName }
    public let pluginID: String
    public let fileName: String
    public let message: String
    public init(pluginID: String, fileName: String, message: String) {
        self.pluginID = pluginID; self.fileName = fileName; self.message = message
    }
}

public final class PluginLoadFailureSink: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PluginLoadFailure] = []
    public init() {}
    func add(_ f: PluginLoadFailure) { lock.lock(); items.append(f); lock.unlock() }
    public var failures: [PluginLoadFailure] { lock.lock(); defer { lock.unlock() }; return items }
}

public struct PluginBundle: Identifiable, Codable, Hashable, Sendable {
    public let id: String        // stable identity (folder / file name)
    public var name: String      // display name
    public var kind: PluginKind
    /// As if directly in `Nova Plug-Ins` (TC: its own `Plug-Ins/`).
    public var fileURLs: [URL]
    public var isEnabled: Bool
    /// Non-empty marks a TC: it replaces stock `Nova Files`; only `Nova.rez` is shared.
    public var novaFilesURLs: [URL] = []
    /// The original never loads subfolders; opt-in via manual plug-in order.
    public var isOptional: Bool = false
    /// Graphics-only plug-ins have no files to locate them by.
    public var folderURL: URL?
    /// `TCAddOns` in load order, after the TC's own `Plug-Ins`.
    public var addOnIDs: [String] = []

    public var isTotalConversion: Bool { !novaFilesURLs.isEmpty }
    /// TC base files first.
    public var allFileURLs: [URL] { novaFilesURLs + fileURLs }

    public init(id: String, name: String, kind: PluginKind = .unknown,
                fileURLs: [URL], isEnabled: Bool = false,
                novaFilesURLs: [URL] = [], isOptional: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.fileURLs = fileURLs
        self.isEnabled = isEnabled
        self.novaFilesURLs = novaFilesURLs
        self.isOptional = isOptional
    }
}

/// Merges base then enabled plug-ins; later wins by `(type, id)`.
public enum GameLibrary {
    /// Classic fork files are handled by the importer via `/..namedfork/rsrc`.
    public static let resourceExtensions: Set<String> = ["rez", "ndat"]


    /// Sorted by path for deterministic load order.
    public static func discoverResourceFiles(in directory: URL) -> [URL] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: directory, includingPropertiesForKeys: nil,
                                    options: [.skipsHiddenFiles]) else {
            Log.data.error("Could not enumerate \(directory.path, privacy: .public) for resource files")
            return []
        }
        var out: [URL] = []
        for case let url as URL in e where resourceExtensions.contains(url.pathExtension.lowercased()) {
            out.append(url)
        }
        let sorted = out.sorted { ($0.path.uppercased(), $0.path) < ($1.path.uppercased(), $1.path) }
        Log.data.debug("Found \(sorted.count, privacy: .public) resource file(s) under \(directory.path, privacy: .public)")
        return sorted
    }

    /// Non-recursive, case-insensitive name order (0x0046f500 skips directories).
    public static func topLevelResourceFiles(in directory: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
        return entries
            .filter { resourceExtensions.contains($0.pathExtension.lowercased()) && !isDirectory($0) }
            .sorted(by: nameOrder)
    }

    static func nameOrder(_ a: URL, _ b: URL) -> Bool {
        (a.lastPathComponent.uppercased(), a.lastPathComponent) < (b.lastPathComponent.uppercased(), b.lastPathComponent)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    private static func subdirectories(of directory: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
        return entries.filter(isDirectory).sorted(by: nameOrder)
    }

    /// `.nplay` layout: `Nova Files/`, `Plug-Ins/`, `Pilots/`.
    static func totalConversion(at folder: URL, id: String) -> PluginBundle? {
        let subs = subdirectories(of: folder)
        guard let novaFiles = subs.first(where: { $0.lastPathComponent.caseInsensitiveCompare("Nova Files") == .orderedSame }) else { return nil }
        let base = topLevelResourceFiles(in: novaFiles)
        guard !base.isEmpty else { return nil }
        let plugDir = subs.first { ["NOVA PLUG-INS", "PLUG-INS"].contains($0.lastPathComponent.uppercased()) }
        var name = id
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        if let nplay = entries.first(where: { $0.pathExtension.lowercased() == "nplay" }),
           let data = try? Data(contentsOf: nplay),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let n = json["name"] as? String, !n.trimmingCharacters(in: .whitespaces).isEmpty {
            name = n
        }
        return PluginBundle(id: id, name: name, kind: .totalConversion,
                            fileURLs: plugDir.map(topLevelResourceFiles(in:)) ?? [],
                            novaFilesURLs: base)
    }

    /// Subfolders are opt-in; a lone wrapper subfolder is looked through.
    private static func bundles(forFolder folder: URL, id: String, name: String) -> [PluginBundle] {
        if let tc = totalConversion(at: folder, id: id) { return [tc] }
        var files = topLevelResourceFiles(in: folder)
        let isPack = { (u: URL) in u.pathExtension.lowercased() == GraphicsPackManifest.folderExtension }
        let packs = subdirectories(of: folder).filter(isPack)
        // e.g. ARPIA2.zip: with no files of its own, `Plug-Ins` is the plug-in.
        var consumed: URL?
        if files.isEmpty, let plug = subdirectories(of: folder).first(where: {
            ["NOVA PLUG-INS", "PLUG-INS"].contains($0.lastPathComponent.uppercased()) }) {
            let inner = topLevelResourceFiles(in: plug)
            if !inner.isEmpty { files = inner; consumed = plug }
        }
        let subs = subdirectories(of: folder).filter { !isPack($0) && $0 != consumed }
        if files.isEmpty, packs.isEmpty, subs.count == 1 {
            return bundles(forFolder: subs[0], id: id, name: name)
        }
        // Scenario in a differently named folder (Aftermath "AM Data Folder") replaces stock; episodes stay opt-in.
        if files.isEmpty, let dataDir = scenarioDataDirectory(in: folder) {
            let base = topLevelResourceFiles(in: dataDir)
            if !base.isEmpty {
                let plugDir = subs.first { ["NOVA PLUG-INS", "PLUG-INS"].contains($0.lastPathComponent.uppercased()) }
                var out = [PluginBundle(id: id, name: name, kind: .totalConversion,
                                        fileURLs: plugDir.map(topLevelResourceFiles(in:)) ?? [],
                                        novaFilesURLs: base)]
                var used = Set([dataDir.standardizedFileURL.path])
                if let plugDir { used.insert(plugDir.standardizedFileURL.path) }
                for sub in subs where !used.contains(sub.standardizedFileURL.path) {
                    let inner = bundles(forFolder: sub, id: id + "/" + sub.lastPathComponent,
                                        name: name + " – " + sub.lastPathComponent)
                    for var b in inner where !b.isTotalConversion {
                        b.isOptional = true
                        out.append(b)
                    }
                }
                return out
            }
        }
        var out: [PluginBundle] = []
        if !files.isEmpty { out.append(PluginBundle(id: id, name: name, fileURLs: files)) }
        else if !packs.isEmpty {
            var b = PluginBundle(id: id, name: packs.count == 1 ? packs[0].deletingPathExtension().lastPathComponent : name,
                                 kind: .graphics, fileURLs: [])
            b.folderURL = folder
            out.append(b)
        }
        var buriedScenario: PluginBundle?
        for sub in subs {
            let inner = bundles(forFolder: sub, id: id + "/" + sub.lastPathComponent,
                                name: name + " – " + sub.lastPathComponent)
            for var b in inner {
                if b.isTotalConversion, files.isEmpty, buriedScenario == nil {
                    // Keep the install folder's id.
                    buriedScenario = PluginBundle(id: id, name: name, kind: .totalConversion,
                                                  fileURLs: b.fileURLs, novaFilesURLs: b.novaFilesURLs)
                } else if !b.isTotalConversion {
                    b.isOptional = true
                    out.append(b)
                }
            }
        }
        if let buriedScenario { out.insert(buriedScenario, at: 0) }
        return out
    }

    /// "AM Data Folder" qualifies; a one-file tweak or plain "data" does not.
    private static func scenarioDataDirectory(in folder: URL) -> URL? {
        let candidates = subdirectories(of: folder).filter { dir in
            guard isScenarioDataName(dir.lastPathComponent) else { return false }
            return topLevelResourceFiles(in: dir).count >= 8
        }
        return candidates.max { topLevelResourceFiles(in: $0).count < topLevelResourceFiles(in: $1).count }
    }

    private static func isScenarioDataName(_ name: String) -> Bool {
        let n = name.lowercased()
        guard n.contains("data"), n.contains("folder") || n.contains("file") || n.hasPrefix("nova") else { return false }
        let blocked = ["plug-in", "plug-ins", "optional", "episode", "image", "doc", "pilot"]
        return !blocked.contains { n.contains($0) }
    }

    /// Bundles start disabled.
    public static func discoverPlugins(in directory: URL) -> [PluginBundle] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) else {
            Log.data.debug("No plug-in directory at \(directory.path, privacy: .public) (or unreadable) — 0 plug-ins discovered")
            return []
        }

        var bundles: [PluginBundle] = []
        for entry in entries.sorted(by: nameOrder) {
            let isDir = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir {
                let found = Self.bundles(forFolder: entry, id: entry.lastPathComponent, name: entry.lastPathComponent)
                if found.isEmpty {
                    Log.data.debug("Plug-in folder \(entry.lastPathComponent, privacy: .public) has no .rez/.ndat files — skipped")
                }
                bundles.append(contentsOf: found)
            } else if resourceExtensions.contains(entry.pathExtension.lowercased()) {
                bundles.append(PluginBundle(id: entry.lastPathComponent,
                                            name: entry.deletingPathExtension().lastPathComponent,
                                            fileURLs: [entry]))
            }
        }
        Log.data.debug("Discovered \(bundles.count, privacy: .public) plug-in bundle(s) under \(directory.path, privacy: .public)")
        return bundles
    }


    /// Parses files, so call on demand.
    public static func classify(_ bundle: PluginBundle) -> PluginKind {
        var systems = 0, ships = 0, total = 0
        for url in bundle.allFileURLs {
            guard let col = try? ResourceFile.read(contentsOf: url) else {
                Log.data.error("classify(\(bundle.id, privacy: .public)): failed to parse \(url.path, privacy: .public) — skipped, kind guess may be inaccurate")
                continue
            }
            systems += col.resources(of: NovaType.syst).count
            ships += col.resources(of: NovaType.ship).count
            total += col.totalCount
        }
        if systems >= 20 || ships >= 30 { return .totalConversion }
        if systems > 0 || ships > 0 { return .patch }
        if total > 0 { return .gameplay }
        return .unknown
    }


    /// 0x004d2a80 opens `Nova.rez` first, so it is the weakest layer.
    public static func baseLoadOrder(_ files: [URL]) -> [URL] {
        files.sorted { a, b in
            let aRez = a.lastPathComponent.uppercased() == "NOVA.REZ"
            let bRez = b.lastPathComponent.uppercased() == "NOVA.REZ"
            if aRez != bRez { return aRez }
            return (a.path.uppercased(), a.path) < (b.path.uppercased(), b.path)
        }
    }

    /// 0x0046f500: all plug-ins load in case-insensitive order, later wins. Enable switches and drag order are `manualPluginOrder`. Subfolders and TCs never auto-load.
    public static func originalPluginOrder(_ plugins: [PluginBundle]) -> [PluginBundle] {
        var chosenTC = false
        var out = plugins.reversed().map { p -> PluginBundle in
            var p = p
            if p.isTotalConversion {
                p.isEnabled = p.isEnabled && !chosenTC
                if p.isEnabled { chosenTC = true }
            } else {
                p.isEnabled = !p.isOptional
            }
            return p
        }
        out.reverse()
        return out.sorted { ($0.id.uppercased(), $0.id) < ($1.id.uppercased(), $1.id) }
    }

    /// A selected TC drops stock `Nova Files` (not `Nova.rez`) and global plug-ins. `flat` orders all plug-in files by name, as the original does.
    static func resolveLayers(baseFiles: [URL], plugins: [PluginBundle], flat: Bool)
        -> (base: [URL], plugins: [(id: String, url: URL)]) {
        let enabled = plugins.filter(\.isEnabled)
        var base = baseFiles
        var layered: [PluginBundle]
        var tcAddOns: [PluginBundle] = []
        if let tc = enabled.last(where: \.isTotalConversion) {
            let shared = baseFiles.filter { $0.lastPathComponent.uppercased() == "NOVA.REZ" }
            base = (shared.isEmpty ? baseFiles : shared) + tc.novaFilesURLs
            var own = tc
            own.novaFilesURLs = []
            layered = [own]
            tcAddOns = tc.addOnIDs.compactMap { id in plugins.first { $0.id == id && !$0.isTotalConversion } }
        } else {
            layered = enabled
        }
        var files: [(id: String, url: URL)] = []
        for p in layered { for u in p.fileURLs.sorted(by: nameOrder) { files.append((p.id, u)) } }
        if flat {
            files = files.enumerated().sorted { a, b in
                let ka = (a.element.url.lastPathComponent.uppercased(), a.element.url.lastPathComponent)
                let kb = (b.element.url.lastPathComponent.uppercased(), b.element.url.lastPathComponent)
                return ka != kb ? ka < kb : a.offset < b.offset
            }.map(\.element)
        }
        // Enhancement: after the TC's Plug-Ins.
        for p in tcAddOns { for u in p.fileURLs.sorted(by: nameOrder) { files.append((p.id, u)) } }
        return (base, files)
    }


    public static func merge(baseFiles: [URL], plugins: [PluginBundle] = [],
                             flatPluginOrder: Bool = true,
                             failures: PluginLoadFailureSink? = nil) throws -> ResourceCollection {
        var collection = ResourceCollection()
        let layers = resolveLayers(baseFiles: baseFiles, plugins: plugins, flat: flatPluginOrder)
        // Parse concurrently; overlay stays in load order.
        for case let col? in try parseConcurrently(baseLoadOrder(layers.base), context: "base file", strict: true) {
            collection.overlay(col)
        }
        Log.data.debug("merge: base layer = \(collection.totalCount, privacy: .public) resource(s), \(collection.types.count, privacy: .public) type(s) from \(layers.base.count, privacy: .public) file(s)")
        // As the original, a bad plug-in file is logged and skipped.
        let parsed = try parseConcurrently(layers.plugins.map(\.url), context: "plug-in file", strict: false) { i, error in
            failures?.add(PluginLoadFailure(pluginID: layers.plugins[i].id,
                                            fileName: layers.plugins[i].url.lastPathComponent,
                                            message: String(describing: error)))
        }
        for (i, col) in parsed.enumerated() {
            guard let col else { continue }
            collection.overlay(col, tag: layers.plugins[i].id)
        }
        Log.data.debug("merge: applied \(layers.plugins.count, privacy: .public) plug-in file(s) — collection now \(collection.totalCount, privacy: .public) resource(s), \(collection.types.count, privacy: .public) type(s)")
        collection.normalizeScenarioRecords()
        return collection
    }

    /// `merge`, but a total conversion that lacks essentials the base has (e.g. a half-copied folder) is left out. `droppedTC` is its id.
    public static func mergePlayable(baseFiles: [URL], plugins: [PluginBundle], flatPluginOrder: Bool = true,
                                     failures: PluginLoadFailureSink? = nil) throws -> (merged: ResourceCollection, droppedTC: String?) {
        let first = Result { try merge(baseFiles: baseFiles, plugins: plugins, flatPluginOrder: flatPluginOrder, failures: failures) }
        if case let .success(m) = first, GameFileDiscovery.missingEssentials(in: m).isEmpty { return (m, nil) }
        guard let tc = plugins.last(where: { $0.isEnabled && $0.isTotalConversion }) else { return (try first.get(), nil) }
        var rest = plugins
        for i in rest.indices where rest[i].isTotalConversion { rest[i].isEnabled = false }
        guard let m = try? merge(baseFiles: baseFiles, plugins: rest, flatPluginOrder: flatPluginOrder, failures: failures),
              GameFileDiscovery.missingEssentials(in: m).isEmpty else { return (try first.get(), nil) }
        Log.data.error("merge: total conversion \(tc.id, privacy: .public) is incomplete — loaded the stock game instead")
        failures?.add(PluginLoadFailure(pluginID: tc.id, fileName: "Nova Files",
                                        message: "Incomplete total conversion, switched off. Delete it or import it again."))
        return (m, tc.id)
    }

    /// Order preserved. `strict` throws; otherwise failures yield nil.
    private static func parseConcurrently(_ urls: [URL], context: String, strict: Bool,
                                          onFailure: ((Int, Error) -> Void)? = nil) throws -> [ResourceCollection?] {
        guard !urls.isEmpty else { return [] }
        var results = [ResourceCollection?](repeating: nil, count: urls.count)
        var firstError: Error?
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            do {
                let col = try ResourceFile.read(contentsOf: urls[i])
                lock.lock(); results[i] = col; lock.unlock()
            } catch {
                Log.data.error("merge: failed to load \(context, privacy: .public) \(urls[i].path, privacy: .public): \(String(describing: error), privacy: .public)")
                lock.lock(); if firstError == nil { firstError = error }; lock.unlock()
                onFailure?(i, error)
            }
        }
        if strict, let firstError { throw firstError }
        return results
    }


    /// Content hash for multiplayer version matching; unlike `fingerprint` it is identical across devices.
    public static func contentHash(of bundle: PluginBundle) -> String {
        var hasher = SHA256()
        for url in bundle.allFileURLs.sorted(by: { $0.path < $1.path }) {
            // Name is hashed too, since it affects load order.
            hasher.update(data: Data(url.lastPathComponent.utf8))
            guard let stream = InputStream(url: url) else { continue }
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                hasher.update(data: Data(buffer[0..<read]))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }


    /// Keys on files, size, mtime and load order to name the sprite disk cache. SHA256 because `Hasher` is seeded per process.
    public static func fingerprint(baseFiles: [URL], plugins: [PluginBundle],
                                   flatPluginOrder: Bool = true) -> String {
        let fm = FileManager.default
        func stamp(_ url: URL) -> String {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? -1
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            return "\(url.lastPathComponent)|\(size)|\(Int(mtime))"
        }
        let layers = resolveLayers(baseFiles: baseFiles, plugins: plugins, flat: flatPluginOrder)
        var parts: [String] = []
        for url in layers.base.sorted(by: { $0.path < $1.path }) { parts.append("B|" + stamp(url)) }
        for (id, url) in layers.plugins { parts.append("P|\(id)|" + stamp(url)) }
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

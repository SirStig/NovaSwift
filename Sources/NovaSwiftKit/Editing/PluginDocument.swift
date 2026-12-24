import Foundation

public enum Provenance: Hashable, Sendable {
    case base
    case new
    case override
    case otherPlugin(String)
}

public enum PluginFormat: String, Codable, Sendable, CaseIterable {
    /// `.rez` (BRGR), what EV Nova CE loads.
    case rez
    case classic
}

public enum PluginDocumentError: Swift.Error, CustomStringConvertible, Equatable {
    case notFound(ResourceKey)
    case notInPlugin(ResourceKey)
    case idInUse(ResourceKey)
    case invalidID(Int)
    case fullExportNotConfirmed

    public var description: String {
        switch self {
        case let .notFound(k): return "\(k) doesn't exist"
        case let .notInPlugin(k): return "\(k) isn't part of this plug-in (override it first)"
        case let .idInUse(k): return "\(k) is already taken by the base game or this plug-in"
        case let .invalidID(id): return "\(id) is not a valid resource id (must be -32768...32767)"
        case .fullExportNotConfirmed:
            return "A full export contains the base game's own data; confirm that you may redistribute it first"
        }
    }
}

public struct RenumberReport: Sendable {
    public let from: ResourceKey
    public let to: ResourceKey
    public let rewritten: [ResourceKey]
    /// Base or other plug-ins; can't be edited here.
    public let externalReferrers: [ResourceKey]
    /// Tied by id arithmetic (`shän`, `dësc`, `PICT`).
    public let implicitRelatives: [ResourceKey]
    /// Old keys.
    public let movedCompanions: [ResourceKey]
    public let blockedCompanions: [ResourceKey]
}

public struct CompanionMove: Sendable, Hashable {
    public let label: String
    public let from: ResourceKey
    public let to: ResourceKey
    public let movable: Bool
    public let blockedReason: String?
}

/// Edits are a layer over a read-only base; `effective` is base plus layer. Not thread-safe.
public final class PluginDocument {


    // Metadata edits aren't undoable.
    public var name: String { didSet { if name != oldValue { metadataChanged() } } }
    public var author: String { didSet { if author != oldValue { metadataChanged() } } }
    public var version: String { didSet { if version != oldValue { metadataChanged() } } }
    public var notes: String { didSet { if notes != oldValue { metadataChanged() } } }


    public private(set) var layer: ResourceCollection
    public let base: ResourceCollection

    private var cachedEffective: ResourceCollection?
    private var cachedReferences: ResourceReferences?
    /// A group flushes as one `onChange`.
    private var pendingGroupKeys: Set<ResourceKey> = []

    public var effective: ResourceCollection {
        if let cachedEffective { return cachedEffective }
        var e = base
        e.overlay(layer)
        cachedEffective = e
        return e
    }

    public var references: ResourceReferences {
        if let cachedReferences { return cachedReferences }
        let r = ResourceReferences(effective)
        cachedReferences = r
        return r
    }

    /// Ignored if `changeCount` moved, so a late result can't clobber newer state.
    public func adoptEffective(_ built: ResourceCollection, atChangeCount count: Int) {
        guard cachedEffective == nil, changeCount == count else { return }
        cachedEffective = built
    }

    /// `staleKeys` are re-indexed here.
    public func adoptReferences(_ built: ResourceReferences, updating staleKeys: Set<ResourceKey>) {
        guard cachedReferences == nil, cachedEffective != nil else { return }
        var r = built
        if !staleKeys.isEmpty { r.update(staleKeys, in: effective) }
        cachedReferences = r
    }

    public var hasEffectiveCached: Bool { cachedEffective != nil }
    public var hasReferencesCached: Bool { cachedReferences != nil }


    /// Monotonic, so a save can tell if the document moved.
    public private(set) var changeCount = 0
    private var savedChangeCount = 0
    /// Undo restores the revision, clearing the unsaved mark; ids are never reissued.
    private var revision = 0
    private var nextRevision = 0
    private var savedRevision = 0
    public var isDirty: Bool { revision != savedRevision }

    private func advanceRevision() {
        nextRevision &+= 1
        revision = nextRevision
    }
    public var onChange: ((Set<ResourceKey>) -> Void)?


    private enum Slot: Equatable { case absent; case present(Resource) }
    private struct Entry {
        var label: String
        var before: [ResourceKey: Slot]
        var after: [ResourceKey: Slot]
        var coalesce: String?
        /// "" = no source.
        var srcBefore: [ResourceKey: String] = [:]
        var srcAfter: [ResourceKey: String] = [:]
        /// Undo restores `revBefore` only if metadata hasn't moved `revision` past `revAfter`.
        var revBefore: Int = 0
        var revAfter: Int = 0
    }
    private var groupRevBefore = 0
    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []
    private var groupDepth = 0
    private var groupEntry: Entry?
    public var undoLimit = 500

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoLabel: String? { undoStack.last?.label }
    public var redoLabel: String? { redoStack.last?.label }


    public init(name: String = "Untitled Plug-in", author: String = "", version: String = "1.0",
                notes: String = "", base: ResourceCollection = ResourceCollection(),
                layer: ResourceCollection = ResourceCollection()) {
        self.name = name; self.author = author; self.version = version; self.notes = notes
        self.base = base; self.layer = layer
    }

    private func metadataChanged() {
        changeCount += 1
        advanceRevision()
        // Editor metadata lives in the primary file.
        if let p = primaryFile { modifiedSources.insert(p) }
    }


    public func resource(_ type: FourCharCode, _ id: Int) -> Resource? { effective.resource(type, id) }

    public func layerResource(_ type: FourCharCode, _ id: Int) -> Resource? { layer.resource(type, id) }

    public func provenance(_ type: FourCharCode, _ id: Int) -> Provenance? {
        let inBase = base.resource(type, id)
        if layer.resource(type, id) != nil { return inBase == nil ? .new : .override }
        guard let inBase else { return nil }
        return inBase.pluginID.isEmpty ? .base : .otherPlugin(inBase.pluginID)
    }

    public struct BrowserEntry: Hashable, Sendable {
        public let key: ResourceKey
        public let name: String
        public let provenance: Provenance
    }

    public func browse(_ type: FourCharCode) -> [BrowserEntry] {
        Self.browse(type, effective: effective, layer: layer, base: base)
    }

    /// Pass copies to run off the main actor.
    public static func browse(_ type: FourCharCode, effective: ResourceCollection,
                              layer: ResourceCollection, base: ResourceCollection) -> [BrowserEntry] {
        effective.resources(of: type).map { r in
            let inBase = base.resource(type, r.id)
            let prov: Provenance
            if layer.resource(type, r.id) != nil { prov = inBase == nil ? .new : .override }
            else if let inBase { prov = inBase.pluginID.isEmpty ? .base : .otherPlugin(inBase.pluginID) }
            else { prov = .base }
            return BrowserEntry(key: ResourceKey(type, r.id), name: r.name, provenance: prov)
        }
    }

    /// Wraps to 128; 32768 means full.
    public func nextFreeID(_ type: FourCharCode, from: Int = 128) -> Int {
        let top = Int(Int16.max)
        let start = min(max(from, Int(Int16.min)), top + 1)
        func used(_ id: Int) -> Bool { layer.resource(type, id) != nil || base.resource(type, id) != nil }
        if start <= top {
            for id in start...top where !used(id) { return id }
        }
        if start > 128 {
            for id in 128..<start where !used(id) { return id }
        }
        return top + 1
    }


    /// False for ids outside Int16.
    @discardableResult
    public func put(_ resource: Resource, label: String? = nil, coalesce: String? = nil) -> Bool {
        guard (Int(Int16.min)...Int(Int16.max)).contains(resource.id) else { return false }
        var r = resource
        r.pluginID = ""
        let key = ResourceKey(r.type, r.id)
        apply([key], label: label ?? "Edit \(key)", coalesce: coalesce) { $0.add(r) }
        return true
    }

    /// Base resources can't be deleted, only overridden.
    @discardableResult
    public func remove(_ type: FourCharCode, _ id: Int) -> Bool {
        guard layer.resource(type, id) != nil else { return false }
        apply([ResourceKey(type, id)], label: "Delete \(ResourceKey(type, id))") { $0.remove(type, id) }
        return true
    }

    @discardableResult
    public func revertToBase(_ type: FourCharCode, _ id: Int) -> Bool {
        guard layer.resource(type, id) != nil, base.resource(type, id) != nil else { return false }
        apply([ResourceKey(type, id)], label: "Revert \(ResourceKey(type, id)) to base") { $0.remove(type, id) }
        return true
    }

    @discardableResult
    public func duplicate(_ type: FourCharCode, _ id: Int) throws -> Int {
        guard var copy = effective.resource(type, id) else { throw PluginDocumentError.notFound(ResourceKey(type, id)) }
        var newID = nextFreeID(type, from: id + 1)
        if let range = NovaType.slotRange[type], !range.contains(newID) { newID = nextFreeID(type, from: range.lowerBound) }
        guard (Int(Int16.min)...Int(Int16.max)).contains(newID) else { throw PluginDocumentError.invalidID(newID) }
        copy = Resource(type: type, id: newID, name: copy.name.isEmpty ? "" : copy.name + " copy",
                        attributes: copy.attributes, data: copy.data)
        put(copy, label: "Duplicate \(ResourceKey(type, id))")
        return newID
    }

    /// Companions from the schema's `related` list. Cheap enough for live preview.
    public func companionPlan(_ type: FourCharCode, from: Int, to: Int) -> [CompanionMove] {
        guard let schema = ResourceSchemas.schema(for: type) else { return [] }
        let valid = Int(Int16.min)...Int(Int16.max)
        var out: [CompanionMove] = []
        for rel in schema.related {
            let src = ResourceKey(rel.type, from + rel.idOffset)
            // Checks layer and base without building `effective`.
            guard layer.resource(src.type, src.id) != nil || base.resource(src.type, src.id) != nil else { continue }
            let dst = ResourceKey(rel.type, to + rel.idOffset)
            var reason: String?
            if layer.resource(src.type, src.id) == nil { reason = "not part of this plug-in" }
            else if !valid.contains(dst.id) { reason = "new id out of range" }
            else if src == dst { reason = "id unchanged" }
            else if layer.resource(dst.type, dst.id) != nil || base.resource(dst.type, dst.id) != nil { reason = "target id in use" }
            out.append(CompanionMove(label: rel.label, from: src, to: dst, movable: reason == nil, blockedReason: reason))
        }
        return out
    }

    /// One undo step. Unmovable companions are reported.
    @discardableResult
    public func renumber(_ type: FourCharCode, from: Int, to: Int, rewriteReferences: Bool = false,
                         moveCompanions: Bool = false) throws -> RenumberReport {
        let src = ResourceKey(type, from), dst = ResourceKey(type, to)
        guard (Int(Int16.min)...Int(Int16.max)).contains(to) else { throw PluginDocumentError.invalidID(to) }
        guard let res = layer.resource(type, from) else {
            throw effective.resource(type, from) == nil ? PluginDocumentError.notFound(src) : PluginDocumentError.notInPlugin(src)
        }
        guard layer.resource(type, to) == nil, base.resource(type, to) == nil else { throw PluginDocumentError.idInUse(dst) }

        var rewritten: [ResourceKey] = []
        var external: [ResourceKey] = []
        let plan = companionPlan(type, from: from, to: to)
        let implicit = plan.map(\.from)
        let toMove = moveCompanions ? plan.filter(\.movable) : []
        let blocked = moveCompanions ? plan.filter { !$0.movable }.map(\.from) : []

        var moves: [(from: ResourceKey, to: ResourceKey)] = [(src, dst)]
        for c in toMove { moves.append((c.from, c.to)) }
        var movedMap: [ResourceKey: ResourceKey] = [:]
        for m in moves { movedMap[m.from] = m.to }
        var referrersByMove: [[ResourceKey]] = []
        for m in moves {
            referrersByMove.append(references.usedBy(m.from).filter { $0.kind != .implicit }.map(\.source))
        }

        beginGroup("Renumber \(src) → \(to)")
        defer { endGroup() }
        for m in moves {
            guard let r = layer.resource(m.from.type, m.from.id) else { continue }
            let moved = Resource(type: m.to.type, id: m.to.id, name: r.name, attributes: r.attributes, data: r.data)
            let file = sourceMap[m.from]          // the moved resource stays in the file it was in
            apply([m.from, m.to], label: "Renumber \(m.from)") { $0.remove(m.from.type, m.from.id); $0.add(moved) }
            if let file, sourceFiles.contains(file) {
                sourceMap[m.to] = file
                modifiedSources.insert(file)
            }
        }

        if rewriteReferences {
            for (n, m) in moves.enumerated() {
                for key in Set(referrersByMove[n]) {
                    let current = movedMap[key] ?? key
                    guard let r = layer.resource(current.type, current.id) else {
                        external.append(key); continue
                    }
                    if let updated = ResourceReferences.rewritten(r, from: m.from, to: m.to.id) {
                        put(updated, label: "Update references in \(ResourceKey(r.type, r.id))")
                        let k = ResourceKey(r.type, r.id)
                        if !rewritten.contains(k) { rewritten.append(k) }
                    }
                }
            }
        } else {
            for (n, _) in moves.enumerated() {
                external.append(contentsOf: referrersByMove[n].filter { k in
                    let current = movedMap[k] ?? k
                    return layer.resource(current.type, current.id) == nil
                })
            }
        }
        let movedOld = toMove.map(\.from)
        return RenumberReport(from: src, to: dst, rewritten: rewritten.sorted(),
                              externalReferrers: Array(Set(external)).sorted(),
                              implicitRelatives: implicit.filter { !movedOld.contains($0) },
                              movedCompanions: movedOld, blockedCompanions: blocked)
    }


    /// Creates an override if needed; repeat edits of a field coalesce.
    @discardableResult
    public func setValue(_ value: FieldValue, field key: String, of type: FourCharCode, _ id: Int) -> Bool {
        guard let schema = ResourceSchemas.schema(for: type), schema.field(key) != nil,
              var r = layer.resource(type, id) ?? effective.resource(type, id) else { return false }
        var data = schema.padded(r.data)
        schema.write(value, key: key, into: &data)
        r.data = data
        return put(r, label: "Edit \(schema.field(key)!.label)", coalesce: "\(type)/\(id)/\(key)")
    }

    @discardableResult
    public func create(_ type: FourCharCode, id: Int? = nil, name: String = "") throws -> Int {
        let newID = id ?? nextFreeID(type)
        guard (Int(Int16.min)...Int(Int16.max)).contains(newID) else { throw PluginDocumentError.invalidID(newID) }
        let data: Data
        if type == NovaType.desc { data = DescRecord().encode() }
        else if let schema = ResourceSchemas.schema(for: type) { data = schema.makeDefault() }
        else if type == NovaType.strList { data = TextResourceCodec.encodeStringList([]) }
        else { data = Data() }
        put(Resource(type: type, id: newID, name: name, data: data), label: "New \(type) #\(newID)")
        return newID
    }


    public func beginGroup(_ label: String) {
        if groupDepth == 0 {
            groupRevBefore = revision
            groupEntry = Entry(label: label, before: [:], after: [:], coalesce: nil,
                               revBefore: revision, revAfter: revision)
        }
        groupDepth += 1
    }

    public func endGroup() {
        guard groupDepth > 0 else { return }
        groupDepth -= 1
        guard groupDepth == 0 else { return }
        if var entry = groupEntry {
            groupEntry = nil
            if !entry.before.isEmpty || !entry.srcBefore.isEmpty {
                entry.revBefore = groupRevBefore
                entry.revAfter = revision
                pushUndo(entry)
            }
        }
        flushPendingGroupChange()
    }

    private func flushPendingGroupChange() {
        guard !pendingGroupKeys.isEmpty else { return }
        let keys = pendingGroupKeys
        pendingGroupKeys = []
        updateReferences(keys)
        onChange?(keys)
    }

    public func withGroup<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        beginGroup(label)
        defer { endGroup() }
        return try body()
    }

    @discardableResult
    public func undo() -> Bool {
        guard groupDepth == 0, let entry = undoStack.popLast() else { return false }
        let jumped = revision != entry.revAfter
        restore(entry.before, sources: entry.srcBefore)
        if jumped { advanceRevision() } else { revision = entry.revBefore }
        redoStack.append(entry)
        return true
    }

    @discardableResult
    public func redo() -> Bool {
        guard groupDepth == 0, let entry = redoStack.popLast() else { return false }
        let jumped = revision != entry.revBefore
        restore(entry.after, sources: entry.srcAfter)
        if jumped { advanceRevision() } else { revision = entry.revAfter }
        undoStack.append(entry)
        return true
    }

    public func clearUndoHistory() { undoStack.removeAll(); redoStack.removeAll() }

    private func restore(_ slots: [ResourceKey: Slot], sources: [ResourceKey: String] = [:]) {
        for (k, slot) in slots {
            switch slot {
            case .absent: layer.remove(k.type, k.id)
            case let .present(r): layer.add(r)
            }
        }
        for (k, s) in sources {
            if let old = sourceMap[k] { modifiedSources.insert(old) }
            if s.isEmpty { sourceMap[k] = nil } else { sourceMap[k] = s; modifiedSources.insert(s) }
        }
        changed(Set(slots.keys).union(sources.keys), bumpRevision: false)
    }


    private func capture(_ keys: [ResourceKey]) -> [ResourceKey: Slot] {
        Dictionary(keys.map { k in (k, layer.resource(k.type, k.id).map(Slot.present) ?? .absent) },
                   uniquingKeysWith: { a, _ in a })
    }

    private func apply(_ keys: [ResourceKey], label: String, coalesce: String? = nil,
                       _ mutate: (inout ResourceCollection) -> Void) {
        let before = capture(keys)
        mutate(&layer)
        let after = capture(keys)
        guard before != after else { return }

        if var g = groupEntry, groupDepth > 0 {
            for (k, s) in before where g.before[k] == nil { g.before[k] = s }
            for (k, s) in after { g.after[k] = s }
            groupEntry = g
        } else {
            redoStack.removeAll()
            if let coalesce, var last = undoStack.last, last.coalesce == coalesce, Set(last.before.keys) == Set(before.keys) {
                last.after = after
                undoStack[undoStack.count - 1] = last
            } else {
                pushUndo(Entry(label: label, before: before, after: after, coalesce: coalesce,
                               revBefore: revision, revAfter: revision))
            }
        }
        if groupDepth > 0 { redoStack.removeAll() }
        changed(Set(keys))
        if groupDepth == 0, var last = undoStack.last {
            last.revAfter = revision
            undoStack[undoStack.count - 1] = last
        }
    }

    private func pushUndo(_ e: Entry) {
        undoStack.append(e)
        redoStack.removeAll()
        if undoStack.count > undoLimit { undoStack.removeFirst(undoStack.count - undoLimit) }
    }

    private func changed(_ keys: Set<ResourceKey>, bumpRevision: Bool = true) {
        changeCount += 1
        if bumpRevision { advanceRevision() }
        trackSources(keys)
        if cachedEffective != nil {
            for k in keys {
                if let r = layer.resource(k.type, k.id) { cachedEffective!.add(r) }
                else if let b = base.resource(k.type, k.id) { cachedEffective!.add(b) }
                else { cachedEffective!.remove(k.type, k.id) }
            }
        }
        if groupDepth > 0 { pendingGroupKeys.formUnion(keys); return }
        updateReferences(keys)
        onChange?(keys)
    }

    private func updateReferences(_ keys: Set<ResourceKey>) {
        if cachedReferences != nil, let e = cachedEffective { cachedReferences!.update(keys, in: e) }
        else if cachedReferences != nil { cachedReferences = nil }
    }


    /// `pack:<relative path>.nsx`
    public static let packPrefix = "pack:"
    public static func isPackKey(_ key: String) -> Bool { key.hasPrefix(packPrefix) }

    /// Load order, later wins. Relative paths or `pack:` keys; empty for new or legacy `open(url:)` documents.
    public private(set) var sourceFiles: [String] = []
    public private(set) var fileFormats: [String: PluginFormat] = [:]
    /// nil = `defaultSource(for:)`.
    public var targetFile: String?

    private var sourceMap: [ResourceKey: String] = [:]
    /// Resources overridden by a later file, kept so Save loses nothing.
    private var shadowed: [String: [Resource]] = [:]
    private var modifiedSources: Set<String> = []

    public var usesFolderLayout: Bool {
        sourceFiles.count > 1 || sourceFiles.contains(where: Self.isPackKey)
    }

    private static func baseName(_ key: String) -> String { (key as NSString).lastPathComponent.lowercased() }

    public var primaryFile: String? {
        let data = sourceFiles.filter { !Self.isPackKey($0) }
        return data.first { !Self.baseName($0).contains("graphic") && !Self.baseName($0).contains("sound") } ?? data.first
    }

    public func defaultSource(for type: FourCharCode) -> String? {
        if let t = targetFile, sourceFiles.contains(t) { return t }
        let data = sourceFiles.filter { !Self.isPackKey($0) }
        if type == GraphicsEnhancementType.descriptor || type == GraphicsEnhancementType.blob {
            return sourceFiles.first(where: Self.isPackKey) ?? primaryFile
        }
        let graphics: Set<FourCharCode> = [NovaType.rleD, NovaType.rle8, NovaType.pict, NovaType.cicn,
                                           NovaType.ppat, NovaType.ppatAlt]
        if graphics.contains(type), let g = data.first(where: { Self.baseName($0).contains("graphic") }) { return g }
        if type == NovaType.snd, let s = data.first(where: { Self.baseName($0).contains("sound") }) { return s }
        return primaryFile
    }

    public func sourceFile(of key: ResourceKey) -> String? {
        guard layer.resource(key.type, key.id) != nil else { return nil }
        return sourceMap[key]
    }

    @discardableResult
    public func setSourceFile(_ file: String, for key: ResourceKey) -> Bool {
        guard sourceFiles.contains(file), layer.resource(key.type, key.id) != nil else { return false }
        let old = sourceMap[key]
        guard old != file else { return false }
        sourceMap[key] = file
        modifiedSources.insert(file)
        if let old { modifiedSources.insert(old) }
        if groupDepth > 0, var g = groupEntry {
            if g.srcBefore[key] == nil { g.srcBefore[key] = old ?? "" }
            g.srcAfter[key] = file
            groupEntry = g
        } else {
            var e = Entry(label: "Move \(key) to \((file as NSString).lastPathComponent)",
                          before: [:], after: [:], coalesce: nil,
                          revBefore: revision, revAfter: revision)
            e.srcBefore = [key: old ?? ""]
            e.srcAfter = [key: file]
            pushUndo(e)
        }
        if groupDepth > 0 { redoStack.removeAll() }
        changed([key])
        if groupDepth == 0, var last = undoStack.last {
            last.revAfter = revision
            undoStack[undoStack.count - 1] = last
        }
        return true
    }

    private func trackSources(_ keys: Set<ResourceKey>) {
        guard !sourceFiles.isEmpty else { return }
        for k in keys {
            if layer.resource(k.type, k.id) != nil, sourceMap[k] == nil, let d = defaultSource(for: k.type) {
                sourceMap[k] = d
            }
            if let s = sourceMap[k] { modifiedSources.insert(s) }
        }
    }

    /// Used after recovery restore, when disk may not match.
    public func markAllSourcesModified() { modifiedSources = Set(sourceFiles) }

    public func collapseSources(to name: String, format: PluginFormat) {
        sourceFiles = [name]
        fileFormats = [name: format]
        sourceMap = [:]
        for (type, rs) in layer.byType { for id in rs.keys { sourceMap[ResourceKey(type, id)] = name } }
        shadowed = [:]
        modifiedSources = [name]
        targetFile = nil
    }

    var shadowedResourceCount: Int { shadowed.values.reduce(0) { $0 + $1.count } }


    /// Only changed files unless `rewriteAll`; `embedPacksInFile` folds `.nsx` into the primary file. Call `didSave` on success.
    public func makeSavePlan(rewriteAll: Bool = false, embedPacksInFile: Bool = false,
                             embedMetadata: Bool = true) -> PluginSavePlan {
        let packs = sourceFiles.filter(Self.isPackKey)
        let dataKeys = sourceFiles.filter { !Self.isPackKey($0) }
        let synthName = Self.safeFileName(name) + ".rez"
        let dataTarget = primaryFile ?? synthName
        func isHD(_ t: FourCharCode) -> Bool { t == GraphicsEnhancementType.descriptor || t == GraphicsEnhancementType.blob }

        var perFile: [String: ResourceCollection] = [:]
        for (type, rs) in layer.byType {
            for (id, r) in rs {
                var target = sourceMap[ResourceKey(type, id)]
                if target == nil || !sourceFiles.contains(target!) { target = defaultSource(for: type) ?? dataTarget }
                var t = target ?? dataTarget
                if Self.isPackKey(t), embedPacksInFile || !isHD(type) { t = dataTarget }
                perFile[t, default: ResourceCollection()].add(r)
            }
        }
        for (file, rs) in shadowed where !Self.isPackKey(file) {
            for r in rs where perFile[file]?.resource(r.type, r.id) == nil { perFile[file, default: ResourceCollection()].add(r) }
        }
        for (file, col) in perFile {
            var out = col
            for d in col.resources(of: GraphicsEnhancementType.descriptor) {
                guard let blob = (try? JSONDecoder().decode(GraphicsEnhancement.self, from: d.data))?.blob,
                      out.resource(GraphicsEnhancementType.blob, blob) == nil,
                      let b = layer.resource(GraphicsEnhancementType.blob, blob) else { continue }
                out.add(b)
            }
            perFile[file] = out
        }
        let usesSynth = primaryFile == nil && perFile[synthName] != nil
        if embedMetadata, primaryFile != nil || usesSynth,
           let json = try? JSONEncoder().encode(Metadata(name: name, author: author, version: version, notes: notes)) {
            perFile[dataTarget, default: ResourceCollection()].add(
                Resource(type: Self.metadataType, id: Self.metadataID, name: "Editor metadata", data: json))
        }

        var plan = PluginSavePlan(changeCount: changeCount)
        func wanted(_ key: String) -> Bool { rewriteAll || modifiedSources.contains(key) || !sourceFiles.contains(key) }
        var written: Set<String> = []
        var dataOrder = dataKeys
        if usesSynth { dataOrder.append(synthName) }
        for key in dataOrder {
            let primaryForcedByPacks = embedPacksInFile && key == dataTarget && !packs.isEmpty
            guard wanted(key) || primaryForcedByPacks else { continue }
            plan.dataFiles.append(.init(relativePath: key, format: fileFormats[key] ?? .rez,
                                        collection: perFile[key] ?? ResourceCollection()))
            written.insert(key)
        }
        if !embedPacksInFile {
            for key in packs where wanted(key) {
                let rel = String(key.dropFirst(Self.packPrefix.count))
                let name = ((rel as NSString).lastPathComponent as NSString).deletingPathExtension
                plan.packs.append(.init(relativePath: rel, name: name, collection: perFile[key] ?? ResourceCollection()))
                written.insert(key)
            }
        }
        plan.writtenKeys = written
        return plan
    }

    public func didSave(_ plan: PluginSavePlan) {
        if changeCount == plan.changeCount {
            modifiedSources.subtract(plan.writtenKeys)
            savedRevision = revision
        }
        savedChangeCount = plan.changeCount
    }

    static func safeFileName(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters)
        let s = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Untitled Plug-in" : s
    }


    /// Pack blobs are renumbered into the layer's `NSbl` ids and back to `asset_N` on save.
    public static func open(files: [LoadedPluginFile], defaultName: String,
                            base: ResourceCollection = ResourceCollection()) -> PluginDocument {
        var metas: [(key: String, meta: Metadata)] = []
        var reservedBlobs = Set<Int>()
        var cleaned: [LoadedPluginFile] = []
        for var f in files {
            if !f.isPack {
                if let m = f.collection.resource(metadataType, metadataID),
                   let decoded = try? JSONDecoder().decode(Metadata.self, from: m.data) {
                    metas.append((f.key, decoded))
                }
                f.collection.remove(metadataType, metadataID)
                reservedBlobs.formUnion(f.collection.resources(of: GraphicsEnhancementType.blob).map(\.id))
            }
            cleaned.append(f)
        }
        let primary: String? = {
            let data = cleaned.filter { !$0.isPack }.map(\.key)
            func b(_ k: String) -> String { (k as NSString).lastPathComponent.lowercased() }
            return data.first { !b($0).contains("graphic") && !b($0).contains("sound") } ?? data.first
        }()
        let meta = metas.first(where: { $0.key == primary })?.meta ?? metas.first?.meta
            ?? Metadata(name: defaultName, author: "", version: "1.0", notes: "")

        var layer = ResourceCollection()
        var map: [ResourceKey: String] = [:]
        var shadow: [String: [Resource]] = [:]
        for f in cleaned {
            let col = f.isPack ? renumberedBlobs(f.collection, reserving: &reservedBlobs) : f.collection
            for (type, rs) in col.byType {
                for (id, r) in rs {
                    let k = ResourceKey(type, id)
                    if let prev = layer.resource(type, id), let ps = map[k] { shadow[ps, default: []].append(prev) }
                    layer.add(r)
                    map[k] = f.key
                }
            }
        }
        let doc = PluginDocument(name: meta.name, author: meta.author, version: meta.version,
                                 notes: meta.notes, base: base, layer: layer)
        doc.sourceFiles = cleaned.map(\.key)
        for f in cleaned where !f.isPack { doc.fileFormats[f.key] = f.format }
        doc.sourceMap = map
        doc.shadowed = shadow
        doc.modifiedSources = []
        doc.savedChangeCount = doc.changeCount
        return doc
    }

    private static func renumberedBlobs(_ pack: ResourceCollection, reserving reserved: inout Set<Int>) -> ResourceCollection {
        var out = ResourceCollection()
        var idMap: [Int: Int] = [:]
        var next = GraphicsPackEmbedding.firstBlobID
        for r in pack.resources(of: GraphicsEnhancementType.blob) {
            while reserved.contains(next) { next += 1 }
            reserved.insert(next)
            idMap[r.id] = next
            out.add(Resource(type: r.type, id: next, name: r.name, attributes: r.attributes, data: r.data))
        }
        for (type, rs) in pack.byType where type != GraphicsEnhancementType.blob {
            for (_, r) in rs {
                guard type == GraphicsEnhancementType.descriptor,
                      var g = try? JSONDecoder().decode(GraphicsEnhancement.self, from: r.data),
                      let old = g.blob, let new = idMap[old], new != old else { out.add(r); continue }
                g.blob = new
                if let json = try? JSONEncoder().encode(g) {
                    out.add(Resource(type: r.type, id: r.id, name: r.name, attributes: r.attributes, data: json))
                } else { out.add(r) }
            }
        }
        return out
    }


    /// A resource the original never loads.
    public static let metadataType = FourCharCode("NSmd")!
    static let metadataID = 128

    private struct Metadata: Codable { var name: String; var author: String; var version: String; var notes: String }

    public struct ExportJob: Sendable {
        let layer: ResourceCollection
        /// Non-nil for a full export.
        let base: ResourceCollection?
        let metadata: Data?
        let excludeHD: Bool
        public let format: PluginFormat
        public let changeCount: Int

        public func encode() throws -> Data {
            var out: ResourceCollection
            if let base {
                out = base
                out.overlay(layer)
            } else if excludeHD {
                out = ResourceCollection()
                for (t, rs) in layer.byType where t != GraphicsEnhancementType.descriptor && t != GraphicsEnhancementType.blob {
                    for r in rs.values { out.add(r) }
                }
            } else {
                out = layer
            }
            if let metadata {
                out.add(Resource(type: PluginDocument.metadataType, id: PluginDocument.metadataID,
                                 name: "Editor metadata", data: metadata))
            }
            switch format {
            case .rez: return RezWriter.write(out)
            case .classic: return try ClassicForkWriter.write(out)
            }
        }
    }

    /// `includeBase` redistributes base game data; only after explicit warned confirmation.
    public func makeExportJob(format: PluginFormat, includeBase: Bool = false, embedMetadata: Bool = true,
                              excludeHD: Bool = false) -> ExportJob {
        var json: Data?
        if embedMetadata {
            // JSONEncoder key order isn't stable, so sort for reproducible bytes.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            json = try? encoder.encode(Metadata(name: name, author: author, version: version, notes: notes))
        }
        return ExportJob(layer: layer, base: includeBase ? base : nil, metadata: json, excludeHD: excludeHD,
                         format: format, changeCount: changeCount)
    }

    /// `includeBase` redistributes base game data.
    public func exportData(format: PluginFormat, includeBase: Bool = false, embedMetadata: Bool = true) throws -> Data {
        try makeExportJob(format: format, includeBase: includeBase, embedMetadata: embedMetadata).encode()
    }

    /// Redistributes base data, so requires acknowledgment.
    public func exportFull(format: PluginFormat, acknowledgingBaseRedistribution: Bool,
                           embedMetadata: Bool = true) throws -> Data {
        guard acknowledgingBaseRedistribution else { throw PluginDocumentError.fullExportNotConfirmed }
        return try exportData(format: format, includeBase: true, embedMetadata: embedMetadata)
    }

    public func save(to url: URL, format: PluginFormat, includeBase: Bool = false, embedMetadata: Bool = true) throws {
        try exportData(format: format, includeBase: includeBase, embedMetadata: embedMetadata).write(to: url, options: .atomic)
        savedChangeCount = changeCount
        savedRevision = revision
    }

    /// Edits made during the write keep it dirty.
    public func markSaved(atChangeCount count: Int) {
        if changeCount == count { savedRevision = revision }
        savedChangeCount = count
    }

    public static func open(url: URL, base: ResourceCollection = ResourceCollection()) throws -> PluginDocument {
        var data = try Data(contentsOf: url)
        if data.isEmpty, let fork = try? Data(contentsOf: url.appendingPathComponent("..namedfork/rsrc")), !fork.isEmpty {
            data = fork // classic file whose resources live in the resource fork
        }
        return try open(data: data, defaultName: url.deletingPathExtension().lastPathComponent, base: base)
    }

    public static func open(data: Data, defaultName: String = "Untitled Plug-in",
                            base: ResourceCollection = ResourceCollection()) throws -> PluginDocument {
        var layer = try ResourceFile.read(data)
        var meta = Metadata(name: defaultName, author: "", version: "1.0", notes: "")
        if let m = layer.resource(metadataType, metadataID),
           let decoded = try? JSONDecoder().decode(Metadata.self, from: m.data) {
            meta = decoded
            layer.remove(metadataType, metadataID)
        }
        let doc = PluginDocument(name: meta.name, author: meta.author, version: meta.version, notes: meta.notes,
                                 base: base, layer: layer)
        doc.savedChangeCount = doc.changeCount
        return doc
    }
}

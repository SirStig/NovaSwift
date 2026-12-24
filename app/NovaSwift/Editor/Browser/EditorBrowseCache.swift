#if os(macOS)
import SwiftUI
import NovaSwiftKit

struct EditorTypeStat: Identifiable, Hashable, Sendable {
    let type: NovaSwiftKit.FourCharCode
    let total: Int
    let new: Int
    let overridden: Int
    let name: String
    let searchText: String
    var id: NovaSwiftKit.FourCharCode { type }
}

struct BrowseRow: Identifiable, Hashable, Sendable {
    let entry: PluginDocument.BrowserEntry
    let lowerName: String
    let idText: String
    var id: ResourceKey { entry.key }

    func matches(_ lowerQuery: String) -> Bool {
        idText.contains(lowerQuery) || lowerName.contains(lowerQuery)
    }
}

struct BrowseList: Sendable {
    let revision: Int
    let rows: [BrowseRow]
    var entries: [PluginDocument.BrowserEntry] { rows.map(\.entry) }
}

/// Built off-main from value snapshots, one per type per revision; the last result stays visible meanwhile.
@MainActor
final class EditorBrowseCache: ObservableObject {
    /// nil until first computed.
    @Published private(set) var stats: [EditorTypeStat]?
    @Published private(set) var statsBusy = false

    private var lists: [NovaSwiftKit.FourCharCode: BrowseList] = [:]
    private var inflight: [NovaSwiftKit.FourCharCode: (revision: Int, task: Task<BrowseList, Never>)] = [:]
    private var statsRevision = -1
    private var statsTask: Task<Void, Never>?

    func reset() {
        statsTask?.cancel()
        for (_, f) in inflight { f.task.cancel() }
        inflight = [:]
        lists = [:]
        stats = nil
        statsRevision = -1
        statsBusy = false
    }


    func cachedList(_ type: NovaSwiftKit.FourCharCode) -> BrowseList? { lists[type] }

    func list(_ type: NovaSwiftKit.FourCharCode, _ model: EditorModel) async -> BrowseList {
        let rev = model.dataRevision
        if let c = lists[type], c.revision == rev { return c }
        if let f = inflight[type], f.revision == rev { return await f.task.value }
        let eff = model.effective, layer = model.document.layer, base = model.base
        let task = Task.detached(priority: .userInitiated) { () -> BrowseList in
            let entries = PluginDocument.browse(type, effective: eff, layer: layer, base: base)
            let rows = entries.map { BrowseRow(entry: $0, lowerName: $0.name.lowercased(), idText: String($0.key.id)) }
            return BrowseList(revision: rev, rows: rows)
        }
        inflight[type] = (rev, task)
        let result = await task.value
        if inflight[type]?.revision == rev { inflight[type] = nil }
        if (lists[type]?.revision ?? -1) < result.revision { lists[type] = result }
        return result
    }


    func refreshStats(_ model: EditorModel) {
        guard model.dataReady else { return }
        let rev = model.dataRevision
        if stats != nil, statsRevision == rev { return }
        statsTask?.cancel()
        let eff = model.effective, layer = model.document.layer, base = model.base
        let first = stats == nil
        statsBusy = true
        statsTask = Task { [weak self] in
            if !first {
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return }
            }
            let out = await Task.detached(priority: .userInitiated) {
                Self.computeStats(eff: eff, layer: layer, base: base)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.stats = out
            self.statsRevision = rev
            self.statsBusy = false
        }
    }

    nonisolated private static func computeStats(eff: ResourceCollection, layer: ResourceCollection,
                                                 base: ResourceCollection) -> [EditorTypeStat] {
        var types = Set(eff.types)
        let known = ResourceSchemas.knownTypes
        for t in known { types.insert(t) }
        var out: [EditorTypeStat] = []
        for t in types {
            let total = eff.byType[t]?.count ?? 0
            var n = 0, o = 0
            for id in (layer.byType[t] ?? [:]).keys { if base.resource(t, id) == nil { n += 1 } else { o += 1 } }
            if total == 0 && !known.contains(t) { continue }
            let name = ResourceSchemas.displayName(for: t)
            out.append(EditorTypeStat(type: t, total: total, new: n, overridden: o, name: name,
                                      searchText: (name + " " + t.stringValue).lowercased()))
        }
        let order = Dictionary(uniqueKeysWithValues: known.enumerated().map { ($1, $0) })
        out.sort { (order[$0.type] ?? 10_000, $0.type.rawValue) < (order[$1.type] ?? 10_000, $1.type.rawValue) }
        return out
    }


    func name(_ type: NovaSwiftKit.FourCharCode, _ id: Int, _ model: EditorModel) -> String {
        model.effective.resource(type, id)?.name ?? ""
    }

    func label(_ type: NovaSwiftKit.FourCharCode, _ id: Int, _ model: EditorModel) -> String {
        guard let r = model.effective.resource(type, id) else { return "#\(id) (missing)" }
        return r.name.isEmpty ? "#\(id)" : "#\(id) \(r.name)"
    }
}

extension Provenance {
    var badgeText: String {
        switch self {
        case .base: return "Base"
        case .new: return "New"
        case .override: return "Override"
        case let .otherPlugin(id): return id
        }
    }
    var badgeColor: Color {
        switch self {
        case .base: return .secondary
        case .new: return .green
        case .override: return novaAmber
        case .otherPlugin: return .cyan
        }
    }
    var isOwn: Bool { self == .new || self == .override }
}

struct ProvenanceBadge: View {
    let provenance: Provenance
    var body: some View {
        Text(provenance.badgeText)
            .font(.system(size: 10, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .foregroundStyle(provenance.badgeColor)
            .background(provenance.badgeColor.opacity(0.14), in: Capsule())
    }
}
#endif

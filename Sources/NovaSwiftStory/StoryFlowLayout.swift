import Foundation

public enum StoryConnector: Hashable, Sendable {
    case start          // a root — nothing in this campaign leads here
    case then           // linear continuation (primary child of a non-branching step)
    case onSuccess, onAccept, onComplete
    case onRefuse, onFailure, onAbort
    case unlocks        // a control-bit dependency, not a scripted branch
    case random         // one arm of an R(...) 50/50 choice

    public var label: String? {
        switch self {
        case .start, .then: return nil
        case .onSuccess:    return "On success"
        case .onAccept:     return "On accept"
        case .onComplete:   return "On completion"
        case .onRefuse:     return "On refuse"
        case .onFailure:    return "On failure"
        case .onAbort:      return "On abort"
        case .unlocks:      return "Unlocks"
        case .random:       return "50/50 chance"
        }
    }

    public static func of(_ edge: StoryMapEdge, primary: Bool, fork: Bool) -> StoryConnector {
        if edge.isRandom { return .random }
        let quiet = primary && !fork
        switch edge.outcome {
        case .success:  return quiet ? .then : .onSuccess
        case .accept:   return quiet ? .then : .onAccept
        case .shipDone: return quiet ? .then : .onComplete
        case .refuse:   return .onRefuse
        case .failure:  return .onFailure
        case .abort:    return .onAbort
        case .none:     return quiet ? .then : .unlocks
        }
    }
}

public struct CrossLink: Identifiable, Hashable, Sendable {
    public let key: String        // the other storyline's key
    public let outgoing: Bool      // true = this step leads into `key`; false = it started from `key`
    public var id: String { "\(key)-\(outgoing)" }
    public init(key: String, outgoing: Bool) { self.key = key; self.outgoing = outgoing }
}

public struct StoryJump: Identifiable, Hashable, Sendable {
    public let connector: StoryConnector
    public let targetID: Int
    public let targetName: String
    public var id: Int { targetID }
    public init(connector: StoryConnector, targetID: Int, targetName: String) {
        self.connector = connector; self.targetID = targetID; self.targetName = targetName
    }
}

public struct StoryFlowRow: Identifiable, Sendable {
    public let node: StoryMapNode
    public let depth: Int
    public let connector: StoryConnector
    public let jumps: [StoryJump]
    public let crossLinks: [CrossLink]
    public let isCurrent: Bool
    public var id: Int { node.id }

    public var step: StorylineStep { node.step }

    public init(node: StoryMapNode, depth: Int, connector: StoryConnector, jumps: [StoryJump],
                crossLinks: [CrossLink], isCurrent: Bool) {
        self.node = node; self.depth = depth; self.connector = connector
        self.jumps = jumps; self.crossLinks = crossLinks; self.isCurrent = isCurrent
    }
}

/// First child stays at the same depth; targets already emitted become `StoryJump` chips.
public func buildStoryFlow(nodes: [StoryMapNode],
                    edges: [StoryMapEdge],
                    crossLinks: [Int: [CrossLink]],
                    currentID: Int?) -> [StoryFlowRow] {
    guard !nodes.isEmpty else { return [] }
    let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let ids = Set(nodes.map(\.id))

    var outgoing: [Int: [StoryMapEdge]] = [:]
    var indegree: [Int: Int] = [:]
    for e in edges where e.from != e.to && ids.contains(e.from) && ids.contains(e.to) {
        outgoing[e.from, default: []].append(e)
        indegree[e.to, default: 0] += 1
    }
    func rank(_ e: StoryMapEdge) -> Int {
        if e.isRandom { return 5 }
        switch e.outcome {
        case .accept, .success, .shipDone: return 0
        case .none:                        return 1   // .unlocks
        case .refuse:                      return 2
        case .failure, .abort:             return 3
        }
    }
    for id in outgoing.keys {
        outgoing[id]?.sort { a, b in
            let (ra, rb) = (rank(a), rank(b))
            if ra != rb { return ra < rb }
            let (sa, sb) = (byID[a.to]?.step.stepNumber ?? 0, byID[b.to]?.step.stepNumber ?? 0)
            return sa < sb
        }
    }

    var roots = nodes.filter { (indegree[$0.id] ?? 0) == 0 }
        .sorted { $0.step.stepNumber < $1.step.stepNumber }
    if roots.isEmpty, let first = nodes.min(by: { $0.step.stepNumber < $1.step.stepNumber }) {
        roots = [first]   // a fully-cyclic subgraph still needs a starting point
    }

    var rows: [StoryFlowRow] = []
    var visited = Set<Int>()

    func layout(_ node: StoryMapNode, depth: Int, connector: StoryConnector) {
        let rowIndex = rows.count
        rows.append(StoryFlowRow(node: node, depth: depth, connector: connector,
                                 jumps: [], crossLinks: crossLinks[node.id] ?? [],
                                 isCurrent: node.id == currentID))

        var treeEdges: [StoryMapEdge] = []
        var jumps: [StoryJump] = []
        for e in outgoing[node.id] ?? [] {
            if visited.contains(e.to) {
                let conn = StoryConnector.of(e, primary: false, fork: true)
                jumps.append(StoryJump(connector: conn, targetID: e.to,
                                       targetName: byID[e.to]?.step.displayName ?? "Step \(e.to)"))
            } else {
                visited.insert(e.to)
                treeEdges.append(e)
            }
        }
        rows[rowIndex] = StoryFlowRow(node: node, depth: depth, connector: connector,
                                      jumps: jumps, crossLinks: crossLinks[node.id] ?? [],
                                      isCurrent: node.id == currentID)

        let fork = treeEdges.count > 1
        for (i, e) in treeEdges.enumerated() {
            guard let child = byID[e.to] else { continue }
            let primary = i == 0
            layout(child, depth: primary ? depth : depth + 1,
                   connector: StoryConnector.of(e, primary: primary, fork: fork))
        }
    }

    for root in roots where !visited.contains(root.id) {
        visited.insert(root.id)
        layout(root, depth: 0, connector: .start)
    }
    for node in nodes.sorted(by: { $0.step.stepNumber < $1.step.stepNumber })
    where !visited.contains(node.id) {
        visited.insert(node.id)
        layout(node, depth: 0, connector: .start)
    }
    return rows
}


public enum StoryGuideLogic {
    public static func currentStepID(in nodes: [StoryMapNode]) -> Int? {
        nodes.filter { $0.step.status != .completed }
            .min(by: { $0.rowIndex < $1.rowIndex })?.id
    }

    public static func crossLinks(in map: StoryMap) -> [Int: [CrossLink]] {
        let byID = Dictionary(map.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Int: [CrossLink]] = [:]
        for edge in map.edges {
            guard let from = byID[edge.from], let to = byID[edge.to],
                  from.storylineKey != to.storylineKey else { continue }
            out[from.id, default: []].append(CrossLink(key: to.storylineKey, outgoing: true))
            out[to.id, default: []].append(CrossLink(key: from.storylineKey, outgoing: false))
        }
        return out
    }

    public static func flow(for key: String, in map: StoryMap,
                            crossLinks: [Int: [CrossLink]]) -> [StoryFlowRow] {
        let nodes = map.nodes.filter { $0.storylineKey == key }
        let ids = Set(nodes.map(\.id))
        let internalEdges = map.edges.filter { ids.contains($0.from) && ids.contains($0.to) }
        return buildStoryFlow(nodes: nodes, edges: internalEdges,
                              crossLinks: crossLinks, currentID: currentStepID(in: nodes))
    }
}

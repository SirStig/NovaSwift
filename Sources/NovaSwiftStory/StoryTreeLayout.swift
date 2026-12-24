import Foundation

public struct StoryTreeNode: Identifiable, Sendable {
    public let step: StorylineStep
    public let column: Int
    public let row: Int
    public var id: Int { step.missionID }

    public init(step: StorylineStep, column: Int, row: Int) {
        self.step = step; self.column = column; self.row = row
    }
}

/// `column` is longest-path depth from a root; unreachable steps chain after the deepest column.
public func layoutTree(steps: [StorylineStep], edges: [StoryMapEdge]) -> [StoryTreeNode] {
    guard !steps.isEmpty else { return [] }
    let ids = Set(steps.map(\.missionID))
    let ordered = steps.sorted { $0.stepNumber < $1.stepNumber }

    var childrenOf: [Int: [Int]] = [:]
    var indegree: [Int: Int] = [:]
    for e in edges where e.from != e.to && ids.contains(e.from) && ids.contains(e.to) {
        childrenOf[e.from, default: []].append(e.to)
        indegree[e.to, default: 0] += 1
    }

    var roots = ordered.filter { (indegree[$0.missionID] ?? 0) == 0 }
    if roots.isEmpty, let first = ordered.first { roots = [first] }

    var column: [Int: Int] = [:]
    var queue: [Int] = []
    for r in roots { column[r.missionID] = 0; queue.append(r.missionID) }
    var qi = 0
    while qi < queue.count {
        let id = queue[qi]; qi += 1
        for child in childrenOf[id] ?? [] {
            let candidate = (column[id] ?? 0) + 1
            if candidate > (column[child] ?? -1) {
                column[child] = candidate
                queue.append(child)
            }
        }
    }
    var nextFallbackColumn = (column.values.max() ?? -1) + 1
    for step in ordered where column[step.missionID] == nil {
        column[step.missionID] = nextFallbackColumn
        nextFallbackColumn += 1
    }

    var parentOf: [Int: Int] = [:]
    for (from, children) in childrenOf {
        for child in children where parentOf[child] == nil { parentOf[child] = from }
    }
    var row: [Int: Int] = [:]
    var usedRowsByColumn: [Int: Set<Int>] = [:]
    let byColumn = Dictionary(grouping: ordered) { column[$0.missionID] ?? 0 }
    for col in byColumn.keys.sorted() {
        for step in (byColumn[col] ?? []).sorted(by: { $0.stepNumber < $1.stepNumber }) {
            var candidate = parentOf[step.missionID].flatMap { row[$0] } ?? 0
            var used = usedRowsByColumn[col, default: []]
            while used.contains(candidate) { candidate += 1 }
            row[step.missionID] = candidate
            used.insert(candidate)
            usedRowsByColumn[col] = used
        }
    }

    return ordered.map { step in
        StoryTreeNode(step: step, column: column[step.missionID] ?? 0, row: row[step.missionID] ?? 0)
    }
}

import Foundation

// `oütf` ModType 16. ModVal: N >= 1 = jumps from here; -1 = inhabited independents; <= -1000 = govt class (-1000 - ModVal). A one-shot reveal stored in the pilot.

extension NovaGame {
    public func mapRevealedSystems(modVal: Int, from originSystem: Int,
                                   isVisible: (Int) -> Bool = { _ in true }) -> Set<Int> {
        Set(mapRevealOrder(modVal: modVal, from: originSystem, isVisible: isVisible))
    }

    /// Order nebula OnExplore scripts fire in; a hidden system blocks the flood.
    public func mapRevealOrder(modVal: Int, from originSystem: Int,
                               isVisible: (Int) -> Bool = { _ in true }) -> [Int] {
        if modVal >= 1 {
            return systemsWithin(jumps: modVal, of: originSystem, isVisible: isVisible)
        }
        if modVal == -1 {
            return inhabitedIndependentSystems()
        }
        if modVal <= -1000 {
            return systems(inGovtClass: -1000 - modVal).sorted()
        }
        return []   // modVal == 0, or the undefined (-1, -1000) band
    }

    /// 0x00467ab0: depth-first with one visited mask, so it can reveal less than the true radius (kept, UI-04). Hidden links follow a visible twin.
    private func systemsWithin(jumps: Int, of origin: Int, isVisible: (Int) -> Bool) -> [Int] {
        guard system(origin) != nil else { return [] }
        let all = systems()
        var byID: [Int: SystRes] = [:]
        var twins: [String: [Int]] = [:]
        for s in all {
            byID[s.id] = s
            twins["\(s.x),\(s.y)", default: []].append(s.id)
        }
        func visibleTwin(_ id: Int) -> Int? {
            // First visible twin, even if `id` is visible (0x0046b920).
            guard let s = byID[id] else { return nil }
            if let group = twins["\(s.x),\(s.y)"]?.sorted(), let first = group.first(where: isVisible) { return first }
            return isVisible(id) ? id : nil
        }
        var visited: Set<Int> = []
        var order: [Int] = []
        func flood(_ id: Int, _ depth: Int) {
            guard depth <= jumps, byID[id] != nil, visited.insert(id).inserted else { return }
            order.append(id)
            for link in byID[id]?.links ?? [] where link >= 128 {
                if let target = visibleTwin(link) { flood(target, depth + 1) }
            }
        }
        flood(origin, 0)
        return order
    }

    /// `government == -1` with a stellar not uninhabited (`spöb.Flags` 0x20) nor a gate (0x00468af0).
    private func inhabitedIndependentSystems() -> [Int] {
        var result: [Int] = []
        for sys in systems() where sys.government < 128 {
            if sys.spobs.contains(where: { id in
                guard let s = spob(id) else { return false }
                return s.flags & 0x20 == 0 && s.flags2 & 0x3000 == 0
            }) {
                result.append(sys.id)
            }
        }
        return result.sorted()
    }

    private func systems(inGovtClass govtClass: Int) -> Set<Int> {
        var result: Set<Int> = []
        for sys in systems() where sys.government >= 0 {
            if govt(sys.government)?.classes.contains(govtClass) ?? false {
                result.insert(sys.id)
            }
        }
        return result
    }
}

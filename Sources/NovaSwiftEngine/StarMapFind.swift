import Foundation

/// Find (0x004aab30): names reduced to `[a-z0-9]`, longest common prefix wins, then shorter name, then earlier system.
/// Fails if no first char matches, or prefix < 2 with several matches. Only selects and centres.
public enum StarMapFind {
    public static func normalize(_ s: String) -> [Character] {
        s.lowercased().filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }.map { $0 }
    }

    public static func find(_ query: String, in candidates: [(id: Int, name: String)]) -> Int? {
        let q = normalize(query)
        var best: (id: Int, prefix: Int, length: Int)?
        var matches = 0
        for c in candidates {
            let n = normalize(c.name)
            var l = 0
            while l < q.count, l < n.count, q[l] == n[l] { l += 1 }
            guard l > 0 else { continue }
            matches += 1
            if best == nil || l > best!.prefix || (l == best!.prefix && n.count < best!.length) {
                best = (c.id, l, n.count)
            }
        }
        guard let best else { return nil }
        if best.prefix < 2 && matches != 1 { return nil }
        return best.id
    }
}

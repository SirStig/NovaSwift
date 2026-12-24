import Foundation
import NovaSwiftKit

public struct NCBReference: Sendable, Identifiable {
    public enum Role: Sendable, Equatable {
        case set, clear, toggle
        /// `negated`: the expression wants the bit clear.
        case test(negated: Bool)
    }

    public let id = UUID()
    public let role: Role
    public let kind: String
    public let resourceID: Int
    public let resourceName: String
    public let field: String

    public var isTest: Bool {
        if case .test = role { return true }
        return false
    }
}

public struct NCBIndex: Sendable {
    public let references: [Int: [NCBReference]]
    public let bits: [Int]
    public let searchText: [Int: String]

    public static let empty = NCBIndex(references: [:], bits: [], searchText: [:])

    public func references(for bit: Int) -> [NCBReference] { references[bit] ?? [] }

    public static func build(from game: NovaGame) -> NCBIndex {
        var refs: [Int: [NCBReference]] = [:]
        var names: [Int: Set<String>] = [:]

        func record(_ bit: Int, _ role: NCBReference.Role,
                    _ kind: String, _ id: Int, _ name: String, _ field: String) {
            refs[bit, default: []].append(
                NCBReference(role: role, kind: kind, resourceID: id,
                             resourceName: name, field: field))
            names[bit, default: []].insert(name.lowercased())
        }

        func addTest(_ expr: String, _ kind: String, _ id: Int, _ name: String, _ field: String) {
            guard !expr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            for (bit, negated) in NCBTest(expr).referencedBits {
                record(bit, .test(negated: negated), kind, id, name, field)
            }
        }

        func addSet(_ expr: String, _ kind: String, _ id: Int, _ name: String, _ field: String) {
            guard !expr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            for (bit, effect) in NCBSet.referencedBits(expr) {
                let role: NCBReference.Role
                switch effect {
                case .set: role = .set
                case .clear: role = .clear
                case .toggle: role = .toggle
                }
                record(bit, role, kind, id, name, field)
            }
        }

        for m in game.missions() {
            let n = m.displayName, i = m.id
            addTest(m.availBits, "mïsn", i, n, "AvailBits")
            addSet(m.onAccept, "mïsn", i, n, "OnAccept")
            addSet(m.onRefuse, "mïsn", i, n, "OnRefuse")
            addSet(m.onSuccess, "mïsn", i, n, "OnSuccess")
            addSet(m.onFailure, "mïsn", i, n, "OnFailure")
            addSet(m.onAbort, "mïsn", i, n, "OnAbort")
            addSet(m.onShipDone, "mïsn", i, n, "OnShipDone")
        }
        for c in game.crons() {
            let n = c.name, i = c.id
            addTest(c.enableOn, "crön", i, n, "EnableOn")
            addSet(c.onStart, "crön", i, n, "OnStart")
            addSet(c.onEnd, "crön", i, n, "OnEnd")
        }
        for s in game.spobs() {
            let n = s.displayName, i = s.id
            addSet(s.onDominate, "spöb", i, n, "OnDominate")
            addSet(s.onRelease, "spöb", i, n, "OnRelease")
            addSet(s.onDestroy, "spöb", i, n, "OnDestroy")
            addSet(s.onRegen, "spöb", i, n, "OnRegen")
        }
        for s in game.ships() {
            let n = s.displayName, i = s.id
            addTest(s.availBits, "shïp", i, n, "AvailBits")
            addTest(s.appearOn, "shïp", i, n, "AppearOn")
            addSet(s.onPurchase, "shïp", i, n, "OnPurchase")
            addSet(s.onCapture, "shïp", i, n, "OnCapture")
            addSet(s.onRetire, "shïp", i, n, "OnRetire")
        }
        for o in game.outfits() {
            let n = o.displayName, i = o.id
            addTest(o.availBits, "oütf", i, n, "AvailBits")
            addSet(o.onPurchase, "oütf", i, n, "OnPurchase")
            addSet(o.onSell, "oütf", i, n, "OnSell")
        }
        for p in game.perses() {
            addTest(p.activeOn, "përs", p.id, p.displayName, "ActiveOn")
        }
        for s in game.systems() {
            addTest(s.visibility, "sÿst", s.id, s.displayName, "Visibility")
        }
        for f in game.fleets() {
            addTest(f.appearOn, "flët", f.id, f.name, "AppearOn")
        }
        for o in game.oopses() {
            addTest(o.activateOn, "öops", o.id, o.name, "ActivateOn")
        }
        for j in game.junks() {
            addTest(j.buyOn, "jünk", j.id, j.name, "BuyOn")
            addTest(j.sellOn, "jünk", j.id, j.name, "SellOn")
        }

        return NCBIndex(
            references: refs,
            bits: refs.keys.sorted(),
            searchText: names.mapValues { $0.joined(separator: " ") })
    }

    public static func describe(_ ref: NCBReference) -> String {
        let role: String
        switch ref.role {
        case .set: role = "sets"
        case .clear: role = "clears"
        case .toggle: role = "toggles"
        case let .test(negated): role = negated ? "tests (needs clear)" : "tests (needs set)"
        }
        return "\(role) — \(ref.kind) #\(ref.resourceID) \(ref.resourceName) · \(ref.field)"
    }

    public func explain(bit: Int, isSet: Bool) -> String {
        let state = isSet ? "SET" : "clear"
        let refs = references(for: bit)
        guard !refs.isEmpty else { return "Bit \(bit) [\(state)] — no references in this data set." }
        return (["Bit \(bit) [\(state)] — \(refs.count) reference(s):"]
                + refs.map { "  " + Self.describe($0) }).joined(separator: "\n")
    }
}

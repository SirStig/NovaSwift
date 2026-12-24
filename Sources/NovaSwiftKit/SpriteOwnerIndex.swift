import Foundation

/// Which objects draw with each sprite id, resolved as the game does: spöb Graphic+1000 (else `rlëD`), wëap +3000, bööm +400, röid +672.
public struct SpriteOwnerIndex: Sendable {
    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case ships = "Ships", stellars = "Stellars", weapons = "Weapons"
        case explosions = "Explosions", asteroids = "Asteroids", other = "Other"
        public var id: String { rawValue }
    }

    public enum ShipLayer: String, CaseIterable, Sendable {
        case base, alt, engine, lights, weapons, shield
    }

    public struct Owner: Hashable, Sendable {
        public let category: Category
        public let resourceID: Int
        public let name: String
        public let layer: ShipLayer?
        public let systems: [SystemRef]
        public let spinID: Int?

        public struct SystemRef: Hashable, Sendable {
            public let id: Int
            public let name: String
        }
    }

    public struct Entry: Identifiable, Sendable {
        public var id: Int { spriteID }
        public let spriteID: Int
        public let owners: [Owner]
        public var category: Category { owners.first?.category ?? .other }
        public var primaryOwners: [Owner] {
            var seen = Set<Int>()
            return owners.filter { $0.category == category && seen.insert($0.resourceID).inserted }
        }

        public var title: String {
            SpriteOwnerIndex.title(names: primaryOwners.map(\.name), category: category)
        }
        public var searchText: String {
            var parts = ["\(spriteID)", "#\(spriteID)"]
            for o in owners {
                parts.append(o.name); parts.append("\(o.resourceID)")
                parts.append(contentsOf: o.systems.map(\.name))
                if let l = o.layer { parts.append(l.rawValue) }
            }
            return parts.joined(separator: " ").lowercased()
        }
        public var systems: [Owner.SystemRef] {
            var seen = Set<Int>(), out: [Owner.SystemRef] = []
            for s in owners.flatMap(\.systems) where seen.insert(s.id).inserted { out.append(s) }
            return out.sorted { $0.id < $1.id }
        }
        public var shipIDs: [Int] {
            Array(Set(owners.filter { $0.category == .ships }.map(\.resourceID))).sorted()
        }
        public var spinID: Int? { owners.lazy.compactMap(\.spinID).first }
    }

    public let entries: [Int: Entry]

    public init(entries: [Int: Entry]) { self.entries = entries }

    public subscript(spriteID: Int) -> Entry? { entries[spriteID] }

    public var sorted: [Entry] {
        entries.values.sorted {
            if $0.category != $1.category { return Category.allCases.firstIndex(of: $0.category)! < Category.allCases.firstIndex(of: $1.category)! }
            let a = $0.title.localizedLowercase, b = $1.title.localizedLowercase
            return a != b ? a < b : $0.spriteID < $1.spriteID
        }
    }


    public static func title(names: [String], category: Category) -> String {
        guard let first = names.first else { return "" }
        let extra = names.count - 1
        guard extra > 0 else { return first }
        let noun = category == .ships ? (extra == 1 ? "variant" : "variants") : "more"
        return "\(first) (+\(extra) \(noun))"
    }


    public init(game: NovaGame) {
        var owners: [Int: [Owner]] = [:]
        func add(_ sprite: Int, _ owner: Owner) {
            guard sprite > 0 else { return }
            owners[sprite, default: []].append(owner)
        }
        func spinSprite(_ spinID: Int) -> Int? { game.spin(spinID)?.spriteID }

        // A shän shares its id with its shïp.
        for ship in game.ships() {
            guard let shan = game.shan(ship.id) else { continue }
            let layers: [(ShipLayer, Int)] = [
                (.base, shan.baseSpriteID), (.alt, shan.hasAltLayer ? shan.altSpriteID : 0),
                (.engine, shan.engineSpriteID), (.lights, shan.lightSpriteID),
                (.weapons, shan.weaponGlowSpriteID), (.shield, shan.shieldSpriteID),
            ]
            for (layer, id) in layers {
                add(id, Owner(category: .ships, resourceID: ship.id, name: ship.displayName,
                              layer: layer, systems: [], spinID: nil))
            }
        }

        var systemsOf: [Int: [Owner.SystemRef]] = [:]
        for s in game.systems() {
            for spob in s.spobs { systemsOf[spob, default: []].append(.init(id: s.id, name: s.displayName)) }
        }
        for spob in game.spobs() {
            let sprite: Int?
            if let spin = game.spin(spob.graphicSpinID) { sprite = spin.spriteID }
            else if game.resources.resource(NovaType.rleD, spob.graphicSpinID) != nil { sprite = spob.graphicSpinID }
            else { sprite = nil }
            guard let sprite else { continue }
            add(sprite, Owner(category: .stellars, resourceID: spob.id, name: spob.displayName, layer: nil,
                              systems: (systemsOf[spob.id] ?? []).sorted { $0.id < $1.id },
                              spinID: game.spin(spob.graphicSpinID) != nil ? spob.graphicSpinID : nil))
        }

        for w in game.weapons() {
            guard let spin = w.graphicSpinID, let sprite = spinSprite(spin) else { continue }
            add(sprite, Owner(category: .weapons, resourceID: w.id, name: w.name, layer: nil, systems: [], spinID: spin))
        }
        for r in game.resources.resources(of: NovaType.boom) {
            let b = BoomRes(r)
            guard let sprite = spinSprite(b.graphicSpinID) else { continue }
            add(sprite, Owner(category: .explosions, resourceID: b.id, name: b.name, layer: nil, systems: [], spinID: b.graphicSpinID))
        }
        for a in game.roids() {
            let spin = a.id + 672
            guard let sprite = spinSprite(spin) else { continue }
            add(sprite, Owner(category: .asteroids, resourceID: a.id, name: a.name, layer: nil, systems: [], spinID: spin))
        }

        for r in game.resources.resources(of: NovaType.spin) {
            let sprite = SpinRes(r).spriteID
            guard sprite > 0, owners[sprite] == nil else { continue }
            let name = r.name.isEmpty ? (r.id == 700 ? "Stars (background)" : "spïn #\(r.id)") : r.name
            add(sprite, Owner(category: .other, resourceID: r.id, name: name, layer: nil, systems: [], spinID: r.id))
        }

        var entries: [Int: Entry] = [:]
        for (sprite, list) in owners {
            let sorted = list.sorted { a, b in
                let ai = Category.allCases.firstIndex(of: a.category)!, bi = Category.allCases.firstIndex(of: b.category)!
                if ai != bi { return ai < bi }
                let ab = a.layer == .base ? 0 : 1, bb = b.layer == .base ? 0 : 1
                if ab != bb { return ab < bb }
                return a.resourceID < b.resourceID
            }
            entries[sprite] = Entry(spriteID: sprite, owners: sorted)
        }
        self.entries = entries
    }
}

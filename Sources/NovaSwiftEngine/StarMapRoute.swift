import Foundation

/// Original route rules (UI-05; 0x004a4353, 0x004a7e80, 0x004a8080), no pathfinding: click a linked system to arm; Shift+click builds hop by hop (31 max) or truncates; arrival pops the head.
/// Shortest path is the `autoRoutePlotting` enhancement.
public struct StarMapRoute: Equatable, Sendable {
    /// The original `short[0x20]` includes the current system.
    public static let maxHops = 31

    public private(set) var hops: [Int] = []
    /// Travel mode 3; the armed system is the route's head.
    public private(set) var armed = false {
        didSet { if armed { hyperspaceMode = true } }
    }
    /// Selected by H, a map click or arming; cleared by a stellar selection or N. Unarmed it reads "No Destination" (#345 / #344).
    public private(set) var hyperspaceMode = false

    public init(hops: [Int] = [], armed: Bool = false) {
        self.hops = Array(hops.prefix(Self.maxHops))
        self.armed = armed && !self.hops.isEmpty
        self.hyperspaceMode = self.armed
    }

    public var armedSystem: Int? { armed ? hops.first : nil }

    @discardableResult
    public mutating func click(_ system: Int, current: Int, linked: (Int, Int) -> Bool) -> Bool {
        guard system != current, linked(current, system) else {
            armed = false
            return false
        }
        if hops.first != system { hops = [system] }
        armed = true
        return true
    }

    @discardableResult
    public mutating func shiftClick(_ system: Int, current: Int, linked: (Int, Int) -> Bool) -> Bool {
        if system == current {
            let changed = !hops.isEmpty
            hops = []
            armed = false
            return changed
        }
        if let at = hops.firstIndex(of: system) {
            hops.removeSubrange((at + 1)...)
            armed = true
            return true
        }
        guard hops.count < Self.maxHops else { return false }
        let tail = hops.last ?? current
        guard linked(tail, system) else { return false }
        hops.append(system)
        armed = true
        return true
    }

    /// `\` key (slot 0x0d; 0x0044b120): cycles the current system's links (max 16). False without links.
    @discardableResult
    public mutating func cycleLink(links: [Int], current: Int, forward: Bool = true,
                                   linked: (Int, Int) -> Bool) -> Bool {
        let links = Array(links.prefix(16))
        guard !links.isEmpty else { return false }
        let at = armed ? hops.first.flatMap { links.firstIndex(of: $0) } : nil
        let next = at.map { ($0 + (forward ? 1 : links.count - 1)) % links.count }
            ?? (forward ? 0 : links.count - 1)
        _ = click(links[next], current: current, linked: linked)
        return true
    }

    /// 0x004a8080 (H, map close, gate arrival): an unlinked head changes nothing. Returns whether armed.
    @discardableResult
    public mutating func sync(current: Int, linked: (Int, Int) -> Bool) -> Bool {
        if let head = hops.first, head != current, linked(current, head) { armed = true }
        return armed
    }

    @discardableResult
    public mutating func rearm() -> Bool {
        armed = !hops.isEmpty
        return armed
    }

    public mutating func disarm() {
        armed = false
        hyperspaceMode = false
    }

    /// H (0x0044b120)
    @discardableResult
    public mutating func selectHyperspace(current: Int, linked: (Int, Int) -> Bool) -> Bool {
        armed = false
        hyperspaceMode = true
        return sync(current: current, linked: linked)
    }

    public mutating func clear() {
        hops = []
        armed = false
    }

    public mutating func set(_ newHops: [Int], cap: Bool = true) {
        hops = cap ? Array(newHops.prefix(Self.maxHops)) : newHops
        armed = !hops.isEmpty
    }

    /// 0x004a7fc0 then 0x004a8080: pops crossed hops if they match; a non-matching route is kept.
    public mutating func arrive(at system: Int, crossing count: Int = 1,
                                linked: (Int, Int) -> Bool = { _, _ in true }) {
        if count > 0, hops.count >= count, hops[count - 1] == system {
            hops.removeFirst(count)
        }
        armed = false
        hyperspaceMode = false      // 0x0044f3d0 resets the travel mode
        sync(current: system, linked: linked)
    }

    /// 0x00457580: the route is not normalised on gate arrival.
    public mutating func arriveViaGate(at system: Int, linked: (Int, Int) -> Bool) {
        armed = false
        sync(current: system, linked: linked)
    }

    /// 0x00432470: hidden hops become their visible twin (0x0046b920), else the route is cut there.
    @discardableResult
    public mutating func revalidate(isVisible: (Int) -> Bool, resolveVisible: (Int) -> Int?) -> Bool {
        var changed = false
        for i in hops.indices where !isVisible(hops[i]) {
            if let twin = resolveVisible(hops[i]) {
                hops[i] = twin
            } else {
                hops.removeSubrange(i...)
                changed = true
                break
            }
            changed = true
        }
        if hops.isEmpty { armed = false }
        return changed
    }
}

import Foundation

// `DITL` rects are the authoritative layout; don't hand-copy them.
// DITL: count-1, then 4 handle, 8 rect (t,l,b,r), type (high bit = disabled), length, payload padded even. DLOG: bounds, procID, visible, goAway, refCon, itemsID, Pascal title.


/// Nearly every `Nova.rez` item is a `.userItem`; only its rect matters.
public enum DITLItemKind: Equatable, Sendable {
    case userItem
    case button
    case checkbox
    case resControl
    case statText
    case editText
    case icon
    case picture
    case unknown(Int)

    init(rawType: Int) {
        switch rawType & 0x7F {
        case 0:  self = .userItem
        case 4:  self = .button
        // The original builds radio buttons as checkboxes (0x004cef50).
        case 5, 6: self = .checkbox
        case 7:  self = .resControl
        case 8:  self = .statText
        case 16: self = .editText
        case 32: self = .icon
        case 64: self = .picture
        default: self = .unknown(rawType & 0x7F)
        }
    }

    var payloadIsText: Bool {
        switch self {
        case .button, .checkbox, .statText, .editText: return true
        default: return false
        }
    }

    var payloadIsResourceID: Bool {
        switch self {
        case .icon, .picture, .resControl: return true
        default: return false
        }
    }
}

public struct DITLItem: Equatable, Sendable {
    /// The game addresses items by index.
    public let index: Int
    public let rect: NovaRect
    public let kind: DITLItemKind
    /// false = high bit of type set: drawn but never hit-tested.
    public let isEnabled: Bool
    public let text: String
    public let resourceID: Int?

    public init(index: Int, rect: NovaRect, kind: DITLItemKind,
                isEnabled: Bool, text: String = "", resourceID: Int? = nil) {
        self.index = index
        self.rect = rect
        self.kind = kind
        self.isEnabled = isEnabled
        self.text = text
        self.resourceID = resourceID
    }
}

// MARK: - DITL

public struct DITLRes: Equatable, Sendable {
    public let id: Int
    public let name: String
    public let items: [DITLItem]

    public init(_ resource: Resource) {
        id = resource.id
        name = resource.name
        items = Self.decodeItems(resource.data)
    }

    /// For stock fallback layouts.
    public init(id: Int, name: String, items: [DITLItem]) {
        self.id = id
        self.name = name
        self.items = items
    }

    public subscript(index: Int) -> DITLItem? {
        items.indices.contains(index) ? items[index] : nil
    }

    /// Some dialogs (#1000) place items outside their `DLOG` bounds.
    public var itemBounds: NovaRect {
        guard let first = items.first else { return NovaRect(top: 0, left: 0, bottom: 0, right: 0) }
        return items.dropFirst().reduce(first.rect) { acc, item in
            NovaRect(top: min(acc.top, item.rect.top),
                     left: min(acc.left, item.rect.left),
                     bottom: max(acc.bottom, item.rect.bottom),
                     right: max(acc.right, item.rect.right))
        }
    }

    /// As `Dialog_ParseItemList` (0x004cef50): text kinds consume their length byte; 7/32/64 read a 2-byte id (16 bytes per item); user and unknown kinds take 14, ignoring length. Unknown kinds create no item, shifting indices. Items pad to even.
    private static func decodeItems(_ d: Data) -> [DITLItem] {
        guard d.count >= 2 else { return [] }
        let base = d.startIndex

        func u8(_ off: Int) -> Int { Int(d[base + off]) }
        func s16(_ off: Int) -> Int {
            let v = (Int(d[base + off]) << 8) | Int(d[base + off + 1])
            return v >= 0x8000 ? v - 0x10000 : v
        }

        // Count is stored minus one.
        let count = s16(0) + 1
        guard count > 0 else { return [] }

        var items: [DITLItem] = []
        items.reserveCapacity(count)
        var off = 2

        for _ in 0..<count {
            guard off + 14 <= d.count else { break }
            let rect = NovaRect(top: s16(off + 4), left: s16(off + 6),
                                bottom: s16(off + 8), right: s16(off + 10))
            let rawType = u8(off + 12)
            let length  = u8(off + 13)
            let kind = DITLItemKind(rawType: rawType)

            var text = ""
            var resourceID: Int?
            switch rawType & 0x7F {
            case 4, 5, 6, 8, 16:
                guard off + 14 + length <= d.count else { return items }
                let payload = d.subdata(in: (base + off + 14)..<(base + off + 14 + length))
                text = String(macRoman: payload)
                off += 14 + length
            case 7, 32, 64:
                guard off + 16 <= d.count else { return items }
                resourceID = s16(off + 14)
                off += 16
            default:
                off += 14
            }
            if off % 2 == 1 { off += 1 }  // items are even-aligned

            if case .unknown = kind { continue }   // the original builds nothing
            items.append(DITLItem(index: items.count, rect: rect, kind: kind,
                                  isEnabled: (rawType & 0x80) == 0,
                                  text: text, resourceID: resourceID))
        }
        return items
    }

    /// First item not user, static text, icon or picture (0x004cef50).
    public var initialFocusIndex: Int? {
        items.first { item in
            switch item.kind {
            case .userItem, .statText, .icon, .picture: return false
            default: return true
            }
        }?.index
    }
}

// MARK: - DLOG

public struct DLOGRes: Equatable, Sendable {
    public let id: Int
    public let name: String
    public let bounds: NovaRect
    public let procID: Int
    public let isVisible: Bool
    public let hasGoAway: Bool
    public let refCon: Int
    public let itemsID: Int
    public let title: String

    /// Stock fallback: procID 1, no close box, hidden.
    public init(id: Int, name: String, bounds: NovaRect, itemsID: Int, title: String = "") {
        self.id = id
        self.name = name
        self.bounds = bounds
        self.procID = 1
        self.isVisible = false
        self.hasGoAway = false
        self.refCon = 0
        self.itemsID = itemsID
        self.title = title
    }

    public init(_ resource: Resource) {
        id = resource.id
        name = resource.name
        let d = resource.data
        let base = d.startIndex

        func s16(_ off: Int) -> Int {
            guard off + 2 <= d.count else { return 0 }
            let v = (Int(d[base + off]) << 8) | Int(d[base + off + 1])
            return v >= 0x8000 ? v - 0x10000 : v
        }
        func s32(_ off: Int) -> Int {
            guard off + 4 <= d.count else { return 0 }
            var v = 0
            for i in 0..<4 { v = (v << 8) | Int(d[base + off + i]) }
            return v >= 0x8000_0000 ? v - 0x1_0000_0000 : v
        }

        bounds    = NovaRect(top: s16(0), left: s16(2), bottom: s16(4), right: s16(6))
        procID    = s16(8)
        isVisible = s16(10) != 0
        hasGoAway = s16(12) != 0
        refCon    = s32(14)
        itemsID   = s16(18)

        // Offset 20.
        var t = ""
        if d.count > 20 {
            let len = Int(d[base + 20])
            if 21 + len <= d.count {
                t = String(macRoman: d.subdata(in: (base + 21)..<(base + 21 + len)))
            }
        }
        title = t
    }
}


public struct NovaDialogRes: Equatable, Sendable {
    public let window: DLOGRes?
    public let items: DITLRes

    public init(window: DLOGRes?, items: DITLRes) {
        self.window = window
        self.items = items
    }

    /// `DLOG` size unioned with item bounds; #1000 is 618×517 but places controls down to y=579.
    public var designSize: NovaSize {
        let b = items.itemBounds
        var w = max(b.right, 0)
        var h = max(b.bottom, 0)
        if let window {
            w = max(w, window.bounds.width)
            h = max(h, window.bounds.height)
        }
        return NovaSize(width: w, height: h)
    }

    public subscript(index: Int) -> DITLItem? { items[index] }
}

public struct NovaSize: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
}


public extension NovaGame {
    func ditl(_ id: Int) -> DITLRes? {
        resources.resource(NovaType.ditl, id).map(DITLRes.init)
    }

    func dlog(_ id: Int) -> DLOGRes? {
        resources.resource(NovaType.dlog, id).map(DLOGRes.init)
    }

    /// Follow `itemsID` rather than assuming matching ids; some `DITL`s have no `DLOG`.
    func dialog(_ id: Int) -> NovaDialogRes? {
        if let window = dlog(id), let items = ditl(window.itemsID) {
            return NovaDialogRes(window: window, items: items)
        }
        if let items = ditl(id) {
            return NovaDialogRes(window: nil, items: items)
        }
        // Stock layout when Nova.rez is missing from an import.
        return StockDialogs.dialog(id)
    }

    /// Data lacking the dialog would give an empty window with no controls.
    func hasDialogItems(_ id: Int, _ needed: Set<Int>) -> Bool {
        guard let items = dialog(id)?.items.items else { return false }
        return needed.isSubset(of: Set(items.map(\.index)))
    }
}

// MARK: - Layout lookup with fallback

/// The `DLOG` position is ignored (0x008730a1): size only, centred; controls at `DITL` rects, so plug-ins can move them.
public struct DITLLayout: Equatable, Sendable {
    public let id: Int
    public let dialog: NovaDialogRes?

    public init(id: Int, dialog: NovaDialogRes?) {
        self.id = id
        self.dialog = dialog
    }

    public func rect(_ index: Int, fallback: NovaRect) -> NovaRect {
        dialog?[index]?.rect ?? fallback
    }

    public func item(_ index: Int) -> DITLItem? { dialog?[index] }

    public func windowSize(fallback: NovaSize) -> NovaSize {
        guard let w = dialog?.window, w.bounds.width > 0, w.bounds.height > 0 else { return fallback }
        return NovaSize(width: w.bounds.width, height: w.bounds.height)
    }

    /// Integer halves, as the original.
    public func windowOrigin(screen: NovaSize, fallback: NovaSize) -> (x: Int, y: Int) {
        let s = windowSize(fallback: fallback)
        return ((screen.width - s.width) / 2, (screen.height - s.height) / 2)
    }

    public var initialFocusIndex: Int? { dialog?.items.initialFocusIndex }
}

public extension NovaGame {
    func ditlLayout(_ id: Int) -> DITLLayout {
        DITLLayout(id: id, dialog: dialog(id))
    }
}

import Foundation

// One field table per type, shared by editor, linter and reference graph. Big-endian.

public enum IntWidth: Int, Sendable, Hashable {
    case w8 = 1, w16 = 2, w32 = 4
}

public enum NCBKind: Sendable, Hashable {
    case test
    case set
}

public enum FieldKind: Sendable, Hashable {
    case int(IntWidth, signed: Bool)
    case flags(IntWidth)
    case enumeration(IntWidth, signed: Bool)
    /// Stored value is `id - base`; -1 and 0 mean none.
    case ref(FourCharCode, base: Int)
    /// Size includes the NUL.
    case cString(Int)
    /// Size includes the length byte.
    case pString(Int)
    /// High byte preserved on write.
    case color
    case ncb(NCBKind, Int)
    case blob(Int)
    /// (x or horizontal, y or vertical)
    case point
    /// top, left, bottom, right.
    case rect
    case mask64
    /// `(container >> shift) & ((1 << width) - 1)`
    case bits(IntWidth, shift: Int, width: Int)

    public static let i8 = FieldKind.int(.w8, signed: true)
    public static let u8 = FieldKind.int(.w8, signed: false)
    public static let i16 = FieldKind.int(.w16, signed: true)
    public static let u16 = FieldKind.int(.w16, signed: false)
    public static let i32 = FieldKind.int(.w32, signed: true)
    public static let u32 = FieldKind.int(.w32, signed: false)

    public var byteSize: Int {
        switch self {
        case let .int(w, _), let .flags(w), let .enumeration(w, _), let .bits(w, _, _): return w.rawValue
        case .ref: return 2
        case let .cString(n), let .pString(n), let .ncb(_, n), let .blob(n): return n
        case .color: return 4
        case .point: return 4
        case .rect: return 8
        case .mask64: return 8
        }
    }
}

/// Flags, enums and refs are all `.int`.
public enum FieldValue: Sendable, Hashable {
    case int(Int)
    case uint64(UInt64)
    case string(String)
    case color(r: UInt8, g: UInt8, b: UInt8)
    case bytes(Data)
    case point(Int, Int)
    case rect(Int, Int, Int, Int)
    case array([FieldValue])

    public var intValue: Int? { if case let .int(v) = self { return v }; return nil }
    public var stringValue: String? { if case let .string(v) = self { return v }; return nil }
}

public struct FlagBit: Sendable, Hashable {
    public let mask: Int
    public let label: String
    public init(_ mask: Int, _ label: String) { self.mask = mask; self.label = label }
}

/// Ranges can encode ids: `mïsn.AvailStel` 10000...10255 = stellar of govt (value - 10000 + 128).
public struct ValueOption: Sendable, Hashable {
    public let label: String
    public let start: Int
    /// `Int.max` / `Int.min` when open-ended.
    public let end: Int
    public let refType: FourCharCode?
    public let base: Int

    public init(_ label: String, start: Int, end: Int? = nil, refType: FourCharCode? = nil, base: Int? = nil) {
        self.label = label
        self.start = start
        self.end = end ?? start
        self.refType = refType
        self.base = base ?? start
    }

    public var step: Int { end < start ? -1 : 1 }
    public var isExact: Bool { start == end }
    public var range: ClosedRange<Int> { Swift.min(start, end)...Swift.max(start, end) }
    public func contains(_ v: Int) -> Bool { range.contains(v) }

    public func payload(for v: Int) -> Int { base + (v - start) * step }
    public func value(forPayload p: Int) -> Int { start + (p - base) * step }
}

/// e.g. `shïp` N's target PICT is 2872 + N.
public struct RelatedResource: Sendable, Hashable {
    public let label: String
    public let type: FourCharCode
    public let idOffset: Int
    public init(_ label: String, _ type: FourCharCode, _ idOffset: Int) {
        self.label = label; self.type = type; self.idOffset = idOffset
    }
}

public enum EditorKind: String, Sendable, Hashable {
    case form      // schema-driven field inspector
    case text      // STR#, STR , dësc, TEXT
    case graphic   // PICT, rlëD, rlë8, cicn, ppat, classic icons/cursors/patterns, NSbl/PNG/icns
    case sound     // snd
    case raw       // hex only
}

/// Meaning depends on a sibling field (ModType, gate CustSndID, bay AmmoType).
public struct ContextualValue: Sendable, Hashable {
    public struct Meaning: Sendable, Hashable {
        public let label: String
        public let refType: FourCharCode?
        public let idBase: Int
        public let minValue: Int
        public let flagBits: [FlagBit]
        public let help: String
        public init(_ label: String, refType: FourCharCode? = nil, idBase: Int = 0, minValue: Int = 1,
                    flagBits: [FlagBit] = [], help: String = "") {
            self.label = label; self.refType = refType; self.idBase = idBase; self.minValue = minValue
            self.flagBits = flagBits; self.help = help
        }
    }
    public let selector: String
    /// -1 = all.
    public let selectorMask: Int
    public let meanings: [Int: Meaning]
    public let fallback: Meaning
    public init(selector: String, selectorMask: Int = -1, meanings: [Int: Meaning], fallback: Meaning) {
        self.selector = selector; self.selectorMask = selectorMask
        self.meanings = meanings; self.fallback = fallback
    }
    public func meaning(for selectorValue: Int) -> Meaning {
        meanings[selectorMask == -1 ? selectorValue : selectorValue & selectorMask] ?? fallback
    }
}

public struct SchemaField: Sendable, Hashable, Identifiable {
    public var id: String { key }
    public let key: String
    public let label: String
    public let group: String
    public let help: String
    public let offset: Int
    public let kind: FieldKind
    public let count: Int
    public let stride: Int
    public let minValue: Int?
    public let maxValue: Int?
    public let flagBits: [FlagBit]
    public let options: [ValueOption]
    public let defaultValue: Int?
    public let contextual: ContextualValue?

    public var isArray: Bool { count > 1 }
    public var byteSpan: Int { (count - 1) * stride + kind.byteSize }

    public init(key: String, label: String, group: String = "General", help: String = "",
                offset: Int, kind: FieldKind, count: Int = 1, stride: Int? = nil,
                min: Int? = nil, max: Int? = nil, flagBits: [FlagBit] = [],
                options: [ValueOption] = [], defaultValue: Int? = nil,
                contextual: ContextualValue? = nil) {
        self.key = key; self.label = label; self.group = group; self.help = help
        self.offset = offset; self.kind = kind; self.count = count
        self.stride = stride ?? kind.byteSize
        self.minValue = min; self.maxValue = max
        self.flagBits = flagBits; self.options = options; self.defaultValue = defaultValue
        self.contextual = contextual
    }

    public func option(for value: Int) -> ValueOption? { options.first { $0.contains(value) } }

    public func reference(for value: Int, selector: Int? = nil) -> (type: FourCharCode, id: Int)? {
        if let ctx = contextual {
            guard let selector else { return nil }
            let m = ctx.meaning(for: selector)
            guard let t = m.refType, value >= m.minValue else { return nil }
            return (t, value + m.idBase)
        }
        if let opt = option(for: value) {
            guard let t = opt.refType else { return nil }
            return (t, opt.payload(for: value))
        }
        if case let .ref(type, base) = kind {
            // Index-style refs (base ≠ 0) count from 0; plain ids use 0 and -1 for none.
            guard base != 0 ? value >= 0 : value > 0 else { return nil }
            return (type, value + base)
        }
        return nil
    }
}

public struct ResourceSchema: Sendable {
    public let type: FourCharCode
    public let displayName: String
    public let editorKind: EditorKind
    public let minimumSize: Int
    public let fields: [SchemaField]
    public let groups: [String]
    public let related: [RelatedResource]
    public let defaults: [String: Int]
    /// Pascal string limit.
    public static let maxNameLength = 255

    public init(type: FourCharCode, displayName: String, editorKind: EditorKind = .form,
                minimumSize: Int, fields: [SchemaField], related: [RelatedResource] = [],
                defaults: [String: Int] = [:]) {
        self.type = type; self.displayName = displayName; self.editorKind = editorKind
        self.minimumSize = minimumSize; self.fields = fields; self.related = related
        self.defaults = defaults
        var seen = Set<String>(), order: [String] = []
        for f in fields where seen.insert(f.group).inserted { order.append(f.group) }
        self.groups = order
        self.index = Dictionary(fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private let index: [String: SchemaField]

    public func field(_ key: String) -> SchemaField? { index[key] }
    public func fields(in group: String) -> [SchemaField] { fields.filter { $0.group == group } }

    public var declaredExtent: Int { fields.map { $0.offset + $0.byteSpan }.max() ?? 0 }

    public func makeDefault() -> Data {
        var d = Data(count: minimumSize)
        for f in fields {
            let v = defaults[f.key] ?? f.defaultValue
            guard let v, v != 0 else { continue }
            let value: FieldValue = f.isArray ? .array(Array(repeating: .int(v), count: f.count)) : .int(v)
            FieldCodec.write(value, field: f, into: &d)
        }
        return d
    }

    public func padded(_ data: Data) -> Data {
        guard data.count < minimumSize else { return data }
        return data + Data(count: minimumSize - data.count)
    }

    public func read(_ key: String, from data: Data) -> FieldValue? {
        field(key).map { FieldCodec.read($0, from: data) }
    }

    @discardableResult
    public func write(_ value: FieldValue, key: String, into data: inout Data) -> Bool {
        guard let f = field(key) else { return false }
        FieldCodec.write(value, field: f, into: &data)
        return true
    }

    public func readAll(from data: Data) -> [String: FieldValue] {
        Dictionary(fields.map { ($0.key, FieldCodec.read($0, from: data)) }, uniquingKeysWith: { a, _ in a })
    }
}

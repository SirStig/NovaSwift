import Foundation

public struct Resource: Hashable, Sendable {
    public let type: FourCharCode
    public let id: Int
    public let name: String
    public let attributes: Int
    public internal(set) var data: Data
    /// "" for base game, else the `PluginBundle.id`.
    public var pluginID: String = ""

    public init(type: FourCharCode, id: Int, name: String = "", attributes: Int = 0, data: Data) {
        self.type = type
        self.id = id
        self.name = name
        self.attributes = attributes
        self.data = data
    }
}

/// Many map entries can point at one blob, so a small file could unpack to gigabytes.
struct ResourceCopyBudget {
    private var left: Int
    init(fileSize: Int) { left = fileSize * 4 + (64 << 20) }
    mutating func spend(_ bytes: Int) throws {
        left -= bytes + 256
        if left < 0 { throw ResourceFileError.corrupt("resources overlap; the file would unpack to far more than its size") }
    }
}

/// Indexed by (type, id). Later overlays replace matching entries, as plug-ins do.
public struct ResourceCollection: Sendable {
    public private(set) var byType: [FourCharCode: [Int: Resource]] = [:]

    public init() {}

    public mutating func add(_ resource: Resource) {
        byType[resource.type, default: [:]][resource.id] = resource
    }

    public mutating func overlay(_ other: ResourceCollection, tag: String = "") {
        for (_, resources) in other.byType {
            for (_, resource) in resources {
                var r = resource
                if !tag.isEmpty { r.pluginID = tag }
                add(r)
            }
        }
    }

    public mutating func remove(_ type: FourCharCode, _ id: Int) {
        byType[type]?[id] = nil
    }

    public func resource(_ type: FourCharCode, _ id: Int) -> Resource? {
        byType[type]?[id]
    }

    public func resources(of type: FourCharCode) -> [Resource] {
        (byType[type] ?? [:]).values.sorted { $0.id < $1.id }
    }

    public var types: [FourCharCode] {
        byType.keys.sorted()
    }

    public var totalCount: Int {
        byType.values.reduce(0) { $0 + $1.count }
    }

    public var typeCounts: [(type: FourCharCode, count: Int)] {
        byType.map { (type: $0.key, count: $0.value.count) }
            .sorted { $0.type < $1.type }
    }
}

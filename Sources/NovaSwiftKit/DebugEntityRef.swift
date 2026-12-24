import Foundation

/// `spöb` id for stellars, `entityID` for ships.
public enum DevEntityRef: Hashable, Sendable {
    case ship(id: Int, name: String)
    case spob(id: Int, name: String)

    public var id: Int {
        switch self {
        case let .ship(id, _): return id
        case let .spob(id, _): return id
        }
    }

    public var name: String {
        switch self {
        case let .ship(_, name): return name
        case let .spob(_, name): return name
        }
    }

    public var commandArg: String { "\(id)" }

    /// SwiftUI `Text` only taps `.link` runs, so refs travel as `devent://<kind>/<id>?name=<name>`.
    public var linkURL: URL {
        var components = URLComponents()
        components.scheme = "devent"
        switch self {
        case .ship: components.host = "ship"
        case .spob: components.host = "spob"
        }
        components.path = "/\(id)"
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        return components.url!
    }

    public init?(linkURL url: URL) {
        guard url.scheme == "devent", let host = url.host,
              let idString = url.pathComponents.dropFirst().first, let id = Int(idString) else { return nil }
        let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "name" })?.value ?? ""
        switch host {
        case "ship": self = .ship(id: id, name: name)
        case "spob": self = .spob(id: id, name: name)
        default: return nil
        }
    }
}

/// Parses `«ship:<id>:<name>»` / `«spob:<id>:<name>»` markers in log lines.
public enum DevLogLinking {
    public enum Segment: Sendable {
        case text(String)
        case entity(DevEntityRef)
    }

    public static func segments(in text: String) -> [Segment] {
        var result: [Segment] = []
        var plain = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "«") {
            plain += rest[rest.startIndex..<open]
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "»"),
                  let ref = parseTag(rest[afterOpen..<close]) else {
                // Treat a malformed marker's `«` as plain text.
                plain.append("«")
                rest = rest[afterOpen...]
                continue
            }
            if !plain.isEmpty { result.append(.text(plain)); plain = "" }
            result.append(.entity(ref))
            rest = rest[rest.index(after: close)...]
        }
        plain += rest
        if !plain.isEmpty { result.append(.text(plain)) }
        return result
    }

    private static func parseTag(_ tag: Substring) -> DevEntityRef? {
        let parts = tag.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let id = Int(parts[1]) else { return nil }
        let name = String(parts[2])
        switch parts[0] {
        case "ship": return .ship(id: id, name: name)
        case "spob": return .spob(id: id, name: name)
        default: return nil
        }
    }
}

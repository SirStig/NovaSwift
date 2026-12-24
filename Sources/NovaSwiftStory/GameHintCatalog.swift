import Foundation

public struct NovaHint: Identifiable, Equatable, Sendable {
    /// Persistence key suffix; never change once shipped.
    public let id: String
    public let title: String
    public let systemImage: String
    public let message: String

    public init(id: String, title: String, systemImage: String, message: String) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.message = message
    }
}

public enum NovaHints {
    public static let spaceportServices = NovaHint(
        id: "spaceport.services", title: "Welcome to the spaceport",
        systemImage: "building.2.fill",
        message: "Visit the Mission BBS and the Bar to find jobs and meet people, the Trade Center to buy and sell cargo, and the Outfitter or Shipyard to upgrade your ship. Tap Leave to take off again.")

    public static let missionBBS = NovaHint(
        id: "missionBBS.howto", title: "Taking a job",
        systemImage: "list.bullet.rectangle.fill",
        message: "Select a listing to read its briefing, then Accept to take the job. Cargo and courier missions pay when you deliver — watch for any deadline.")

    public static let outfitter = NovaHint(
        id: "outfitter.howto", title: "Upgrading your ship",
        systemImage: "wrench.and.screwdriver.fill",
        message: "Outfits install permanently — afterburners, shields, weapons and cargo space. Some need free mass or a specific hull, so check the description before you buy.")

    public static let all: [NovaHint] = [spaceportServices, missionBBS, outfitter]

    public static func storageKey(_ id: String) -> String { "novaswift.hint.\(id)" }

    public static func shouldShow(active: Bool, dismissed: Bool, seen: Bool) -> Bool {
        active && !dismissed && !seen
    }

    public static func hint(forSpaceportScreen screen: String) -> NovaHint? {
        switch screen {
        case "hub": return spaceportServices
        case "bbs": return missionBBS
        case "outfitter": return outfitter
        default: return nil
        }
    }
}

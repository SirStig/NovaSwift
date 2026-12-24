import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Cosmetic-only plug-ins (art, sound, text) must not block a multiplayer join. Mixed plug-ins count as gameplay, and their session hash covers only gameplay resources.
/// Shared by the Apple app and the Godot bridge.
public enum PluginGameplay {
    /// Anything not listed counts as gameplay.
    public static let cosmeticTypes: Set<String> = [
        "PICT", "cicn", "ppat", "PAT#", "PAT ", "clut", "icns", "ICON", "ICN#", "icl4", "icl8", "ics#", "ics4", "ics8", "crsr",
        "rlë8", "rlëD", "spïn", "snd ", "STR#", "STR ", "TEXT", "styl", "FONT", "NFNT", "MENU", "DLOG", "DITL", "dësc",
        "ïntf", "cölr", "vers", "sïft", "shän", "bööm",
    ]

    public static func isGameplay(type: FourCharCode) -> Bool { !cosmeticTypes.contains(type.stringValue) }

    public struct Result: Equatable, Codable, Sendable {
        public var cosmetic: Bool
        /// Gameplay resources only, sorted; whole-file hash when cosmetic.
        public var hash: String
        public init(cosmetic: Bool, hash: String) { self.cosmetic = cosmetic; self.hash = hash }
    }

    /// Reads every container, so cache by file stamp.
    public static func analyze(_ bundle: PluginBundle) -> Result {
        let whole = GameLibrary.contentHash(of: bundle)
        if bundle.isTotalConversion { return Result(cosmetic: false, hash: whole) }
        var gameplay: [Resource] = []
        for url in bundle.allFileURLs.sorted(by: { $0.path < $1.path }) {
            guard let col = try? ResourceFile.read(contentsOf: url) else { return Result(cosmetic: false, hash: whole) }
            for (type, byID) in col.byType where isGameplay(type: type) {
                gameplay.append(contentsOf: byID.values)
            }
        }
        if gameplay.isEmpty { return Result(cosmetic: true, hash: whole) }
        return Result(cosmetic: false, hash: hash(gameplay))
    }

    public static func hash(_ resources: [Resource]) -> String {
        var h = SHA256()
        for r in resources.sorted(by: { ($0.type.rawValue, $0.id) < ($1.type.rawValue, $1.id) }) {
            h.update(data: Data("\(r.type.stringValue)#\(r.id)#\(r.name)#".utf8))
            h.update(data: r.data)
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

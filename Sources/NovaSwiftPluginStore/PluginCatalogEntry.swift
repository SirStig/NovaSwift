import Foundation
import NovaSwiftKit

/// Master copy is `catalog.json` in NovaSwift-Plugins; keep its schema/catalog.schema.json in step.
public struct PluginCatalogDocument: Codable, Equatable, Sendable {
    public static let supportedSchemaVersion = 1

    public var schemaVersion: Int
    public var updated: String?
    public var plugins: [PluginCatalogEntry]

    public init(schemaVersion: Int = PluginCatalogDocument.supportedSchemaVersion,
                updated: String? = nil, plugins: [PluginCatalogEntry]) {
        self.schemaVersion = schemaVersion
        self.updated = updated
        self.plugins = plugins
    }
}

/// Needs a direct file download link, not a web page.
public struct PluginCatalogEntry: Codable, Identifiable, Hashable, Sendable {
    /// Also the install folder name, so equals `PluginBundle.id`.
    public let id: String
    public let name: String
    public let author: String
    public let version: String
    public let summary: String
    public let description: String
    public let tags: [String]
    public let isTotalConversion: Bool
    public let iconURL: URL?
    public let screenshotURLs: [URL]
    public let downloadURLs: [URL]
    public var sha256: String?
    public let sizeBytes: Int64?
    public let homepageURL: URL?
    public let sourceURL: URL?
    public let license: String?
    public let minNovaSwiftVersion: String?
    public let dependencies: [String]
    public let addedDate: String?
    public let updatedDate: String?
    public let popularity: Int
    public let featured: Bool

    public init(id: String, name: String, author: String, version: String = "1.0",
                summary: String, description: String = "", tags: [String] = [],
                isTotalConversion: Bool = false, iconURL: URL? = nil,
                screenshotURLs: [URL] = [], downloadURLs: [URL] = [], sha256: String? = nil,
                sizeBytes: Int64? = nil, homepageURL: URL? = nil, sourceURL: URL? = nil,
                license: String? = nil, minNovaSwiftVersion: String? = nil,
                dependencies: [String] = [], addedDate: String? = nil,
                updatedDate: String? = nil, popularity: Int = 0, featured: Bool = false) {
        self.id = id; self.name = name; self.author = author; self.version = version
        self.summary = summary; self.description = description; self.tags = tags
        self.isTotalConversion = isTotalConversion; self.iconURL = iconURL
        self.screenshotURLs = screenshotURLs; self.downloadURLs = downloadURLs
        self.sha256 = sha256; self.sizeBytes = sizeBytes; self.homepageURL = homepageURL
        self.sourceURL = sourceURL; self.license = license
        self.minNovaSwiftVersion = minNovaSwiftVersion; self.dependencies = dependencies
        self.addedDate = addedDate; self.updatedDate = updatedDate; self.popularity = popularity
        self.featured = featured
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        author = try c.decode(String.self, forKey: .author)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
        summary = try c.decode(String.self, forKey: .summary)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        isTotalConversion = try c.decodeIfPresent(Bool.self, forKey: .isTotalConversion) ?? false
        iconURL = try c.decodeIfPresent(URL.self, forKey: .iconURL)
        screenshotURLs = try c.decodeIfPresent([URL].self, forKey: .screenshotURLs) ?? []
        downloadURLs = try c.decodeIfPresent([URL].self, forKey: .downloadURLs) ?? []
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        // The catalog is remote and unsigned: web links only, never file:, javascript: or app schemes.
        homepageURL = Self.webLink(try c.decodeIfPresent(URL.self, forKey: .homepageURL))
        sourceURL = Self.webLink(try c.decodeIfPresent(URL.self, forKey: .sourceURL))
        license = try c.decodeIfPresent(String.self, forKey: .license)
        minNovaSwiftVersion = try c.decodeIfPresent(String.self, forKey: .minNovaSwiftVersion)
        dependencies = try c.decodeIfPresent([String].self, forKey: .dependencies) ?? []
        addedDate = try c.decodeIfPresent(String.self, forKey: .addedDate)
        updatedDate = try c.decodeIfPresent(String.self, forKey: .updatedDate)
        popularity = try c.decodeIfPresent(Int.self, forKey: .popularity) ?? 0
        featured = try c.decodeIfPresent(Bool.self, forKey: .featured) ?? false
    }

    public static func webLink(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    public var kind: PluginKind {
        if isTotalConversion { return .totalConversion }
        if tags.contains(where: { $0.lowercased() == "patch" }) { return .patch }
        return .gameplay
    }

    public func hasTag(_ tag: String) -> Bool {
        tags.contains { $0.lowercased() == tag.lowercased() }
    }

    public var downloadHost: String {
        downloadURLs.first?.host ?? "the author's site"
    }

    public var recencyDate: String { updatedDate ?? addedDate ?? "" }

    public func isUpdate(over installedVersion: String?) -> Bool {
        guard let installedVersion else { return false }
        return version.compare(installedVersion, options: .numeric) == .orderedDescending
    }
}

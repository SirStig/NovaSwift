import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum PluginCatalogError: Error, LocalizedError, Equatable {
    case unsupportedSchema(Int)
    case duplicateIDs([String])
    case unsafeIDs([String])
    case badStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let v): return "The catalog uses format version \(v); update NovaSwift to read it."
        case .duplicateIDs(let ids): return "The catalog lists the same plug-in twice: \(ids.joined(separator: ", "))."
        case .unsafeIDs(let ids): return "The catalog has plug-in ids that aren't valid folder names: \(ids.joined(separator: ", "))."
        case .badStatus(let code): return "The catalog server answered HTTP \(code)."
        }
    }
}

public enum PluginCatalogSource: String, Sendable { case remote, cache, bundled }

public struct PluginCatalogResult: Sendable {
    public let document: PluginCatalogDocument
    public let source: PluginCatalogSource
    public let remoteError: String?
    public var isOffline: Bool { remoteError != nil }
}

/// Remote, then last good download, then the bundled copy.
public struct PluginCatalogProvider: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    public let remoteURL: URL
    public let cacheFile: URL
    public let bundled: PluginCatalogDocument
    let fetch: Fetch

    public init(remoteURL: URL = PluginCatalog.remoteURL,
                cacheFile: URL = PluginCatalogProvider.defaultCacheFile,
                bundled: PluginCatalogDocument = PluginCatalog.bundled,
                fetch: @escaping Fetch = PluginCatalogProvider.urlSessionFetch) {
        self.remoteURL = remoteURL
        self.cacheFile = cacheFile
        self.bundled = bundled
        self.fetch = fetch
    }

    public static var defaultCacheFile: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("NovaSwift/PluginCatalog.json")
    }

    public static let urlSessionFetch: Fetch = { url in
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("NovaSwift", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PluginCatalogError.badStatus(http.statusCode)
        }
        return data
    }

    public static func decode(_ data: Data) throws -> PluginCatalogDocument {
        let doc = try JSONDecoder().decode(PluginCatalogDocument.self, from: data)
        guard doc.schemaVersion >= 1, doc.schemaVersion <= PluginCatalogDocument.supportedSchemaVersion else {
            throw PluginCatalogError.unsupportedSchema(doc.schemaVersion)
        }
        var seen = Set<String>(), dupes = Set<String>()
        for p in doc.plugins where !seen.insert(p.id).inserted { dupes.insert(p.id) }
        if !dupes.isEmpty { throw PluginCatalogError.duplicateIDs(dupes.sorted()) }
        let unsafe = doc.plugins.map(\.id).filter { !PluginInstaller.isSafeID($0) }
        if !unsafe.isEmpty { throw PluginCatalogError.unsafeIDs(unsafe.sorted()) }
        return doc
    }

    /// A remote entry with no checksum borrows the bundled one if first URL and size match.
    public static func merge(remote: PluginCatalogDocument, bundled: PluginCatalogDocument) -> PluginCatalogDocument {
        let byID = Dictionary(bundled.plugins.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = remote
        for i in out.plugins.indices where out.plugins[i].sha256 == nil {
            if let b = byID[out.plugins[i].id], let sha = b.sha256,
               b.downloadURLs.first == out.plugins[i].downloadURLs.first, b.sizeBytes == out.plugins[i].sizeBytes {
                out.plugins[i].sha256 = sha
            }
        }
        return out
    }

    public func cached() -> PluginCatalogDocument? {
        guard let data = try? Data(contentsOf: cacheFile) else { return nil }
        return try? Self.decode(data)
    }

    public func offline(error: String? = nil) -> PluginCatalogResult {
        if let doc = cached() { return PluginCatalogResult(document: Self.merge(remote: doc, bundled: bundled), source: .cache, remoteError: error) }
        return PluginCatalogResult(document: bundled, source: .bundled, remoteError: error)
    }

    public func load() async -> PluginCatalogResult {
        do {
            let data = try await fetch(remoteURL)
            let doc = try Self.decode(data)
            try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: cacheFile, options: .atomic)
            return PluginCatalogResult(document: Self.merge(remote: doc, bundled: bundled), source: .remote, remoteError: nil)
        } catch {
            return offline(error: error.localizedDescription)
        }
    }
}

import Foundation

public enum PluginCatalog {
    public static let remoteURL = URL(string: "https://raw.githubusercontent.com/SirStig/NovaSwift-Plugins/main/catalog.json")!

    public static let bundled: PluginCatalogDocument = loadBundled()

    public static var all: [PluginCatalogEntry] { bundled.plugins }

    public static func entry(id: String) -> PluginCatalogEntry? {
        all.first { $0.id == id }
    }

    private static func loadBundled() -> PluginCatalogDocument {
        guard let url = bundledURL(),
              let data = try? Data(contentsOf: url),
              let doc = try? PluginCatalogProvider.decode(data) else {
            return PluginCatalogDocument(plugins: [])
        }
        return doc
    }

    /// Off Darwin `Bundle.module` traps if the bundle isn't beside the executable (Godot packages ship only libraries), so find it manually.
    private static func bundledURL() -> URL? {
        #if canImport(Darwin)
        return Bundle.module.url(forResource: "PluginCatalog", withExtension: "json")
        #else
        let bundleName = "NovaSwift_NovaSwiftPluginStore.resources"
        var dirs: [URL] = [Bundle.main.bundleURL, URL(fileURLWithPath: FileManager.default.currentDirectoryPath)]
        if let exe = Bundle.main.executableURL { dirs.append(exe.deletingLastPathComponent()) }
        for d in dirs {
            let u = d.appendingPathComponent(bundleName).appendingPathComponent("PluginCatalog.json")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
        #endif
    }
}

import Foundation
import NovaSwiftKit
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

/// Finds DLOG/DITL resources when an import misses them (the exe reads `Nova.rez`, 0x004d2a80). Windows: beside `Nova Files`. WineNova: zipped in the app or under ~/Library/Application Support/WineNova.
/// Original Mac: the app's resources. Candidates must contain DITL 3001.
public enum NovaRezLocator {
    static let wineNovaPrefixPath =
        "Library/Application Support/WineNova/SharedSupport/prefix/drive_c/Program Files/EV Nova/Nova.rez"
    static let wineNovaZipPath = "Contents/Resources/Zips/SharedSupport.zip"
    static let macSupportPath = "Library/Application Support/EV Nova"
    static let maxCandidateBytes = 8 << 20

    public static func hasNovaRez(_ files: [URL]) -> Bool {
        files.contains { $0.lastPathComponent.caseInsensitiveCompare("Nova.rez") == .orderedSame }
    }

    public static func locate(in root: URL) -> URL? {
        let fm = FileManager.default
        // One folder up; a sandboxed app can't read there and moves on.
        if root.lastPathComponent.caseInsensitiveCompare("Nova Files") == .orderedSame,
           let hit = accept(root.deletingLastPathComponent().appendingPathComponent("Nova.rez")) {
            return hit
        }
        for app in appBundles(in: root) {
            let zip = app.appendingPathComponent(wineNovaZipPath)
            if fm.fileExists(atPath: zip.path), let rez = extractNovaRez(fromZip: zip) { return rez }
            for f in files(in: app.appendingPathComponent("Contents/Resources"), depth: 1)
            where f.pathExtension.lowercased() == "rsrc" || f.pathExtension.isEmpty {
                if let hit = accept(f) { return hit }
            }
            for f in files(in: app.appendingPathComponent("Contents/MacOS"), depth: 0) {
                if let hit = accept(f) { return hit }
            }
        }
        // A classic app is a single file with a resource fork.
        for f in files(in: root, depth: 0) where f.pathExtension.isEmpty {
            if let hit = accept(f) { return hit }
        }
        // No home directory API on iOS.
        #if os(macOS)
        let home = fm.homeDirectoryForCurrentUser
        for f in files(in: home.appendingPathComponent(macSupportPath), depth: 2) {
            if let hit = accept(f) { return hit }
        }
        return accept(home.appendingPathComponent(wineNovaPrefixPath))
        #else
        return nil
        #endif
    }

    /// True if it holds DITL 3001 (data fork, or resource fork on macOS).
    public static func holdsDialogs(_ url: URL) -> Bool { dialogBytes(url) != nil }

    static func dialogBytes(_ url: URL) -> Data? {
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: url.path) else { return nil }
        var forks = [url]
        #if os(macOS)
        forks.append(url.appendingPathComponent("..namedfork/rsrc"))
        #endif
        for f in forks {
            guard let size = (try? fm.attributesOfItem(atPath: f.path))?[.size] as? Int,
                  size >= 16, size <= maxCandidateBytes,
                  let data = try? Data(contentsOf: f),
                  let c = try? ResourceFile.read(data),
                  c.resource(NovaType.ditl, 3001) != nil else { continue }
            return data
        }
        return nil
    }

    /// Returns `url` or a temp `Nova.rez`; nil if no dialogs.
    static func accept(_ url: URL) -> URL? {
        guard let data = dialogBytes(url) else { return nil }
        if url.lastPathComponent.caseInsensitiveCompare("Nova.rez") == .orderedSame,
           (try? Data(contentsOf: url)) == data {
            return url
        }
        return writeTemp(data)
    }

    static func writeTemp(_ data: Data) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("novaswift-novarez-\(UUID().uuidString)", isDirectory: true)
        let dest = dir.appendingPathComponent("Nova.rez")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dest)
            return dest
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    static func files(in dir: URL, depth: Int) -> [URL] {
        let fm = FileManager.default
        let kids = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                options: [.skipsHiddenFiles])) ?? []
        var out: [URL] = []
        for k in kids {
            let isDir = (try? k.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if !isDir { out.append(k) }
            else if depth > 0, k.pathExtension.lowercased() != "app" { out += files(in: k, depth: depth - 1) }
        }
        return out
    }

    static func appBundles(in root: URL) -> [URL] {
        let fm = FileManager.default
        func kids(_ dir: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles])) ?? []
        }
        var out: [URL] = root.pathExtension.lowercased() == "app" ? [root] : []
        for k in kids(root) {
            if k.pathExtension.lowercased() == "app" { out.append(k) }
            else if (try? k.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                out += kids(k).filter { $0.pathExtension.lowercased() == "app" }
            }
        }
        return out
    }

    static func extractNovaRez(fromZip zip: URL) -> URL? {
        #if canImport(ZIPFoundation)
        guard let archive = Archive(url: zip, accessMode: .read),
              let entry = archive.first(where: {
                  $0.type == .file
                      && ($0.path as NSString).lastPathComponent.caseInsensitiveCompare("Nova.rez") == .orderedSame
                      && $0.uncompressedSize <= UInt64(maxCandidateBytes)
              }) else { return nil }
        var data = Data()
        do { _ = try archive.extract(entry) { data.append($0) } } catch { return nil }
        guard let c = try? ResourceFile.read(data), c.resource(NovaType.ditl, 3001) != nil else { return nil }
        return writeTemp(data)
        #else
        return nil
        #endif
    }
}

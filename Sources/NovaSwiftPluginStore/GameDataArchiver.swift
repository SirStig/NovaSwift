import Foundation
import Crypto
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

/// Lives in this package because ZIPFoundation is linked here. Blocking; call off the main actor.
public enum GameDataArchiver {

    /// SHA-256 of sorted relative paths and sizes. No mtimes, or every device would re-upload what it downloaded. nil if empty.
    public static func fingerprint(of directory: URL) -> String? {
        let files = regularFiles(under: directory)
        guard !files.isEmpty else { return nil }
        let manifest = files
            .map { "\($0.relativePath(from: directory))|\($0.fileSize)" }
            .sorted()
            .joined(separator: "\n")
        let digest = SHA256.hash(data: Data(manifest.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Contents only, no wrapping folder. Caller deletes the temp file.
    public static func zip(directory: URL) throws -> URL {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("novaswift-gamedata-\(UUID().uuidString)")
            .appendingPathExtension("zip")
        try FileManager().zipItem(at: directory, to: dest,
                                  shouldKeepParent: false, compressionMethod: .deflate)
        return dest
    }

    /// On failure the partial destination is removed.
    @discardableResult
    public static func unzip(archive: URL, into destDir: URL) throws -> Int {
        let fm = FileManager()
        // Validate (path escapes, symlinks, zip bombs) before removing the old data.
        try PluginInstaller.validateZip(at: archive)
        if fm.fileExists(atPath: destDir.path) { try fm.removeItem(at: destDir) }
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        do {
            try PluginInstaller.unzip(archive, to: destDir)
        } catch {
            try? fm.removeItem(at: destDir)
            throw error
        }
        return regularFiles(under: destDir).count
    }

    /// Caller deletes the directory.
    public static func unzipToTemporary(archive: URL) throws -> URL {
        try PluginInstaller.validateZip(at: archive)
        let fm = FileManager()
        let dest = fm.temporaryDirectory
            .appendingPathComponent("novaswift-unzip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        do {
            try PluginInstaller.unzip(archive, to: dest)
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        return dest
    }

    private static func regularFiles(under directory: URL) -> [URL] {
        let fm = FileManager()
        guard let e = fm.enumerator(at: directory,
                                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                    options: [.skipsHiddenFiles]) else { return [] }
        return e.compactMap { $0 as? URL }.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
    }
}

private extension URL {
    func relativePath(from base: URL) -> String {
        let full = standardizedFileURL.path
        let basePath = base.standardizedFileURL.path
        guard full.hasPrefix(basePath) else { return lastPathComponent }
        return String(full.dropFirst(basePath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    var fileSize: Int {
        (try? resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }
}

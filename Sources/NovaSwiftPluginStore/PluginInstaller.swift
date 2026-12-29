import Foundation
#if canImport(ZIPFoundation)
import ZIPFoundation
#endif
import NovaSwiftKit

public enum PluginInstallError: Error, LocalizedError {
    case unsupportedArchive
    case prebundledCannotBeDeleted
    case checksumMismatch
    case macArchive(String)
    case unsafeArchive(String)
    case unsafeID(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedArchive: return "Couldn't open this file as a plug-in. Supported: .zip, StuffIt (.sit/.hqx/.sea/.bin) and loose .rez/.ndat files."
        case .prebundledCannotBeDeleted: return "Prebundled plug-ins can be disabled but not deleted."
        case .macArchive(let why): return why
        case .unsafeArchive(let why): return "This archive was refused: \(why)"
        case .unsafeID(let id): return "The plug-in id \"\(id)\" can't be used as a folder name, so it was refused."
        case .checksumMismatch: return "The download doesn't match the checksum in the catalog, so it was discarded."
        }
    }
}

public struct InstalledPluginInfo: Codable, Equatable, Sendable {
    public var id: String
    public var version: String
    public var installedAt: Date
    public var sha256: String?

    public init(id: String, version: String, installedAt: Date = Date(), sha256: String? = nil) {
        self.id = id; self.version = version; self.installedAt = installedAt; self.sha256 = sha256
    }
}

public struct InstalledFile: Equatable, Sendable, Identifiable {
    public var id: String { path }
    public let path: String   // relative to the plug-in folder
    public let size: Int64
}

/// Always extracts into `destRoot/<id>/` so `PluginBundle.id` equals the catalog id.
public enum PluginInstaller {
    static let metadataName = ".novaswift-plugin.json"

    @discardableResult
    public static func install(archiveAt zipURL: URL, id: String, into destRoot: URL,
                               originalName: String? = nil,
                               version: String? = nil, sha256: String? = nil) throws -> URL {
        guard isSafeID(id) else { throw PluginInstallError.unsafeID(id) }
        let fm = FileManager.default
        try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let destDir = destRoot.appendingPathComponent(id, isDirectory: true)
        // Unpack beside the installed copy, so a bad archive can't wipe a working plug-in.
        let staging = destRoot.appendingPathComponent(".installing-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        do {
            if isZip(zipURL) {
                try validateZip(at: zipURL)
                try unzip(zipURL, to: staging)
            } else if let nm = originalName ?? Optional(zipURL.lastPathComponent),
                      !GameLibrary.resourceExtensions.contains((nm as NSString).pathExtension.lowercased()),
                      let head = try? Data(contentsOf: zipURL), MacArchive.recognizes(head, name: nm) {
                do { try MacArchive.extractArchive(at: zipURL, name: nm, to: staging) }
                catch let e as MacArchiveError {
                    throw PluginInstallError.macArchive(e.errorDescription ?? "Couldn't open this archive.")
                }
            } else {
                let name = originalName ?? zipURL.lastPathComponent
                guard GameLibrary.resourceExtensions.contains((name as NSString).pathExtension.lowercased()) else {
                    throw PluginInstallError.unsupportedArchive
                }
                try fm.copyItem(at: zipURL, to: staging.appendingPathComponent(name))
            }
        } catch let e as PluginInstallError {
            throw e
        } catch {
            throw PluginInstallError.unsupportedArchive
        }
        try? fm.removeItem(at: staging.appendingPathComponent("__MACOSX"))
        if fm.fileExists(atPath: destDir.path) { try fm.removeItem(at: destDir) }
        try fm.moveItem(at: staging, to: destDir)
        try? fm.removeItem(at: zipURL)
        if let version {
            writeInfo(InstalledPluginInfo(id: id, version: version, sha256: sha256), in: destRoot)
        }
        return destDir
    }

    public static let maxZipEntries = 10_000
    public static let maxZipUncompressed: UInt64 = 3 * 1024 * 1024 * 1024

    /// Rejects path escapes, symlinks and oversized archives. Run before extraction.
    public static func validateZip(at url: URL) throws {
        #if os(Windows)
        try validateZipWindows(at: url)
        #else
        guard let archive = Archive(url: url, accessMode: .read) else { throw PluginInstallError.unsupportedArchive }
        var count = 0
        var total: UInt64 = 0
        for entry in archive {
            count += 1
            let (sum, overflow) = total.addingReportingOverflow(entry.uncompressedSize)
            total = overflow ? .max : sum
            let parts = entry.path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            if entry.path.hasPrefix("/") || entry.path.hasPrefix("\\") || parts.contains("..") || entry.path.contains("\0")
                || (entry.path.count >= 2 && entry.path.dropFirst().first == ":") {
                throw PluginInstallError.unsafeArchive("it contains a path that leaves the plug-in folder (\(entry.path.prefix(60))).")
            }
            if entry.type == .symlink { throw PluginInstallError.unsafeArchive("it contains a symbolic link.") }
            if count > maxZipEntries { throw PluginInstallError.unsafeArchive("it contains too many files.") }
            if total > maxZipUncompressed { throw PluginInstallError.unsafeArchive("it would unpack to more than \(maxZipUncompressed >> 30) GB.") }
        }
        #endif
    }

    /// Header sizes can lie, so the bytes actually written are capped at what `validateZip` approved.
    static func unzip(_ url: URL, to dest: URL) throws {
        let fm = FileManager.default
        #if os(Windows)
        try fm.unzipItem(at: url, to: dest)
        #else
        guard let archive = Archive(url: url, accessMode: .read) else { throw PluginInstallError.unsupportedArchive }
        for entry in archive {
            let target = dest.appendingPathComponent(entry.path)
            guard entry.type == .file else {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: target.path), fm.createFile(atPath: target.path, contents: nil) else {
                throw PluginInstallError.unsafeArchive("it contains the same file twice.")
            }
            let out = try FileHandle(forWritingTo: target)
            defer { try? out.close() }
            var written: UInt64 = 0
            let crc = try archive.extract(entry) { chunk in
                written += UInt64(chunk.count)
                guard written <= entry.uncompressedSize else {
                    throw PluginInstallError.unsafeArchive("a file is larger than the archive says it is.")
                }
                try out.write(contentsOf: chunk)
            }
            guard crc == entry.checksum else { throw PluginInstallError.unsafeArchive("a file is damaged.") }
            if let date = entry.fileAttributes[.modificationDate] {
                try? fm.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
            }
        }
        #endif
    }

    static func isZip(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let magic = (try? h.read(upToCount: 4)) ?? Data()
        return magic == Data([0x50, 0x4B, 0x03, 0x04]) || magic == Data([0x50, 0x4B, 0x05, 0x06])
    }

    public static func writeInfo(_ info: InstalledPluginInfo, in destRoot: URL) {
        let file = destRoot.appendingPathComponent(info.id, isDirectory: true).appendingPathComponent(metadataName)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(info) { try? data.write(to: file, options: .atomic) }
    }

    public static func info(id: String, in destRoot: URL) -> InstalledPluginInfo? {
        let file = destRoot.appendingPathComponent(id, isDirectory: true).appendingPathComponent(metadataName)
        guard let data = try? Data(contentsOf: file) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(InstalledPluginInfo.self, from: data)
    }

    public static func files(id: String, in destRoot: URL) -> [InstalledFile] {
        let dir = destRoot.appendingPathComponent(id, isDirectory: true).resolvingSymlinksInPath()
        guard let e = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var out: [InstalledFile] = []
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if v?.isDirectory == true { continue }
            let rel = String(url.resolvingSymlinksInPath().path.dropFirst(dir.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            out.append(InstalledFile(path: rel, size: Int64(v?.fileSize ?? 0)))
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    public static func delete(id: String, from destRoot: URL, prebundled: Bool) throws {
        guard !prebundled else { throw PluginInstallError.prebundledCannotBeDeleted }
        guard isSafeID(id) else { throw PluginInstallError.unsafeID(id) }
        let dir = destRoot.appendingPathComponent(id, isDirectory: true)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// Ids come from remote JSON and become folders that get emptied or deleted, so no separators or `..`.
    public static func isSafeID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128, id != ".", id != ".." else { return false }
        #if os(Windows)
        let colonIsUnsafe = true    // drive-relative paths and NTFS streams
        #else
        let colonIsUnsafe = false   // a Finder name shown with "/" is stored with ":"; harmless on POSIX
        #endif
        return !id.unicodeScalars.contains { $0 == "/" || $0 == "\\" || ($0 == ":" && colonIsUnsafe) || $0.value < 0x20 || $0.value == 0x7F }
    }

    public static func isInstalled(id: String, in destRoot: URL) -> Bool {
        guard isSafeID(id) else { return false }
        var isDir: ObjCBool = false
        let path = destRoot.appendingPathComponent(id, isDirectory: true).path
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}

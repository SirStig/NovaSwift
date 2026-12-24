import Foundation
import NovaSwiftKit

/// `<uuid>.evpilot` files with rotating backups; atomic writes.
public final class PilotArchive {

    public enum StorageLocation: Equatable, Sendable {
        case local(URL)
        case iCloud(URL)

        public var url: URL {
            switch self { case .local(let u), .iCloud(let u): return u }
        }
        public var isCloud: Bool { if case .iCloud = self { return true }; return false }
    }

    public let location: StorageLocation
    public var root: URL { location.url }
    public var backupsRoot: URL { root.appendingPathComponent("Backups", isDirectory: true) }
    /// The first backup is always kept too.
    public var maxBackupsPerPilot: Int
    private let now: () -> Date

    private let fm = FileManager.default

    public init(location: StorageLocation,
                maxBackupsPerPilot: Int = 8,
                now: @escaping () -> Date = { Date() }) {
        self.location = location
        self.maxBackupsPerPilot = max(1, maxBackupsPerPilot)
        self.now = now
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            Log.pilot.error("PilotArchive.init: failed to create pilot directory at \(self.root.path, privacy: .public) (iCloud=\(location.isCloud)): \(String(describing: error), privacy: .public)")
        }
    }


    public static func defaultLocalRoot() -> URL {
        // tvOS only allows writes in Caches; iCloud is the durable copy.
        #if os(tvOS)
        let base = (try? FileManager.default.url(for: .cachesDirectory,
                                                 in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        #else
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory,
                                                 in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        #endif
        return base.appendingPathComponent("\(AppInstance.saveFolderName)/Pilots", isDirectory: true)
    }

    /// Must match `NovaSwift.entitlements`. nil would only resolve the first entitled container.
    public static let defaultICloudContainerID = "iCloud.com.houseofkac.novaswift"

    /// nil if unavailable. Can block on first use; call off the main thread.
    public static func iCloudRoot(containerID: String? = defaultICloudContainerID) -> URL? {
        #if canImport(Darwin)
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: containerID) else {
            return nil
        }
        return container.appendingPathComponent("Documents/Pilots", isDirectory: true)
        #else
        return nil
        #endif
    }

    public static func iCloudAvailable(containerID: String? = defaultICloudContainerID) -> Bool {
        iCloudRoot(containerID: containerID) != nil
    }

    public static func resolveDefault(preferICloud: Bool, containerID: String? = defaultICloudContainerID,
                                      maxBackupsPerPilot: Int = 8) -> PilotArchive {
        if preferICloud, let cloud = iCloudRoot(containerID: containerID) {
            return PilotArchive(location: .iCloud(cloud), maxBackupsPerPilot: maxBackupsPerPilot)
        }
        return PilotArchive(location: .local(defaultLocalRoot()), maxBackupsPerPilot: maxBackupsPerPilot)
    }


    public func fileURL(for id: UUID) -> URL {
        root.appendingPathComponent("\(id.uuidString).\(PilotSave.fileExtension)")
    }
    private func backupDir(for id: UUID) -> URL {
        backupsRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }


    public func list() -> [PilotSave] {
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else {
            Log.pilot.error("PilotArchive.list: failed to read pilot directory at \(self.root.path, privacy: .public)")
            return []
        }
        let saves = items
            .filter { $0.pathExtension == PilotSave.fileExtension }
            .compactMap { url -> PilotSave? in
                do {
                    return try decode(contentsOf: url)
                } catch {
                    Log.pilot.error("PilotArchive.list: skipping unreadable pilot file \(url.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
                    return nil
                }
            }
        Log.pilot.debug("PilotArchive.list: loaded \(saves.count) pilot(s) from \(items.count) file(s)")
        return saves.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func load(id: UUID) throws -> PilotSave {
        do {
            return try decode(contentsOf: fileURL(for: id))
        } catch {
            Log.pilot.error("PilotArchive.load: failed to load pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    public func exists(id: UUID) -> Bool { fm.fileExists(atPath: fileURL(for: id).path) }

    private func decode(contentsOf url: URL) throws -> PilotSave {
        let data = try Data(contentsOf: url)
        return try Self.decoder.decode(PilotSave.self, from: data)
    }


    @discardableResult
    public func save(_ pilot: PilotSave, backup: Bool = true) throws -> PilotSave {
        var pilot = pilot
        pilot.updatedAt = now()
        let url = fileURL(for: pilot.id)
        if backup, fm.fileExists(atPath: url.path) {
            do {
                try backUp(id: pilot.id, from: url)
            } catch {
                Log.pilot.error("PilotArchive.save: pre-save backup failed for pilot \(pilot.id, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let data = try Self.encoder.encode(pilot)
            try data.write(to: url, options: .atomic)
        } catch {
            Log.pilot.error("PilotArchive.save: failed to save pilot \(pilot.id, privacy: .public) (\"\(pilot.displayName, privacy: .public)\"): \(String(describing: error), privacy: .public)")
            throw error
        }
        Log.pilot.debug("PilotArchive.save: saved pilot \(pilot.id, privacy: .public) (\"\(pilot.displayName, privacy: .public)\")")
        return pilot
    }

    public func backUpNow(id: UUID) throws {
        let url = fileURL(for: id)
        guard fm.fileExists(atPath: url.path) else {
            Log.pilot.debug("PilotArchive.backUpNow: no on-disk save for pilot \(id, privacy: .public); nothing to back up")
            return
        }
        do {
            try backUp(id: id, from: url)
        } catch {
            Log.pilot.error("PilotArchive.backUpNow: failed for pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    private func backUp(id: UUID, from url: URL) throws {
        let dir = backupDir(for: id)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let stamp = Int(now().timeIntervalSince1970 * 1000)
            var dest = dir.appendingPathComponent("\(stamp).\(PilotSave.fileExtension)")
            var bump = 0
            while fm.fileExists(atPath: dest.path) {
                bump += 1
                dest = dir.appendingPathComponent("\(stamp)-\(bump).\(PilotSave.fileExtension)")
            }
            try fm.copyItem(at: url, to: dest)
        } catch {
            Log.pilot.error("PilotArchive.backUp: failed to write backup for pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
        pruneBackups(id: id)
    }

    private func pruneBackups(id: UUID) {
        let all = backups(for: id)   // ascending by timestamp
        guard all.count > maxBackupsPerPilot else { return }
        let keep = Set([all.first!] + all.suffix(maxBackupsPerPilot - 1))
        for url in all where !keep.contains(url) { try? fm.removeItem(at: url) }
    }

    public func backups(for id: UUID) -> [URL] {
        let dir = backupDir(for: id)
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return [] }
        return items
            .filter { $0.pathExtension == PilotSave.fileExtension }
            .sorted { backupOrder($0) < backupOrder($1) }
    }

    public func loadBackups(for id: UUID) -> [(url: URL, save: PilotSave)] {
        backups(for: id).reversed().compactMap { url in
            do {
                return (url, try decode(contentsOf: url))
            } catch {
                Log.pilot.error("PilotArchive.loadBackups: skipping unreadable backup \(url.lastPathComponent, privacy: .public) for pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }

    @discardableResult
    public func restore(id: UUID, from backupURL: URL) throws -> PilotSave {
        do {
            var save = try decode(contentsOf: backupURL)
            save.id = id   // keep the roster identity stable
            let restored = try self.save(save, backup: true)
            Log.pilot.notice("PilotArchive.restore: restored pilot \(id, privacy: .public) from backup \(backupURL.lastPathComponent, privacy: .public)")
            return restored
        } catch {
            Log.pilot.error("PilotArchive.restore: failed to restore pilot \(id, privacy: .public) from \(backupURL.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    public func backupTimestamp(_ url: URL) -> Int { backupOrder(url) }

    private func backupOrder(_ url: URL) -> Int {
        // "<millis>.evpilot" or "<millis>-<n>.evpilot".
        let name = url.deletingPathExtension().lastPathComponent
        let head = name.split(separator: "-").first.map(String.init) ?? name
        return Int(head) ?? 0
    }


    public func delete(id: UUID) throws {
        let file = fileURL(for: id)
        if fm.fileExists(atPath: file.path) {
            do {
                try fm.removeItem(at: file)
            } catch {
                Log.pilot.error("PilotArchive.delete: failed to remove pilot file for \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        let dir = backupDir(for: id)
        if fm.fileExists(atPath: dir.path) {
            do {
                try fm.removeItem(at: dir)
            } catch {
                Log.pilot.error("PilotArchive.delete: failed to remove backups for pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        Log.pilot.notice("PilotArchive.delete: deleted pilot \(id, privacy: .public)")
    }

    /// Strict Play death: every store, since local/iCloud migration copies rather than moves.
    @discardableResult
    public static func deleteEverywhere(id: UUID, archives: [PilotArchive]) -> Int {
        var held = 0
        var seen = Set<URL>()
        for archive in archives where seen.insert(archive.root.standardizedFileURL).inserted {
            let had = archive.exists(id: id) || !archive.backups(for: id).isEmpty
            do {
                try archive.delete(id: id)
                if had { held += 1 }
            } catch {
                Log.pilot.error("PilotArchive.deleteEverywhere: failed in \(archive.root.path, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        Log.pilot.notice("PilotArchive.deleteEverywhere: deleted pilot \(id, privacy: .public) from \(held) store(s)")
        return held
    }

    /// Fresh `pilotGroupID`, so it doesn't count against the source's 3-slot cap.
    @discardableResult
    public func duplicate(id: UUID, newName: String? = nil) throws -> PilotSave {
        do {
            var save = try load(id: id)
            save.id = UUID()
            save.pilotGroupID = save.id
            if let newName { save.displayName = newName }
            else { save.displayName += " Copy" }
            save.createdAt = now()
            let duplicated = try self.save(save, backup: false)
            Log.pilot.notice("PilotArchive.duplicate: duplicated pilot \(id, privacy: .public) as \(duplicated.id, privacy: .public)")
            return duplicated
        } catch {
            Log.pilot.error("PilotArchive.duplicate: failed to duplicate pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    /// Same pilot: keeps `displayName` and `pilotGroupID`. The 3-slot cap is enforced by the roster, not here.
    @discardableResult
    public func createSlot(from id: UUID) throws -> PilotSave {
        do {
            var save = try load(id: id)
            save.id = UUID()
            save.createdAt = now()
            let created = try self.save(save, backup: false)
            Log.pilot.notice("PilotArchive.createSlot: created slot \(created.id, privacy: .public) for pilot group \(created.pilotGroupID, privacy: .public) from \(id, privacy: .public)")
            return created
        } catch {
            Log.pilot.error("PilotArchive.createSlot: failed to create slot from pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }


    /// Moves pilots when iCloud sync is toggled. Without `overwrite` the destination wins.
    @discardableResult
    public func importPilots(from source: PilotArchive, overwrite: Bool = false) -> Int {
        guard source.root != root else { return 0 }
        guard let items = try? fm.contentsOfDirectory(at: source.root, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else {
            Log.pilot.error("PilotArchive.importPilots: cannot read source at \(source.root.path, privacy: .public)")
            return 0
        }
        var copied = 0
        for src in items where src.pathExtension == PilotSave.fileExtension {
            let dest = root.appendingPathComponent(src.lastPathComponent)
            do {
                if fm.fileExists(atPath: dest.path) {
                    guard overwrite else { continue }
                    try fm.removeItem(at: dest)
                }
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                try fm.copyItem(at: src, to: dest)
                copied += 1
                let id = src.deletingPathExtension().lastPathComponent
                copyBackupFolder(id: id, from: source)
            } catch {
                Log.pilot.error("PilotArchive.importPilots: failed to copy \(src.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        Log.pilot.notice("PilotArchive.importPilots: copied \(copied) pilot(s) from \(source.location.isCloud ? "iCloud" : "local", privacy: .public) into \(self.location.isCloud ? "iCloud" : "local", privacy: .public)")
        return copied
    }

    private func copyBackupFolder(id: String, from source: PilotArchive) {
        let srcDir = source.backupsRoot.appendingPathComponent(id, isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(at: srcDir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles]) else { return }
        let dstDir = backupsRoot.appendingPathComponent(id, isDirectory: true)
        try? fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        for f in files where f.pathExtension == PilotSave.fileExtension {
            let dst = dstDir.appendingPathComponent(f.lastPathComponent)
            if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: f, to: dst) }
        }
    }


    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

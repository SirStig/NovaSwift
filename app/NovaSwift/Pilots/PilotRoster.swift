import Foundation
import SwiftUI
import NovaSwiftKit
import NovaSwiftStory

@MainActor
final class PilotRoster: ObservableObject {
    /// iCloud when `GameSettings.iCloudSaves` is set and the container is reachable, else local.
    private(set) var archive: PilotArchive {
        get { flushPendingSaves(); return store }
        set { flushPendingSaves(); store = newValue }
    }
    private var store: PilotArchive
    /// Reading waits out pending saves on `saveQueue`.
    private static let saveQueue = DispatchQueue(label: "com.novaswift.pilot-saves", qos: .userInitiated)
    /// Off main: iCloud file coordination can block and froze landing. Serial to keep saves ordered.
    @Published private(set) var pilots: [PilotSave] = []
    @Published private(set) var isCloudBacked: Bool

    @Published private(set) var selectedID: UUID?
    private static let selectedIDKey = "com.novaswift.roster.selectedPilotID"

    init(archive: PilotArchive? = nil, preferICloud: Bool = false) {
        let resolved = archive ?? PilotArchive.resolveDefault(preferICloud: preferICloud)
        self.store = resolved
        self.isCloudBacked = resolved.location.isCloud
        if let raw = AppInstance.defaults.string(forKey: Self.selectedIDKey) {
            self.selectedID = UUID(uuidString: raw)
        }
        #if os(macOS)
        // Per instance, so a local-MP test instance keeps its own (`AppInstance`).
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: nil) { _ in
            PilotRoster.saveQueue.sync {}
        }
        #endif
        Log.pilot.debug("PilotRoster.init: archive at \(self.archive.root.path, privacy: .public) (iCloud=\(self.archive.location.isCloud))")
        refresh()
    }

    func refresh() {
        apply(archive.list())
    }

    private func apply(_ listed: [PilotSave]) {
        pilots = listed
        if let id = selectedID, !pilots.contains(where: { $0.id == id }) {
            Log.pilot.debug("PilotRoster.refresh: clearing stale selection \(id, privacy: .public)")
            setSelected(nil)
        }
        Log.pilot.debug("PilotRoster.refresh: \(self.pilots.count) pilot(s) in roster")
    }

    var isEmpty: Bool { pilots.isEmpty }
    var mostRecent: PilotSave? { pilots.first }


    var selected: PilotSave? {
        if let id = selectedID, let save = pilots.first(where: { $0.id == id }) { return save }
        let gs = groups
        return gs.count == 1 ? gs[0].mostRecent : nil
    }

    /// With no explicit choice, only auto-picks when there's exactly one pilot group.
    var hasSelection: Bool { selected != nil }

    func setSelected(_ id: UUID?) {
        selectedID = id
        if let id { AppInstance.defaults.set(id.uuidString, forKey: Self.selectedIDKey) }
        else { AppInstance.defaults.removeObject(forKey: Self.selectedIDKey) }
    }


    func useICloud(_ prefer: Bool) {
        // Migrates pilots. Stays local if iCloud is unreachable; lookup runs off main since it can block.
        if prefer == isCloudBacked { return }
        let currentLocal = !isCloudBacked
        Task.detached(priority: .userInitiated) {
            let destination: PilotArchive?
            if prefer {
                if let cloud = PilotArchive.iCloudRoot() {
                    destination = PilotArchive(location: .iCloud(cloud))
                } else {
                    destination = nil   // iCloud not available; stay local
                }
            } else {
                destination = PilotArchive(location: .local(PilotArchive.defaultLocalRoot()))
            }
            await MainActor.run {
                guard let destination else {
                    Log.pilot.notice("PilotRoster.useICloud: iCloud requested but unavailable; staying on local storage")
                    return
                }
                destination.importPilots(from: self.archive, overwrite: false)
                self.archive = destination
                self.isCloudBacked = destination.location.isCloud
                Log.pilot.notice("PilotRoster.useICloud: switched to \(self.isCloudBacked ? "iCloud" : "local", privacy: .public) storage at \(destination.root.path, privacy: .public) (was \(currentLocal ? "local" : "iCloud", privacy: .public))")
                self.refresh()
            }
        }
    }


    @discardableResult
    func create(name: String, isMale: Bool, strictPlay: Bool = false, scenario: CharRes, game: NovaGame,
                nickname: String = "", shipName: String? = nil) -> PilotSave {
        var save = PilotSaves.makeNew(name: name, isMale: isMale, strictPlay: strictPlay,
                                      scenario: scenario, game: game,
                                      nickname: nickname, shipName: shipName)
        do {
            save = try archive.save(save, backup: false)
            Log.pilot.notice("PilotRoster.create: created pilot \(save.id, privacy: .public) \"\(save.displayName, privacy: .public)\"")
        } catch {
            Log.pilot.error("PilotRoster.create: failed to persist new pilot \"\(save.displayName, privacy: .public)\": \(String(describing: error), privacy: .public)")
        }
        refresh()
        return save
    }

    /// Possible bug: if the write fails, the caller still gets an unpersisted save.
    @discardableResult
    func importConverted(_ result: EVNovaPilotImportResult, game: NovaGame) -> PilotSave? {
        let name = result.summary.pilotName
        var save = PilotSave(displayName: name.isEmpty ? "Captain" : name,
                             scenarioName: "Imported from EV Nova",
                             player: result.player, game: game,
                             dataFingerprint: Self.fingerprint(for: game))
        do {
            save = try archive.save(save, backup: false)
            Log.pilot.notice("PilotRoster.importConverted: imported pilot \(save.id, privacy: .public) \"\(save.displayName, privacy: .public)\" from \(result.summary.format.rawValue, privacy: .public)")
        } catch {
            Log.pilot.error("PilotRoster.importConverted: failed to persist \"\(name, privacy: .public)\": \(String(describing: error), privacy: .public)")
            return nil
        }
        refresh()
        return save
    }

    @discardableResult
    func adopt(state: PlayerState, game: NovaGame?) -> PilotSave {
        var save = PilotSave(displayName: state.pilotName.isEmpty ? "Captain" : state.pilotName,
                             scenarioName: "", player: state, game: game,
                             dataFingerprint: game.map(Self.fingerprint(for:)) ?? "")
        do {
            save = try archive.save(save, backup: false)
            Log.pilot.notice("PilotRoster.adopt: adopted live pilot into roster as \(save.id, privacy: .public)")
        } catch {
            Log.pilot.error("PilotRoster.adopt: failed to persist adopted pilot \"\(save.displayName, privacy: .public)\": \(String(describing: error), privacy: .public)")
        }
        refresh()
        return save
    }

    /// Gives a never-saved live pilot a roster id so autosave stops no-oping.
    func persist(id: UUID, state: PlayerState, game: NovaGame?, backup: Bool) {
        let archive = store
        Self.saveQueue.async {
            PilotSaves.persist(archive: archive, id: id, state: state, game: game, backup: backup)
            let listed = archive.list()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.store === archive else { return }
                self.apply(listed)
            }
        }
    }

    func flushPendingSaves() {
        Self.saveQueue.sync {}
    }


    func delete(_ id: UUID) {
        do {
            try archive.delete(id: id)
            Log.pilot.notice("PilotRoster.delete: deleted pilot \(id, privacy: .public)")
        } catch {
            Log.pilot.error("PilotRoster.delete: failed to delete pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        refresh()
    }
    /// Call before other archive access and on background/quit.
    func deleteAfterStrictPlayDeath(_ id: UUID) {
        // FL-03: deletes every backup and the other store's copy (switching stores copies). Off main: iCloud lookup blocks.
        let group = pilots.first { $0.id == id }?.pilotGroupID
        let ids = group.map { g in pilots.filter { $0.pilotGroupID == g }.map(\.id) } ?? [id]
        for slot in ids { PilotArchive.deleteEverywhere(id: slot, archives: [archive]) }
        refresh()
        let currentIsCloud = archive.location.isCloud
        Task.detached(priority: .utility) {
            var others: [PilotArchive] = []
            if currentIsCloud {
                others.append(PilotArchive(location: .local(PilotArchive.defaultLocalRoot())))
            } else if let cloud = PilotArchive.iCloudRoot() {
                others.append(PilotArchive(location: .iCloud(cloud)))
            }
            for slot in ids { PilotArchive.deleteEverywhere(id: slot, archives: others) }
            await MainActor.run { self.refresh() }
        }
    }

    func duplicate(_ id: UUID) {
        do {
            let dup = try archive.duplicate(id: id)
            Log.pilot.notice("PilotRoster.duplicate: duplicated pilot \(id, privacy: .public) as \(dup.id, privacy: .public)")
        } catch {
            Log.pilot.error("PilotRoster.duplicate: failed to duplicate pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        refresh()
    }
    func rename(_ id: UUID, to name: String, game: NovaGame?) {
        guard var save = try? archive.load(id: id) else {
            Log.pilot.error("PilotRoster.rename: failed to load pilot \(id, privacy: .public) to rename")
            return
        }
        save.displayName = name
        do {
            _ = try archive.save(save, backup: false)
        } catch {
            Log.pilot.error("PilotRoster.rename: failed to save renamed pilot \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        refresh()
    }


    /// The original keeps one file per pilot, so all of this pilot's slots go.
    struct HistoryEntry: Identifiable {
        let url: URL
        let save: PilotSave
        var id: URL { url }
    }

    func history(for id: UUID) -> [HistoryEntry] {
        archive.loadBackups(for: id).map { HistoryEntry(url: $0.url, save: $0.save) }
    }

    @discardableResult
    func restore(_ id: UUID, from entry: HistoryEntry) -> PilotSave? {
        let restored = try? archive.restore(id: id, from: entry.url)
        if restored == nil {
            Log.pilot.error("PilotRoster.restore: failed to restore pilot \(id, privacy: .public) from \(entry.url.lastPathComponent, privacy: .public)")
        } else {
            Log.pilot.notice("PilotRoster.restore: restored pilot \(id, privacy: .public) from \(entry.url.lastPathComponent, privacy: .public)")
        }
        refresh()
        return restored
    }

    /// Backs up the current state first, so it's undoable.
    static func fingerprint(for game: NovaGame) -> String {
        PilotSaves.fingerprint(for: game)
    }


    nonisolated static let maxSlotsPerPilot = 3

    struct PilotGroup: Identifiable {
        let id: UUID   // == pilotGroupID
        let slots: [PilotSave]
        var mostRecent: PilotSave { slots.max { $0.updatedAt < $1.updatedAt } ?? slots[0] }
        var canAddSlot: Bool { slots.count < PilotRoster.maxSlotsPerPilot }
    }

    /// Oldest first; slot number is position.
    var groups: [PilotGroup] {
        Dictionary(grouping: pilots, by: \.pilotGroupID)
            .map { PilotGroup(id: $0.key, slots: $0.value.sorted { $0.createdAt < $1.createdAt }) }
            .sorted { $0.mostRecent.updatedAt > $1.mostRecent.updatedAt }
    }

    @discardableResult
    func addSlot(to groupID: UUID, from templateID: UUID) -> PilotSave? {
        guard groups.first(where: { $0.id == groupID })?.canAddSlot == true else {
            Log.pilot.debug("PilotRoster.addSlot: group \(groupID, privacy: .public) is already at the \(PilotRoster.maxSlotsPerPilot)-slot cap")
            return nil
        }
        let created = try? archive.createSlot(from: templateID)
        if let created {
            Log.pilot.notice("PilotRoster.addSlot: added slot \(created.id, privacy: .public) to group \(groupID, privacy: .public)")
        } else {
            Log.pilot.error("PilotRoster.addSlot: failed to create a slot from \(templateID, privacy: .public)")
        }
        refresh()
        return created
    }

    func renameGroup(_ groupID: UUID, to name: String, game: NovaGame?) {
        for slot in groups.first(where: { $0.id == groupID })?.slots ?? [] {
            rename(slot.id, to: name, game: game)
        }
    }

    func deleteGroup(_ groupID: UUID) {
        for slot in groups.first(where: { $0.id == groupID })?.slots ?? [] {
            do {
                try archive.delete(id: slot.id)
            } catch {
                Log.pilot.error("PilotRoster.deleteGroup: failed to delete slot \(slot.id, privacy: .public) of group \(groupID, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        Log.pilot.notice("PilotRoster.deleteGroup: deleted pilot group \(groupID, privacy: .public)")
        refresh()
    }

    struct GroupHistoryEntry: Identifiable {
        let slotID: UUID
        let entry: HistoryEntry
        var id: URL { entry.url }
    }

    func groupHistory(for groupID: UUID) -> [GroupHistoryEntry] {
        let slots = groups.first(where: { $0.id == groupID })?.slots ?? []
        return slots
            .flatMap { slot in history(for: slot.id).map { GroupHistoryEntry(slotID: slot.id, entry: $0) } }
            .sorted { $0.entry.save.updatedAt > $1.entry.save.updatedAt }
    }
}

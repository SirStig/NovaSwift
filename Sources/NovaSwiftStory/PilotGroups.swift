import Foundation

/// Saves sharing a `pilotGroupID` are one pilot's slots, oldest first. Mirrors `PilotRoster.groups`.
public enum PilotGroups {
    public static let maxSlotsPerPilot = 3

    public struct Group: Identifiable, Sendable {
        public let id: UUID          // == pilotGroupID
        public let slots: [PilotSave]
        public var mostRecent: PilotSave { slots.max { $0.updatedAt < $1.updatedAt } ?? slots[0] }
        public var canAddSlot: Bool { slots.count < PilotGroups.maxSlotsPerPilot }
    }

    public static func groups(_ saves: [PilotSave]) -> [Group] {
        Dictionary(grouping: saves, by: \.pilotGroupID)
            .map { Group(id: $0.key, slots: $0.value.sorted { $0.createdAt < $1.createdAt }) }
            .sorted { $0.mostRecent.updatedAt > $1.mostRecent.updatedAt }
    }

    public static func history(of group: Group, in archive: PilotArchive)
        -> [(slotID: UUID, slotIndex: Int, url: URL, save: PilotSave)] {
        group.slots.enumerated()
            .flatMap { i, slot in archive.loadBackups(for: slot.id).map { (slot.id, i, $0.url, $0.save) } }
            .sorted { $0.save.updatedAt > $1.save.updatedAt }
    }

    @discardableResult
    public static func deleteGroupAfterStrictPlayDeath(id: UUID, in archive: PilotArchive) -> [UUID] {
        let group = archive.list().first { $0.id == id }?.pilotGroupID
        let ids = group.map { g in archive.list().filter { $0.pilotGroupID == g }.map(\.id) } ?? [id]
        for slot in ids { PilotArchive.deleteEverywhere(id: slot, archives: [archive]) }
        return ids
    }
}

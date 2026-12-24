import Foundation

/// The original (0x004c7db0) saves only on new pilot, spaceport launch (and quit while landed) and Strict Play pod respawn.
/// Other reasons write only under `frequentAutosave`.
public enum PilotSaveReason: Sendable, Equatable {
    case newPilot
    case launch
    case podRespawn
    case manual
    case land
    case jump
    case event
    case periodic
    case background
    /// The original saves on quit while landed, and a suspended iOS app can be killed, so always save.
    case backgroundLanded

    public func shouldSave(frequentAutosave: Bool, strictPlay: Bool) -> Bool {
        switch self {
        case .newPilot, .launch, .backgroundLanded: return true
        case .podRespawn:        return strictPlay || frequentAutosave
        default:                 return frequentAutosave
        }
    }

    public var wantsBackup: Bool {
        switch self {
        case .launch, .land, .manual, .periodic: return true
        default: return false
        }
    }
}

extension PlayerState {
    /// Original deletes the file (0x00489210, 0x004cd040) unless the ship is the escape pod.
    public var strictPlayDeathDeletesPilot: Bool {
        isStrictPlay && shipType != Self.escapePodShipID
    }

    public static let escapePodShipID = 895

    /// 0x004cb260: shield and armor load full (only fuel restores). Missing plug-in outfits and junk are dropped; a missing hull becomes `fallbackShipID`.
    @discardableResult
    public mutating func normalizeForLoad(outfitExists: (Int) -> Bool,
                                          junkExists: (Int) -> Bool = { _ in true },
                                          shipExists: (Int) -> Bool,
                                          fallbackShipID: Int?) -> Bool {
        shield = nil
        armor = nil
        var repaired = false
        for id in outfits.keys where !outfitExists(id) {
            outfits[id] = nil
            repaired = true
        }
        for id in cargo.keys where id >= 128 && !junkExists(id) {
            cargo[id] = nil
            repaired = true
        }
        if !shipExists(shipType), let fallbackShipID {
            shipType = fallbackShipID
            repaired = true
        }
        return repaired
    }
}

import Foundation
import NovaSwiftKit

/// 0x00466030, drawn by 0x0045d600 with an IFF (ModType 14). Colours are 16-bit QuickDraw.
public enum RadarIFF {
    public typealias RGB16 = (r: UInt16, g: UInt16, b: UInt16)

    public static let inactive: RGB16 = (0x8000, 0x8000, 0x8000)
    public static let yellow: RGB16 = (0xFFFF, 0xFFFF, 0)
    public static let orange: RGB16 = (0xFFFF, 0x6666, 0)
    public static let red: RGB16 = (0xFFFF, 0, 0)
    public static let green: RGB16 = (0, 0xFFFF, 0)
    public static let wormhole: RGB16 = (0, 22000, 22000)

    /// First match wins: not landable, wrong destroyed state for Flags 0x0080 (0x0046e3f0) or uninhabited (0x20) = grey; hypergate = yellow under always-land rank, else last rule; wormhole = dark cyan; dominated = green; always-land rank = yellow;
    /// MinStatus 32767, or reputation below a MinStatus above -32767 = red if reputation negative else orange; else yellow.
    public static func stellarColor(_ spob: SpobRes, state: PlayerState, game: NovaGame, system: Int) -> RGB16 {
        let destroyed = state.isStellarDestroyed(spob.id)
        guard spob.canLand, destroyed == spob.landsOnlyWhenDestroyed, !spob.isUninhabited else { return inactive }
        let alwaysLand = RankPrivilege.alwaysLands(at: spob.government, state: state, game: game)
        func standing() -> RGB16 {
            let rep = state.reputation(atSystem: system)
            let refused = spob.minStatus == 32767 || (rep < spob.minStatus && spob.minStatus > -32767)
            guard refused else { return yellow }
            return rep < 0 ? red : orange
        }
        if spob.isHypergate { return alwaysLand ? yellow : standing() }
        if spob.isWormhole { return wormhole }
        if state.hasDominated(spob.id) || spob.startsDominated { return green }
        if alwaysLand { return yellow }
        return standing()
    }
}

import Foundation

/// 0x00456480 / 0x00456ca0: before transport, `FUN_0049e3c0` plays the MovieFile of the `dësc` whose id is the travel selection (ship+0x6c): destination sÿst for hypergates, the wormhole's spöb otherwise. Flags 0x0002 double size, 0x0004 blank screen. Skipped if QuickTime Movies is off (0x005914d3). Stock ships none.
public enum GateTravelMovie {
    public static func descID(forTravelSelection id: Int) -> Int { id }
}

extension NovaGame {
    /// nil if no record or no movie.
    public func gateTravelMovieDesc(selection: Int?) -> DescRes? {
        guard let selection, selection >= 128,
              let d = desc(GateTravelMovie.descID(forTravelSelection: selection)),
              let name = d.movieFilename?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        return d
    }
}

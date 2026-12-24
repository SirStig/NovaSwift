import Foundation
import NovaSwiftKit

/// STR# 2002 #34 ("cr" in stock), refreshed from the loaded data.
enum CreditsFormatting {
    nonisolated(unsafe) static var suffix = "cr"

    static func refresh(from game: NovaGame) {
        if let s = game.stringList(2002)?.string(at: 34), !s.isEmpty { suffix = s }
        else { suffix = "cr" }
    }
}

extension Int {
    /// `FUN_00465af0`: "N,NNN" below a million, else "N.NNM" truncated.
    var creditsHUD: String {
        let n = self
        if n < 1000 { return "\(n)" }
        if n < 1_000_000 { return "\(n / 1000)," + String(format: "%03d", n % 1000) }
        return "\(n / 1_000_000)." + String(format: "%02d", (n % 1_000_000) / 10_000) + "M"
    }

    /// As `DrawContext_DrawGroupedUInt` 0x00465af0: millions truncated, not rounded.
    var creditsAbbreviated: String {
        NovaNumberFormat.grouped(self) + " " + CreditsFormatting.suffix
    }
}

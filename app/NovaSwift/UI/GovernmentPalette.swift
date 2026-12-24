import SwiftUI
import NovaSwiftKit
import NovaSwiftEngine

/// About 16 of 68 base `gövt` leave `mapColor` black; those get a deterministic hue by government id.
struct GovernmentPalette {
    private let shared: GovernmentMapPalette

    static let independent = Color(white: 0.62)

    init(game: NovaGame) { shared = GovernmentMapPalette(game: game) }

    private static func swiftUIColor(_ rgb: [Double]) -> Color {
        Color(red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    func fallbackColor(for government: Int) -> Color {
        Self.swiftUIColor(shared.fallbackColor(for: government))
    }

    func color(for government: Int) -> Color {
        Self.swiftUIColor(shared.color(for: government))
    }
}

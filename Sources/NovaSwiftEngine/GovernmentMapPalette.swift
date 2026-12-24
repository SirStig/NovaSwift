import Foundation
import NovaSwiftKit

/// ~16 of 68 base governments leave `gövt.mapColor` black; those get a hue by sorted id.
public struct GovernmentMapPalette {
    private let game: NovaGame
    private let fallbackByGovernment: [Int: [Double]]

    public static let palette: [[Double]] = [
        [0.35, 0.62, 1.0],   // blue
        [1.0, 0.4, 0.4],     // red
        [0.72, 0.48, 1.0],   // purple
        [0.3, 0.82, 0.85],   // cyan
        [1.0, 0.52, 0.76],   // pink
        [0.93, 0.84, 0.35],  // gold
        [0.28, 0.72, 0.62],  // teal
        [0.62, 0.6, 0.95],   // lavender
    ]

    public static let independent: [Double] = [0.62, 0.62, 0.62]

    public init(game: NovaGame) {
        self.game = game
        var map: [Int: [Double]] = [:]
        for (i, id) in game.govts().map(\.id).sorted().enumerated() {
            map[id] = Self.palette[i % Self.palette.count]
        }
        self.fallbackByGovernment = map
    }

    public func fallbackColor(for government: Int) -> [Double] {
        guard government >= 0, let color = fallbackByGovernment[government] else { return Self.independent }
        return color
    }

    public func color(for government: Int) -> [Double] {
        guard government >= 0 else { return Self.independent }
        if let mc = game.govt(government)?.mapColor, mc.r != 0 || mc.g != 0 || mc.b != 0 {
            return [Double(mc.r) / 255, Double(mc.g) / 255, Double(mc.b) / 255]
        }
        return fallbackColor(for: government)
    }
}

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// `cölr` #128 (only the first is loaded), 244 bytes, field order from the Nova Bible, colours 0x00RRGGBB, 64-byte Mac Roman font names.
// The gridBright (86) / gridDim (90) pairing is a guess.

public struct ColrRes {
    public let id: Int
    public let name: String

    // Offsets 0, 4, 8.
    public let buttonUp: NovaColor
    public let buttonDown: NovaColor
    public let buttonGrey: NovaColor

    // Offset 12 (64 bytes), size at 76.
    public let menuFont: String
    public let menuFontSize: Int
    // Offsets 78, 82.
    public let menuColor1: NovaColor
    public let menuColor2: NovaColor

    // Offsets 86, 90; pairing is a guess.
    public let gridBright: NovaColor
    public let gridDim: NovaColor

    // Rect at 94, relative to window centre; colours at 102, 106, 110.
    public let progressBar: NovaRect
    public let progBright: NovaColor
    public let progDim: NovaColor
    public let progOutline: NovaColor

    /// Offsets 114-137, relative to a 1024×768 menu's top-left.
    public let buttonPositions: [CGPoint]

    // Offset 138.
    public let floatingMap: NovaColor
    // Offsets 142, 146, 150; hilite 154.
    public let listText: NovaColor
    public let listBkgnd: NovaColor
    public let listHilite: NovaColor
    public let escortHilite: NovaColor

    // Offset 158 (64 bytes), size at 222.
    public let buttonFont: String
    public let buttonFontSz: Int

    // Offsets 224-243.
    public let logo: CGPoint
    public let rollover: CGPoint
    public let slide1: CGPoint
    public let slide2: CGPoint
    public let slide3: CGPoint

    public init(_ resource: Resource) {
        id = resource.id
        name = resource.name
        let d = resource.data

        func color(_ off: Int) -> NovaColor {
            // 0x00RRGGBB
            guard off + 4 <= d.count else { return NovaColor(r: 0, g: 0, b: 0) }
            let b = d.startIndex + off
            return NovaColor(r: d[b + 1], g: d[b + 2], b: d[b + 3])
        }
        func i16(_ off: Int) -> Int {
            guard off + 2 <= d.count else { return 0 }
            let b = d.startIndex + off
            let v = (Int(d[b]) << 8) | Int(d[b + 1])
            return v >= 0x8000 ? v - 0x10000 : v
        }
        func rect(_ off: Int) -> NovaRect {
            NovaRect(top: i16(off), left: i16(off + 2), bottom: i16(off + 4), right: i16(off + 6))
        }
        func point(_ off: Int) -> CGPoint {
            CGPoint(x: i16(off), y: i16(off + 2))
        }
        func fixedString(_ off: Int, length: Int) -> String {
            guard off < d.count else { return "" }
            let end = min(d.startIndex + off + length, d.endIndex)
            let bytes = d[(d.startIndex + off)..<end].prefix { $0 != 0 }
            return String(macRoman: Data(bytes))
        }

        buttonUp   = color(0)
        buttonDown = color(4)
        buttonGrey = color(8)

        menuFont     = fixedString(12, length: 64)
        menuFontSize = i16(76)
        menuColor1   = color(78)
        menuColor2   = color(82)

        gridBright = color(86)
        gridDim    = color(90)

        progressBar = rect(94)
        progBright  = color(102)
        progDim     = color(106)
        progOutline = color(110)

        buttonPositions = (0..<6).map { point(114 + $0 * 4) }

        floatingMap  = color(138)
        listText     = color(142)
        listBkgnd    = color(146)
        listHilite   = color(150)
        escortHilite = color(154)

        buttonFont   = fixedString(158, length: 64)
        buttonFontSz = i16(222)

        logo      = point(224)
        rollover  = point(228)
        slide1    = point(232)
        slide2    = point(236)
        slide3    = point(240)
    }
}

public extension NovaGame {
    func colr(_ id: Int = 128) -> ColrRes? {
        resources.resource(NovaType.colr, id).map(ColrRes.init)
    }
}

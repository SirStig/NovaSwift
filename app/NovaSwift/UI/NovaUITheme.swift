import SwiftUI
import NovaSwiftKit

/// Interface colours and fonts from `cölr` #128; `IntfRes` covers the flight HUD.
struct NovaUITheme: Equatable {
    var buttonUp: Color
    var buttonDown: Color
    var buttonGrey: Color

    var gridBright: Color
    var gridDim: Color

    var listText: Color
    var listBkgnd: Color
    var listHilite: Color

    var progBright: Color
    var progDim: Color
    var progOutline: Color

    var floatingMap: Color
    var escortHilite: Color

    /// `cölr.menuFont` is unused: main-menu labels are PICT art.
    var buttonFont: String?
    var buttonFontSize: CGFloat?

    /// Used per field when a colour decodes to pure black, likely a zeroed decode.
    static let fallback = NovaUITheme(
        buttonUp: .white,
        buttonDown: Color(white: 0.5),
        buttonGrey: Color(white: 0.15),
        gridBright: Color(red: 1, green: 0, blue: 0),
        gridDim: Color(white: 0.25),
        listText: .white,
        listBkgnd: .clear,
        listHilite: Color.white.opacity(0.14),
        progBright: novaAmber,
        progDim: Color(white: 0.05),
        progOutline: Color(white: 0.30),
        floatingMap: novaAmber.opacity(0.25),
        escortHilite: novaAmber.opacity(0.16),
        buttonFont: nil,
        buttonFontSize: nil)

    init(buttonUp: Color, buttonDown: Color, buttonGrey: Color,
         gridBright: Color, gridDim: Color,
         listText: Color, listBkgnd: Color, listHilite: Color,
         progBright: Color, progDim: Color, progOutline: Color,
         floatingMap: Color, escortHilite: Color,
         buttonFont: String?, buttonFontSize: CGFloat? = nil) {
        self.buttonUp = buttonUp; self.buttonDown = buttonDown; self.buttonGrey = buttonGrey
        self.gridBright = gridBright; self.gridDim = gridDim
        self.listText = listText; self.listBkgnd = listBkgnd; self.listHilite = listHilite
        self.progBright = progBright; self.progDim = progDim; self.progOutline = progOutline
        self.floatingMap = floatingMap; self.escortHilite = escortHilite
        self.buttonFont = buttonFont
        self.buttonFontSize = buttonFontSize
    }

    init(colr: ColrRes?) {
        guard let c = colr else { self = .fallback; return }
        let f = NovaUITheme.fallback
        func col(_ nc: NovaColor, _ fb: Color) -> Color {
            (nc.r == 0 && nc.g == 0 && nc.b == 0)
                ? fb
                : Color(red: Double(nc.r) / 255, green: Double(nc.g) / 255, blue: Double(nc.b) / 255)
        }
        func font(_ name: String) -> String? {
            let t = name.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return nil }
            let resolved = NovaFontFallback.resolve(t, fallback: NovaFontRole.button.family)
            return NovaFontAvailability.isAvailable(resolved) ? resolved : nil
        }
        self.init(
            buttonUp: col(c.buttonUp, f.buttonUp),
            buttonDown: col(c.buttonDown, f.buttonDown),
            buttonGrey: col(c.buttonGrey, f.buttonGrey),
            gridBright: col(c.gridBright, f.gridBright),
            gridDim: col(c.gridDim, f.gridDim),
            listText: col(c.listText, f.listText),
            // `listBkgnd` is black in the base game, meaning let the frame show through.
            listBkgnd: col(c.listBkgnd, f.listBkgnd),
            listHilite: col(c.listHilite, f.listHilite),
            progBright: col(c.progBright, f.progBright),
            progDim: col(c.progDim, f.progDim),
            progOutline: col(c.progOutline, f.progOutline),
            floatingMap: col(c.floatingMap, f.floatingMap),
            escortHilite: col(c.escortHilite, f.escortHilite),
            buttonFont: font(c.buttonFont),
            buttonFontSize: (6...48).contains(c.buttonFontSz) ? CGFloat(c.buttonFontSz) : nil)
    }
}

private struct NovaUIThemeKey: EnvironmentKey {
    static let defaultValue: NovaUITheme = .fallback
}

extension EnvironmentValues {
    var novaTheme: NovaUITheme {
        get { self[NovaUIThemeKey.self] }
        set { self[NovaUIThemeKey.self] = newValue }
    }
}

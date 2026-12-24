import SwiftUI
import CoreText

/// Charcoal and Geneva are Apple's and not bundled; registered from the player's data, else bundled lookalikes.
enum NovaFontRole {
    case title      // Charcoal — large screen/app titles
    case heading    // Charcoal — dialog titles, section headers
    case body       // Geneva — descriptions, list rows, field text
    case caption    // Geneva — secondary/meta text, footnotes
    case button     // Geneva — button/action labels
    case hud        // Geneva — HUD/status-bar numeric readouts

    var family: String {
        switch self {
        case .title, .heading: return NovaFontFallback.resolve("Charcoal", fallback: NovaFontFallback.chrome)
        case .body, .caption, .button, .hud: return NovaFontFallback.resolve("Geneva", fallback: NovaFontFallback.text)
        }
    }

    /// Deliberately larger than the original point sizes; authentic screens scale with their PICT instead.
    var baseSize: CGFloat {
        switch self {
        case .title:   return 28
        case .heading: return 20
        case .body:    return 15
        case .caption: return 13
        case .button:  return 15
        case .hud:     return 14
        }
    }

    var minimumSize: CGFloat {
        switch self {
        case .title:   return 20
        case .heading: return 16
        case .body:    return 13
        case .caption: return 11
        case .button:  return 13
        case .hud:     return 11
        }
    }

    var maximumSize: CGFloat { baseSize * 1.6 }
}

/// SIL OFL stand-ins: Rubik for Charcoal, Arimo for Geneva.
enum NovaFontFallback {
    static let chrome = "Rubik"
    static let text = "Arimo"
    static let bundledFontFileNames = [chrome, text]

    static func resolve(_ family: String, fallback: String) -> String {
        NovaFontAvailability.isAvailable(family) ? family : fallback
    }
}

/// CoreText silently substitutes, so this is how to tell. Cached; invalidated on font registration.
enum NovaFontAvailability {
    private static var cache: [String: Bool] = [:]

    static func isAvailable(_ family: String) -> Bool {
        if let cached = cache[family] { return cached }
        let font = CTFontCreateWithName(family as CFString, 12, nil)
        let resolved = (CTFontCopyFamilyName(font) as String) == family
        cache[family] = resolved
        return resolved
    }

    static func reset() { cache.removeAll() }
}

private struct NovaTextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

private struct NovaUIScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

private struct NovaHUDFontFamilyKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct NovaDesignSpaceTextKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var novaTextScale: CGFloat {
        get { self[NovaTextScaleKey.self] }
        set { self[NovaTextScaleKey.self] = newValue }
    }

    /// The player's UI scale setting (0.8-1.4).
    var novaUIScale: CGFloat {
        get { self[NovaUIScaleKey.self] }
        set { self[NovaUIScaleKey.self] = newValue }
    }

    /// Plug-in `ïntf.statusFont`; only `.hud` consults it.
    var novaHUDFontFamily: String? {
        get { self[NovaHUDFontFamilyKey.self] }
        set { self[NovaHUDFontFamilyKey.self] = newValue }
    }

    /// Text in fixed PICT rects must scale exactly: no readable floor, no UI scale.
    var novaDesignSpaceText: Bool {
        get { self[NovaDesignSpaceTextKey.self] }
        set { self[NovaDesignSpaceTextKey.self] = newValue }
    }
}

extension View {
    func novaTextScale(_ scale: CGFloat) -> some View {
        environment(\.novaTextScale, scale)
    }

    /// Not `min(w/1024, h/768)`: on an iPhone that is about 0.4 and makes text unreadable.
    func novaResponsive(maxScale: CGFloat = 1.6) -> some View {
        GeometryReader { geo in
            let reference: CGFloat = 1440   // a typical desktop window width
            let raw = geo.size.width / reference
            let scale = min(max(raw, 1.0), maxScale)
            self.novaTextScale(scale)
        }
    }
}

private struct NovaFontModifier: ViewModifier {
    @Environment(\.novaTextScale) private var scale
    @Environment(\.novaUIScale) private var uiScale
    @Environment(\.novaHUDFontFamily) private var hudFamily
    @Environment(\.novaDesignSpaceText) private var designSpace
    let role: NovaFontRole
    let weight: Font.Weight
    let baseSize: CGFloat
    let minimumSize: CGFloat
    let maximumSize: CGFloat

    func body(content: Content) -> some View {
        let size = designSpace
            ? baseSize * scale
            : (baseSize * scale).clamped(to: minimumSize...maximumSize) * uiScale
        let family = (role == .hud ? hudFamily : nil) ?? role.family
        content.font(.custom(family, size: size).weight(weight))
    }
}

extension View {
    /// No blanket `minimumScaleFactor`: labels would each shrink differently.
    func novaFont(_ role: NovaFontRole, weight: Font.Weight = .regular, size: CGFloat? = nil) -> some View {
        let base = size ?? role.baseSize
        let ratio = base / role.baseSize
        return modifier(NovaFontModifier(role: role, weight: weight, baseSize: base,
                                         minimumSize: role.minimumSize * ratio,
                                         maximumSize: role.maximumSize * ratio))
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

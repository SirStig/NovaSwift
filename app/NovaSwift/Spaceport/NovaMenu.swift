import SwiftUI
import NovaSwiftKit
#if os(macOS)
import AppKit
#endif

/// EV Nova menu space: positions are offsets from the frame PICT's centre, native pixels.
struct NovaSpace {
    let width: CGFloat
    let height: CGFloat
    func point(_ cx: CGFloat, _ cy: CGFloat) -> CGPoint {
        CGPoint(x: width / 2 + cx, y: height / 2 + cy)
    }
}

extension View {
    func novaPlace(_ space: NovaSpace, _ cx: CGFloat, _ cy: CGFloat) -> some View {
        let p = space.point(cx, cy)
        return self.offset(x: p.x, y: p.y)
    }
}

/// Screen size the original's frame PICTs were authored for, at 1:1.
let novaReferenceScreen = CGSize(width: 1024, height: 768)

/// All frames share the scale of a letterboxed 1024x768 screen so relative sizes match the original.
/// `minScale` is a readability floor, ignored if the frame would not fit; `maxScale` caps large displays.
func novaFrameScale(frame: CGSize, viewport: CGSize,
                    minScale: CGFloat = 1.0, maxScale: CGFloat = 2.6) -> CGFloat {
    guard frame.width > 0, frame.height > 0, viewport.width > 0, viewport.height > 0 else { return 1 }
    let screenFit = min(viewport.width / novaReferenceScreen.width,
                        viewport.height / novaReferenceScreen.height)
    let frameFit = min(viewport.width / frame.width, viewport.height / frame.height)
    return min(frameFit, maxScale, max(screenFit, minScale))
}

struct NovaMenu<Content: View>: View {
    let frame: CGImage
    var maxScale: CGFloat = 2.6
    /// Keeps a transparent background so the dialog overlays the spaceport hub.
    var overlay: Bool = false
    @Environment(\.novaDebugEnabled) private var novaDebug
    @ViewBuilder var content: (NovaSpace) -> Content

    var body: some View {
        let nw = CGFloat(frame.width), nh = CGFloat(frame.height)
        let space = NovaSpace(width: nw, height: nh)
        GeometryReader { geo in
            let scale = novaFrameScale(frame: CGSize(width: nw, height: nh), viewport: geo.size, maxScale: maxScale)
            ZStack(alignment: .topLeading) {
                Image(decorative: frame, scale: 1)
                    .interpolation(.high)
                    .resizable()
                    .frame(width: nw, height: nh)
                content(space).novaTextScale(1)
                if novaDebug { NovaDebugGrid.forSpace(space) }
            }
            .frame(width: nw, height: nh, alignment: .topLeading)
            .cursorScaleEffect(scale)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .background((overlay ? Color.clear : Color.black).ignoresSafeArea())
    }
}

struct NovaText: View {
    let text: String
    var size: CGFloat = 12
    var color: Color = .white
    var width: CGFloat? = nil
    var align: TextAlignment = .leading
    var weight: Font.Weight = .regular
    var shrinkToFit: Bool = false

    init(_ text: String, size: CGFloat = 12, color: Color = .white,
         width: CGFloat? = nil, align: TextAlignment = .leading, weight: Font.Weight = .regular,
         shrinkToFit: Bool = false) {
        self.text = text
        self.size = size
        self.color = color
        self.width = width
        self.align = align
        self.weight = weight
        self.shrinkToFit = shrinkToFit
    }

    var body: some View {
        Text(text)
            .font(.custom(NovaFontRole.body.family, size: size).weight(weight))
            .foregroundStyle(color)
            .multilineTextAlignment(align)
            .lineLimit(shrinkToFit ? 1 : nil)
            .minimumScaleFactor(shrinkToFit ? 0.5 : 1)
            .frame(width: width,
                   alignment: align == .leading ? .leading : (align == .trailing ? .trailing : .center))
            .fixedSize(horizontal: width == nil, vertical: true)
    }
}

/// Three-slice button (PICTs 7500-7508). `width` is the middle span; caps add to it (13 each in stock).
struct NovaButton: View {
    let graphics: SpaceportGraphics
    let title: String
    var width: CGFloat = 120
    var enabled: Bool = true
    /// Option-click (the original's Alt-click) or long-press asks for a quantity. Declared before `action` so trailing closures bind to `action`.
    var onQuantity: (() -> Void)? = nil
    /// The original beeps (snd 153) on a greyed button. Keep declared before `action`.
    var onRefused: (() -> Void)? = nil
    let action: () -> Void
    @Environment(\.novaTheme) private var theme
    @State private var longPressFired = false

    var body: some View {
        #if os(tvOS)
        // tvOS: no real `Button`, or the focus engine paints a white platter over the art.
        NovaButtonFace(graphics: graphics, title: title, width: width,
                       state: enabled ? .normal : .grey, theme: theme)
            .contentShape(Rectangle())
            .cursorClickable { if enabled { action() } else { onRefused?() } }
        #else
        Button(action: {
            guard enabled else { onRefused?(); return }
            #if os(macOS)
            if let onQuantity, NSEvent.modifierFlags.contains(.option) { onQuantity(); return }
            #endif
            if longPressFired { longPressFired = false; return }
            action()
        }) { Color.clear }
            .buttonStyle(NovaButtonStyle(graphics: graphics, title: title, width: width,
                                         enabled: enabled, theme: theme))
            .disabled(!enabled && onRefused == nil)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                    guard enabled, let onQuantity else { return }
                    longPressFired = true
                    onQuantity()
                }
            )
            .cursorClickable { if enabled { action() } else { onRefused?() } }
        #endif
    }
}

/// The original's PICT #134/#135 arrows use a vector opcode we don't decode, so an SF Symbol stands in.
struct NovaIconButton: View {
    let graphics: SpaceportGraphics
    let systemName: String
    var enabled: Bool = true
    let action: () -> Void
    @Environment(\.novaTheme) private var theme

    var body: some View {
        #if os(tvOS)
        NovaIconButtonFace(graphics: graphics, systemName: systemName,
                           state: enabled ? .normal : .grey, enabled: enabled, theme: theme)
            .contentShape(Rectangle())
            .cursorClickable { if enabled { action() } }
        #else
        Button(action: { if enabled { action() } }) { Color.clear }
            .buttonStyle(NovaIconButtonStyle(graphics: graphics, systemName: systemName,
                                             enabled: enabled, theme: theme))
            .disabled(!enabled)
            .cursorClickable { if enabled { action() } }
        #endif
    }
}

struct NovaIconButtonStyle: ButtonStyle {
    let graphics: SpaceportGraphics
    let systemName: String
    let enabled: Bool
    var theme: NovaUITheme = .fallback

    func makeBody(configuration: Configuration) -> some View {
        NovaIconButtonFace(graphics: graphics, systemName: systemName,
                           state: !enabled ? .grey : (configuration.isPressed ? .clicked : .normal),
                           enabled: enabled, theme: theme)
            .contentShape(Rectangle())
    }
}

/// The original labels these `^ & + -`, drawn as 2px-pen vector glyphs; SF Symbol names map onto them.
struct NovaIconButtonFace: View {
    let graphics: SpaceportGraphics
    let systemName: String
    let state: SpaceportGraphics.ButtonState
    let enabled: Bool
    var theme: NovaUITheme = .fallback

    var body: some View {
        let slices = graphics.buttonSlices(state)
        ThreeStateButtonArt(slices: slices, totalWidth: CGFloat(slices.left?.width ?? 12)
                                + CGFloat(slices.right?.width ?? 12),
                            label: Self.glyphLabel(systemName), state: state, theme: theme)
    }

    static func glyphLabel(_ systemName: String) -> String {
        if systemName.hasPrefix("arrowtriangle.up") || systemName.hasPrefix("chevron.up") { return "^" }
        if systemName.hasPrefix("arrowtriangle.down") || systemName.hasPrefix("chevron.down") { return "&" }
        if systemName.hasPrefix("plus") { return "+" }
        if systemName.hasPrefix("minus") { return "-" }
        return ""
    }
}

/// `NovaUi_DrawThreeStateButton` 0x004a3340: masked caps at PICT width, unmasked middle stretched between, then glyph or centred label.
struct ThreeStateButtonArt: View {
    let slices: (left: CGImage?, middle: CGImage?, right: CGImage?)
    let totalWidth: CGFloat
    var height: CGFloat = 25
    let label: String
    let state: SpaceportGraphics.ButtonState
    var theme: NovaUITheme = .fallback
    var labelColor: Color? = nil

    var body: some View {
        let layout = ThreeStateButton.layout(width: Int(totalWidth.rounded()),
                                             leftCapWidth: slices.left?.width,
                                             rightCapWidth: slices.right?.width)
        ZStack(alignment: .topLeading) {
            piece(slices.middle, CGFloat(layout.middleWidth)).offset(x: CGFloat(layout.middleX))
            piece(slices.left, CGFloat(layout.leftCapWidth))
            piece(slices.right, CGFloat(layout.rightCapWidth)).offset(x: CGFloat(layout.rightCapX))
            labelView
        }
        .frame(width: totalWidth, height: height, alignment: .topLeading)
    }

    @ViewBuilder private var labelView: some View {
        let colour = labelColor ?? stateColour
        if let segs = ThreeStateButton.glyph(label, width: Int(totalWidth.rounded()), height: Int(height)) {
            Path { p in
                // QuickDraw's 2x2 pen hangs below-right of the path.
                for g in segs {
                    p.move(to: CGPoint(x: CGFloat(g.fromX) + 1, y: CGFloat(g.fromY) + 1))
                    p.addLine(to: CGPoint(x: CGFloat(g.toX) + 1, y: CGFloat(g.toY) + 1))
                }
            }
            .stroke(colour, style: StrokeStyle(lineWidth: 2, lineCap: .square))
            .frame(width: totalWidth, height: height)
        } else if !label.isEmpty {
            Text(label)
                .font(.custom(theme.buttonFont ?? NovaFontRole.button.family,
                              size: theme.buttonFontSize ?? 12))
                .foregroundStyle(colour)
                .fixedSize()
                .frame(width: totalWidth, height: height)
        }
    }

    private var stateColour: Color {
        switch state {
        case .normal:  return theme.buttonUp
        case .clicked: return theme.buttonDown
        case .grey:    return theme.buttonGrey
        }
    }

    @ViewBuilder private func piece(_ image: CGImage?, _ w: CGFloat) -> some View {
        if w > 0 {
            if let image {
                Image(decorative: image, scale: 1).interpolation(.none).resizable()
                    .frame(width: w, height: height)
            } else {
                Color.black.frame(width: w, height: height)
            }
        }
    }
}

struct NovaButtonStyle: ButtonStyle {
    let graphics: SpaceportGraphics
    let title: String
    let width: CGFloat
    let enabled: Bool
    var theme: NovaUITheme = .fallback

    func makeBody(configuration: Configuration) -> some View {
        NovaButtonFace(graphics: graphics, title: title, width: width,
                       state: !enabled ? .grey : (configuration.isPressed ? .clicked : .normal),
                       theme: theme)
            .contentShape(Rectangle())
    }
}

struct NovaButtonFace: View {
    let graphics: SpaceportGraphics
    let title: String
    let width: CGFloat
    let state: SpaceportGraphics.ButtonState
    var theme: NovaUITheme = .fallback

    var body: some View {
        let slices = graphics.buttonSlices(state)
        ThreeStateButtonArt(slices: slices,
                            totalWidth: CGFloat(slices.left?.width ?? 12) + width
                                + CGFloat(slices.right?.width ?? 12),
                            label: title, state: state, theme: theme)
    }
}

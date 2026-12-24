import SwiftUI
import NovaSwiftKit

/// Overlay dialog on PICTs 8524/8525/8526, fixed width, content height; plain panel without game data.
struct NovaDialog<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    var width: CGFloat = 460
    var buttons: [NovaDialogButton]
    @ViewBuilder var content: () -> Content

    private var graphics: SpaceportGraphics? { model.uiGraphics }

    private var footerScale: CGFloat {
        #if os(iOS)
        min(max(UIScreen.main.bounds.width / 430, 0.78), 1.0)
        #else
        1.0
        #endif
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()

            // CAUTION: the two `ViewThatFits` variants are separate subtrees, so content that grows past the threshold loses all view state.
            // An always-ScrollView is not a fix: it proposes nil height and breaks measuring content.
            ViewThatFits(in: .vertical) {
                card(scrolls: false)
                card(scrolls: true)
            }
            .frame(maxWidth: width)
            .padding(12)
            #if os(tvOS)
            .cursorScaleEffect(1.5)
            #endif
        }
        // 0x004cfdd0: Return presses item 1; these dialogs set no cancel item, so Esc does nothing.
        .novaDialogKeys(onDefault: defaultAction)
        .cursorCancel(backAction)
        .cursorModal()
    }

    private var backAction: (() -> Void)? {
        let back = buttons.first { !$0.isDefault && ($0.isCancel || novaDialogBackTitles.contains($0.title)) }
            ?? (buttons.count == 1 ? buttons.first : nil)
        guard let b = back, b.enabled else { return nil }
        return { model.audio.play(.uiSelect); b.action() }
    }

    private var defaultAction: (() -> Void)? {
        guard let b = buttons.first(where: { $0.isDefault }), b.enabled else { return nil }
        return { model.audio.play(.uiSelect); b.action() }
    }

    private func card(scrolls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if scrolls {
                ScrollView { dialogBody }
                    .cursorScrollable()
            } else {
                dialogBody
            }

            HStack(spacing: 10) {
                Spacer()
                // Keyed by position so duplicate titles stay unique and clicks land.
                ForEach(Array(buttons.enumerated()), id: \.offset) { _, b in
                    // Both faces register their own cursor target; adding another would overlap.
                    footerButton(b)
                        .novaDialogKey(isDefault: b.isDefault, isCancel: b.isCancel)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
        }
        .frame(maxWidth: .infinity)
        .background(NovaPanelBackground(graphics: graphics, modern: model.settings.modernDialogs))
    }

    private var dialogBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).novaFont(.heading, weight: .bold).foregroundStyle(novaAmber)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 16)
    }

    @ViewBuilder private func footerButton(_ b: NovaDialogButton) -> some View {
        if let graphics, !model.settings.modernDialogs {
            NovaButton(graphics: graphics, title: b.title,
                       width: max(50, CGFloat(b.title.count) * 8), enabled: b.enabled) {
                model.audio.play(.uiSelect)
                b.action()
            }
        } else {
            CursorButton { model.audio.play(.uiSelect); b.action() } label: {
                Text(b.title)
                    .novaFont(.button, size: 15 * footerScale)
                    .foregroundStyle(!b.enabled ? Color(white: 0.45)
                                     : (b.isDefault ? .black : .white))
                    .padding(.horizontal, 18 * footerScale).padding(.vertical, 7 * footerScale)
                    .background(
                        Capsule().fill(
                            b.isDefault
                            ? LinearGradient(colors: [novaAmber, novaAmber.opacity(0.82)],
                                             startPoint: .top, endPoint: .bottom)
                            : LinearGradient(colors: [Color(white: 0.34), Color(white: 0.20)],
                                             startPoint: .top, endPoint: .bottom))
                    )
                    .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
            }
            .disabled(!b.enabled)
        }
    }
}

struct DialogChrome<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    var onClose: () -> Void = {}
    @ViewBuilder var content: () -> Content

    /// Laid out at this size, then scaled to fit so phones see the whole form.
    private let designW: CGFloat = 660
    private let designH: CGFloat = 620

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.55).ignoresSafeArea()

                // No content measurement: the preference-based fit could silently fail to shrink.
                let boundW = min(geo.size.width, Self.screenSize.width)
                let boundH = min(geo.size.height, Self.screenSize.height)
                let availW = max(1, boundW - 28)
                let availH = max(1, boundH - 28)
                let scale = min(1, min(availW / designW, availH / designH))

                card
                    .frame(width: designW, height: designH)
                    .background(NovaPanelBackground(graphics: model.uiGraphics, modern: model.settings.modernDialogs))
                    .cursorScaleEffect(scale)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .cursorCancel(onClose)
        .cursorModal()
    }

    private var card: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).novaFont(.heading, weight: .bold).foregroundStyle(novaAmber)
                Spacer()
            }
            .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 10)

            content()
                .cursorScrollable()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            HStack {
                Spacer()
                doneButton
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
        }
    }

    private static var screenSize: CGSize {
        #if os(iOS)
        return UIScreen.main.bounds.size
        #else
        return CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        #endif
    }

    @ViewBuilder private var doneButton: some View {
        if let graphics = model.uiGraphics, !model.settings.modernDialogs {
            NovaButton(graphics: graphics, title: "Done", width: 60) { onClose() }
        } else {
            CursorButton { onClose() } label: {
                Text("Done").novaFont(.button, weight: .semibold)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 22).padding(.vertical, 7)
                    .background(Capsule().fill(novaAmber))
            }
        }
    }
}

/// PICTs 8524 (top, 9px), 8525 (stretches), 8526 (bottom, 40px control strip); 8521-8523 as fallback. Native width 441.
struct NovaPanelBackground: View {
    let graphics: SpaceportGraphics?
    var modern: Bool = false

    var body: some View {
        if modern {
            ModernDialogPanel()
        } else if let g = graphics,
           let top = g.pict(8524) ?? g.pict(8521), let middle = g.pict(8525) ?? g.pict(8522),
           let bottom = g.pict(8526) ?? g.pict(8523) {
            VStack(spacing: 0) {
                Image(decorative: top, scale: 1).resizable().frame(height: 9)
                Image(decorative: middle, scale: 1).resizable()
                Image(decorative: bottom, scale: 1).resizable().frame(height: 40)
            }
        } else {
            RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.10))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.2)))
        }
    }
}

struct ModernDialogPanel: View {
    private let corner: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        shape
            .fill(
                LinearGradient(colors: [Color(red: 0.03, green: 0.06, blue: 0.15),
                                        Color(red: 0.05, green: 0.11, blue: 0.24)],
                               startPoint: .top, endPoint: .bottom)
            )
            .overlay(
                RadialGradient(colors: [Color(red: 0.15, green: 0.35, blue: 0.6).opacity(0.35), .clear],
                               center: .top, startRadius: 0, endRadius: 340)
                    .clipShape(shape)
            )
            .overlay(waves.clipShape(shape).allowsHitTesting(false))
            .overlay(shape.inset(by: 3).strokeBorder(.white.opacity(0.08), lineWidth: 1))
            .overlay(
                shape.strokeBorder(
                    LinearGradient(colors: [Color(white: 0.82), Color(white: 0.34),
                                            Color(white: 0.62), Color(white: 0.26)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 3.5)
            )
            .shadow(color: .black.opacity(0.6), radius: 20, y: 10)
    }

    private var waves: some View {
        Canvas { ctx, size in
            for (i, yFrac) in [0.34, 0.54, 0.74].enumerated() {
                var path = Path()
                let baseY = size.height * yFrac
                let amp = 5.0 + Double(i) * 2.5
                path.move(to: CGPoint(x: 0, y: baseY))
                var x = 0.0
                while x <= size.width {
                    let y = baseY + sin(x / 40 + Double(i) * 1.3) * amp
                    path.addLine(to: CGPoint(x: x, y: y))
                    x += 6
                }
                ctx.stroke(path, with: .color(Color(red: 0.35, green: 0.7, blue: 1.0).opacity(0.06)),
                           lineWidth: 1)
            }
        }
    }
}

private let novaDialogBackTitles: Set<String> = [
    "Cancel", "No", "Close", "Back", "Skip", "Not Now", "Done", "Leave", "Decline", "Refuse",
]

struct NovaDialogButton {
    let title: String
    var isDefault = false
    var enabled = true
    var cancelRole = false
    let action: () -> Void
    var isCancel: Bool { !isDefault && (cancelRole || ["Cancel", "No"].contains(title)) }
}

extension View {
    /// `UiWindow_RunInteractionLoop` 0x004cfdd0, items +0x24 / +0x28.
    @ViewBuilder func novaDialogKey(isDefault: Bool, isCancel: Bool) -> some View {
        #if os(macOS) || os(iOS)
        if isDefault { keyboardShortcut(.defaultAction) }
        else if isCancel { keyboardShortcut(.cancelAction) }
        else { self }
        #else
        self
        #endif
    }
}

let novaAmber = Color(red: 1.0, green: 0.7, blue: 0.28)

struct NovaTextField: View {
    let placeholder: String
    @Binding var text: String
    var padSuggestions: (() -> [String])? = nil
    #if os(tvOS)
    @State private var editing = false
    #else
    @EnvironmentObject private var model: AppModel
    #endif

    var body: some View {
        #if os(tvOS)
        // tvOS: an inline TextField can't take focus here, so a cursor button summons the keyboard.
        CursorButton { editing = true } label: {
            HStack(spacing: 8) {
                Text(text.isEmpty ? placeholder : text)
                    .novaFont(.body)
                    .foregroundStyle(text.isEmpty ? Color.secondary : .white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "keyboard")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color(white: 0.04), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(white: 0.3)))
            .contentShape(Rectangle())
        }
        .tvTextEntry(text: $text, editing: $editing, placeholder: placeholder)
        #else
        TextField("", text: $text, prompt: Text(placeholder)
            .font(.custom(NovaFontRole.body.family, size: NovaFontRole.body.baseSize)).foregroundColor(.secondary))
            .textFieldStyle(.plain)
            .novaFont(.body)
            .foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color(white: 0.04), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(white: 0.3)))
            .padTextEntry(placeholder, text: $text, suggestions: padSuggestions)
        #endif
    }
}

struct NovaSelectRow<Detail: View>: View {
    let title: String
    let selected: Bool
    var systemImage: String? = nil
    @ViewBuilder var detail: () -> Detail
    let action: () -> Void

    var body: some View {
        CursorButton(action: action) {
            HStack(spacing: 10) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .foregroundStyle(selected ? .black : .white)
                        .frame(width: 18)
                }
                VStack(alignment: .leading, spacing: 2) {
                    NovaText(title, size: 13, color: selected ? .black : .white, weight: .bold)
                    detail()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(selected ? novaAmber : Color(white: 0.14),
                        in: RoundedRectangle(cornerRadius: 5))
        }
    }
}

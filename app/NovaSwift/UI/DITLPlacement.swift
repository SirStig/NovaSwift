import SwiftUI
import NovaSwiftKit

/// `DITL` rects are window-relative and the backdrop PICT sits at the window origin, so `NovaSpace` offset is `left - frameWidth/2, top - frameHeight/2`.
/// DLOG position is ignored (0x008730a1).
struct DITLPlacement {
    let layout: DITLLayout
    let window: CGSize
    let windowSize: CGSize

    init(_ game: NovaGame?, _ id: Int, window frame: CGSize) {
        let layout = game?.ditlLayout(id) ?? DITLLayout(id: id, dialog: nil)
        self.layout = layout
        window = frame
        let size = layout.windowSize(fallback: NovaSize(width: Int(frame.width),
                                                         height: Int(frame.height)))
        windowSize = CGSize(width: size.width, height: size.height)
    }

    init(_ game: NovaGame?, _ id: Int, frame: CGImage) {
        self.init(game, id, window: CGSize(width: frame.width, height: frame.height))
    }

    func rect(_ index: Int, top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat) -> CGRect {
        let r = layout.rect(index, fallback: NovaRect(top: Int(top), left: Int(left),
                                                       bottom: Int(bottom), right: Int(right)))
        return CGRect(x: r.left, y: r.top, width: r.width, height: r.height)
    }

    func rect(_ index: Int, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> CGRect {
        rect(index, top: y, left: x, bottom: y + h, right: x + w)
    }

    /// Lets hand-tuned positions keep their nudge and still follow a replacement DITL.
    func delta(_ index: Int, stock s: CGRect) -> (dx: CGFloat, dy: CGFloat, dw: CGFloat, dh: CGFloat) {
        let r = rect(index, x: s.minX, y: s.minY, w: s.width, h: s.height)
        return (r.minX - s.minX, r.minY - s.minY, r.width - s.width, r.height - s.height)
    }

    func centreOffset(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x - window.width / 2, y: p.y - window.height / 2)
    }

    var initialFocusIndex: Int? { layout.initialFocusIndex }
}

typealias DITLItemRect = (left: Int, top: Int, w: Int, h: Int)

func ditlItemLookup(_ game: NovaGame?, _ id: Int) -> (Int, DITLItemRect) -> DITLItemRect {
    let layout = game?.ditlLayout(id) ?? DITLLayout(id: id, dialog: nil)
    return { index, s in
        let r = layout.rect(index, fallback: NovaRect(top: s.top, left: s.left,
                                                      bottom: s.top + s.h, right: s.left + s.w))
        return (r.left, r.top, r.width, r.height)
    }
}

extension NovaSpace {
    var size: CGSize { CGSize(width: width, height: height) }
}

extension View {
    func ditlPlace(_ space: NovaSpace, _ placement: DITLPlacement, _ rect: CGRect) -> some View {
        let o = placement.centreOffset(rect.origin)
        return novaPlace(space, o.x, o.y)
    }
}

extension NovaButton {
    /// Caps are 13 px each.
    init(graphics: SpaceportGraphics, title: String, ditl rect: CGRect, enabled: Bool = true,
         onQuantity: (() -> Void)? = nil, action: @escaping () -> Void) {
        self.init(graphics: graphics, title: title, width: max(0, rect.width - 26),
                  enabled: enabled, onQuantity: onQuantity, action: action)
    }
}

extension View {
    func ditlPlace(_ space: NovaSpace, _ placement: DITLPlacement, _ index: Int,
                   stock: CGRect, at cx: CGFloat, _ cy: CGFloat) -> some View {
        let m = placement.delta(index, stock: stock)
        return novaPlace(space, cx + m.dx, cy + m.dy)
    }
}


extension View {
    /// 0x004cfdd0: Return is the default item, Esc the cancel item. Pass nil when disabled; the original ignores the key.
    func novaDialogKeys(onDefault: (() -> Void)? = nil, onCancel: (() -> Void)? = nil) -> some View {
        background(NovaDialogKeyButtons(onDefault: onDefault, onCancel: onCancel))
            .cursorDefault(onDefault)
            .cursorCancel(onCancel)
    }
}

private struct NovaDialogKeyButtons: View {
    let onDefault: (() -> Void)?
    let onCancel: (() -> Void)?

    var body: some View {
        #if os(tvOS)
        // tvOS: these reach items via the cursor registrations; the root view swallows the exit command.
        Color.clear
        #else
        ZStack {
            if let onDefault {
                Button("", action: onDefault).keyboardShortcut(.defaultAction)
            }
            if let onCancel {
                Button("", action: onCancel).keyboardShortcut(.cancelAction)
            }
        }
        .buttonStyle(.plain)
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        #endif
    }
}

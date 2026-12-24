import SwiftUI

/// Shows the design coordinate under the cursor as a `.novaPlace(...)` call. Settings ▸ Developer or ⇧⌘D.


private struct NovaDebugKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var novaDebugEnabled: Bool {
        get { self[NovaDebugKey.self] }
        set { self[NovaDebugKey.self] = newValue }
    }
}

extension View {
    func novaDebugEnabled(_ on: Bool) -> some View { environment(\.novaDebugEnabled, on) }
}


/// `centered` reports offsets from the frame centre (`NovaSpace`), else top-left units (`NovaLayout`).
struct NovaDebugGrid: View {
    let viewSize: CGSize
    let designSize: CGSize
    let origin: CGPoint
    let scale: CGFloat
    let centered: Bool
    var label: String = ""
    var step: CGFloat = 50

    @State private var probe: CGPoint?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in draw(&ctx) }
                .allowsHitTesting(false)

            Color.white.opacity(0.001)
                .contentShape(Rectangle())
            #if !os(tvOS)
                .gesture(DragGesture(minimumDistance: 0).onChanged { probe = $0.location })
            #endif

            header
            if let p = probe { crosshair(p) }
        }
        .frame(width: viewSize.width, height: viewSize.height, alignment: .topLeading)
    }

    private func toView(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
        CGPoint(x: origin.x + dx * scale, y: origin.y + dy * scale)
    }
    private func toDesign(_ p: CGPoint) -> (CGFloat, CGFloat) {
        let dx = (p.x - origin.x) / scale
        let dy = (p.y - origin.y) / scale
        return centered ? (dx - designSize.width / 2, dy - designSize.height / 2) : (dx, dy)
    }

    private func draw(_ ctx: inout GraphicsContext) {
        let g = Color.green
        let frame = CGRect(origin: toView(0, 0),
                           size: CGSize(width: designSize.width * scale, height: designSize.height * scale))
        ctx.stroke(Path(frame), with: .color(g.opacity(0.55)), lineWidth: 1)

        var dx: CGFloat = 0
        while dx <= designSize.width {
            let x = toView(dx, 0).x
            let onAxis = centered && abs(dx - designSize.width / 2) < 0.5
            var path = Path()
            path.move(to: CGPoint(x: x, y: frame.minY))
            path.addLine(to: CGPoint(x: x, y: frame.maxY))
            ctx.stroke(path, with: .color(g.opacity(onAxis ? 0.55 : 0.14)), lineWidth: onAxis ? 1 : 0.5)
            let value = centered ? Int(dx - designSize.width / 2) : Int(dx)
            ctx.draw(Text("\(value)").font(.system(size: 8, design: .monospaced)).foregroundColor(g.opacity(0.75)),
                     at: CGPoint(x: x + 2, y: frame.minY + 7), anchor: .leading)
            dx += step
        }
        var dy: CGFloat = 0
        while dy <= designSize.height {
            let y = toView(0, dy).y
            let onAxis = centered && abs(dy - designSize.height / 2) < 0.5
            var path = Path()
            path.move(to: CGPoint(x: frame.minX, y: y))
            path.addLine(to: CGPoint(x: frame.maxX, y: y))
            ctx.stroke(path, with: .color(g.opacity(onAxis ? 0.55 : 0.14)), lineWidth: onAxis ? 1 : 0.5)
            let value = centered ? Int(dy - designSize.height / 2) : Int(dy)
            ctx.draw(Text("\(value)").font(.system(size: 8, design: .monospaced)).foregroundColor(g.opacity(0.75)),
                     at: CGPoint(x: frame.minX + 2, y: y + 1), anchor: .topLeading)
            dy += step
        }
    }

    private var header: some View {
        let title = label.isEmpty
            ? "UI DEBUG · \(Int(designSize.width))×\(Int(designSize.height))"
            : "UI DEBUG · \(label)"
        return Text(title)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundColor(.green)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(Color.black.opacity(0.7))
            .position(x: toView(designSize.width / 2, 0).x, y: origin.y + 8)
            .allowsHitTesting(false)
    }

    private func crosshair(_ p: CGPoint) -> some View {
        let (cx, cy) = toDesign(p)
        let call = centered
            ? "novaPlace(space, \(Int(cx.rounded())), \(Int(cy.rounded())))"
            : "x: \(Int(cx.rounded()))  y: \(Int(cy.rounded()))"
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: p.x - 14, y: p.y)); path.addLine(to: CGPoint(x: p.x + 14, y: p.y))
                path.move(to: CGPoint(x: p.x, y: p.y - 14)); path.addLine(to: CGPoint(x: p.x, y: p.y + 14))
            }
            .stroke(Color.yellow, lineWidth: 1)

            Text(call)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(.yellow)
                .padding(3)
                .background(Color.black.opacity(0.85))
                .fixedSize()
                .offset(x: min(p.x + 10, max(0, viewSize.width - 210)),
                        y: min(max(0, p.y - 20), max(0, viewSize.height - 18)))
        }
        .frame(width: viewSize.width, height: viewSize.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

extension NovaDebugGrid {
    static func forSpace(_ space: NovaSpace, label: String = "") -> NovaDebugGrid {
        let size = CGSize(width: space.width, height: space.height)
        return NovaDebugGrid(viewSize: size, designSize: size, origin: .zero, scale: 1,
                             centered: true, label: label.isEmpty ? "\(Int(space.width))×\(Int(space.height)) frame" : label)
    }

    static func forLayout(_ layout: NovaLayout, viewSize: CGSize, label: String = "") -> NovaDebugGrid {
        NovaDebugGrid(viewSize: viewSize, designSize: layout.design, origin: layout.origin,
                      scale: layout.scale, centered: false,
                      label: label.isEmpty ? "\(Int(layout.design.width))×\(Int(layout.design.height)) canvas" : label)
    }
}

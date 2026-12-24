import SwiftUI

@MainActor
final class CursorScrollTargets {
    static let shared = CursorScrollTargets()

    struct Target {
        var frame: CGRect
        var host = CursorTargets.rootHost
        var layer = 0
        var scrollBy: (CGVector) -> Void
    }

    private(set) var targets: [UUID: Target] = [:]

    func update(_ id: UUID, frame: CGRect, host: UUID, layer: Int,
                scrollBy: @escaping (CGVector) -> Void) {
        targets[id] = Target(frame: frame, host: host, layer: layer, scrollBy: scrollBy)
    }

    func remove(_ id: UUID) { targets.removeValue(forKey: id) }

    func live(in host: UUID) -> [Target] {
        let top = CursorTargets.shared.topLayer(in: host)
        return targets.values.filter { $0.host == host && $0.layer == top }
    }

    /// Over none, the largest live one.
    func target(at point: CGPoint, in host: UUID) -> Target? {
        let candidates = live(in: host)
        return candidates
            .filter { $0.frame.contains(point) }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            ?? candidates.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }
}

extension View {
    /// No-op before iOS/tvOS 18 and macOS 15.
    @ViewBuilder
    func cursorScrollable() -> some View {
        if #available(iOS 18.0, tvOS 18.0, macOS 15.0, *) {
            modifier(CursorScrollable())
        } else {
            self
        }
    }

    func cursorPannable(_ scrollBy: @escaping (CGVector) -> Void) -> some View {
        modifier(CursorPannable(scrollBy: scrollBy))
    }
}

private struct CursorPannable: ViewModifier {
    let scrollBy: (CGVector) -> Void
    @State private var id = UUID()
    @Environment(\.cursorHost) private var host
    @Environment(\.cursorLayer) private var layer

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { geo in
                let _ = CursorScrollTargets.shared.update(
                    id, frame: geo.frame(in: .global), host: host, layer: layer,
                    scrollBy: scrollBy)
                Color.clear.onDisappear { CursorScrollTargets.shared.remove(id) }
            }
        )
    }
}

@available(iOS 18.0, tvOS 18.0, macOS 15.0, *)
private struct CursorScrollable: ViewModifier {
    @State private var id = UUID()
    @State private var position = ScrollPosition()
    @Environment(\.cursorHost) private var host
    @Environment(\.cursorLayer) private var layer
    @State private var offset: CGPoint = .zero
    @State private var minOffset: CGPoint = .zero
    @State private var maxOffset: CGPoint = .zero
    private struct Metrics: Equatable {
        var offset: CGPoint, minOffset: CGPoint, maxOffset: CGPoint
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Metrics.self) { geo in
                let minX = -geo.contentInsets.leading, minY = -geo.contentInsets.top
                return Metrics(
                    offset: geo.contentOffset,
                    minOffset: CGPoint(x: minX, y: minY),
                    maxOffset: CGPoint(
                        x: max(minX, geo.contentSize.width + geo.contentInsets.trailing
                                   - geo.containerSize.width),
                        y: max(minY, geo.contentSize.height + geo.contentInsets.bottom
                                   - geo.containerSize.height)))
            } action: { _, m in
                offset = m.offset; minOffset = m.minOffset; maxOffset = m.maxOffset
            }
            .background(
                GeometryReader { geo in
                    let _ = {
                        CursorScrollTargets.shared.update(
                            id, frame: geo.frame(in: .global), host: host, layer: layer,
                            scrollBy: { d in
                                let canX = maxOffset.x > minOffset.x
                                let canY = maxOffset.y > minOffset.y
                                guard canX || canY else { return }
                                let target = CGPoint(
                                    x: canX ? min(max(offset.x + d.dx, minOffset.x), maxOffset.x) : offset.x,
                                    y: canY ? min(max(offset.y + d.dy, minOffset.y), maxOffset.y) : offset.y)
                                position.scrollTo(point: target)
                                // The geometry callback lags the next 60 Hz tick.
                                offset = target
                            })
                    }()
                    Color.clear.onDisappear { CursorScrollTargets.shared.remove(id) }
                }
            )
    }
}

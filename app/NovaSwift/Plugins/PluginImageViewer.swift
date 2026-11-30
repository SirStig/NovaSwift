import SwiftUI

struct PluginImageViewerItem: Equatable {
    var urls: [URL]
    var index: Int
}

/// Full-window screenshot viewer: fit to the window at full resolution, zoom up to
/// 6x (pinch, buttons, double-click, + / -), pan while zoomed, swipe or arrow
/// between pictures, thumbnail strip below.
struct PluginImageViewer: View {
    @Binding var item: PluginImageViewerItem?
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var pinchBase: CGFloat?
    @State private var dragBase: CGSize?
    @State private var swipe: CGFloat = 0
    @State private var stageSize: CGSize = .zero
    #if !os(tvOS)
    @FocusState private var focused: Bool
    #endif

    private static let maxScale: CGFloat = 6
    private static let doubleClickScale: CGFloat = 2.5
    private static let pixelSize = 4096

    private var urls: [URL] { item?.urls ?? [] }
    private var index: Int { min(max(item?.index ?? 0, 0), max(urls.count - 1, 0)) }
    private var url: URL? { urls.indices.contains(index) ? urls[index] : nil }
    private var zoomed: Bool { scale > 1.01 }

    var body: some View {
        ZStack {
            Color.black.opacity(0.96).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                stage
                if urls.count > 1 { thumbnails }
            }
        }
        .foregroundStyle(.white)
        .onChange(of: index) { _, _ in resetZoom(animated: false) }
        #if !os(tvOS)
        .focusable().focusEffectDisabled().focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in key(press) ? .handled : .ignored }
        #endif
        .cursorCancel { close() }
        .cursorModal()
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 10) {
            if urls.count > 1 {
                Text("\(index + 1) of \(urls.count)")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                roundButton("minus.magnifyingglass", "Zoom out", size: 34) { zoom(by: 1 / 1.5) }
                    .disabled(!zoomed)
                Text("\(Int((scale * 100).rounded()))%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .frame(minWidth: 46)
                roundButton("plus.magnifyingglass", "Zoom in", size: 34) { zoom(by: 1.5) }
                    .disabled(scale >= Self.maxScale - 0.01)
                roundButton("arrow.down.right.and.arrow.up.left", "Fit to window", size: 34) { resetZoom(animated: true) }
                    .disabled(!zoomed)
            }
            .padding(3)
            .background(Color.white.opacity(0.10), in: Capsule())
            roundButton("xmark", "Close", size: 38) { close() }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private var stage: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.001)
                RemoteImage(url: url, contentMode: .fit, maxPixelSize: Self.pixelSize) {
                    ProgressView().tint(.white)
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .scaleEffect(scale)
                .offset(x: offset.width + swipe, y: offset.height)
                if urls.count > 1 && !zoomed {
                    HStack {
                        roundButton("chevron.left", "Previous", size: 46) { step(-1) }
                        Spacer()
                        roundButton("chevron.right", "Next", size: 46) { step(1) }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            #if !os(tvOS)
            .onTapGesture(count: 2, coordinateSpace: .local) { p in toggleZoom(at: p) }
            .onTapGesture(count: 1, coordinateSpace: .local) { p in
                if !zoomed && !fittedRect.contains(p) { close() }
            }
            .gesture(dragGesture)
            .simultaneousGesture(magnifyGesture)
            #endif
            .onAppear { stageSize = geo.size }
            .onChange(of: geo.size) { _, size in
                stageSize = size
                offset = clamped(offset)
            }
        }
    }

    private var thumbnails: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { i, u in
                        let on = i == index
                        Button { select(i) } label: {
                            RemoteImage(url: u, contentMode: .fill, maxPixelSize: 700) {
                                Color.white.opacity(0.08)
                            }
                            .frame(width: 104, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(on ? pluginAccent : Color.white.opacity(0.15), lineWidth: on ? 2.5 : 1))
                            .opacity(on ? 1 : 0.55)
                        }
                        .buttonStyle(.novaPlain)
                        .id(i)
                        .accessibilityLabel("Screenshot \(i + 1)")
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .cursorScrollable()
            .onChange(of: index) { _, i in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(i, anchor: .center) } }
            .onAppear { proxy.scrollTo(index, anchor: .center) }
        }
    }

    private func roundButton(_ symbol: String, _ label: String, size: CGFloat,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
                .background(Color.white.opacity(0.14), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.novaPlain)
        .accessibilityLabel(label)
    }

    // MARK: Gestures

    #if !os(tvOS)
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = pinchBase ?? scale
                pinchBase = base
                scale = min(max(base * value.magnification, 1), Self.maxScale)
                offset = clamped(offset)
            }
            .onEnded { _ in
                pinchBase = nil
                if !zoomed { resetZoom(animated: true) }
            }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                if zoomed {
                    let base = dragBase ?? offset
                    dragBase = base
                    offset = clamped(CGSize(width: base.width + value.translation.width,
                                            height: base.height + value.translation.height))
                } else if urls.count > 1 {
                    swipe = value.translation.width
                }
            }
            .onEnded { value in
                dragBase = nil
                guard !zoomed else { return }
                let dx = value.predictedEndTranslation.width
                if dx < -80 { step(1) } else if dx > 80 { step(-1) }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { swipe = 0 }
            }
    }

    private func key(_ press: KeyPress) -> Bool {
        switch press.key {
        case .leftArrow: step(-1); return true
        case .rightArrow: step(1); return true
        case .escape: close(); return true
        default: break
        }
        switch press.characters {
        case "+", "=": zoom(by: 1.5); return true
        case "-", "_": zoom(by: 1 / 1.5); return true
        case "0": resetZoom(animated: true); return true
        default: return false
        }
    }
    #endif

    // MARK: Geometry

    /// Where the picture sits at 1x: aspect-fit inside the stage.
    private var fittedRect: CGRect {
        var size = stageSize
        if let url, let image = DecodedImageCache.shared.image(for: url, maxPixelSize: Self.pixelSize),
           image.width > 0, image.height > 0, stageSize.width > 0, stageSize.height > 0 {
            let fit = min(stageSize.width / CGFloat(image.width), stageSize.height / CGFloat(image.height))
            size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
        }
        return CGRect(x: (stageSize.width - size.width) / 2, y: (stageSize.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    private func clamped(_ o: CGSize, scale s: CGFloat? = nil) -> CGSize {
        let s = s ?? scale
        let fitted = fittedRect.size
        let maxX = max(0, (fitted.width * s - stageSize.width) / 2)
        let maxY = max(0, (fitted.height * s - stageSize.height) / 2)
        return CGSize(width: min(max(o.width, -maxX), maxX), height: min(max(o.height, -maxY), maxY))
    }

    // MARK: Actions

    private func zoom(by factor: CGFloat) {
        let target = min(max(scale * factor, 1), Self.maxScale)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            offset = clamped(CGSize(width: offset.width * target / scale, height: offset.height * target / scale),
                             scale: target)
            scale = target
        }
    }

    /// Double-click: zoom to 2.5x keeping the clicked point under the pointer, or back to fit.
    private func toggleZoom(at point: CGPoint) {
        guard !zoomed else { resetZoom(animated: true); return }
        let s = Self.doubleClickScale
        let dx = point.x - stageSize.width / 2, dy = point.y - stageSize.height / 2
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            offset = clamped(CGSize(width: -dx * (s - 1), height: -dy * (s - 1)), scale: s)
            scale = s
        }
    }

    private func resetZoom(animated: Bool) {
        let reset = { scale = 1; offset = .zero; swipe = 0 }
        if animated { withAnimation(.spring(response: 0.3, dampingFraction: 0.85), reset) } else { reset() }
    }

    private func step(_ delta: Int) {
        guard urls.count > 1 else { return }
        select((index + delta + urls.count) % urls.count)
    }

    private func select(_ i: Int) {
        guard item != nil, urls.indices.contains(i) else { return }
        item?.index = i
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.18)) { item = nil }
    }
}

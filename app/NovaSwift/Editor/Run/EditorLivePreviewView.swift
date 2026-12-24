#if os(macOS)
import SwiftUI
import SpriteKit
import NovaSwiftKit
import NovaSwiftEngine

// Usage: `preview.update(collection:systemID:base:)` on every edit; it debounces (~300 ms), rebuilds off-main and reloads the system in place.
// A fresh scene only on first build or when the camera ship's shïp/shän changed. Needs `AppModel` in the environment.

@MainActor
final class EditorPreviewModel: ObservableObject {

    enum Status: Equatable {
        case idle
        case building
        case ready
        case failed(String)
    }

    @Published private(set) var host: GameHost?
    @Published private(set) var status: Status = .idle
    /// ms.
    @Published private(set) var lastRebuildMillis: Double = 0
    @Published private(set) var lastBuild: EditorBuild?
    @Published private(set) var systemID: Int?

    @Published var showTraffic = true { didSet { applyTraffic() } }
    @Published var paused = false { didSet { applyPause() } }
    /// >1 zooms out.
    @Published var zoom: Double = 1.0 { didSet { applyZoom() } }

    var debounce: Duration = .milliseconds(300)

    private weak var app: AppModel?
    private var pending: (collection: ResourceCollection, systemID: Int, base: ResourceCollection?)?
    private var debounceTask: Task<Void, Never>?
    private var generation = 0
    private var holdTimer: Timer?
    private var cameraPose: Vec2?
    private var playerKey: Int?
    private(set) var reusedScenes = 0
    private(set) var freshScenes = 0

    init() {}

    deinit { holdTimer?.invalidate() }


    /// `base` lets the sprite cache re-decode only changed rlëD.
    func update(collection: ResourceCollection, systemID: Int, base: ResourceCollection? = nil) {
        pending = (collection, systemID, base)
        debounceTask?.cancel()
        guard app != nil else { return }   // runs on `bind`
        let wait: Duration = (host == nil && status != .building) ? .zero : debounce
        debounceTask = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return }
            await self?.rebuild()
        }
    }

    func rebuildNow() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in await self?.rebuild() }
    }

    /// +y is down.
    func center(onSystemX x: Double, y: Double) {
        guard let ship = host?.scene.playerShip else { return }
        ship.position = Vec2(x, -y)
        host?.scene.camera?.position = CGPoint(x: x, y: -y)
        cameraPose = ship.position
    }

    func resetCamera() { center(onSystemX: 0, y: 0) }

    func teardown() {
        debounceTask?.cancel()
        holdTimer?.invalidate(); holdTimer = nil
        host = nil
        playerKey = nil
        status = .idle
        EditorHD.shared.release(self, app: app)
    }


    func bind(_ app: AppModel) {
        let first = self.app == nil
        self.app = app
        if (first || host == nil), let p = pending { update(collection: p.collection, systemID: p.systemID, base: p.base) }
    }

    func pan(viewDX: Double, viewDY: Double) {
        guard let ship = host?.scene.playerShip else { return }
        let z = zoom
        ship.position = ship.position + Vec2(-viewDX * z, viewDY * z)
        ship.velocity = Vec2()
        cameraPose = ship.position
        if paused {   // the scene isn't updating: move the camera directly
            host?.scene.camera?.position = CGPoint(x: ship.position.x, y: ship.position.y)
        }
    }

    func zoomBy(_ factor: Double) {
        zoom = min(8, max(0.2, zoom * factor))
    }

    private func rebuild() async {
        guard let app, let p = pending else { return }
        generation += 1
        let gen = generation
        status = .building
        let t0 = DispatchTime.now().uptimeNanoseconds
        let sameSystem = host != nil && systemID == p.systemID
        if let ship = host?.scene.playerShip { cameraPose = ship.position }

        EditorHD.shared.acquire(self)
        let result = await EditorGameFactory.build(
            collection: p.collection, base: p.base,
            flightTuning: FlightTuning(enhancements: app.settings.enhancements),
            systemID: p.systemID, shipID: nil,
            hd: EditorHD.inputs(app: app, base: p.base))
        guard gen == generation, !Task.isCancelled else { return }   // superseded
        // Let the loading state paint before main-actor scene construction.
        await Task.yield()
        guard gen == generation, !Task.isCancelled else { return }

        switch result {
        case .failure(let err):
            status = .failed(err.localizedDescription)   // keep showing the last good scene
        case .success(let build):
            guard let shipID = build.defaultStart?.shipID else {
                status = .failed("No ship available to host the preview."); return
            }
            let key = Self.playerKey(shipID: shipID, in: p.collection)

            if let host, playerKey == key, build.game.system(p.systemID) != nil {
                host.scene.editorAdoptGalaxy(build.galaxy)
                host.scene.editorReloadSystem(to: p.systemID)
                if let ship = host.scene.playerShip {
                    if sameSystem, let pose = cameraPose { ship.position = pose }
                    else { ship.position = Vec2() }
                    ship.velocity = Vec2()
                    host.scene.camera?.position = CGPoint(x: ship.position.x, y: ship.position.y)
                    cameraPose = ship.position
                }
                systemID = host.scene.editorSystemID
                lastBuild = build
                reusedScenes += 1
                applyAll()
                lastRebuildMillis = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
                status = .ready
                Log.scene.info("EditorPreviewModel: reloaded system \(p.systemID, privacy: .public) in place in \(self.lastRebuildMillis, format: .fixed(precision: 1), privacy: .public) ms")
                return
            }

            var opts = EditorHostOptions(systemID: p.systemID, shipID: shipID)
            opts.invulnerable = true
            opts.muted = true
            opts.hidePlayer = true
            opts.position = sameSystem ? (cameraPose ?? Vec2()) : Vec2()
            guard let newHost = GameHost.makeEditorHost(model: app, build: build, options: opts) else {
                status = .failed("Couldn't build system #\(p.systemID)."); return
            }
            host = newHost
            playerKey = key
            freshScenes += 1
            systemID = newHost.scene.editorSystemID
            lastBuild = build
            cameraPose = newHost.scene.playerShip?.position
            applyAll()
            startHoldTimer()
            lastRebuildMillis = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
            status = .ready
            Log.scene.info("EditorPreviewModel: rebuilt system \(p.systemID, privacy: .public) in \(self.lastRebuildMillis, format: .fixed(precision: 1), privacy: .public) ms")
        }
    }

    private static func playerKey(shipID: Int, in c: ResourceCollection) -> Int {
        var h = Hasher()
        h.combine(shipID)
        h.combine(c.resource(NovaType.ship, shipID)?.data)
        h.combine(c.resource(NovaType.shan, shipID)?.data)
        return h.finalize()
    }

    private func applyAll() {
        applyZoom(); applyTraffic(); applyPause()
    }

    private func applyZoom() {
        guard let app, let scene = host?.scene else { return }
        var s = app.settings
        s.cameraZoom = zoom
        s.showPlanetLabels = true
        s.mouseAiming = false
        scene.applyDisplaySettings(s)
    }

    private func applyTraffic() {
        guard let world = host?.scene.editorWorld else { return }
        if showTraffic {
            if world.spawner == nil { /* re-enabled on the next rebuild */ }
        } else {
            world.spawner = nil
            world.removeAllNPCs()
        }
    }

    private func applyPause() {
        host?.scene.isPaused = paused
    }

    /// Pin the camera ship: gravity wells or entry overspeed would drift it.
    private func startHoldTimer() {
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let ship = self?.host?.scene.playerShip else { return }
                ship.velocity = Vec2()
                ship.shield = ship.maxShield
                ship.armor = ship.maxArmor
            }
        }
    }
}


struct EditorLivePreviewView: View {
    @ObservedObject var model: EditorPreviewModel
    @EnvironmentObject private var app: AppModel
    var showsToolbar = true

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if let host = model.host {
                PreviewSKViewRepresentable(
                    scene: host.scene,
                    onPan: { model.pan(viewDX: $0, viewDY: $1) },
                    onZoom: { model.zoomBy($0) })
            }
            statusOverlay
            VStack(spacing: 0) {
                EditorRefreshStrip(active: model.status == .building && model.host != nil)
                Spacer(minLength: 0)
            }
            if showsToolbar { toolbar }
        }
        .clipped()
        .onAppear { model.bind(app) }
        .onDisappear { model.teardown() }
    }

    @ViewBuilder private var statusOverlay: some View {
        switch model.status {
        case .building where model.host == nil:
            EditorLoadingOverlay(label: "Starting preview\u{2026}")
        case .failed(let msg):
            VStack {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .padding(6).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                Spacer()
            }.padding(8).frame(maxHeight: .infinity, alignment: .top)
        case .idle where model.host == nil:
            EditorLoadingOverlay(label: "Starting preview\u{2026}")
        default:
            EmptyView()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $model.showTraffic) { Image(systemName: "airplane") }
                .toggleStyle(.button).help("NPC traffic")
            Toggle(isOn: $model.paused) { Image(systemName: "pause.fill") }
                .toggleStyle(.button).help("Pause")
            Button { model.resetCamera() } label: { Image(systemName: "scope") }
                .help("Centre on system origin")
            Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
            Slider(value: Binding(get: { log2(model.zoom) }, set: { model.zoom = pow(2, $0) }),
                   in: -2...3).frame(width: 90)
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if model.status == .building { ProgressView().controlSize(.mini) }
            if model.lastRebuildMillis > 0 {
                Text(String(format: "%.0f ms", model.lastRebuildMillis))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.borderless)
        .tint(novaAmber)
        .controlSize(.small)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.black.opacity(0.65))
        .foregroundStyle(novaAmber)
    }
}


final class EditorPreviewSKView: SKView {
    var onPan: (Double, Double) -> Void = { _, _ in }
    var onZoom: (Double) -> Void = { _ in }

    override var acceptsFirstResponder: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) { onPan(Double(event.deltaX), Double(event.deltaY)) }
    override func rightMouseDragged(with event: NSEvent) { onPan(Double(event.deltaX), Double(event.deltaY)) }
    override func otherMouseDragged(with event: NSEvent) { onPan(Double(event.deltaX), Double(event.deltaY)) }
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            onZoom(exp(-Double(event.scrollingDeltaY) * 0.02))
        } else {
            onPan(Double(event.scrollingDeltaX), -Double(event.scrollingDeltaY))
        }
    }
    override func magnify(with event: NSEvent) { onZoom(1 / (1 + Double(event.magnification))) }
}

private struct PreviewSKViewRepresentable: NSViewRepresentable {
    let scene: SKScene
    var onPan: (Double, Double) -> Void
    var onZoom: (Double) -> Void

    func makeNSView(context: Context) -> EditorPreviewSKView {
        let v = EditorPreviewSKView()
        v.ignoresSiblingOrder = true
        v.preferredFramesPerSecond = 60
        v.onPan = onPan; v.onZoom = onZoom
        v.presentScene(scene)
        return v
    }

    func updateNSView(_ v: EditorPreviewSKView, context: Context) {
        v.onPan = onPan; v.onZoom = onZoom
        if v.scene !== scene { v.presentScene(scene) }   // same view, new scene: no flash
    }

    static func dismantleNSView(_ v: EditorPreviewSKView, coordinator: ()) {
        v.presentScene(nil)
    }
}
#endif

import SwiftUI
import GameController
import CoreText
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory

/// Systems never visited, linked or charted aren't drawn. Chrome is DITL #2000 on PICT #8509.
struct GalaxyMapView: View {
    @ObservedObject var nav: NavigationModel
    @ObservedObject var pilot: PilotStore
    var onJump: () -> Void
    var onClose: () -> Void
    var fullscreen: Bool = false

    var playerMarkers: [Int: [PlayerMapMarker]] = [:]

    struct PlayerMapMarker: Equatable {
        let id: String
        let name: String
    }

    /// Hypergate destination picker: tapping calls `onSelect(destGateSpobID, destSystemID)` instead of plotting.
    struct GateSelection {
        let originSystem: Int
        let destinations: [(gateSpobID: Int, systemID: Int)]
        let onSelect: (Int, Int) -> Void
    }
    var gateSelection: GateSelection?

    struct DestinationPreview {
        let systemID: Int
        let label: String
    }
    var destinationPreview: DestinationPreview?
    /// In-flight mini map (`Ui_DrawSystemRouteMap` 0x004a99f0): no chrome, no input.
    var miniMap: Bool = false
    /// Map units per pixel (0x005759e0).
    var miniMapUnitsPerPixel: Double = 0.5625

    @State private var zoom: CGFloat = GalaxyMapView.defaultZoom
    @State private var pan: CGSize = .zero
    @State private var dragLast: CGSize = .zero
    @State private var pinchStartZoom: CGFloat?
    @State private var govtPalette: GovernmentPalette?
    @State private var graphics: SpaceportGraphics?
    @State private var showingFinder = false
    /// STR# 150 #56/#57 (UI-18). Off by default, as the original's prefs reset (0x004c7400).
    @AppStorage("com.novaswift.map.showBorders") private var showBorders = false
    @State private var overlayCache = PoliticalOverlayCache()
    @State private var nebulae: [MapNebula] = []

    @State private var missionDestinations: [(systemID: Int, names: [String])] = []
    // Systems hidden by `sÿst.Visibility` are in `nav.hiddenSystems`: neither drawn nor routable.

    /// Seven zoom-level PICTs, smallest first; `image` is the largest.
    private struct MapNebula { let id, x, y, w, h: Int; let image: CGImage; let variants: [CGImage?] }
    /// ActiveOn holds and explored (flags +8, +9).
    @State private var drawnNebulae: Set<Int> = []
    /// cicn 15000 mission target (upper-left), 15001 previewed destination (upper-right).
    @State private var markerIcons: [Int: CGImage] = [:]

    @State private var gateLinks: [GateLink] = []

    private struct GateLink { let a, b: Int; let wormhole: Bool }

    static let defaultZoom: CGFloat = 2.4
    private var minZoom: CGFloat { fullscreen ? 0.5 : Self.classicMinZoom }   // whole galaxy (~945 units wide) in view
    private var maxZoom: CGFloat { fullscreen ? 16 : Self.classicMaxZoom }    // a linked neighbor fills most of the screen
    /// Original zoom is map units per pixel, 0.5...2.0 (0x00575a00 / 0x00575a08), start 0.5625 (0x005759d8); − ×4/3, + ×0.75.
    /// Here zoom is points per unit.
    static let classicMinZoom: CGFloat = 0.5
    static let classicMaxZoom: CGFloat = 2.0
    static let classicDefaultZoom: CGFloat = 1 / 0.5625
    static let classicHitRadius: CGFloat = 10

    @Environment(\.novaTheme) private var theme
    private let amber = Color(red: 1.0, green: 0.7, blue: 0.28)
    private let routeGreen = Color(red: 0.3, green: 0.95, blue: 0.4)
    private let routeWarn = Color(red: 1.0, green: 0.4, blue: 0.32)
    private let adjacentGrey = Color(white: 0.42)
    private let gateHyper = Color(red: 0.3, green: 0.85, blue: 0.95).opacity(0.85)     // hypergate link
    private let gateWormhole = Color(red: 0.78, green: 0.45, blue: 1.0).opacity(0.85)  // wormhole link
    private let gateRouteBlue = Color(red: 0.25, green: 0.62, blue: 1.0)

    var body: some View {
        if miniMap {
            GeometryReader { _ in
                Canvas { ctx, size in drawMap(ctx: &ctx, size: size, blinkOn: true) }
            }
            .background(Color.black)
            // cölr FloatingMap (0x00735658).
            .overlay(Rectangle().strokeBorder(theme.floatingMap, lineWidth: 1))
            .onAppear {
                zoom = CGFloat(1 / miniMapUnitsPerPixel)
                rebuildMissionDestinations()
            }
            .onChange(of: miniMapUnitsPerPixel) { _, v in zoom = CGFloat(1 / v) }
        } else {
            mapBody
        }
    }

    private var mapBody: some View {
        ZStack {
            Color.black.opacity(0.94).ignoresSafeArea()

            if fullscreen {
                fullscreenChrome
            } else if let graphics, let frame = graphics.pict(Self.frameID) {
                authenticChrome(frame: frame)
            } else {
                mapCanvas
                legacyChrome
            }
        }
        .novaResponsive()
        .onAppear {
            if !fullscreen, zoom == Self.defaultZoom { zoom = Self.classicDefaultZoom }
            rebuildGovtColors()
            let g = graphics ?? nav.game.map { SpaceportGraphics(game: $0) }
            if graphics == nil { graphics = g }
            rebuildNebulae(using: g)
            rebuildGateLinks()
            rebuildMissionDestinations()
            if let preview = destinationPreview, let sys = nav.system(preview.systemID) {
                centerOn(sys)
            }
        }
        .cursorCancel(onClose)
        .sheet(isPresented: $showingFinder) {
            SystemFinderView(nav: nav, pilot: pilot) { system in centerOn(system) }
                .cursorHost()
        }
    }

    private var mapCanvas: some View {
        GeometryReader { geo in
            TimelineView(.periodic(from: .now, by: 0.4)) { timeline in
                let blinkOn = Int(timeline.date.timeIntervalSinceReferenceDate / 0.4) % 2 == 0
                Canvas { ctx, size in
                    drawMap(ctx: &ctx, size: size, blinkOn: blinkOn)
                }
            }
            .contentShape(Rectangle())
            // Controller: Ⓐ picks (no drag-plot), right stick pans, triggers zoom; left stick stays the cursor.
            .cursorClickable(drags: false, at: { location in
                handleTap(at: location, viewSize: geo.size)
            })
            .cursorPannable { delta in
                pan.width -= delta.dx
                pan.height -= delta.dy
            }
            .task(id: "map-controller-zoom") { await pollControllerZoom() }
            #if !os(tvOS)
            .gesture(
                DragGesture()
                    .onChanged { g in
                        pan.width += g.translation.width - dragLast.width
                        pan.height += g.translation.height - dragLast.height
                        dragLast = g.translation
                    }
                    .onEnded { _ in dragLast = .zero }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        let base = pinchStartZoom ?? zoom
                        pinchStartZoom = base
                        setZoom(base * value)
                    }
                    .onEnded { _ in pinchStartZoom = nil },
                including: fullscreen ? .all : .none   // the original zooms with its − / + buttons only
            )
            .onTapGesture { location in
                handleTap(at: location, viewSize: geo.size)
            }
            #endif
        }
    }

    private func pollControllerZoom() async {
        while !Task.isCancelled {
            if let padDevice = GCController.active?.extendedGamepad,
               !CursorTargets.shared.suppressed, CursorTargets.shared.suspensions.isEmpty {
                let zoomIn = Double(padDevice.rightTrigger.value)
                let zoomOut = Double(padDevice.leftTrigger.value)
                if zoomIn > 0.1 || zoomOut > 0.1 {
                    setZoom(zoom * (1 + (zoomIn - zoomOut) * 0.03))
                }
            }
            try? await Task.sleep(nanoseconds: 33_000_000)
        }
    }

    private func rebuildGovtColors() {
        guard let game = nav.game else { return }
        govtPalette = GovernmentPalette(game: game)
    }

    private func rebuildNebulae(using graphics: SpaceportGraphics?) {
        guard nebulae.isEmpty, let game = nav.game, let graphics else { return }
        nebulae = game.nebulae().compactMap { neb in
            let baseID = game.nebulaImageID(index: neb.id - 128)
            guard let image = graphics.pict(baseID) ?? graphics.pict(baseID - 1) ?? graphics.pict(baseID - 2) else {
                Log.spaceport.error("Galaxy map: no PICT for nebula \(neb.id, privacy: .public) (\(neb.name, privacy: .public)) — tried \(baseID, privacy: .public)/-1/-2")
                return nil
            }
            let base = 9500 + 7 * (neb.id - 128)
            return MapNebula(id: neb.id, x: neb.x, y: neb.y, w: neb.width, h: neb.height, image: image,
                             variants: (0..<7).map { graphics.pict(base + $0) })
        }
    }

    /// Wormholes with all links −1 (random) draw nothing.
    private func rebuildGateLinks() {
        guard gateLinks.isEmpty, let game = nav.game else { return }
        let systems = nav.systems()
        var spobSystem: [Int: Int] = [:]
        for s in systems { for sp in s.spobs { spobSystem[sp] = s.id } }
        var seen = Set<Int>()
        var links: [GateLink] = []
        for s in systems {
            for sp in s.spobs {
                guard let gate = game.spob(sp), gate.isGate else { continue }
                for target in gate.hyperLinks {
                    guard let other = spobSystem[target], other != s.id else { continue }
                    let key = min(s.id, other) * 100_000 + max(s.id, other)
                    if seen.insert(key).inserted {
                        links.append(GateLink(a: s.id, b: other, wormhole: gate.isWormhole))
                    }
                }
            }
        }
        gateLinks = links
    }

    private func rebuildMissionDestinations() {
        guard let game = nav.game else { return }
        let engine = StoryEngine(game: game, player: pilot.state)
        var dests = engine.missionDestinations()
        if let preview = destinationPreview {
            if let i = dests.firstIndex(where: { $0.systemID == preview.systemID }) {
                dests[i].names.append(preview.label)
            } else {
                dests.append((systemID: preview.systemID, names: [preview.label]))
                dests.sort { $0.systemID < $1.systemID }
            }
        }
        missionDestinations = dests
        // Pushed into the nav model so course plotting skips story-hidden systems too.
        nav.hiddenSystems = engine.hiddenSystemIDs()
        drawnNebulae = engine.exploredActiveNebulaIDs()
        loadMarkerIcons(game)
    }

    /// `Resource_LoadCicn` 0x004a8100; read from player data, never bundled.
    private func loadMarkerIcons(_ game: NovaGame) {
        guard markerIcons.isEmpty else { return }
        for id in [15000, 15001] {
            if let r = game.resources.resource(NovaType.cicn, id),
               let sheet = try? CICN.decode(r.data), let cg = sheet.makeCGImage() {
                markerIcons[id] = cg
            }
        }
    }

    /// `gövt.mapColor` for territory, not the relationship dots; per-faction hue if black.
    private func govtMapColor(_ government: Int, game: NovaGame) -> Color {
        govtPalette?.color(for: government) ?? GovernmentPalette.independent
    }

    private let relFriendly    = Color(red: 0.35, green: 0.62, blue: 1.0)   // blue
    private let relNeutral     = Color(red: 0.95, green: 0.85, blue: 0.32)  // yellow
    private let relEnemy       = Color(red: 0.95, green: 0.3, blue: 0.25)   // red
    private let relPirate      = Color(white: 0.42)                         // dark grey
    private let relUninhabited = Color(white: 0.72)                         // light grey

    /// Dot colour is the player's standing with the government, not the government's own colour.
    private func relationColor(for s: SystRes, game: NovaGame) -> Color {
        let gov = s.government
        guard gov >= 0, let g = game.govt(gov) else { return relUninhabited }
        if g.alwaysAttacksPlayer || g.xenophobic { return relPirate }
        // Reputation is per system (EC-02).
        let standing = pilot.state.reputation(atSystem: s.id)
        if standing < 0 { return relEnemy }
        if standing > 0 || g.neverAttacksPlayer { return relFriendly }
        return relNeutral
    }

    /// Classic ring colour (`Stellar_ComputeStellarDisplayColor` 0x00466260): unvisited dark grey, no usable port light grey, any dominated green,
    /// any landable blue, else orange (reputation >= 0) or red. No yellow.
    private func originalMarkerColor(for s: SystRes, game: NovaGame, visited: Bool) -> Color {
        guard visited else { return Color(white: 0.25) }
        let usable = s.spobs.compactMap(game.spob).filter {
            !$0.isGate && !$0.isUninhabited && !pilot.state.isStellarDestroyed($0.id)
        }
        guard !usable.isEmpty else { return Color(white: 0.75) }
        let rep = pilot.state.legalStatusReputation(inSystem: s.id, game: game)
        var dominated = 0, landable = 0, friendly = 0, hostile = 0
        for spob in usable {
            if pilot.state.hasDominated(spob.id) { dominated += 1; continue }
            let alwaysLand = RankPrivilege.alwaysLands(at: spob.government, state: pilot.state, game: game)
            let forbidden = spob.minStatus == 32767 || (rep < spob.minStatus && spob.minStatus > -32767)
            if !alwaysLand && forbidden {
                if rep < 0 { hostile += 1 } else { friendly += 1 }
            } else {
                landable += 1
            }
        }
        if dominated > 0 { return Color(red: 0.2, green: 0.85, blue: 0.3) }
        if landable > 0 { return Color(red: 0, green: 0, blue: 1) }
        if friendly > 0 { return Color(red: 1, green: 0.4, blue: 0) }
        if hostile > 0 { return Color(red: 1, green: 0, blue: 0) }
        return Color(white: 0.75)
    }


    private func drawMap(ctx: inout GraphicsContext, size: CGSize, blinkOn: Bool) {
        let systems = nav.systems().filter { !nav.hiddenSystems.contains($0.id) }
        guard let cur = nav.current, let game = nav.game else { return }
        var byID: [Int: SystRes] = [:]
        for s in systems { byID[s.id] = s }

        // The mini map selects the armed link's system (0x004a9b30).
        let selectedID: Int? = miniMap ? (nav.jumpArmed ? nav.route.first : nil) : nav.selectedSystemID

        let explored = pilot.state.exploredSystems
        let charted = pilot.chartedSystems
        let adjacent = nav.adjacentToKnown(explored: explored, charted: charted)
        var visibility: [Int: SystemVisibility] = [:]
        for s in systems {
            visibility[s.id] = nav.visibility(of: s.id, explored: explored, adjacent: adjacent, charted: charted)
        }

        let center = CGPoint(x: size.width / 2 + pan.width,
                             y: size.height / 2 + pan.height)
        func plot(_ x: Int, _ y: Int) -> CGPoint {
            CGPoint(x: center.x + CGFloat(x - cur.x) * zoom,
                    y: center.y + CGFloat(y - cur.y) * zoom)
        }
        let visibleRect = CGRect(origin: .zero, size: size).insetBy(dx: -60, dy: -60)

        // Territory is derived from `syst.government`, only for known systems so adjacency never leaks allegiance.
        if showBorders && !fullscreen && !miniMap {
            drawClassicPoliticalOverlay(ctx: &ctx, size: size, systems: systems, visibility: visibility,
                                        plot: plot, game: game)
        } else if showBorders && fullscreen {
            var tctx = ctx
            tctx.blendMode = .plusLighter
            let glowR = min(max(30 * zoom, 16), 320)
            let glowRect = visibleRect.insetBy(dx: -glowR, dy: -glowR)
            // Government colours are low red/green, so additive overlap deepens rather than whitens.
            func glowShading(_ col: Color, at center: CGPoint) -> GraphicsContext.Shading {
                .radialGradient(Gradient(stops: [
                    .init(color: col.opacity(0.36), location: 0.0),
                    .init(color: col.opacity(0.30), location: 0.42),
                    .init(color: col.opacity(0.14), location: 0.74),
                    .init(color: .clear, location: 1.0),
                ]), center: center, startRadius: 0, endRadius: glowR)
            }
            for s in systems {
                let vis = visibility[s.id] ?? .unknown
                guard vis == .explored || vis == .chartered, s.government >= 0 else { continue }
                let p = plot(s.x, s.y)
                guard glowRect.contains(p) else { continue }
                let col = govtMapColor(s.government, game: game)
                tctx.fill(Path(ellipseIn: CGRect(x: p.x - glowR, y: p.y - glowR, width: glowR * 2, height: glowR * 2)),
                          with: glowShading(col, at: p))
            }
        }

        if !nebulae.isEmpty, !miniMap {
            if fullscreen {
                var nctx = ctx
                nctx.opacity = 0.5
                for neb in nebulae {
                    let tl = plot(neb.x, neb.y)
                    let rect = CGRect(x: tl.x, y: tl.y, width: CGFloat(neb.w) * zoom, height: CGFloat(neb.h) * zoom)
                    guard rect.intersects(visibleRect) else { continue }
                    nctx.draw(nctx.resolve(Image(decorative: neb.image, scale: 1)), in: rect)
                }
            } else {
                // Classic (0x004a51f0): active, explored nebulae only; smallest PICT at least destination-sized; transfer mode 0x25 (addMax).
                var nctx = ctx
                nctx.blendMode = .lighten
                for neb in nebulae where drawnNebulae.contains(neb.id) {
                    let tl = plot(neb.x, neb.y)
                    let rect = CGRect(x: tl.x.rounded(), y: tl.y.rounded(),
                                      width: (CGFloat(neb.w) * zoom).rounded(), height: (CGFloat(neb.h) * zoom).rounded())
                    guard rect.intersects(CGRect(origin: .zero, size: size)) else { continue }
                    var pick: CGImage?
                    for v in neb.variants.compactMap({ $0 }) {
                        pick = v
                        if rect.width <= CGFloat(v.width) || rect.height <= CGFloat(v.height) { break }
                    }
                    guard let image = pick ?? Optional(neb.image) else { continue }
                    nctx.draw(nctx.resolve(Image(decorative: image, scale: 1)), in: rect)
                }
            }
        }

        // Links radiate only from visited or charted systems (UI-18).
        func visited(_ id: Int) -> Bool {
            let v = visibility[id] ?? .unknown
            return v == .explored || v == .chartered
        }
        var links = Path()
        var currentLinks = Path()
        for s in systems {
            guard visibility[s.id] != .unknown else { continue }
            let a = plot(s.x, s.y)
            // `systemNeighbors`, not `s.links`, so links declared only by the far end draw.
            for link in game.systemNeighbors(s.id) {
                guard let n = byID[link], link > s.id, visibility[link] != .unknown,
                      visited(s.id) || visited(link) else { continue }
                let b = plot(n.x, n.y)
                guard visibleRect.contains(a) || visibleRect.contains(b) else { continue }
                if s.id == nav.currentSystemID || link == nav.currentSystemID {
                    currentLinks.move(to: a); currentLinks.addLine(to: b)
                } else {
                    links.move(to: a); links.addLine(to: b)
                }
            }
        }
        let canJumpNow = nav.availableJumps >= 1
        if fullscreen {
            ctx.stroke(links, with: .color(.white.opacity(0.16)), lineWidth: 1)
            ctx.stroke(currentLinks, with: .color((canJumpNow ? routeGreen : routeWarn).opacity(0.6)), lineWidth: 1.3)
        } else {
            // Classic (0x004a8100): links 0x00733b62 (20000), 0x00733b68 (4000) in gate mode, armed link 0x00733b38 (0, 0x9900, 0).
            let linkGrey = Color(white: gateSelection != nil ? 4000.0 / 65535 : 20000.0 / 65535)
            ctx.stroke(links, with: .color(linkGrey), lineWidth: 1)
            ctx.stroke(currentLinks, with: .color(linkGrey), lineWidth: 1)
            if nav.jumpArmed, let head = nav.route.first, let h = byID[head] {
                var armed = Path(); armed.move(to: plot(cur.x, cur.y)); armed.addLine(to: plot(h.x, h.y))
                ctx.stroke(armed, with: .color(Color(red: 0, green: 0x99 / 255.0, blue: 0)), lineWidth: 1)
            }
        }

        // The original draws gate links only in the gate picker.
        for gl in gateLinks where fullscreen {
            guard let a = byID[gl.a], let b = byID[gl.b],
                  visibility[gl.a] != .unknown, visibility[gl.b] != .unknown else { continue }
            let pa = plot(a.x, a.y), pb = plot(b.x, b.y)
            guard visibleRect.contains(pa) || visibleRect.contains(pb) else { continue }
            var path = Path(); path.move(to: pa); path.addLine(to: pb)
            ctx.stroke(path, with: .color(gl.wormhole ? gateWormhole : gateHyper),
                       style: StrokeStyle(lineWidth: 1.3, dash: [2.5, 3]))
        }

        // Gate destinations ignore fog of war.
        if let gs = gateSelection, let origin = byID[gs.originSystem], !fullscreen {
            // Classic: 8 px barbs at ±45°, 3 px white selected, else 2 px cyan (0x004a8100).
            let pa = plot(origin.x, origin.y)
            for dest in gs.destinations {
                guard let d = byID[dest.systemID] else { continue }
                let pb = plot(d.x, d.y)
                let selected = dest.systemID == selectedID
                var line = Path(); line.move(to: pa); line.addLine(to: pb)
                let angle = atan2(pb.y - pa.y, pb.x - pa.x)
                for barb in [angle + .pi * 3 / 4, angle - .pi * 3 / 4] {
                    line.move(to: pb)
                    line.addLine(to: CGPoint(x: pb.x + 8 * cos(barb), y: pb.y + 8 * sin(barb)))
                }
                ctx.stroke(line, with: .color(selected ? .white : .cyan), lineWidth: selected ? 3 : 2)
            }
        } else if let gs = gateSelection, let origin = byID[gs.originSystem] {
            let pa = plot(origin.x, origin.y)
            for dest in gs.destinations {
                guard let d = byID[dest.systemID] else { continue }
                let pb = plot(d.x, d.y)
                var line = Path(); line.move(to: pa); line.addLine(to: pb)
                ctx.stroke(line, with: .color(gateRouteBlue), lineWidth: 3)
                let ring = Path(ellipseIn: CGRect(x: pb.x - 7, y: pb.y - 7, width: 14, height: 14))
                ctx.stroke(ring, with: .color(gateRouteBlue), lineWidth: 2)
            }
        }

        if !nav.route.isEmpty, !fullscreen, gateSelection == nil {
            // Classic: solid 2 px in 0x00733b32, hidden in gate mode.
            var path = Path()
            path.move(to: plot(cur.x, cur.y))
            for hop in nav.route { guard let s = byID[hop] else { break }; path.addLine(to: plot(s.x, s.y)) }
            ctx.stroke(path, with: .color(Color(red: 0, green: 1, blue: 0)), lineWidth: 2)
        } else if !nav.route.isEmpty, fullscreen {
            let greenHops = min(nav.availableJumps, nav.route.count)
            var from = plot(cur.x, cur.y)
            for (i, hop) in nav.route.enumerated() {
                guard let s = byID[hop] else { break }
                let to = plot(s.x, s.y)
                var seg = Path()
                seg.move(to: from); seg.addLine(to: to)
                let color = i < greenHops ? routeGreen : routeWarn
                ctx.stroke(seg, with: .color(color.opacity(0.9)),
                           style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                from = to
            }
        }

        let neighborIDs = Set(game.systemNeighbors(cur.id))
        // Names show while units-per-pixel <= 1.1 (0x00575a10), plus the selected system (0x004a8100).
        let showLabels = fullscreen ? zoom >= 1.1 : zoom >= 1 / 1.1
        let missionIDs = Set(missionDestinations.map(\.systemID))
        // Canvas is already scaled by `novaFrameScale`; don't apply a viewport factor again.
        let labelSize: CGFloat = 11

        for s in systems {
            let vis = visibility[s.id] ?? .unknown
            // Classic marks mission targets even through fog (0x004a8100).
            guard vis != .unknown || (!fullscreen && missionIDs.contains(s.id)) else { continue }
            let p = plot(s.x, s.y)
            guard visibleRect.contains(p) else { continue }
            let isCurrent = s.id == nav.currentSystemID
            let isDestination = s.id == nav.destinationID
            let hopIndex = nav.route.firstIndex(of: s.id)
            let onRoute = hopIndex != nil
            let isKnownDetail = vis == .explored || vis == .chartered
            let hopAffordable = hopIndex.map { $0 < nav.availableJumps } ?? true

            if !fullscreen {
                // Classic (0x004a8100): black disc, 0x00466260 ring 8 px/1 px pen, or 12 px/2 px past 0.5 units per pixel.
                let zoomedIn = 1 / zoom <= 0.5
                let half: CGFloat = zoomedIn ? 6 : 4
                let pen: CGFloat = zoomedIn ? 2 : 1
                let disc = CGRect(x: p.x - half, y: p.y - half, width: half * 2, height: half * 2)
                ctx.fill(Path(ellipseIn: disc), with: .color(.black))
                ctx.stroke(Path(ellipseIn: disc.insetBy(dx: pen / 2, dy: pen / 2)),
                           with: .color(originalMarkerColor(for: s, game: game, visited: isKnownDetail)), lineWidth: pen)
                if isCurrent {
                    let d: CGFloat = zoomedIn ? 3 : 2
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - d, y: p.y - d, width: d * 2, height: d * 2)), with: .color(.cyan))
                }
                if !miniMap, s.id == selectedID {
                    // Eight 3 px strokes 1 px in from the corners of the point inset by -6 (-8), 0x00733b32 (0x004a51f0).
                    let h: CGFloat = zoomedIn ? 8 : 6
                    let l = p.x - h, r = p.x + h, t = p.y - h, b = p.y + h
                    var br = Path()
                    for (x0, x1, y) in [(l + 1, l + 4, t + 0.5), (l + 1, l + 4, b + 0.5), (r - 1, r - 4, t + 0.5), (r - 1, r - 4, b + 0.5)] {
                        br.move(to: CGPoint(x: x0, y: y)); br.addLine(to: CGPoint(x: x1, y: y))
                    }
                    for (x, y0, y1) in [(l + 0.5, t + 1, t + 4), (l + 0.5, b - 1, b - 4), (r + 0.5, t + 1, t + 4), (r + 0.5, b - 1, b - 4)] {
                        br.move(to: CGPoint(x: x, y: y0)); br.addLine(to: CGPoint(x: x, y: y1))
                    }
                    ctx.stroke(br, with: .color(Color(red: 0, green: 1, blue: 0)), lineWidth: 1)
                }
                // Geneva 9, pen at baseline (x + 7, y + 4).
                if isKnownDetail, showLabels || s.id == selectedID {
                    let t = ctx.resolve(Text(s.displayName).font(.custom(NovaFontRole.hud.family, size: 9))
                                            .foregroundStyle(Color.white))
                    let sz = t.measure(in: CGSize(width: 400, height: 40))
                    let base = t.firstBaseline(in: sz)
                    ctx.draw(t, at: CGPoint(x: p.x + 7, y: p.y + 4 - base), anchor: .topLeading)
                }
                continue
            }
            let markColor: Color = isCurrent ? amber
                : onRoute ? (hopAffordable ? routeGreen : routeWarn)
                : isKnownDetail ? relationColor(for: s, game: game)
                : adjacentGrey
            let r: CGFloat = isCurrent || isDestination ? 5 : 4
            let ring = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            ctx.fill(ring, with: .color(isCurrent ? amber : Color(white: 0.03)))
            ctx.stroke(ring, with: .color(markColor), lineWidth: 1.4)

            if isDestination {
                let ringColor = nav.route.count <= nav.availableJumps ? routeGreen : routeWarn
                let ring = Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
                ctx.stroke(ring, with: .color(ringColor), lineWidth: 1.2)
            }

            if s.id == selectedID, !isCurrent, !isDestination {
                let ring = Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
                ctx.stroke(ring, with: .color(.white.opacity(0.8)), lineWidth: 1)
            }

            if isCurrent && blinkOn {
                ctx.stroke(crosshair(at: p, arm: 9, gap: 5), with: .color(amber), lineWidth: 1.3)
            }

            // No label for unvisited systems, so adjacency leaks no names (UI-18).
            if isKnownDetail, showLabels || isCurrent || isDestination || s.id == selectedID {
                let name = s.displayName
                let color: Color = isCurrent ? amber
                    : onRoute ? (hopAffordable ? routeGreen : routeWarn)
                    : isKnownDetail ? (neighborIDs.contains(s.id) ? .white.opacity(0.9) : .white.opacity(0.7))
                    : .white.opacity(0.4)
                let weight: Font.Weight = isCurrent || isDestination ? .bold : .regular
                ctx.draw(
                    Text(name).font(.custom(NovaFontRole.hud.family, size: labelSize).weight(weight))
                        .foregroundStyle(color),
                    at: CGPoint(x: p.x + r + 5, y: p.y), anchor: .leading
                )
            }
        }

        let bob: CGFloat = blinkOn ? 0 : 3
        let previewID = destinationPreview?.systemID
        for dest in missionDestinations {
            guard let s = byID[dest.systemID] else { continue }
            let p = plot(s.x, s.y)
            guard visibleRect.contains(p) else { continue }
            if fullscreen {
                drawMissionArrow(ctx: &ctx, at: p, bob: bob)
                drawMissionLabel(ctx: &ctx, at: p, names: dest.names)
            } else if dest.systemID == previewID, let icon = markerIcons[15001] {
                // cicn 15001, 16 px up and right.
                ctx.draw(Image(decorative: icon, scale: 1), in: CGRect(x: p.x, y: p.y - 16, width: 16, height: 16))
            } else if let icon = markerIcons[15000] {
                // cicn 15000, 16 px up and left.
                ctx.draw(Image(decorative: icon, scale: 1), in: CGRect(x: p.x - 16, y: p.y - 16, width: 16, height: 16))
            } else {
                drawMissionArrow(ctx: &ctx, at: p, bob: 0)
            }
        }

        for (sysID, players) in playerMarkers {
            guard let s = byID[sysID] else { continue }
            let p = plot(s.x, s.y)
            guard visibleRect.contains(p) else { continue }
            drawPlayerMarkers(ctx: &ctx, at: p, players: players)
        }
    }

    private func drawMissionArrow(ctx: inout GraphicsContext, at p: CGPoint, bob: CGFloat) {
        let tip = CGPoint(x: p.x - 3, y: p.y - 6 + bob)
        let base = CGPoint(x: tip.x - 7, y: tip.y - 9)
        let dx = base.x - tip.x, dy = base.y - tip.y
        let len = max(hypot(dx, dy), 0.001)
        let nx = -dy / len, ny = dx / len          // unit normal to the axis
        let hw: CGFloat = 4.6                       // half-width at the base
        let b1 = CGPoint(x: base.x + nx * hw, y: base.y + ny * hw)
        let b2 = CGPoint(x: base.x - nx * hw, y: base.y - ny * hw)

        var tri = Path()
        tri.move(to: tip)
        tri.addLine(to: b1)
        tri.addLine(to: b2)
        tri.closeSubpath()

        ctx.stroke(tri, with: .color(.black.opacity(0.55)), lineWidth: 1.8)
        ctx.fill(tri, with: .linearGradient(
            Gradient(colors: [Color(red: 1.0, green: 0.72, blue: 0.16),
                              Color(red: 0.86, green: 0.13, blue: 0.05)]),
            startPoint: tip, endPoint: base))
    }

    private func drawMissionLabel(ctx: inout GraphicsContext, at p: CGPoint, names: [String]) {
        guard !names.isEmpty else { return }
        let text = names.joined(separator: ", ")
        ctx.draw(
            Text(text).font(.custom(NovaFontRole.hud.family, size: 9).weight(.semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.16)),
            at: CGPoint(x: p.x - 10, y: p.y - 22), anchor: .bottomLeading
        )
    }

    private func drawPlayerMarkers(ctx: inout GraphicsContext, at p: CGPoint,
                                   players: [PlayerMapMarker]) {
        let dotR: CGFloat = 3
        let rowH: CGFloat = 12
        let baseY = p.y - 10   // clear of the dot itself and the mission arrow's tip
        for (i, player) in players.enumerated() {
            let cy = baseY - CGFloat(players.count - 1 - i) * rowH
            let cx = p.x
            let color = Self.playerColor(for: player.id)

            let dot = Path(ellipseIn: CGRect(x: cx - dotR, y: cy - dotR,
                                             width: dotR * 2, height: dotR * 2))
            ctx.stroke(dot, with: .color(.black.opacity(0.7)), lineWidth: 1.5)
            ctx.fill(dot, with: .color(color))

            var label = ctx.resolve(Text(player.name).font(.system(size: 9, weight: .bold)))
            let tx = cx + dotR + 4
            label.shading = .color(.black.opacity(0.75))
            ctx.draw(label, at: CGPoint(x: tx + 0.7, y: cy + 0.7), anchor: .leading)
            label.shading = .color(color)
            ctx.draw(label, at: CGPoint(x: tx, y: cy), anchor: .leading)
        }
    }

    static func playerColor(for id: String) -> Color {
        let palette: [Color] = [.cyan, .green, .yellow, .pink, .mint, .purple, .teal, .blue]
        var hash = 5381
        for byte in id.utf8 { hash = (hash &* 33) &+ Int(byte) }
        return palette[Int(hash.magnitude % UInt(palette.count))]   // abs(Int.min) traps
    }

    private func crosshair(at p: CGPoint, arm: CGFloat, gap: CGFloat) -> Path {
        var path = Path()
        for sx in [CGFloat(-1), 1] {
            for sy in [CGFloat(-1), 1] {
                let corner = CGPoint(x: p.x + sx * (gap + arm), y: p.y + sy * (gap + arm))
                path.move(to: CGPoint(x: corner.x - sx * arm * 0.7, y: corner.y))
                path.addLine(to: corner)
                path.addLine(to: CGPoint(x: corner.x, y: corner.y - sy * arm * 0.7))
            }
        }
        return path
    }


    private func handleTap(at location: CGPoint, viewSize: CGSize) {
        guard let cur = nav.current else { return }
        let center = CGPoint(x: viewSize.width / 2 + pan.width,
                             y: viewSize.height / 2 + pan.height)

        if let gs = gateSelection {
            var pick: (gate: Int, sys: Int, dist: CGFloat)?
            for dest in gs.destinations {
                guard let s = nav.game?.system(dest.systemID) else { continue }
                let p = CGPoint(x: center.x + CGFloat(s.x - cur.x) * zoom,
                                y: center.y + CGFloat(s.y - cur.y) * zoom)
                let d = hypot(p.x - location.x, p.y - location.y)
                if fullscreen {
                    if d < (pick?.dist ?? 24) { pick = (dest.gateSpobID, dest.systemID, d) }
                } else if pick == nil, abs(p.x - location.x) <= Self.classicHitRadius,
                          abs(p.y - location.y) <= Self.classicHitRadius {
                    pick = (dest.gateSpobID, dest.systemID, d)
                }
            }
            if let pick { gs.onSelect(pick.gate, pick.sys) }
            return
        }

        let explored = pilot.state.exploredSystems
        let charted = pilot.chartedSystems
        let adjacent = nav.adjacentToKnown(explored: explored, charted: charted)
        let missionSystems = Set(missionDestinations.map(\.systemID))
        var best: (id: Int, dist: CGFloat)?
        // Classic (0x004a3aa0): unlatched systems are clickable if linked from the current system, or the route tail with Shift.
        // Touch has no Shift, so both count.
        let reachBase = (Self.isShiftHeld && !nav.route.isEmpty) ? (nav.route.last ?? cur.id) : cur.id
        var reachable = Set(nav.game?.systemNeighbors(reachBase) ?? [])
        if Self.touchExtendsRoute, !Self.isShiftHeld, let tail = nav.route.last {
            reachable.formUnion(nav.game?.systemNeighbors(tail) ?? [])
        }
        for s in nav.systems() {
            guard !nav.hiddenSystems.contains(s.id) else { continue }
            // Only latched systems, mission targets and the selection are clickable (UI-05).
            guard nav.visibility(of: s.id, explored: explored, adjacent: adjacent, charted: charted) != .unknown
                    || missionSystems.contains(s.id) || s.id == nav.selectedSystemID
                    || (!fullscreen && reachable.contains(s.id)) else { continue }
            let p = CGPoint(x: center.x + CGFloat(s.x - cur.x) * zoom,
                            y: center.y + CGFloat(s.y - cur.y) * zoom)
            let d = hypot(p.x - location.x, p.y - location.y)
            if fullscreen {
                if d < (best?.dist ?? 18) { best = (s.id, d) }
            } else if best == nil, abs(p.x - location.x) <= Self.classicHitRadius,
                      abs(p.y - location.y) <= Self.classicHitRadius {
                best = (s.id, d)
            }
        }
        guard let hit = best else { return }
        if nav.autoRoutePlotting {
            if hit.id == nav.currentSystemID { nav.clearCourse() } else { nav.plotCourse(to: hit.id) }
        } else if Self.isShiftHeld || (Self.touchExtendsRoute
                    && (hit.id == nav.selectedSystemID || nav.extendsRouteTail(hit.id))) {
            // Shift+click extends the route. On touch, tapping one link past the tail extends; a second tap on the selection acts as Shift+click.
            nav.shiftClick(system: hit.id)
        } else {
            nav.click(system: hit.id)
        }
    }

    private static var isShiftHeld: Bool {
        #if os(macOS)
        return NSEvent.modifierFlags.contains(.shift)
        #else
        guard let keys = GCKeyboard.coalesced?.keyboardInput else { return false }
        return keys.button(forKeyCode: .leftShift)?.isPressed == true
            || keys.button(forKeyCode: .rightShift)?.isPressed == true
        #endif
    }

    private static var touchExtendsRoute: Bool {
        #if os(macOS)
        return false
        #else
        return true
        #endif
    }

    private func stepZoom(_ value: CGFloat) {
        let factor = value / zoom
        pan.width *= factor
        pan.height *= factor
        zoom = value
    }

    /// `PoliticalOverlay` 0x004a9d50: one disc per visible twin group, visible known systems with a government (Flags2 0x0004 clear) and a usable stellar.
    private func drawClassicPoliticalOverlay(ctx: inout GraphicsContext, size: CGSize, systems: [SystRes],
                                             visibility: [Int: SystemVisibility],
                                             plot: (Int, Int) -> CGPoint, game: NovaGame) {
        let w = Int(size.width) / PoliticalOverlay.cellSize, h = Int(size.height) / PoliticalOverlay.cellSize
        let unitsPerPixel = 1 / Double(zoom)
        var discs: [PoliticalOverlay.Disc] = []
        var seenSpots = Set<[Int]>()
        for s in systems {
            guard pilot.state.isSystemExplored(s.id), visibility[s.id] != .unknown, s.government >= 128,
                  let g = game.govt(s.government), g.flags2 & 0x0004 == 0,
                  !usableStellars(s, game: game).isEmpty,
                  seenSpots.insert([s.x, s.y]).inserted else { continue }
            let p = plot(s.x, s.y)
            discs.append(.init(cellX: Int(p.x) / PoliticalOverlay.cellSize, cellY: Int(p.y) / PoliticalOverlay.cellSize,
                               govt: s.government, small: g.flags2 & 0x0002 != 0))
        }
        let key = PoliticalOverlayCache.Key(w: w, h: h, zoom: Double(zoom), discs: discs.map { [$0.cellX, $0.cellY, $0.govt, $0.small ? 1 : 0] })
        guard let image = overlayCache.image(for: key, build: {
            var grid = PoliticalOverlay(width: w, height: h)
            for d in discs {
                grid.paint(d, zoom: unitsPerPixel) { a, b in
                    a == b || (game.govt(a)?.allies.contains(b) ?? false) || (game.govt(b)?.allies.contains(a) ?? false)
                }
            }
            return grid.rgba { id in
                let c = game.govt(id)?.mapColor
                return (Int(c?.r ?? 0), Int(c?.g ?? 0), Int(c?.b ?? 0))
            }
        }) else { return }
        let octx = ctx
        octx.draw(octx.resolve(Image(decorative: image, scale: 1).interpolation(.none)),
                  in: CGRect(x: 0, y: 0, width: CGFloat(w * PoliticalOverlay.cellSize), height: CGFloat(h * PoliticalOverlay.cellSize)))
    }

    private func setZoom(_ value: CGFloat) {
        let clamped = min(maxZoom, max(minZoom, value))
        let factor = clamped / zoom
        pan.width *= factor
        pan.height *= factor
        zoom = clamped
    }

    private func centerOn(_ system: SystRes) {
        guard let cur = nav.current else { return }
        pan.width = -CGFloat(system.x - cur.x) * zoom
        pan.height = -CGFloat(system.y - cur.y) * zoom
    }

    /// DITL #2000 idx7: closest known system; plots and pans.
    private func findNearestSystem() {
        guard nav.autoRoutePlotting, let cur = nav.current else { return }
        let explored = pilot.state.exploredSystems
        let charted = pilot.chartedSystems
        let adjacent = nav.adjacentToKnown(explored: explored, charted: charted)
        let nearest = nav.systems()
            .filter { s in
                s.id != cur.id
                    && nav.visibility(of: s.id, explored: explored, adjacent: adjacent, charted: charted) != .unknown
            }
            .min { a, b in
                hypot(Double(a.x - cur.x), Double(a.y - cur.y)) < hypot(Double(b.x - cur.x), Double(b.y - cur.y))
            }
        guard let nearest else { return }
        nav.plotCourse(to: nearest.id)
        centerOn(nearest)
    }

    // MARK: Chrome — authentic (DITL #2000 "Map", drawn on PICT #8509)

    /// PICT #8509, 601×513.
    private static let frameID = 8509

    /// Rects (left, top, w, h) in the 601×513 frame; fallback when the data's DITL #2000 is absent. idx6 is off-frame.
    private struct Items {
        typealias R = (left: Int, top: Int, w: Int, h: Int)
        let canvas, panel, routeBar, zoomOut, zoomIn, nearest, named, clear, done: R
        init(_ game: NovaGame?) {
            let l = game?.ditlLayout(2000) ?? DITLLayout(id: 2000, dialog: nil)
            func r(_ i: Int, _ s: R) -> R {
                let x = l.rect(i, fallback: NovaRect(top: s.top, left: s.left,
                                                     bottom: s.top + s.h, right: s.left + s.w))
                return (x.left, x.top, x.width, x.height)
            }
            canvas   = r(2, (left: 9,   top: 8,   w: 458, h: 420))  // idx2 — starmap
            panel    = r(5, (left: 474, top: 8,   w: 120, h: 429))  // idx5 — system info
            routeBar = r(1, (left: 8,   top: 436, w: 586, h: 42))   // idx1 — course/fuel
            zoomOut  = r(3, (left: 408, top: 483, w: 25,  h: 25))   // idx3
            zoomIn   = r(4, (left: 438, top: 483, w: 25,  h: 25))   // idx4
            // Items (1-based) from 0x0049f1f0 / 0x004a3aa0: 8 Clear Route, 9 Show/Hide Borders, 10 Find.
            clear    = r(7, (left: 155, top: 483, w: 120, h: 25))   // idx7 — "Clear Route"
            named    = r(8, (left: 11,  top: 483, w: 130, h: 25))   // idx8 — "Show/Hide Borders"
            nearest  = r(9, (left: 288, top: 483, w: 99,  h: 25))   // idx9 — "Find"
            done     = r(0, (left: 483, top: 483, w: 99,  h: 25))   // idx0 — "Done"
        }
    }
    private var items: Items { Items(graphics?.game ?? nav.game) }

    /// Offset from the frame centre, top-left anchored (`NovaSpace`).
    private func cx(_ item: (left: Int, top: Int, w: Int, h: Int), _ nw: CGFloat) -> CGFloat { CGFloat(item.left) - nw / 2 }
    private func cy(_ item: (left: Int, top: Int, w: Int, h: Int), _ nh: CGFloat) -> CGFloat { CGFloat(item.top) - nh / 2 }

    private func buttonLabel(_ index1: Int, fallback: String) -> String {
        graphics?.buttonLabel(index1, fallback: fallback) ?? fallback
    }

    private func authenticChrome(frame: CGImage) -> some View {
        let nw = CGFloat(frame.width), nh = CGFloat(frame.height)
        let space = NovaSpace(width: nw, height: nh)
        let items = self.items
        return GeometryReader { geo in
            let scale = novaFrameScale(frame: CGSize(width: nw, height: nh), viewport: geo.size)
            ZStack(alignment: .topLeading) {
                Image(decorative: frame, scale: 1).interpolation(.high).resizable()
                    .frame(width: nw, height: nh)

                mapCanvas
                    .frame(width: CGFloat(items.canvas.w), height: CGFloat(items.canvas.h))
                    .clipped()
                    .novaPlace(space, cx(items.canvas, nw), cy(items.canvas, nh))

                classicSidePanel
                    .frame(width: CGFloat(items.panel.w), height: CGFloat(items.panel.h), alignment: .topLeading)
                    .clipped()
                    .novaPlace(space, cx(items.panel, nw), cy(items.panel, nh))

                Group {
                    // The gate prompt shows while the selection is current or none (0x004a51f0).
                    if gateSelection != nil, nav.selectedSystemID == nil || nav.selectedSystemID == nav.currentSystemID,
                       let game = nav.game {
                        let prompt = OriginalText(game: game).misc(308)
                        qdText(prompt, x: (CGFloat(items.routeBar.w) - Self.genevaWidth(prompt)) / 2, y: 24,
                               color: Self.themeLight)
                    } else {
                        originalStatusBar
                    }
                }
                .frame(width: CGFloat(items.routeBar.w), height: CGFloat(items.routeBar.h), alignment: .topLeading)
                .novaPlace(space, cx(items.routeBar, nw), cy(items.routeBar, nh))

                bottomButtons(space: space, nw: nw, nh: nh)
            }
            .frame(width: nw, height: nh, alignment: .topLeading)
            .cursorScaleEffect(scale)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    private var relationLegend: some View {
        VStack(alignment: .leading, spacing: 2) {
            legendRow(relFriendly, "Friendly")
            legendRow(relNeutral, "Neutral")
            legendRow(relEnemy, "Wanted")
            legendRow(relPirate, "Pirate")
            legendRow(relUninhabited, "Uninhabited")
            if !gateLinks.isEmpty {
                Divider().overlay(.white.opacity(0.2)).frame(width: 60)
                legendLine(gateHyper, "Hypergate")
                legendLine(gateWormhole, "Wormhole")
            }
        }
        .padding(5)
        .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
    }

    private func legendRow(_ c: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().strokeBorder(c, lineWidth: 1.2).frame(width: 7, height: 7)
            NovaText(label, size: 9, color: .white.opacity(0.85))
        }
    }

    private func legendLine(_ c: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Rectangle().fill(c).frame(width: 6, height: 2)
            NovaText(label, size: 9, color: .white.opacity(0.85))
        }
    }

    /// `NovaUi_RedrawStarmapWindow` 0x004a51f0 (UI-18, UI-14); labels from STR# 2002; "<Unknown>" until visited or charted.
    @ViewBuilder
    private var sidePanel: some View {
        if let cur = nav.current, let game = nav.game {
            let infoID = nav.selectedSystemID ?? nav.destinationID ?? nav.currentSystemID
            if let sys = nav.system(infoID) {
                let text = OriginalText(game: game)
                let explored = pilot.state.exploredSystems
                let charted = pilot.chartedSystems
                let known = pilot.state.isSystemExplored(infoID)
                // STR# 2002 #337 current, #340 gate destination, #339 jump armed, else #338 (0x004a51f0).
                let gateDest = gateSelection?.destinations.contains { $0.systemID == infoID } ?? false
                let header = infoID == cur.id ? text.misc(337)
                    : (gateDest && gateSelection != nil) ? text.misc(340)
                    : nav.jumpArmed ? text.misc(339)
                    : text.misc(338)
                let usable = usableStellars(sys, game: game)
                // Goods and services need level 2 (landed or charted, UI-04). Older saves count explored as landed.
                let detailed = (pilot.state.landedSystems ?? explored).contains(infoID) || charted.contains(infoID)
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 3) {
                        panelLabel(header)
                        panelValue(known ? sys.displayName : text.misc(310),
                                   color: sys.id == cur.id ? amber : .white, bold: true)
                        if !known {
                            EmptyView()
                        } else if usable.isEmpty {
                            panelLabel(text.misc(334)).padding(.top, 8)
                        } else {
                            panelLabel(text.misc(325)).padding(.top, 8)
                            panelValue(game.govt(sys.government)?.displayName ?? text.misc(333),
                                       color: fullscreen ? govtMapColor(sys.government, game: game) : .white)
                            panelLabel(text.misc(326)).padding(.top, 6)
                            panelValue(LegalStatus.label(inSystem: sys.id, player: pilot.state, game: game))
                            panelLabel(text.misc(327)).padding(.top, 6)
                            ForEach(detailed ? goodsTraded(usable, game: game, text: text) : [text.misc(310)],
                                    id: \.self) { panelValue($0) }
                            panelLabel(text.misc(328)).padding(.top, 6)
                            ForEach(detailed ? services(usable, text: text) : [text.misc(310)],
                                    id: \.self) { panelValue($0) }
                        }
                    }
                    .padding(8)
                }
                .cursorScrollable()
            }
        }
    }

    /// 0x00468210 / 0x004682d0: inhabited, landable, not a gate, destroyed exactly when Flags 0x0080 asks.
    private func usableStellars(_ sys: SystRes, game: NovaGame) -> [SpobRes] {
        sys.spobs.compactMap { game.spob($0) }.filter {
            !$0.isUninhabited && $0.usableForTravel(destroyed: pilot.state.isStellarDestroyed($0.id))
        }
    }

    private func goodsTraded(_ usable: [SpobRes], game: NovaGame, text: OriginalText) -> [String] {
        let goods = Set(usable.flatMap { game.commodityMarket(at: $0).map(\.commodity) })
        let names = Commodity.allCases.filter { goods.contains($0) }.map { game.commodityName($0) }
        return names.isEmpty ? [text.misc(335)] : names
    }

    private func serviceTags(_ usable: [SpobRes], text: OriginalText) -> [String] {
        var names: [String] = []
        if usable.contains(where: { $0.hasCommodityExchange }) { names.append(text.misc(329)) }
        if usable.contains(where: { $0.hasOutfitter }) { names.append(text.misc(330)) }
        if usable.contains(where: { $0.hasShipyard }) { names.append(text.misc(331)) }
        return names
    }

    private func services(_ usable: [SpobRes], text: OriginalText) -> [String] {
        let names = serviceTags(usable, text: text)
        return names.isEmpty ? [text.misc(332)] : names
    }

    private func panelLabel(_ s: String) -> some View {
        NovaText(s, size: 10, color: Color(white: 0.6), width: 104)
    }

    private func panelValue(_ s: String, color: Color = .white, bold: Bool = false) -> some View {
        NovaText(s, size: 11, color: color, width: 98, weight: bold ? .bold : .regular)
            .padding(.leading, 5)
    }


    /// 0x00733b50 (0xC000).
    static let themeLight = Color(white: 0xC000 / 65535.0)
    /// 0x00733b5c (0x4000).
    static let themeDim = Color(white: 0x4000 / 65535.0)

    static func genevaWidth(_ s: String) -> CGFloat {
        let font = CTFontCreateWithName(NovaFontRole.hud.family as CFString, 9, nil)
        let attr = NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attr), nil, nil, nil))
    }

    /// Baseline at (x, y), like MoveTo + DrawString.
    private func qdText(_ s: String, x: CGFloat, y: CGFloat, color: Color = .white) -> some View {
        Text(s).font(.custom(NovaFontRole.hud.family, size: 9))
            .foregroundStyle(color)
            .lineLimit(1).fixedSize()
            .alignmentGuide(.top) { $0[.firstTextBaseline] }
            .offset(x: x, y: y)
    }

    /// Original status bar (0x004a51f0), item 2: "Ports:", "Navigation Hazards:", date.
    @ViewBuilder
    private var originalStatusBar: some View {
        if let game = nav.game {
            let text = OriginalText(game: game)
            let infoID = nav.selectedSystemID ?? nav.destinationID ?? nav.currentSystemID
            let known = pilot.state.isSystemExplored(infoID)
            let sys = nav.system(infoID)
            let width = CGFloat(items.routeBar.w)
            let date = text.date(for: pilot.state)
            ZStack(alignment: .topLeading) {
                Color.clear
                qdText(text.misc(309), x: 10, y: 12, color: Self.themeLight)
                if known {
                    ForEach(Array(portLines(sys, game: game, text: text, width: width).enumerated()), id: \.offset) { _, run in
                        qdText(run.text, x: run.x, y: run.y)
                    }
                } else {
                    qdText(text.misc(310), x: 45, y: 12)
                }
                qdText(text.misc(311), x: 10, y: 36, color: Self.themeLight)
                qdText(known ? hazards(sys, game: game, text: text) : text.misc(310), x: 110, y: 36)
                qdText(date, x: width - Self.genevaWidth(date) - 5, y: 36, color: Self.themeDim)
            }
        }
    }

    /// The original's pen arithmetic: names at (45, 12), wrap to (45, 24) past right edge less 20, not counting the wrapped name.
    private func portLines(_ sys: SystRes?, game: NovaGame, text: OriginalText, width: CGFloat) -> [(text: String, x: CGFloat, y: CGFloat)] {
        let names = (sys?.spobs ?? []).compactMap { game.spob($0) }
            .filter { !$0.isUninhabited && !pilot.state.isStellarDestroyed($0.id) }
            .map(\.displayName)
        guard !names.isEmpty else { return [(text.misc(335), 45, 12)] }
        var runs: [(text: String, x: CGFloat, y: CGFloat)] = []
        var pen: CGFloat = 45, y: CGFloat = 12, used: CGFloat = 0
        let sep = Self.genevaWidth(", ")
        for (i, name) in names.enumerated() {
            let w = Self.genevaWidth(name)
            if width - 20 < w + 45 + used { pen = 45; y = 24; used = 0 } else { used += w }
            runs.append((name, pen, y)); pen += w
            if i < names.count - 1 {
                runs.append((", ", pen, y)); pen += sep; used += sep
            }
        }
        return runs
    }

    /// Item 6 (0x004a51f0), original pen positions.
    @ViewBuilder
    private var classicSidePanel: some View {
        if let cur = nav.current, let game = nav.game,
           let sys = nav.system(nav.selectedSystemID ?? nav.destinationID ?? nav.currentSystemID) {
            let text = OriginalText(game: game)
            let level = pilot.state.discoveryLevel(sys.id)
            let gateDest = gateSelection?.destinations.contains { $0.systemID == sys.id } ?? false
            let header = nav.jumpArmed ? text.misc(339)
                : sys.id == cur.id ? text.misc(337)
                : gateDest ? text.misc(340) : text.misc(338)
            let usable = usableStellars(sys, game: game)
            ZStack(alignment: .topLeading) {
                Color.clear
                qdText(header, x: 10, y: 12, color: Self.themeLight)
                qdText(level < 1 ? text.misc(310) : sys.displayName, x: 15, y: 26)
                if level >= 1 {
                    if usable.isEmpty {
                        qdText(text.misc(334), x: 10, y: 75)
                    } else {
                        qdText(text.misc(325), x: 10, y: 75, color: Self.themeLight)
                        qdText(game.govt(sys.government)?.displayName ?? text.misc(333), x: 15, y: 88)
                        qdText(text.misc(326), x: 10, y: 119, color: Self.themeLight)
                        qdText(LegalStatus.label(inSystem: sys.id, player: pilot.state, game: game), x: 15, y: 132)
                        qdText(text.misc(327), x: 10, y: 155, color: Self.themeLight)
                        if level < 2 {
                            qdText(text.misc(310), x: 15, y: 168)
                        } else {
                            ForEach(Array(goodsTraded(usable, game: game, text: text).enumerated()), id: \.offset) { i, g in
                                qdText(g, x: 15, y: 168 + 12 * CGFloat(i))
                            }
                        }
                        qdText(text.misc(328), x: 10, y: 250, color: Self.themeLight)
                        let tags = serviceTags(usable, text: text)
                        if tags.isEmpty {
                            qdText(level < 2 ? text.misc(310) : text.misc(332), x: 15, y: 262)
                        } else if level < 2 {
                            qdText(text.misc(310), x: 15, y: 263)
                        } else {
                            ForEach(Array(tags.enumerated()), id: \.offset) { i, t in
                                qdText(t, x: 15, y: 263 + 12 * CGFloat(i))
                            }
                        }
                    }
                }
            }
        }
    }

    private func ports(_ sys: SystRes?, game: NovaGame, text: OriginalText) -> String {
        let names = (sys?.spobs ?? []).compactMap { game.spob($0) }
            .filter { !$0.isUninhabited && !pilot.state.isStellarDestroyed($0.id) }
            .map(\.displayName)
        return names.isEmpty ? text.misc(335) : names.joined(separator: ", ")
    }

    /// Asteroids <4 sparse, <7 moderate; interference <34 light, <67 moderate; murk <31 reduced, <61 severely reduced, else greatly.
    private func hazards(_ sys: SystRes?, game: NovaGame, text: OriginalText) -> String {
        guard let sys else { return text.misc(335) }
        var parts: [String] = []
        // 0x004a51f0.
        if sys.spobs.compactMap({ game.spob($0) }).contains(where: { $0.gravity != 0 }) {
            parts.append(text.misc(312))
        }
        if sys.asteroidCount > 0 {
            let level = sys.asteroidCount < 4 ? 313 : sys.asteroidCount < 7 ? 314 : 315
            parts.append("\(text.misc(level)) \(text.misc(316))")
        }
        if sys.interference > 0 {
            let level = sys.interference < 34 ? 317 : sys.interference < 67 ? 318 : 319
            parts.append("\(text.misc(level)) \(text.misc(320))")
        }
        if sys.murk > 0 {
            let level = sys.murk < 31 ? 321 : sys.murk < 61 ? 322 : 323
            parts.append("\(text.misc(level)) \(text.misc(324))")
        }
        // STR# #335.
        let joined = parts.isEmpty ? text.misc(335) : parts.joined(separator: ", ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    private func spobServices(_ spob: SpobRes) -> String {
        var tags: [String] = []
        if spob.hasBar { tags.append("Bar") }
        if spob.hasOutfitter { tags.append("Outfitter") }
        if spob.hasShipyard { tags.append("Shipyard") }
        if spob.hasCommodityExchange { tags.append("Trade") }
        return tags.isEmpty ? "—" : tags.joined(separator: " · ")
    }

    @ViewBuilder
    private var routeBar: some View {
        HStack {
            if let destID = nav.destinationID, let dest = nav.system(destID) {
                let hops = nav.nextJumpHopCount
                let canGo = nav.canAfford(hops: hops)
                let explored = pilot.state.exploredSystems
                let charted = pilot.chartedSystems
                let destKnown = nav.visibility(of: destID, explored: explored,
                                               adjacent: nav.adjacentToKnown(explored: explored, charted: charted),
                                               charted: charted)
                    != .adjacent
                let destName = destKnown ? dest.displayName : "Unexplored"
                // Not `.novaFont`: its 13-15 pt roles are oversized inside the scaled frame.
                VStack(alignment: .leading, spacing: 2) {
                    NovaText("COURSE: \(destName) — \(nav.route.count) JUMP\(nav.route.count == 1 ? "" : "S")",
                             size: 11, color: nav.route.count <= nav.availableJumps ? routeGreen : routeWarn,
                             weight: .semibold)
                    NovaText("FUEL: \(Int(nav.currentFuel))/\(Int(nav.shipMaxFuel))  (\(nav.availableJumps) jump\(nav.availableJumps == 1 ? "" : "s"))",
                             size: 10, color: Color(white: 0.65))
                        .monospacedDigit()
                }
                Spacer()
                Button(action: onJump) {
                    NovaText(canGo ? (hops > 1 ? "JUMP ×\(hops)" : "JUMP") : "NO FUEL",
                             size: 11, color: canGo ? routeGreen : routeWarn, weight: .bold)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .background((canGo ? routeGreen : routeWarn).opacity(0.18), in: Capsule())
                        .overlay(Capsule().strokeBorder((canGo ? routeGreen : routeWarn).opacity(0.6)))
                }
                .buttonStyle(.novaPlain)
                .disabled(!canGo)
            } else {
                NovaText("Click a system to plot a course · drag to pan · pinch or +/− to zoom",
                         size: 10, color: Color(white: 0.65))
                Spacer()
            }
        }
        .padding(.horizontal, 12)
    }

    /// "Nearest System" / "Named System" have no STR# 150 entry, so literal text.
    @ViewBuilder
    private func bottomButtons(space: NovaSpace, nw: CGFloat, nh: CGFloat) -> some View {
        let items = self.items
        if let graphics {
            NovaButton(graphics: graphics, title: buttonLabel(SpaceportLabel.done, fallback: "Done"),
                       width: CGFloat(items.done.w - 26), action: onClose)
                .novaPlace(space, cx(items.done, nw), cy(items.done, nh))
            // `DAT_007dc744`.
            NovaButton(graphics: graphics, title: buttonLabel(49, fallback: "Clear Route"),
                       width: CGFloat(items.clear.w - 26),
                       enabled: !nav.route.isEmpty && gateSelection == nil) { nav.clearCourse() }
                .novaPlace(space, cx(items.clear, nw), cy(items.clear, nh))
            // Original row: Borders, Find, Clear Route, −, +, Done (UI-18). `autoRoutePlotting` replaces Find with Nearest System.
            if nav.autoRoutePlotting {
                NovaButton(graphics: graphics, title: "Nearest System",
                           width: CGFloat(items.nearest.w - 26), action: findNearestSystem)
                    .novaPlace(space, cx(items.nearest, nw), cy(items.nearest, nh))
            } else {
                NovaButton(graphics: graphics, title: buttonLabel(60, fallback: "Find"),
                           width: CGFloat(items.nearest.w - 26)) { showingFinder = true }
                    .novaPlace(space, cx(items.nearest, nw), cy(items.nearest, nh))
            }
            NovaButton(graphics: graphics,
                       title: showBorders ? buttonLabel(57, fallback: "Hide Borders")
                                          : buttonLabel(56, fallback: "Show Borders"),
                       width: CGFloat(items.named.w - 26)) { showBorders.toggle() }
                .novaPlace(space, cx(items.named, nw), cy(items.named, nh))
            // −/+ step zoom by 4/3 and 0.75, disabled at limits (`DAT_007dc742` / `DAT_007dc743`).
            NovaIconButton(graphics: graphics, systemName: "minus", enabled: zoom > Self.classicMinZoom) {
                stepZoom(zoom * 0.75)
            }
                .novaPlace(space, cx(items.zoomOut, nw), cy(items.zoomOut, nh))
            NovaIconButton(graphics: graphics, systemName: "plus", enabled: zoom < Self.classicMaxZoom) {
                stepZoom(zoom / 0.75)
            }
                .novaPlace(space, cx(items.zoomIn, nw), cy(items.zoomIn, nh))
        }
    }

    // MARK: Chrome — fallback (no Map PICT resolved)

    private var legacyChrome: some View {
        VStack {
            HStack {
                Text("GALAXY MAP").novaFont(.heading, weight: .bold)
                    .foregroundStyle(amber)
                Spacer()
                zoomButton("minus.magnifyingglass") { setZoom(zoom / 1.4) }
                zoomButton("plus.magnifyingglass") { setZoom(zoom * 1.4) }
                zoomButton("scope") { pan = .zero; zoom = GalaxyMapView.defaultZoom }
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.subheadline.weight(.bold))
                        .padding(8).background(.ultraThinMaterial, in: Circle())
                }.buttonStyle(.novaPlain)
            }
            Spacer()
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                routeBar
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.5), in: Capsule())
            }
        }
        .padding(14)
    }

    private func zoomButton(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.subheadline)
                .padding(8).background(.ultraThinMaterial, in: Circle())
        }.buttonStyle(.novaPlain)
    }


    private var fullscreenChrome: some View {
        ZStack {
            mapCanvas.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("GALAXY MAP").novaFont(.heading, weight: .bold).foregroundStyle(amber)
                    Spacer()
                    overlayIcon("minus.magnifyingglass") { setZoom(zoom / 1.4) }
                    overlayIcon("plus.magnifyingglass") { setZoom(zoom * 1.4) }
                    overlayIcon("scope") { pan = .zero; zoom = GalaxyMapView.defaultZoom }
                    overlayButton("Done", tint: amber, action: onClose)
                }
                .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 26)
                .background(scrim(top: true))

                Spacer()

                VStack(alignment: .leading, spacing: 12) {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in routeBar }
                    HStack(spacing: 12) {
                        overlayButton("Named System") { showingFinder = true }
                        if nav.autoRoutePlotting {
                            overlayButton("Nearest System", action: findNearestSystem)
                        }
                        overlayButton(showBorders ? "Hide Borders" : "Show Borders") { showBorders.toggle() }
                        overlayButton("Clear Route") { nav.clearCourse() }
                        Spacer()
                    }
                }
                .padding(.horizontal, 22).padding(.top, 28).padding(.bottom, 18)
                .background(scrim(top: false))
            }
            .ignoresSafeArea(edges: .horizontal)

            HStack(alignment: .top) {
                Spacer()
                sidePanel
                    .frame(width: 160, alignment: .top)
                    .padding(10)
                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.floatingMap))
                    .padding(.top, 92).padding(.trailing, 20)
            }

            VStack {
                Spacer()
                HStack {
                    relationLegend.padding(.leading, 22).padding(.bottom, 112)
                    Spacer()
                }
            }
        }
    }

    private func scrim(top: Bool) -> some View {
        LinearGradient(colors: [.black.opacity(0.72), .black.opacity(0.0)],
                       startPoint: top ? .top : .bottom,
                       endPoint: top ? .bottom : .top)
            .allowsHitTesting(false)
    }

    private func overlayButton(_ title: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        let c = tint ?? amber
        return Button(action: action) {
            Text(title).novaFont(.body, weight: .semibold).foregroundStyle(c)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(c.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(c.opacity(0.5)))
        }.buttonStyle(.novaPlain)
    }

    private func overlayIcon(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName).font(.subheadline.weight(.semibold)).foregroundStyle(amber)
                .frame(width: 34, height: 34)
                .background(amber.opacity(0.14), in: Circle())
                .overlay(Circle().strokeBorder(amber.opacity(0.5)))
        }.buttonStyle(.novaPlain)
    }
}

final class PoliticalOverlayCache {
    struct Key: Equatable { let w: Int, h: Int; let zoom: Double; let discs: [[Int]] }
    private var key: Key?
    private var image: CGImage?

    func image(for key: Key, build: () -> [UInt8]) -> CGImage? {
        if key == self.key, let image { return image }
        self.key = key
        guard key.w > 0, key.h > 0 else { image = nil; return nil }
        var pixels = build()
        let made: CGImage? = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: key.w, height: key.h, bitsPerComponent: 8,
                                      bytesPerRow: key.w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            return ctx.makeImage()
        }
        image = made
        return made
    }
}

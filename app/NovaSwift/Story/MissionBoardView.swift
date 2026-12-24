import SwiftUI
import AVFoundation
import NovaSwiftKit
import NovaSwiftStory

/// 0x00440c90 BBS, 0x00447170 offer popup.
private struct MissionWindowKeys: ViewModifier {
    let onKey: (KeyPress) -> Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable().focusEffectDisabled().focused($focused)
            .onAppear { focused = true }
            .onKeyPress(phases: .down) { onKey($0) ? .handled : .ignored }
    }
}

extension View {
    func missionWindowKeys(_ onKey: @escaping (KeyPress) -> Bool) -> some View {
        modifier(MissionWindowKeys(onKey: onKey))
    }
}

/// 0x00447170: Return or the accept label's first letter accepts; refuse label's first letter refuses if allowed. Equal initials match neither.
enum MissionOfferKey {
    case accept, refuse

    static func resolve(_ press: KeyPress, acceptLabel: String, refuseLabel: String,
                        canRefuse: Bool) -> MissionOfferKey? {
        if press.key == .return { return .accept }
        guard let typed = press.characters.lowercased().first,
              let a = acceptLabel.lowercased().first, let r = refuseLabel.lowercased().first,
              a != r else { return nil }
        if typed == a { return .accept }
        if canRefuse, typed == r { return .refuse }
        return nil
    }
}

private struct FlightNavKey: EnvironmentKey {
    static let defaultValue: NavigationModel? = nil
}

extension EnvironmentValues {
    var flightNav: NavigationModel? {
        get { self[FlightNavKey.self] }
        set { self[FlightNavKey.self] = newValue }
    }
}

/// 0x0043c470, 0x00442510.
enum LandedNested: Identifiable, Equatable {
    case map(Int?)
    case playerInfo
    case missionInfo

    var id: String {
        switch self {
        case .map(let system): return "map-\(system ?? -1)"
        case .playerInfo: return "player"
        case .missionInfo: return "missions"
        }
    }
}

/// 0x00447170 / 0x00499270: arrows 10 px, Page 250 px, Home/End clamp.
@MainActor
func offerTextScrollDelta(_ press: KeyPress) -> CGFloat? {
    switch press.key {
    case .upArrow: return -10
    case .downArrow: return 10
    case .pageUp: return -250
    case .pageDown: return 250
    case .home: return -1_000_000
    case .end: return 1_000_000
    default: return nil
    }
}

/// 0x00440c90 / 0x00447170. Mission-info is consumed even with no visible mission (0x0043c470 action 10).
@MainActor
func dockedWindowKey(_ press: KeyPress, bindings: KeyBindings, preselect: Int?,
                     game: NovaGame, pilot: PilotStore) -> (nested: LandedNested?, consumed: Bool) {
    let token = KeyToken.from(press)
    guard !token.isEmpty else { return (nil, false) }
    let map = bindings.token(for: .galaxyMap)
    let player = bindings.token(for: .playerInfo)
    let mission = bindings.token(for: .missionInfo)
    if !map.isEmpty, token == map { return (.map(preselect), true) }
    if !player.isEmpty, token == player { return (.playerInfo, true) }
    if !mission.isEmpty, token == mission {
        let visible = pilot.state.activeMissions.contains { game.mission($0.missionID)?.invisible != true }
        return (visible ? .missionInfo : nil, true)
    }
    return (nil, false)
}

/// Installed from the scroll view's body so it sees the latest offset.
final class BriefingScroller {
    var apply: ((CGFloat) -> Void)?
    func scroll(by delta: CGFloat) { apply?(delta) }
}

struct BriefingPane<Content: View>: View {
    let scroller: BriefingScroller
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 18.0, tvOS 18.0, macOS 15.0, *) {
            BriefingPaneModern(scroller: scroller, content: content)
        } else {
            ScrollView(showsIndicators: false) { content() }.cursorScrollable()
        }
    }
}

@available(iOS 18.0, tvOS 18.0, macOS 15.0, *)
private struct BriefingPaneModern<Content: View>: View {
    let scroller: BriefingScroller
    @ViewBuilder var content: () -> Content
    @State private var position = ScrollPosition()
    @State private var offset: CGFloat = 0
    @State private var minY: CGFloat = 0
    @State private var maxY: CGFloat = 0

    private struct Metrics: Equatable {
        var offset: CGFloat
        var minY: CGFloat
        var maxY: CGFloat
    }

    var body: some View {
        let _ = {
            scroller.apply = { delta in
                let y = min(max(offset + delta, minY), maxY)
                position.scrollTo(point: CGPoint(x: 0, y: y))
                offset = y
            }
        }()
        ScrollView(showsIndicators: false) { content() }
            .scrollPosition($position)
            .onScrollGeometryChange(for: Metrics.self) { geo in
                let top = -geo.contentInsets.top
                return Metrics(
                    offset: geo.contentOffset.y,
                    minY: top,
                    maxY: max(top, geo.contentSize.height + geo.contentInsets.bottom - geo.containerSize.height))
            } action: { _, m in
                offset = m.offset
                minY = m.minY
                maxY = m.maxY
            }
    }
}

struct LandedWindowCover: View {
    let kind: LandedNested
    let graphics: SpaceportGraphics
    @ObservedObject var pilot: PilotStore
    @ObservedObject var nav: NavigationModel
    var fullscreenMap: Bool
    var closeToken: String
    var onClose: () -> Void

    private var game: NovaGame { graphics.game }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            switch kind {
            case .map(let system):
                GalaxyMapView(nav: nav, pilot: pilot, onJump: {}, onClose: onClose,
                              fullscreen: fullscreenMap,
                              destinationPreview: system.map { id in
                                  .init(systemID: id, label: game.system(id)?.displayName ?? "")
                              })
            case .playerInfo:
                PlayerInfoView(graphics: graphics, pilot: pilot, onJettison: jettisonCargo,
                               onDone: onClose, closeToken: closeToken)
            case .missionInfo:
                MissionInfoView(graphics: graphics, game: game, pilot: pilot, onClose: onClose)
            }
        }
        .cursorCancel(onClose)
        .cursorModal()
    }

    /// 0x0041f330: no pods drawn while docked.
    private func jettisonCargo() {
        let engine = StoryEngine(game: game, player: pilot.state)
        _ = engine.jettisonCargo(docked: true)
        pilot.state = engine.player
        pilot.save()
    }
}

/// List rows only (DITL #1006, about 16px each); callers own the frame. Rows open DITL #1012 (mission computer) or #1016 (bar).
struct MissionBoardView: View {
    let game: NovaGame
    @ObservedObject var pilot: PilotStore
    let spob: SpobRes
    let location: MissionOfferLocation
    var width: CGFloat = 300

    @EnvironmentObject private var appModel: AppModel

    @StateObject private var services = AppGameServices()
    @State private var engine: StoryEngine?
    @State private var offered: [MissionRes] = []
    @State private var graphics: SpaceportGraphics?
    @State private var showStoryGuide = false
    @State private var storyGuideFocusKey: String?
    @State private var mapPreview: DestinationPreviewTarget?
    @StateObject private var mapNav = NavigationModel(game: nil, startSystemID: 128)

    private var storylineTags: [Int: MissionStorylineTag] {
        appModel.settings.showMissionStorylineTags ? appModel.data.storylineTags : [:]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if offered.isEmpty {
                NovaText("No missions available at this time.", size: 11, color: Color(white: 0.6),
                          width: width, align: .leading)
            } else {
                ForEach(offered, id: \.id) { mission in
                    HStack(spacing: 4) {
                        Button { present(mission) } label: {
                            HStack(spacing: 6) {
                                NovaText(engine?.resolvedName(for: mission) ?? mission.displayName, size: 11, width: width - 65, align: .leading)
                                Spacer(minLength: 0)
                                NovaText(mission.pay.creditsAbbreviated, size: 11,
                                         color: Color(red: 1, green: 0.85, blue: 0.4), width: 60, align: .trailing)
                            }
                            .padding(.vertical, 2.5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.novaPlain)
                        if let tag = storylineTags[mission.id] {
                            StorylineTagBadge(title: tag.title) { openStoryline(tag.key) }
                        }
                    }
                }
            }
        }
        .overlay { StoryTextOverlay(services: services) }
        .onAppear(perform: buildEngine)
        .storylineGuideSheet(isPresented: $showStoryGuide, game: game, player: { pilot.state },
                             storylineKey: storyGuideFocusKey)
        .sheet(item: $mapPreview) { target in
            GalaxyMapView(nav: mapNav, pilot: pilot,
                          onJump: {},                       // read-only preview: nowhere to jump from a spaceport
                          onClose: { mapPreview = nil },
                          fullscreen: appModel.settings.fullscreenGalaxyMap,
                          destinationPreview: .init(systemID: target.systemID, label: target.label))
                .cursorHost()
        }
        .sheet(isPresented: Binding(get: { services.pendingOffer != nil },
                                    set: { if !$0 { services.pendingOffer = nil } })) {
            Group {
            if let offer = services.pendingOffer, let graphics {
                let tag = storylineTags[offer.mission.id]
                switch location {
                case .missionComputer:
                    MissionInfoSheet(graphics: graphics, offer: offer, offered: offered,
                                      resolvedName: { engine?.resolvedName(for: $0) ?? $0.displayName },
                                      onSelect: { present($0) },
                                      onAccept: { accept(offer) }, onDecline: { decline(offer) },
                                      storylineTag: tag, onOpenStoryline: tag.map { t in { openStoryline(t.key) } },
                                      onShowDestination: showDestinationAction(for: offer),
                                      mapPreselect: engine?.offerHighlightSystem(for: offer.mission))
                case .bar:
                    MissionSingleDialog(graphics: graphics, offer: offer, offered: offered,
                                        onPage: { present($0) },
                                        onAccept: { accept(offer) }, onDecline: { decline(offer) },
                                        storylineTag: tag, onOpenStoryline: tag.map { t in { openStoryline(t.key) } },
                                        onShowDestination: showDestinationAction(for: offer),
                                        mapPreselect: engine?.offerHighlightSystem(for: offer.mission))
                // Other locations have no sheet yet; fall back so an offer is never dropped.
                default:
                    MissionInfoSheet(graphics: graphics, offer: offer, offered: offered,
                                      resolvedName: { engine?.resolvedName(for: $0) ?? $0.displayName },
                                      onSelect: { present($0) },
                                      onAccept: { accept(offer) }, onDecline: { decline(offer) },
                                      storylineTag: tag, onOpenStoryline: tag.map { t in { openStoryline(t.key) } },
                                      onShowDestination: showDestinationAction(for: offer),
                                      mapPreselect: engine?.offerHighlightSystem(for: offer.mission))
                }
            }
            }
            .cursorHost()
        }
    }

    private func buildEngine() {
        let e = StoryEngine(game: game, player: pilot.state, services: services,
                            seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id))
        engine = e
        offered = list(e)
        if graphics == nil { graphics = SpaceportGraphics(game: game) }
        let here = game.systems().first { $0.spobs.contains(spob.id) }?.id ?? pilot.state.currentSystem
        mapNav.configure(game: game, startSystemID: here)
    }

    /// Only mïsn Flags 0x0100 marks the destination (0x00442510 button 4).
    private func showDestinationAction(for offer: MissionOffer) -> (() -> Void)? {
        guard let sys = engine?.offerHighlightSystem(for: offer.mission) else { return nil }
        let label = game.system(sys)?.displayName ?? ""
        return { mapPreview = DestinationPreviewTarget(systemID: sys, label: label) }
    }

    /// The mission computer list is fixed at landing and compacted by accepts.
    private func list(_ e: StoryEngine) -> [MissionRes] {
        location == .missionComputer ? e.missionComputerList(spob: spob.id)
            : e.missionsOffered(at: location, spob: spob.id)
    }

    /// A can't-refuse offer with no text activates silently, so write the pilot back either way.
    private func present(_ mission: MissionRes) {
        guard let engine else { return }
        if !engine.present(mission) {
            pilot.state = engine.player
            pilot.save()
            offered = list(engine)
        }
    }

    private func openStoryline(_ key: String) {
        storyGuideFocusKey = key
        showStoryGuide = true
    }

    private func accept(_ offer: MissionOffer) {
        guard let engine else { return }
        _ = engine.accept(offer.mission.id)
        pilot.state = engine.player
        pilot.save()
        services.pendingOffer = nil
        offered = list(engine)
    }

    private func decline(_ offer: MissionOffer) {
        guard let engine else { return }
        engine.decline(offer.mission.id)
        pilot.state = engine.player
        services.pendingOffer = nil
    }
}

extension View {
    @ViewBuilder func touchMapBar(graphics: SpaceportGraphics, shown: Bool = true,
                                  _ action: @escaping () -> Void) -> some View {
        #if os(iOS) || os(tvOS)
        safeAreaInset(edge: .bottom, spacing: 0) {
            if shown {
                NovaButton(graphics: graphics, title: "Map", width: 72, action: action)
                    .padding(.vertical, 6)
                    .accessibilityLabel("Show this mission on the galaxy map")
            }
        }
        #else
        self
        #endif
    }
}

struct DestinationMapBadge: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color(red: 0.55, green: 0.82, blue: 1.0))
        }
        .buttonStyle(.novaPlain)
        .accessibilityLabel("Show destination on the galaxy map")
        .help("Show this mission's destination on the galaxy map")
    }
}

private struct DestinationPreviewTarget: Identifiable {
    let systemID: Int
    let label: String
    var id: Int { systemID }
}


/// Native-size PICT for a `.sheet`, unlike `NovaMenu`'s shared scaling.
private struct MissionPictFrame<Content: View>: View {
    let image: CGImage
    @ViewBuilder var content: (NovaSpace) -> Content

    var body: some View {
        let space = NovaSpace(width: CGFloat(image.width), height: CGFloat(image.height))
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1).interpolation(.high).resizable()
                .frame(width: space.width, height: space.height)
            content(space)
        }
        .frame(width: space.width, height: space.height)
        .shrinkToFitViewport()
    }
}

/// PICTs 8521/8522/8523, 441px wide; the middle stretches.
private struct MissionThreeSliceFrame<Content: View>: View {
    let top: CGImage
    let middle: CGImage
    let bottom: CGImage
    let width: CGFloat
    let height: CGFloat
    let topHeight: CGFloat
    let bottomHeight: CGFloat
    @ViewBuilder var content: (NovaSpace) -> Content

    var body: some View {
        let space = NovaSpace(width: width, height: height)
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                slice(top, topHeight)
                slice(middle, height - topHeight - bottomHeight)
                slice(bottom, bottomHeight)
            }
            content(space)
        }
        .frame(width: width, height: height)
        .shrinkToFitViewport()
    }

    private func slice(_ image: CGImage, _ h: CGFloat) -> some View {
        Image(decorative: image, scale: 1).interpolation(.high).resizable()
            .frame(width: width, height: max(h, 0))
    }
}


/// DITL #1012 on PICT #8517 (471x155). Item 5 lies outside the frame and is not drawn. Item 1 lists other offers, item 3 is the briefing.
private struct MissionInfoSheet: View {
    let graphics: SpaceportGraphics
    let offer: MissionOffer
    let offered: [MissionRes]
    let resolvedName: (MissionRes) -> String
    let onSelect: (MissionRes) -> Void
    let onAccept: () -> Void
    let onDecline: () -> Void
    var storylineTag: MissionStorylineTag? = nil
    var onOpenStoryline: (() -> Void)? = nil
    var onShowDestination: (() -> Void)? = nil
    var mapPreselect: Int? = nil

    @EnvironmentObject private var appModel: AppModel
    @Environment(\.flightNav) private var flightNav
    @StateObject private var localNav = NavigationModel(game: nil, startSystemID: 128)
    @State private var nested: LandedNested?
    @State private var briefingScroll = BriefingScroller()
    private var mapNav: NavigationModel { flightNav ?? localNav }

    private static let pictID = 8517

    var body: some View {
        Group {
            if let image = graphics.pict(Self.pictID) {
                let d = DITLPlacement(graphics.game, 1012, frame: image)
                MissionPictFrame(image: image) { space in
                    let title = d.rect(2, top: 1, left: 13, bottom: 13, right: 206)
                    HStack(spacing: 4) {
                        NovaText(offer.title, size: 11, width: max(0, title.width - 30),
                                 align: .leading, weight: .bold)
                        if let onShowDestination { DestinationMapBadge(action: onShowDestination) }
                        if let storylineTag, let onOpenStoryline {
                            StorylineTagBadge(title: storylineTag.title, action: onOpenStoryline)
                        }
                    }
                    .frame(width: title.width, alignment: .leading)
                    .ditlPlace(space, d, title)
                    let reward = d.rect(6, top: 4, left: 343, bottom: 16, right: 465)
                    NovaText(offer.mission.pay.creditsAbbreviated, size: 11,
                             color: Color(red: 1, green: 0.85, blue: 0.4), width: reward.width, align: .trailing)
                        .ditlPlace(space, d, reward)
                    let list = d.rect(1, top: 24, left: 9, bottom: 108, right: 204)
                    offersList(list.size).ditlPlace(space, d, list)
                    let brief = d.rect(3, top: 26, left: 218, bottom: 117, right: 460)
                    BriefingPane(scroller: briefingScroll) {
                        NovaText(offer.briefingText, size: 10, width: brief.width, align: .leading)
                    }
                    .frame(width: brief.width, height: brief.height)
                    .ditlPlace(space, d, brief)
                    if offer.canRefuse {
                        let refuse = d.rect(4, top: 125, left: 57, bottom: 150, right: 156)
                        NovaButton(graphics: graphics, title: offer.refuseButton, ditl: refuse, action: onDecline)
                            .ditlPlace(space, d, refuse)
                    }
                    let accept = d.rect(0, top: 125, left: 290, bottom: 150, right: 389)
                    // Always live: a failed activation shows its no-room text and closes (0x0043f100, 0x004a1670).
                    NovaButton(graphics: graphics, title: offer.acceptButton, ditl: accept, action: onAccept)
                        .ditlPlace(space, d, accept)
                }
            } else {
                fallback
            }
        }
        .cursorCancel(offer.canRefuse ? onDecline : nil)
        .touchMapBar(graphics: graphics) { present(.map(mapPreselect)) }
        .missionWindowKeys { press in
            if consumeDockedKey(press) { return true }
            switch MissionOfferKey.resolve(press, acceptLabel: offer.acceptButton,
                                           refuseLabel: offer.refuseButton, canRefuse: offer.canRefuse) {
            case .accept: onAccept(); return true
            case .refuse: onDecline(); return true
            case nil: return false
            }
        }
        .sheet(item: $nested) { kind in
            LandedWindowCover(kind: kind, graphics: graphics, pilot: appModel.pilot, nav: mapNav,
                              fullscreenMap: appModel.settings.fullscreenGalaxyMap,
                              closeToken: appModel.bindings.token(for: .playerInfo),
                              onClose: { nested = nil })
                .cursorHost()
        }
    }

    private func consumeDockedKey(_ press: KeyPress) -> Bool {
        let hit = dockedWindowKey(press, bindings: appModel.bindings, preselect: mapPreselect,
                                  game: graphics.game, pilot: appModel.pilot)
        if let kind = hit.nested { present(kind) }
        if hit.consumed { return true }
        if let delta = offerTextScrollDelta(press) {
            briefingScroll.scroll(by: delta)
            return true
        }
        return false
    }

    private func present(_ kind: LandedNested) {
        if flightNav == nil { localNav.configure(game: graphics.game, startSystemID: appModel.pilot.state.currentSystem) }
        nested = kind
    }

    private func offersList(_ size: CGSize) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(offered, id: \.id) { mission in
                    Button { onSelect(mission) } label: {
                        NovaText(resolvedName(mission), size: 10,
                                 color: mission.id == offer.mission.id ? .white : Color(white: 0.6),
                                 width: max(0, size.width - 4), align: .leading)
                            .padding(.vertical, 1)
                    }
                    .buttonStyle(.novaPlain)
                }
            }
        }
        .cursorScrollable()
        .frame(width: size.width, height: size.height)
    }

    private var fallback: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text(offer.title).novaFont(.heading)
                if let onShowDestination { DestinationMapBadge(action: onShowDestination) }
                if let storylineTag, let onOpenStoryline {
                    StorylineTagBadge(title: storylineTag.title, action: onOpenStoryline)
                }
            }
            ScrollView { Text(offer.briefingText).novaFont(.body).frame(maxWidth: .infinity, alignment: .leading) }
                .cursorScrollable()
            HStack {
                if offer.canRefuse { PadFallbackButton(offer.refuseButton, action: onDecline) }
                Spacer()
                Button(offer.acceptButton, action: onAccept).novaProminentButton()
            }
        }
        .padding(20)
        .frame(width: 380, height: 280)
        .novaResponsive()
    }
}


/// DITL #1016 on PICTs 8521-8523. DLOG bounds (441x317) are too short for items 3/4/6/7, which are skipped; items 8/9 page between offers.
struct MissionSingleDialog: View {
    let graphics: SpaceportGraphics
    let offer: MissionOffer
    let offered: [MissionRes]
    let onPage: (MissionRes) -> Void
    let onAccept: () -> Void
    let onDecline: () -> Void
    var storylineTag: MissionStorylineTag? = nil
    var onOpenStoryline: (() -> Void)? = nil
    var onShowDestination: (() -> Void)? = nil
    var mapPreselect: Int? = nil

    @EnvironmentObject private var model: AppModel
    @Environment(\.flightNav) private var flightNav
    @StateObject private var localNav = NavigationModel(game: nil, startSystemID: 128)
    @State private var nested: LandedNested?
    @State private var briefingScroll = BriefingScroller()
    private var mapNav: NavigationModel { flightNav ?? localNav }
    @State private var moviePlayer: AVPlayer?
    @State private var movieGIF: URL?

    private static let upperID = 8521, middleID = 8522, lowerID = 8523
    private static let frameWidth: CGFloat = 441
    private static let frameHeight: CGFloat = 317
    private static let topHeight: CGFloat = 9
    private static let bottomHeight: CGFloat = 40

    private var ditl: DITLPlacement {
        let stock = DITLPlacement(graphics.game, 1016,
                                  window: CGSize(width: Self.frameWidth, height: Self.frameHeight))
        return DITLPlacement(graphics.game, 1016, window: stock.windowSize)
    }

    private var index: Int? { offered.firstIndex { $0.id == offer.mission.id } }

    private var movieFilename: String? {
        model.data.game?.desc(offer.mission.offerTextID)?.movieFilename
    }
    /// dësc Flags 0x0001.
    private var movieAfterText: Bool {
        model.data.game?.desc(offer.mission.offerTextID)?.moviePlaysAfterText ?? false
    }
    @State private var afterMovie: (() -> Void)?

    private func consumeDockedKey(_ press: KeyPress) -> Bool {
        let hit = dockedWindowKey(press, bindings: model.bindings, preselect: mapPreselect,
                                  game: graphics.game, pilot: model.pilot)
        if let kind = hit.nested { present(kind) }
        if hit.consumed { return true }
        if let delta = offerTextScrollDelta(press) {
            briefingScroll.scroll(by: delta)
            return true
        }
        return false
    }

    private func present(_ kind: LandedNested) {
        if flightNav == nil { localNav.configure(game: graphics.game, startSystemID: model.pilot.state.currentSystem) }
        nested = kind
    }

    /// 0x00442510.
    private func finish(_ action: @escaping () -> Void) {
        if movieAfterText, movieFilename != nil, moviePlayer == nil, afterMovie == nil {
            afterMovie = action
            playMovie()
            if moviePlayer == nil { afterMovie = nil; action() }
        } else {
            action()
        }
    }

    var body: some View {
        GeometryReader { geo in
            let scale = novaFrameScale(frame: ditl.windowSize,
                                       viewport: geo.size)
            frameBody
                .cursorScaleEffect(scale)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .overlay { if moviePlayer != nil { moviePlayerOverlay } }
        .touchMapBar(graphics: graphics, shown: moviePlayer == nil && movieGIF == nil) {
            present(.map(mapPreselect))
        }
        .cursorCancel(offer.canRefuse ? { finish(onDecline) } : nil)
        .missionWindowKeys { press in
            guard moviePlayer == nil, movieGIF == nil else { return false }
            if consumeDockedKey(press) { return true }
            switch MissionOfferKey.resolve(press, acceptLabel: offer.acceptButton,
                                           refuseLabel: offer.refuseButton, canRefuse: offer.canRefuse) {
            case .accept: finish(onAccept); return true
            case .refuse: finish(onDecline); return true
            case nil: return false
            }
        }
        .sheet(item: $nested) { kind in
            LandedWindowCover(kind: kind, graphics: graphics, pilot: model.pilot, nav: mapNav,
                              fullscreenMap: model.settings.fullscreenGalaxyMap,
                              closeToken: model.bindings.token(for: .playerInfo),
                              onClose: { nested = nil })
                .cursorHost()
        }
        // 0x00442510.
        .onAppear { if !movieAfterText { playMovie() } }
    }

    @ViewBuilder private var moviePlayerOverlay: some View {
        if let movieGIF {
            ZStack {
                Color.black.opacity(0.92).ignoresSafeArea()
                VStack(spacing: 14) {
                    AnimatedGIFView(url: movieGIF, onFinish: dismissMovie)
                        .frame(maxWidth: 640, maxHeight: 400)
                    NovaButton(graphics: graphics, title: "Skip", width: 42, action: dismissMovie)
                }
            }
        } else if let moviePlayer {
            ZStack {
                Color.black.opacity(0.92).ignoresSafeArea()
                VStack(spacing: 14) {
                    MoviePlayerView(player: moviePlayer)
                        .frame(maxWidth: 640, maxHeight: 400)
                        .onReceive(NotificationCenter.default.publisher(
                            for: .AVPlayerItemDidPlayToEndTime, object: moviePlayer.currentItem)) { _ in
                            dismissMovie()
                        }
                        .onReceive(NotificationCenter.default.publisher(
                            for: .AVPlayerItemFailedToPlayToEndTime, object: moviePlayer.currentItem)) { _ in
                            dismissMovie()
                        }
                    NovaButton(graphics: graphics, title: "Skip", width: 42, action: dismissMovie)
                }
            }
        }
    }

    private func playMovie() {
        guard let filename = movieFilename, let url = model.data.videoURL(named: filename) else { return }
        if url.pathExtension.lowercased() == "gif" { movieGIF = url; return }
        let player = AVPlayer(url: url)
        moviePlayer = player
        player.play()
    }

    private func dismissMovie() {
        guard moviePlayer != nil || movieGIF != nil else { return }
        moviePlayer?.pause()
        moviePlayer = nil
        movieGIF = nil
        if let action = afterMovie {
            afterMovie = nil
            action()
        }
    }

    @ViewBuilder private var frameBody: some View {
        Group {
            if let top = graphics.pict(Self.upperID), let middle = graphics.pict(Self.middleID),
               let bottom = graphics.pict(Self.lowerID) {
                MissionThreeSliceFrame(top: top, middle: middle, bottom: bottom,
                                        width: ditl.windowSize.width, height: ditl.windowSize.height,
                                        topHeight: Self.topHeight, bottomHeight: Self.bottomHeight) { space in
                    let d = ditl
                    let pane = d.rect(2, top: 9, left: 12, bottom: 276, right: 427)
                    BriefingPane(scroller: briefingScroll) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                NovaText(offer.title, size: 11, width: max(0, pane.width - 47),
                                         align: .leading, weight: .bold)
                                if let onShowDestination { DestinationMapBadge(action: onShowDestination) }
                                if let storylineTag, let onOpenStoryline {
                                    StorylineTagBadge(title: storylineTag.title, action: onOpenStoryline)
                                }
                            }
                            if let pid = offer.pictureID, let cg = graphics.pict(pid) {
                                Image(decorative: cg, scale: 1)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: max(0, pane.width - 8), maxHeight: 140)
                            }
                            NovaText(offer.briefingText, size: 10, width: max(0, pane.width - 4), align: .leading)
                        }
                        .padding(.top, 2).padding(.leading, 2)
                    }
                    .frame(width: pane.width, height: pane.height)
                    .ditlPlace(space, d, pane)

                    if offer.canRefuse {
                        let refuse = d.rect(1, top: 285, left: 117, bottom: 310, right: 216)
                        NovaButton(graphics: graphics, title: offer.refuseButton, ditl: refuse, action: { finish(onDecline) })
                            .ditlPlace(space, d, refuse)
                        let accept = d.rect(0, top: 285, left: 225, bottom: 310, right: 324)
                        NovaButton(graphics: graphics, title: offer.acceptButton, ditl: accept,
                                   action: { finish(onAccept) })
                            .ditlPlace(space, d, accept)
                    } else {
                        let accept = d.rect(5, top: 285, left: 173, bottom: 310, right: 272)
                        NovaButton(graphics: graphics, title: offer.acceptButton, ditl: accept,
                                   action: { finish(onAccept) })
                            .ditlPlace(space, d, accept)
                    }

                    if offered.count > 1, let index {
                        pageButton(system: "chevron.left", enabled: index > 0) {
                            onPage(offered[index - 1])
                        }
                        .ditlPlace(space, d, d.rect(8, top: 287, left: 340, bottom: 310, right: 363))
                        pageButton(system: "chevron.right", enabled: index < offered.count - 1) {
                            onPage(offered[index + 1])
                        }
                        .ditlPlace(space, d, d.rect(9, top: 287, left: 373, bottom: 310, right: 396))
                    }
                }
            } else {
                fallback
            }
        }
    }

    private func pageButton(system: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 12, weight: .bold))
                .foregroundStyle(enabled ? .white : Color(white: 0.35))
                .frame(width: 23, height: 23)
        }
        .buttonStyle(.novaPlain)
        .disabled(!enabled)
    }

    private var fallback: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text(offer.title).novaFont(.heading)
                if let onShowDestination { DestinationMapBadge(action: onShowDestination) }
                if let storylineTag, let onOpenStoryline {
                    StorylineTagBadge(title: storylineTag.title, action: onOpenStoryline)
                }
            }
            ScrollView { Text(offer.briefingText).novaFont(.body).frame(maxWidth: .infinity, alignment: .leading) }
                .cursorScrollable()
            HStack {
                if offer.canRefuse { PadFallbackButton(offer.refuseButton, action: onDecline) }
                Spacer()
                Button(offer.acceptButton, action: onAccept).novaProminentButton()
            }
        }
        .padding(20)
        .frame(width: 380, height: 280)
        .novaResponsive()
    }
}

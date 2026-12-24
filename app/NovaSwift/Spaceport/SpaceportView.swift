import SwiftUI
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory

struct SpaceportView: View {
    let graphics: SpaceportGraphics
    let galaxy: Galaxy
    let spob: SpobRes
    @ObservedObject var pilot: PilotStore
    var onDepart: () -> Void
    var onLiveSync: () -> Void = {}
    var showHints: Bool = false
    var nav: NavigationModel? = nil

    @EnvironmentObject private var appModel: AppModel

    @State private var screen: Screen = .hub
    @State private var landingHintDismissed = false
    @State private var showStoryGuide = false
    @State private var storyGuideFocusKey: String?
    enum Screen { case hub, trade, outfit, shipyard, bar, missions }

    @StateObject private var services = AppGameServices()
    /// 0x00455e10 plays the spöb's `dësc` movie on docking.
    @StateObject private var landingMovie = DescMoviePlayback()
    @State private var engine: StoryEngine?
    @State private var rolledLanding = false
    @State private var shopPoll = 0
    @State private var bbsGeneration = 0

    private var game: NovaGame { graphics.game }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            hub

            if screen != .hub {
              ZStack {
                Color.black.opacity(0.5).ignoresSafeArea()
                    .onTapGesture { screen = .hub }
                    .transition(.opacity)

                Group {
                    switch screen {
                    case .hub:      EmptyView()
                    case .trade:    TradeCenterView(graphics: graphics, spob: spob, pilot: pilot,
                                                    galaxy: galaxy, onLiveSync: onLiveSync, onDone: { screen = .hub })
                    case .outfit:   OutfitterView(graphics: graphics, spob: spob, pilot: pilot,
                                                  galaxy: galaxy, showHints: showHints, onLiveSync: onLiveSync,
                                                  onDone: { screen = .hub })
                    case .shipyard: ShipyardView(graphics: graphics, spob: spob, pilot: pilot,
                                                 galaxy: galaxy, onLiveSync: onLiveSync, onDone: { screen = .hub })
                    case .bar:      BarView(graphics: graphics, spob: spob, pilot: pilot, galaxy: galaxy,
                                            onDone: { screen = .hub })
                    case .missions: MissionBBSView(graphics: graphics, spob: spob, pilot: pilot,
                                                   showHints: showHints, onDone: { screen = .hub },
                                                   onReopen: reopenMissionBBS)
                                        .id(bbsGeneration)
                    }
                }
                .transition(.scale(scale: 0.97).combined(with: .opacity))
              }
              .cursorCancel { screen = .hub }
              .cursorModal()
            }

            if let offer = services.pendingOffer {
                ZStack {
                    Color.black.opacity(0.5).ignoresSafeArea().transition(.opacity)
                    MissionSingleDialog(graphics: graphics, offer: offer, offered: [offer.mission],
                                        onPage: { _ in },
                                        onAccept: { acceptOffer(offer) }, onDecline: { declineOffer(offer) },
                                        storylineTag: storylineTag(for: offer.mission.id),
                                        onOpenStoryline: storylineTag(for: offer.mission.id).map { t in { openStoryline(t.key) } },
                                        mapPreselect: engine?.offerHighlightSystem(for: offer.mission))
                        .transition(.opacity)
                }
                .cursorCancel { declineOffer(offer) }
                .cursorModal()
            }

            StoryTextOverlay(services: services)
            DescMovieOverlay(playback: landingMovie)
        }
        .cursorCancel(depart)
        .storylineGuideSheet(isPresented: $showStoryGuide, game: game, player: { pilot.state },
                             storylineKey: storyGuideFocusKey)
        .gameHint(GameHints.spaceportServices,
                  active: showHints && screen == .hub,
                  dismissed: $landingHintDismissed)
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: screen)
        .animation(.easeInOut(duration: 0.25), value: landingHintDismissed)
        .onAppear {
            Log.spaceport.info("Landed at spöb \(spob.id, privacy: .public) (\(spob.name, privacy: .public)) — shipyard=\(spob.hasShipyard, privacy: .public) outfitter=\(spob.hasOutfitter, privacy: .public) trade=\(spob.hasCommodityExchange, privacy: .public) bar=\(spob.hasBar, privacy: .public) uninhabited=\(spob.isUninhabited, privacy: .public)")
            // A `Q` from a mission accepted here closes the screen; its message waits for launch.
            services.onCloseSpaceportScreen = { screen = .hub }
            landingMovie.begin(descID: spob.id, data: appModel.data, always: true)
            rollLandingOffer()
            // 0x00455e10: uninhabited stellars (flag 0x20) skip auto-refuel and play snd 151.
            if spob.isUninhabited { appModel.audio.play(.beep2) } else { autoRecharge() }
        }
        .onChange(of: screen) { oldValue, newValue in
            HangWatchdog.note("spaceport -> \(newValue)")
            Log.spaceport.debug("Spaceport screen -> \(String(describing: newValue), privacy: .public) at spöb \(spob.id, privacy: .public)")
            // Closing trade, outfitter or shipyard resets lane offers (0x00448660).
            if [.trade, .outfit, .shipyard].contains(oldValue) { clearLaneOfferContext() }
            switch newValue {
            case .trade:    rollOffer(at: .tradeCenter)
            case .shipyard: rollOffer(at: .shipyard)
            case .outfit:   rollOffer(at: .outfitter)
            default: break
            }
            shopPoll += 1
        }
        .task(id: shopPoll) { await pollShopOffers() }
        .environment(\.flightNav, nav)
    }

    /// Shops re-offer every `30 + Random(30)` ticks while no offer is up (0x0048d190).
    private func pollShopOffers() async {
        while !Task.isCancelled {
            let ticks = 30 + Int.random(in: 0..<30)
            try? await Task.sleep(nanoseconds: UInt64(ticks) * 1_000_000_000 / 60)
            guard !Task.isCancelled else { return }
            guard services.pendingOffer == nil, services.storyText == nil else { continue }
            switch screen {
            case .trade:    rollOffer(at: .tradeCenter)
            case .shipyard: rollOffer(at: .shipyard)
            case .outfit:   rollOffer(at: .outfitter)
            default:        return
            }
        }
    }

    private func clearLaneOfferContext() {
        let eng = StoryEngine(game: game, player: pilot.state, services: services,
                              seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id))
        eng.clearLaneOfferContext()
        pilot.state = eng.player
    }

    /// 0x0043c470: with all slots taken or nothing eligible, a text explains instead. After an accept it reopens, closing silently if empty.
    private func openMissionBBS() {
        let eng = StoryEngine(game: game, player: pilot.state, services: services,
                              seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id))
        if let refusal = eng.missionBBSRefusal(spob: spob.id) {
            pilot.state = eng.player
            if !refusal.isEmpty { services.showStoryText(refusal, title: "") }
            return
        }
        pilot.state = eng.player
        screen = .missions
    }

    private func reopenMissionBBS() {
        let eng = StoryEngine(game: game, player: pilot.state, services: services,
                              seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id))
        let refused = eng.missionBBSRefusal(spob: spob.id) != nil
        pilot.state = eng.player
        if refused { screen = .hub } else { bbsGeneration += 1 }
    }


    private func rollLandingOffer() {
        guard !rolledLanding else { return }
        rolledLanding = true
        rollOffer(at: .mainSpaceport)
    }

    /// 0x00448670: first eligible mission not accepted, refused, or failed to activate since the last screen change.
    private func rollOffer(at location: MissionOfferLocation) {
        guard services.pendingOffer == nil else { return }   // don't stack offers
        let eng = StoryEngine(game: game, player: pilot.state, services: services,
                              seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id))
        engine = eng
        let mission = eng.nextLaneOffer(at: location, spob: spob.id)
        pilot.state = eng.player                             // the offer context latch
        guard let mission else { return }
        Log.spaceport.debug("Location offer at spöb \(spob.id, privacy: .public) loc=\(String(describing: location), privacy: .public): mission \(mission.id, privacy: .public)")
        if !eng.present(mission) {
            // A can't-refuse offer with no text activates silently.
            pilot.state = eng.player
            pilot.save()
        }
    }

    private func acceptOffer(_ offer: MissionOffer) {
        guard let engine else { return }
        _ = engine.accept(offer.mission.id)
        pilot.state = engine.player
        pilot.save()
        services.pendingOffer = nil
    }

    private func declineOffer(_ offer: MissionOffer) {
        guard let engine else { return }
        engine.decline(offer.mission.id)
        pilot.state = engine.player
        pilot.save()
        services.pendingOffer = nil
    }

    private func storylineTag(for missionID: Int) -> MissionStorylineTag? {
        guard appModel.settings.showMissionStorylineTags else { return nil }
        return appModel.data.storylineTags[missionID]
    }

    private func openStoryline(_ key: String) {
        storyGuideFocusKey = key
        showStoryGuide = true
    }


    @ViewBuilder private var hub: some View {
        if let frame = graphics.frame(.spaceport) {
            let d = DITLPlacement(game, 1000, frame: frame)
            let area = d.delta(4, stock: CGRect(x: 3, y: 3, width: 612, height: 285))
            let name = d.delta(2, stock: CGRect(x: 159, y: 297, width: 303, height: 18))
            let desc = d.delta(5, stock: CGRect(x: 160, y: 327, width: 301, height: 185))
            NovaMenu(frame: frame) { space in
                // DITL #1000 item 4. Stations have no landscape PICT (`landingPictID` 0xFFFF), so show their sprite.
                if let land = graphics.landscape(for: spob) {
                    Image(decorative: land, scale: 1).interpolation(.high).resizable()
                        .frame(width: CGFloat(land.width), height: CGFloat(land.height))
                        .novaPlace(space, -306 + area.dx, -256 + area.dy)
                } else if let sprite = game.spobSprite(spob.id)?.frameCGImage(0) {
                    // Cap upscale at 1.5x; station sprites are low-res.
                    let w = CGFloat(sprite.width), h = CGFloat(sprite.height)
                    let s = min(1.5, min((560 + area.dw) / w, (265 + area.dh) / h))
                    let dw = w * s, dh = h * s
                    Image(decorative: sprite, scale: 1).interpolation(.high).resizable()
                        .frame(width: dw, height: dh)
                        .novaPlace(space, -dw / 2 + area.dx + area.dw / 2,
                                   -113 - dh / 2 + area.dy + area.dh / 2)
                }
                NovaText(spob.name, size: 15, width: 303 + name.dw, align: .center)
                    .novaPlace(space, -150 + name.dx, 39 + name.dy)
                ScrollView(showsIndicators: false) {
                    NovaText(game.descText(spob.id), size: 10, width: 301 + desc.dw, align: .leading)
                }
                .cursorScrollable()
                .frame(width: 301 + desc.dw, height: 175 + desc.dh)
                .novaPlace(space, -149 + desc.dx, 70 + desc.dy)
                buttonColumn(space, d)
            }
        } else {
            fallbackHub
        }
    }

    /// DITL #1000 slot offsets from the frame centre. Item 0 (Leave) lies below the frame, so Leave uses the right column's 4th slot.
    private static let rightSlotY: [String: CGFloat] = ["shipyard": 74, "outfitter": 116, "recharge": 158, "leave": 198]
    private static let leftSlotY: [String: CGFloat] = ["bar": 74, "missionBBS": 116, "tradeCenter": 158]
    private static let leftX: CGFloat = -304
    private static let rightX: CGFloat = 160

    private typealias ButtonItem = (key: String, title: String, action: () -> Void)

    private var leftButtonItems: [ButtonItem] {
        var items: [ButtonItem] = []
        if spob.hasBar {
            items.append(("bar", graphics.buttonLabel(SpaceportLabel.bar, fallback: "Bar"), { screen = .bar }))
        }
        if !spob.isUninhabited {
            items.append(("missionBBS", graphics.buttonLabel(SpaceportLabel.missionBBS, fallback: "Mission BBS"),
                          { openMissionBBS() }))
        }
        if spob.hasCommodityExchange {
            items.append(("tradeCenter", graphics.buttonLabel(SpaceportLabel.tradeCenter, fallback: "Trade Center"), { screen = .trade }))
        }
        return items
    }

    private var rightButtonItems: [ButtonItem] {
        var items: [ButtonItem] = []
        if spob.hasShipyard {
            items.append(("shipyard", graphics.buttonLabel(SpaceportLabel.shipyard, fallback: "Shipyard"), { screen = .shipyard }))
        }
        if spob.hasOutfitter {
            items.append(("outfitter", graphics.buttonLabel(SpaceportLabel.outfitter, fallback: "Outfitter"), { screen = .outfit }))
        }
        // Recharge shows only at inhabited ports with a non-full tank.
        if !spob.isUninhabited, needsRecharge {
            let label = graphics.buttonLabel(SpaceportLabel.recharge, fallback: "Recharge")
            items.append(("recharge", label, { rechargeShip() }))
        }
        return items
    }


    private var maxFuel: Double? {
        PilotEconomy.loadout(pilot.state, galaxy: galaxy)?.maxFuel
    }
    /// nil saved fuel means full.
    private var currentFuel: Double { pilot.state.fuel ?? (maxFuel ?? 0) }
    private var needsRecharge: Bool {
        guard let maxFuel else { return false }
        return currentFuel < maxFuel - 0.5
    }
    /// `oütf` ModType 19.
    private var hasAutoRecharger: Bool {
        PilotEconomy.loadout(pilot.state, galaxy: galaxy)?.hasAutoRefuel ?? false
    }

    /// `Player_RefuelShipWithCredits` 0x004250f0: 1 credit a unit, whole units only, no dominated-world waiver.
    private func autoRecharge() {
        guard let cost = SpaceportShops.autoRecharge(&pilot.state, spob: spob, galaxy: galaxy) else { return }
        onLiveSync()
        Log.spaceport.debug("Auto-recharger filled fuel at spöb \(spob.id, privacy: .public) for \(cost, privacy: .public)cr")
    }

    private static let slotItem: [String: (index: Int, stock: CGRect)] = [
        "bar": (10, CGRect(x: 3, y: 333, width: 145, height: 25)),
        "missionBBS": (9, CGRect(x: 3, y: 374, width: 145, height: 25)),
        "tradeCenter": (6, CGRect(x: 3, y: 414, width: 145, height: 25)),
        "shipyard": (8, CGRect(x: 471, y: 333, width: 145, height: 25)),
        "outfitter": (7, CGRect(x: 471, y: 375, width: 145, height: 25)),
        "recharge": (3, CGRect(x: 471, y: 416, width: 145, height: 25)),
        "leave": (11, CGRect(x: 471, y: 456, width: 145, height: 25)),
    ]

    private func slotButton(_ space: NovaSpace, _ d: DITLPlacement, key: String, x: CGFloat, y: CGFloat,
                            title: String, action: @escaping () -> Void) -> some View {
        let m = Self.slotItem[key].map { d.delta($0.index, stock: $0.stock) } ?? (dx: 0, dy: 0, dw: 0, dh: 0)
        return NovaButton(graphics: graphics, title: title, width: max(0, 120 + m.dw), action: action)
            .novaPlace(space, x + m.dx, y + m.dy)
    }

    @ViewBuilder private func buttonColumn(_ space: NovaSpace, _ d: DITLPlacement) -> some View {
        ForEach(leftButtonItems, id: \.key) { item in
            slotButton(space, d, key: item.key, x: Self.leftX, y: Self.leftSlotY[item.key] ?? 74,
                       title: item.title, action: item.action)
        }
        ForEach(rightButtonItems, id: \.key) { item in
            slotButton(space, d, key: item.key, x: Self.rightX, y: Self.rightSlotY[item.key] ?? 74,
                       title: item.title, action: item.action)
        }
        slotButton(space, d, key: "leave", x: Self.rightX, y: Self.rightSlotY["leave"] ?? 198,
                   title: graphics.buttonLabel(SpaceportLabel.leave, fallback: "Leave"), action: depart)
    }

    /// EC-23, 0x00491f30 item 4: nothing if uninhabited; 1 credit per whole unit, free at a dominated stellar.
    private func rechargeShip() {
        guard maxFuel != nil else {
            Log.spaceport.error("Recharge tapped at spöb \(spob.id, privacy: .public) but no loadout for ship \(pilot.state.shipType, privacy: .public) — no-op")
            return
        }
        guard let cost = SpaceportShops.recharge(&pilot.state, spob: spob, galaxy: galaxy) else { return }
        onLiveSync()
        Log.spaceport.debug("Recharged fuel at spöb \(spob.id, privacy: .public) for \(cost, privacy: .public)cr")
    }

    /// 0x00448660.
    private func depart() {
        clearLaneOfferContext()
        onDepart()
    }

    // MARK: Fallback (data has no interface PICT)

    private var fallbackHub: some View {
        VStack(spacing: 16) {
            Text(spob.name).novaFont(.title, weight: .bold).foregroundStyle(.white)
            ScrollView { Text(game.descText(spob.id)).novaFont(.body).foregroundStyle(.white.opacity(0.85)) }
                .cursorScrollable()
                .frame(maxHeight: 300)
            HStack {
                if spob.hasShipyard { PadFallbackButton("Shipyard") { screen = .shipyard } }
                if spob.hasOutfitter { PadFallbackButton("Outfitter") { screen = .outfit } }
                if spob.hasCommodityExchange { PadFallbackButton("Trade Center") { screen = .trade } }
                if spob.hasBar { PadFallbackButton("Bar") { screen = .bar } }
                if !spob.isUninhabited { PadFallbackButton("Mission BBS") { openMissionBBS() } }
                Button("Leave", action: depart).novaProminentButton()
            }
        }
        .padding(40)
        .novaResponsive()
    }
}

/// Mission BBS (PICT 8505, DITL #1006). Items: 7 header, 1 list, 4 title+pay, 3 briefing, 0 Accept, 6 Done.
/// Browsing never fires OnRefuse.
struct MissionBBSView: View {
    let graphics: SpaceportGraphics
    let spob: SpobRes
    @ObservedObject var pilot: PilotStore
    var showHints: Bool = false
    var onDone: () -> Void
    /// After an accept the original closes and reopens the board, or not at all if nothing is left (0x0043c470).
    var onReopen: (() -> Void)? = nil

    @EnvironmentObject private var appModel: AppModel
    @Environment(\.flightNav) private var flightNav
    @StateObject private var localNav = NavigationModel(game: nil, startSystemID: 128)
    @State private var nested: LandedNested?
    @StateObject private var services = AppGameServices()
    @State private var engine: StoryEngine?
    @State private var offered: [MissionRes] = []
    @State private var hintDismissed = false
    @State private var reopenAfterTexts = false
    private var game: NovaGame { graphics.game }

    var body: some View {
        Group {
            if let frame = graphics.frame(.missionBBS) {
                let d = DITLPlacement(game, 1006, frame: frame)
                NovaMenu(frame: frame, overlay: true) { space in
                    let header = d.rect(7, top: 3, left: 14, bottom: 18, right: 410)
                    HStack(spacing: 0) {
                        NovaText("Mission BBS", size: 10, width: header.width / 2, align: .leading, weight: .bold)
                        Spacer(minLength: 0)
                        // 0x00441620.
                        NovaText(OriginalText(game: game).date(for: pilot.state), size: 10,
                                 color: Color(white: 0.75), width: header.width / 2, align: .trailing)
                    }
                    .frame(width: header.width)
                    .ditlPlace(space, d, header)
                    let list = d.rect(1, top: 30, left: 10, bottom: 174, right: 205)
                    offerList(width: list.width)
                        .frame(width: list.width, height: list.height)
                        .clipped()
                        .ditlPlace(space, d, list)
                    if let offer = services.pendingOffer {
                        let title = d.rect(4, top: 34, left: 233, bottom: 55, right: 502)
                        NovaText(offer.title, size: 10, width: title.width, weight: .bold)
                            .frame(width: title.width, height: title.height, alignment: .leading)
                            .ditlPlace(space, d, title)
                        let brief = d.rect(3, top: 60, left: 233, bottom: 153, right: 500)
                        ScrollView(showsIndicators: false) {
                            NovaText(offer.briefingText, size: 10, width: brief.width, align: .leading)
                        }
                        .cursorScrollable()
                        .frame(width: brief.width, height: brief.height)
                        .clipped()
                        .ditlPlace(space, d, brief)
                        let acceptRect = d.rect(0, top: 170, left: 266, bottom: 195, right: 365)
                        // BBS labels are STR# 150 #26 and #1, never the mïsn's (0x004a1290).
                        NovaButton(graphics: graphics, title: graphics.buttonLabel(26, fallback: "Accept"),
                                   ditl: acceptRect) { accept(offer) }
                            .ditlPlace(space, d, acceptRect)
                    }
                    let done = d.rect(6, top: 170, left: 368, bottom: 195, right: 467)
                    NovaButton(graphics: graphics,
                               title: graphics.buttonLabel(SpaceportLabel.leave, fallback: "Leave"),
                               ditl: done, action: onDone)
                        .ditlPlace(space, d, done)
                }
            } else {
                VStack {
                    Text("Mission BBS").foregroundStyle(.white)
                    MissionBoardView(game: game, pilot: pilot, spob: spob, location: .missionComputer)
                    PadFallbackButton("Leave", action: onDone)
                }.padding()
            }
        }
        .overlay { StoryTextOverlay(services: services) }
        .touchMapBar(graphics: graphics, openBoardMap)
        .cursorCancel(onDone)
        .missionWindowKeys(bbsKey)
        .sheet(item: $nested) { kind in
            LandedWindowCover(kind: kind, graphics: graphics, pilot: pilot,
                              nav: flightNav ?? localNav,
                              fullscreenMap: appModel.settings.fullscreenGalaxyMap,
                              closeToken: appModel.bindings.token(for: .playerInfo),
                              onClose: { nested = nil })
                .cursorHost()
        }
        .gameHint(GameHints.missionBBS, active: showHints, dismissed: $hintDismissed)
        .animation(.easeInOut(duration: 0.25), value: hintDismissed)
        .onAppear(perform: buildEngine)
        .onChange(of: services.storyQueue.count) { _, count in
            if count == 0, reopenAfterTexts { reopenAfterTexts = false; reopen() }
        }
    }

    private func reopen() {
        if let onReopen { onReopen() } else { onDone() }
    }

    /// 0x00440c90 action 6. Touch has no key, so it is also a button.
    private func openBoardMap() {
        let preselect = services.pendingOffer.flatMap { engine?.offerHighlightSystem(for: $0.mission) }
        if flightNav == nil {
            let here = game.systems().first { $0.spobs.contains(spob.id) }?.id ?? pilot.state.currentSystem
            localNav.configure(game: game, startSystemID: here)
        }
        nested = .map(preselect)
    }

    /// 0x00440c90: map/info keys; Return, Esc, `l` leave; `a` accepts; Tab/Down next, Up previous, wrapping.
    private func bbsKey(_ press: KeyPress) -> Bool {
        guard services.storyText == nil else { return false }
        let preselect = services.pendingOffer.flatMap { engine?.offerHighlightSystem(for: $0.mission) }
        let hit = dockedWindowKey(press, bindings: appModel.bindings, preselect: preselect,
                                  game: game, pilot: pilot)
        if let kind = hit.nested {
            if flightNav == nil {
                let here = game.systems().first { $0.spobs.contains(spob.id) }?.id ?? pilot.state.currentSystem
                localNav.configure(game: game, startSystemID: here)
            }
            nested = kind
        }
        if hit.consumed { return true }
        switch press.key {
        case .return, .escape: onDone(); return true
        case .tab, .downArrow: step(1); return true
        case .upArrow: step(-1); return true
        default: break
        }
        switch press.characters.lowercased() {
        case "l": onDone(); return true
        case "a":
            guard let offer = services.pendingOffer else { return false }
            accept(offer); return true
        default: return false
        }
    }

    private func step(_ delta: Int) {
        guard !offered.isEmpty else { return }
        let current = offered.firstIndex { $0.id == services.pendingOffer?.mission.id }
        let next = current.map { ($0 + delta + offered.count) % offered.count } ?? (delta > 0 ? 0 : offered.count - 1)
        present(offered[next])
    }

    private func offerList(width: CGFloat) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if offered.isEmpty {
                    NovaText("No missions available.", size: 10, color: Color(white: 0.6), width: max(0, width - 4))
                        .padding(.top, 2).padding(.leading, 2)
                }
                ForEach(offered, id: \.id) { mission in
                    let isSelected = services.pendingOffer?.mission.id == mission.id
                    Button { present(mission) } label: {
                        NovaText(engine?.resolvedName(for: mission) ?? mission.displayName, size: 10,
                                 color: isSelected ? .white : Color(white: 0.65), width: max(0, width - 6))
                            .padding(.vertical, 1.5).padding(.horizontal, 3)
                            .background(isSelected ? Color.white.opacity(0.14) : .clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.novaPlain)
                }
            }
        }
        .cursorScrollable()
    }

    private func buildEngine() {
        services.onCloseSpaceportScreen = onDone        // a `Q` from an accept leaves the BBS
        let e = StoryEngine(game: game, player: pilot.state, services: services,
                            seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id))
        engine = e
        offered = e.missionComputerList(spob: spob.id)
        if let first = offered.first { present(first) }
    }

    /// A can't-refuse mission with no offer text activates at once and counts as accepted.
    private func present(_ mission: MissionRes) {
        guard let engine else { return }
        if !engine.present(mission) {
            pilot.state = engine.player
            pilot.save()
            finishAccept()
        }
    }

    /// A failed activation keeps the board open; success closes and reopens it.
    private func accept(_ offer: MissionOffer) {
        guard let engine else { return }
        let ok = engine.accept(offer.mission.id)
        pilot.state = engine.player
        pilot.save()
        if ok {
            services.pendingOffer = nil
            finishAccept()
        }
    }

    private func finishAccept() {
        if services.storyText == nil { reopen() } else { reopenAfterTexts = true }
    }

}

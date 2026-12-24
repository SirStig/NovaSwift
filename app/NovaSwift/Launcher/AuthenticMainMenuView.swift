import SwiftUI
import NovaSwiftKit
import NovaSwiftStory

/// PICT 8000, rlëD 8010, 8050-8055.
enum MainMenuAction: CaseIterable { case newPilot, openPilot, enterShip, setPrefs, aboutNova, quitNova }

struct MainMenuAssets {
    struct ButtonArt {
        let action: MainMenuAction
        let normal: CGImage
        let pressed: CGImage
        let size: CGSize
        /// In 1024×768 design space.
        let origin: CGPoint
        /// spïn 607 frame, centred at cölr `rollover`.
        let rolloverIcon: CGImage?
    }
    /// `cölr` Slide1-3 + `spïn` 608-610.
    struct SlideStrip {
        /// Frame 0 is retracted and matches PICT 8000; the last is fully extended.
        let frames: [CGImage]
        let origin: CGPoint
        let size: CGSize
    }

    let background: CGImage?
    let logo: CGImage?
    let logoSize: CGSize
    let buttons: [ButtonArt]
    let colr: ColrRes?
    let slides: [SlideStrip]
    let rolloverDefault: CGImage?
    let rolloverSize: CGSize

    // cölr #128 Button1-6 fallbacks, spïn 600-605 order.
    private static let fallbackPositions: [CGPoint] = [
        CGPoint(x: 349, y: 400), CGPoint(x: 344, y: 464), CGPoint(x: 345, y: 528),
        CGPoint(x: 555, y: 401), CGPoint(x: 581, y: 464), CGPoint(x: 580, y: 528),
    ]
    /// cölr #128 Slide1-3 fallbacks.
    private static let fallbackSlideAnchors: [CGPoint] = [
        CGPoint(x: 343, y: 399), CGPoint(x: 337, y: 462), CGPoint(x: 337, y: 526),
    ]

    static func load(_ game: NovaGame?) -> MainMenuAssets? {
        guard let game else { return nil }
        let colr = game.colr()
        let positions = colr?.buttonPositions ?? fallbackPositions
        func rle(_ id: Int) -> SpriteSheet? {
            guard let d = game.resources.resource(NovaType.rleD, id)?.data else { return nil }
            return try? RLED.decode(d)
        }
        func pict(_ id: Int) -> CGImage? {
            guard let d = game.resources.resource(NovaType.pict, id)?.data,
                  let s = PICT.decodeLogged(d, id: id) else { return nil }
            return s.makeCGImage()
        }

        // spïn 607: six icons in spïn 600-605 order plus the "ATMOS" wordmark.
        var rolloverFrames: [CGImage] = []
        var rolloverSize = CGSize(width: 136, height: 98)
        if let sheet = game.spinSheet(607) {
            rolloverFrames = sheet.frameCGImages(0..<sheet.frameCount).map(\.image)
            rolloverSize = CGSize(width: sheet.frameWidth, height: sheet.frameHeight)
        }

        // 0x004ad960.
        let specs: [(MainMenuAction, Int)] = [
            (.newPilot, 600), (.openPilot, 601), (.quitNova, 602),
            (.enterShip, 603), (.setPrefs, 604), (.aboutNova, 605),
        ]
        var buttons: [ButtonArt] = []
        for (i, spec) in specs.enumerated() {
            guard let sheet = game.spinSheet(spec.1) else { continue }
            let pair = sheet.frameCGImages(0...1)
            guard let n = pair.first(where: { $0.index == 0 })?.image,
                  let p = pair.first(where: { $0.index == 1 })?.image else { continue }
            buttons.append(.init(action: spec.0, normal: n, pressed: p,
                                 size: CGSize(width: sheet.frameWidth, height: sheet.frameHeight),
                                 origin: positions[min(i, positions.count - 1)],
                                 rolloverIcon: i < rolloverFrames.count ? rolloverFrames[i] : nil))
        }
        guard !buttons.isEmpty else { return nil }

        // spïn 606: a PICT sheet of 7 frames (rlëD in some data); take the last.
        var logo: CGImage?
        var logoSize = CGSize.zero
        if let spin = game.spin(606) {
            let tileW = spin.tileWidth, tileH = spin.tileHeight
            if let sheet = rle(spin.spriteID), let f = sheet.frameCGImage(0) {
                logo = f
                logoSize = CGSize(width: sheet.frameWidth, height: sheet.frameHeight)
            } else if let full = pict(spin.spriteID) {
                let w = tileW > 0 ? min(tileW, full.width) : full.width
                let h = tileH > 0 ? min(tileH, full.height) : full.height
                let lastFrame = max(0, spin.tilesDown - 1)
                let y = min(lastFrame * h, max(0, full.height - h))
                // Keep the raw opaque frame: keying out black replaces the backdrop with the logo's own stars.
                logo = full.cropping(to: CGRect(x: 0, y: y, width: w, height: h)) ?? full
                logoSize = CGSize(width: logo?.width ?? w, height: logo?.height ?? h)
            }
        }

        // PICT 8030-8032, `tilesDown` frames stacked (11/10/11), placed by cölr Slide1-3; panels slide in once.
        var slides: [MainMenuAssets.SlideStrip] = []
        let slideAnchors: [CGPoint] = colr.map { [$0.slide1, $0.slide2, $0.slide3] }
            ?? Self.fallbackSlideAnchors
        for (i, spinID) in [608, 609, 610].enumerated() {
            guard let spin = game.spin(spinID) else { continue }
            var frames: [CGImage] = []
            var frameSize = CGSize(width: spin.tileWidth, height: spin.tileHeight)
            if let sheet = rle(spin.spriteID) {
                frames = sheet.frameCGImages(0..<sheet.frameCount).map(\.image)
                frameSize = CGSize(width: sheet.frameWidth, height: sheet.frameHeight)
            } else if let full = pict(spin.spriteID) {
                let w = spin.tileWidth > 0 ? min(spin.tileWidth, full.width) : full.width
                let h = spin.tileHeight > 0 ? min(spin.tileHeight, full.height) : full.height
                guard h > 0 else { continue }
                let count = spin.tilesDown > 0 ? spin.tilesDown : full.height / max(1, h)
                frames = (0..<count).compactMap { row in
                    full.cropping(to: CGRect(x: 0, y: row * h, width: w, height: h))
                }
                frameSize = CGSize(width: w, height: h)
            }
            guard !frames.isEmpty else { continue }
            slides.append(.init(frames: frames,
                                origin: slideAnchors[min(i, slideAnchors.count - 1)],
                                size: frameSize))
        }

        return MainMenuAssets(background: pict(8000), logo: logo, logoSize: logoSize, buttons: buttons, colr: colr,
                              slides: slides,
                              rolloverDefault: rolloverFrames.count > 6 ? rolloverFrames[6] : rolloverFrames.last,
                              rolloverSize: rolloverSize)
    }

}

struct AuthenticMainMenuView: View {
    @EnvironmentObject private var model: AppModel
    let assets: MainMenuAssets

    @State private var appeared = false
    @State private var sheet: Sheet?
    @State private var hoveredAction: MainMenuAction?
    @State private var buttonFrames: [MainMenuAction: CGRect] = [:]
    @State private var trackedButton: MainMenuAction?
    @State private var pointerTracking = false
    @FocusState private var menuFocused: Bool
    @State private var slideFrame = 0
    @State private var slideTimer: Timer?
    /// `cölr` gives no delay; 1/20 s is our choice.
    private static let slideFrameInterval: TimeInterval = 1.0 / 20.0
    private enum Sheet: String, Identifiable {
        case newPilot, openPilot, settings, about, plugins, importData, acknowledgements
        var id: String { rawValue }
    }

    private let base = CGSize(width: 1024, height: 768)

    var body: some View {
        NovaCanvas(design: base, fit: .fit) { layout in
            ZStack(alignment: .topLeading) {
                Color.black

                if let bg = assets.background {
                    Image(decorative: bg, scale: 1)
                        .resizable().interpolation(.medium)
                        .novaPlace(layout, x: 0, y: 0, w: base.width, h: base.height)
                }

                slideStrips(layout: layout)

                if let logo = assets.logo, assets.logoSize.height > 0 {
                    // The logo bakes in surrounding art, so draw it opaque at cölr LogoX/Y (offsets 224-227) to land pixel-exact over PICT 8000.
                    let logoOrigin = assets.colr?.logo
                        ?? CGPoint(x: (base.width - assets.logoSize.width) / 2, y: 162)
                    Image(decorative: logo, scale: 1)
                        .resizable().interpolation(.medium)
                        .novaPlace(layout,
                                   x: logoOrigin.x, y: logoOrigin.y,
                                   w: assets.logoSize.width, h: assets.logoSize.height)
                        // No `scaleEffect`: it breaks the pixel-exact overlay.
                        .opacity(appeared ? 1 : 0)
                        .animation(.easeOut(duration: 0.6), value: appeared)
                }

                buttons(layout: layout)
                rolloverIndicator(layout: layout)
                pilotStatus(layout: layout)
                modernExtras   // port-added features not in the original menu
            }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .overlay { dialogOverlay }
        .focusable()
        .focusEffectDisabled()
        .focused($menuFocused)
        .onKeyPress(phases: .down) { press in menuKey(press) }
        .onDisappear {
            slideTimer?.invalidate()
            slideTimer = nil
        }
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { appeared = true }
            menuFocused = true
            startSlideAnimation()               // cölr Slide1-3 shutter flourish
            model.prepareAudioAndData()         // ensure main-menu background music is playing
        }
    }

    /// An overlay, not `.sheet`, which doubles the panel.
    @ViewBuilder private var dialogOverlay: some View {
        if let which = sheet {
            Group {
                switch which {
                case .newPilot:   NewPilotView(onClose: { sheet = nil })
                case .openPilot:  PilotListView(onClose: { sheet = nil })
                case .settings:   SettingsView(onClose: { sheet = nil })
                case .about:
                    // 0x00486120: dësc 32767.
                    if let game = model.data.game, let desc = game.desc(32767) {
                        DescTextDialog(title: "", text: AboutNovaText.text(game: game),
                                       graphicID: desc.pictureID, descID: 32767, onClose: { sheet = nil })
                    } else {
                        AboutView(onClose: { sheet = nil })
                    }
                case .plugins:    PluginsView(onClose: { sheet = nil })
                case .importData: DataSetupWizard(onClose: { sheet = nil }, startAtImport: true)
                case .acknowledgements: acknowledgements
                }
            }
            .transition(.opacity)
            .preferredColorScheme(.dark)
            .cursorCancel { sheet = nil }
            .cursorModal()
        }
    }

    /// `FUN_004873b0`: STR# 2002 labels, cölr menu colours and font, PICT 3000+class added below the knob. #276 no pilot, #275 creating one.
    @ViewBuilder private func pilotStatus(layout: NovaLayout) -> some View {
        let bright = assets.colr.map { color($0.menuColor1) } ?? novaAmber
        let dim = assets.colr.map { color($0.menuColor2) } ?? novaAmber.opacity(0.55)
        let cx = base.width / 2, cy = base.height / 2
        let fontSize = CGFloat(assets.colr.map { $0.menuFontSize > 0 ? $0.menuFontSize : 9 } ?? 9)
        let game = model.data.game

        if sheet == .newPilot {
            centredLine(s2002(MainMenuReadout.creatingPilotString), dim, fontSize, layout)
        } else if let save = model.roster.selected {
            if model.killedPilotID == save.id {
                centredLine(MainMenuReadout.killedLine(pilotName: save.displayName,
                                                       killedText: s2002(MainMenuReadout.killedString)),
                            dim, fontSize, layout)
            } else {
                ForEach(Array(MainMenuReadout.lines.enumerated()), id: \.offset) { _, line in
                    readoutText(lineText(line, save: save, game: game), lineIsLabel(line) ? dim : bright, fontSize,
                                x: cx + CGFloat(line.dx), baseline: cy + CGFloat(line.baselineDY), layout)
                }
                if let pict = targetingPict(shipType: save.player.shipType) {
                    let hd = game.flatMap { $0.shan(save.player.shipType)?.baseSpriteID }
                        .flatMap { HDGraphics.shared.tintedPortrait(baseSpriteID: $0, like: pict) }
                    Image(decorative: hd ?? pict, scale: 1)
                        .resizable().interpolation(hd == nil ? .none : .high)
                        .aspectRatio(contentMode: .fit)
                        // Transfer mode 0x22 (addOver).
                        .blendMode(.plusLighter)
                        .novaPlace(layout, x: cx - CGFloat(pict.width / 2),
                                   y: cy + CGFloat(MainMenuReadout.shipPictTopDY),
                                   w: CGFloat(pict.width), h: CGFloat(pict.height))
                }
            }
        } else if slideSettled(2) {
            centredLine(s2002(MainMenuReadout.noPilotString), dim, fontSize, layout)
        }
    }

    private func s2002(_ i: Int) -> String { model.data.game?.stringList(2002)?.string(at: i) ?? "" }

    /// The original puts the glyph box top at baseline − font size.
    private func readoutText(_ text: String, _ colour: Color, _ size: CGFloat,
                             x: CGFloat, baseline: CGFloat, _ layout: NovaLayout) -> some View {
        Text(text)
            .font(.custom(assets.colr?.menuFont.isEmpty == false ? assets.colr!.menuFont : NovaFontRole.body.family,
                          size: size * layout.scale))
            .foregroundStyle(colour)
            .lineLimit(1)
            .fixedSize()
            .frame(width: layout.length(400), height: layout.length(size * 1.5), alignment: .topLeading)
            .position(layout.point(x + 200, baseline - size + size * 0.75))
    }

    private func centredLine(_ text: String, _ colour: Color, _ size: CGFloat,
                             _ layout: NovaLayout) -> some View {
        let half = CGFloat(MainMenuReadout.centredLineHalfWidth)
        let baseline = base.height / 2 + CGFloat(MainMenuReadout.centredLineBaselineDY)
        return Text(text)
            .font(.custom(assets.colr?.menuFont.isEmpty == false ? assets.colr!.menuFont : NovaFontRole.body.family,
                          size: size * layout.scale))
            .foregroundStyle(colour)
            .lineLimit(1)
            .fixedSize()
            .frame(width: layout.length(half * 2), height: layout.length(size * 1.5))
            .position(layout.point(base.width / 2, baseline - size + size * 0.75))
    }

    private func lineText(_ line: MainMenuReadout.Line, save: PilotSave, game: NovaGame?) -> String {
        switch line.kind {
        case .label(let i): return s2002(i)
        case .value(let f): return readoutValue(f, save: save, game: game)
        }
    }

    private func lineIsLabel(_ line: MainMenuReadout.Line) -> Bool {
        if case .label = line.kind { return true }
        return false
    }

    private func readoutValue(_ field: MainMenuReadout.Line.Field, save: PilotSave, game: NovaGame?) -> String {
        let ship = game?.ship(save.player.shipType)
        switch field {
        case .pilotName:    return save.displayName
        case .shipName:     return save.snapshot.shipName
        case .shipClass:    return ship?.displayName ?? ""
        case .shipSubtitle: return ship?.subtitle ?? ""
        case .combatRating: return game.map { OriginalText(game: $0).combatRating(save.player.combatRating) } ?? save.snapshot.ratingTitle
        case .legalStatus:  return legalStatusText(save, game: game)
        case .date:
            let d = save.player.date
            let ch = game?.startingChar()
            let str137 = game?.stringList(137)
            return MainMenuReadout.date(day: d.day, month: d.month, year: d.year,
                                        prefix: ch?.datePrefix ?? "", suffix: ch?.dateSuffix ?? "",
                                        str137: { str137?.string(at: $0) })
        }
    }

    /// 0x00468d90 / 0x00468af0: STR# 134; #396 "N/A" with no usable stellar or a xenophobic government.
    private func legalStatusText(_ save: PilotSave, game: NovaGame?) -> String {
        guard let game else { return "" }
        return LegalStatus.label(inSystem: save.player.currentSystem, player: save.player, game: game)
    }

    /// 3000 + class − 128, else the class sharing its hull sprite (`FUN_004aeda0`).
    private func targetingPict(shipType id: Int) -> CGImage? {
        guard let game = model.data.game, let graphics = model.uiGraphics else { return nil }
        if game.resources.resource(NovaType.pict, 3000 + id - 128) != nil {
            return graphics.pict(3000 + id - 128)
        }
        guard let base = game.shan(id)?.baseSpriteID,
              let donor = game.ships().map(\.id).sorted()
                .first(where: { $0 < id && game.shan($0)?.baseSpriteID == base }),
              game.resources.resource(NovaType.pict, 3000 + donor - 128) != nil
        else { return nil }
        return graphics.pict(3000 + donor - 128)
    }

    private func slideSettled(_ index: Int) -> Bool {
        guard index < assets.slides.count else { return true }
        return slideFrame >= assets.slides[index].frames.count - 1
    }

    @ViewBuilder private func slideStrips(layout: NovaLayout) -> some View {
        ForEach(Array(assets.slides.enumerated()), id: \.offset) { _, strip in
            let idx = min(slideFrame, strip.frames.count - 1)
            Image(decorative: strip.frames[idx], scale: 1)
                .resizable().interpolation(.medium)
                .novaPlace(layout, x: strip.origin.x, y: strip.origin.y,
                           w: strip.size.width, h: strip.size.height)
        }
    }

    private func startSlideAnimation() {
        slideTimer?.invalidate()
        let last = assets.slides.map(\.frames.count).max().map { $0 - 1 } ?? 0
        guard last > 0 else { return }
        slideFrame = 0
        // snd 602 at start, 603 on landing (`FUN_0048bfb0`).
        let landings = assets.slides.map { $0.frames.count - 1 }
        for _ in landings { model.audio.playMenuSlide(landed: false) }
        slideTimer = Timer.scheduledTimer(withTimeInterval: Self.slideFrameInterval,
                                          repeats: true) { timer in
            Task { @MainActor in
                slideFrame += 1
                for landing in landings where landing == slideFrame { model.audio.playMenuSlide(landed: true) }
                if slideFrame >= last {
                    slideFrame = last
                    timer.invalidate()
                    slideTimer = nil
                }
            }
        }
    }

    /// Fallback (444, 465) is the base cölr #128.
    @ViewBuilder private func rolloverIndicator(layout: NovaLayout) -> some View {
        let origin = assets.colr?.rollover ?? CGPoint(x: 444, y: 465)
        let size = assets.rolloverSize
        ZStack {
            if let icon = currentRolloverIcon {
                Image(decorative: icon, scale: 1)
                    .resizable().interpolation(.medium)
                    .transition(.opacity.combined(with: .scale(scale: 0.82)))
                    .id(hoveredAction)
            }
        }
        .animation(.easeOut(duration: 0.15), value: hoveredAction)
        .novaPlace(layout, x: origin.x, y: origin.y, w: size.width, h: size.height)
        .opacity(appeared ? 1 : 0)
        .animation(.easeOut(duration: 0.4).delay(0.55), value: appeared)
    }

    private var currentRolloverIcon: CGImage? {
        guard let hoveredAction, let art = assets.buttons.first(where: { $0.action == hoveredAction })
        else { return assets.rolloverDefault }
        return art.rolloverIcon ?? assets.rolloverDefault
    }

    private func color(_ c: NovaColor) -> Color {
        Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    private var modernExtras: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                extraButton("Plugins", "puzzlepiece.extension.fill") { sheet = .plugins }
                #if os(macOS)
                extraButton("Plugin Editor", "hammer.fill") { model.screen = .editor }
                #endif
                Spacer()
            }
            .padding(.leading, 20)
            .padding(.bottom, 18)
        }
        .opacity(appeared ? 1 : 0)
        .animation(.easeOut(duration: 0.4).delay(0.5), value: appeared)
    }

    private func extraButton(_ label: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        CursorButton { model.audio.play(.uiSelect); action() } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                Text(label).font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
        }
        .foregroundStyle(.white.opacity(0.85))
    }

    private func buttons(layout: NovaLayout) -> some View {
        ForEach(Array(assets.buttons.enumerated()), id: \.offset) { i, art in
            MenuSpriteButton(art: art,
                             pressed: trackedButton == art.action,
                             pointerHeld: pointerTracking,
                             onHoverChange: { isHovering in
                                 if isHovering {
                                     hoveredAction = art.action
                                 } else if hoveredAction == art.action {
                                     hoveredAction = nil
                                 }
                             },
                             onFrame: { buttonFrames[art.action] = $0 },
                             action: { activate(art.action) },
                             track: trackPointer(at:),
                             release: releasePointer(at:))
                .novaPlace(layout, origin: art.origin, size: art.size)
                // The original draws each button only after its row's shutter lands.
                .opacity(slideSettled(MainMenuReadout.slideIndex(forButton: i)) ? 1 : 0)
                .allowsHitTesting(slideSettled(MainMenuReadout.slideIndex(forButton: i)))
        }
    }

    /// 0x004872a0; X = Acknowledgements (dësc 32766).
    private func menuKey(_ press: KeyPress) -> KeyPress.Result {
        guard sheet == nil, press.modifiers.isEmpty || press.modifiers == .shift else { return .ignored }
        switch press.characters.lowercased() {
        case "n": activate(.newPilot)
        case "o": activate(.openPilot)
        case "q": activate(.quitNova)
        case "e": activate(.enterShip)
        case "p": activate(.setPrefs)
        case "a": activate(.aboutNova)
        case "x":
            model.audio.play(.uiSelect)
            sheet = .acknowledgements
        default: return .ignored
        }
        return .handled
    }

    @ViewBuilder private var acknowledgements: some View {
        // dësc 32766 may carry a movie.
        DescTextDialog(title: "", text: model.data.game?.descText(32766) ?? "",
                       graphicID: model.data.game?.desc(32766)?.pictureID, descID: 32766,
                       onClose: { sheet = nil })
    }

    private func button(at point: CGPoint) -> MainMenuAction? {
        for (i, art) in assets.buttons.enumerated()
        where slideSettled(MainMenuReadout.slideIndex(forButton: i)) {
            if buttonFrames[art.action]?.contains(point) == true { return art.action }
        }
        return nil
    }

    /// `FUN_004861b0`: snd 600 on press or entering a button, 601 on leaving all.
    private func trackPointer(at point: CGPoint) {
        let hit = button(at: point)
        if !pointerTracking {
            pointerTracking = true
            trackedButton = hit
            if hit != nil { model.audio.playMenuButton(down: true) }
        } else if hit != trackedButton {
            model.audio.playMenuButton(down: hit != nil)
            trackedButton = hit
        }
    }

    private func releasePointer(at point: CGPoint) {
        let hit = button(at: point)
        pointerTracking = false
        trackedButton = nil
        guard let hit else { return }
        model.audio.playMenuButton(down: false)
        perform(hit)
    }

    /// `FUN_0048bc20`: snd 600, wait, snd 601, act.
    private func activate(_ action: MainMenuAction) {
        model.audio.playMenuTransition { perform(action) }
    }

    private func perform(_ action: MainMenuAction) {
        switch action {
        case .newPilot: sheet = .newPilot
        case .openPilot: sheet = .openPilot
        case .enterShip:
            // Don't silently resume the newest save when the pilot is ambiguous.
            if !model.enterShip() { sheet = .openPilot }
        case .setPrefs: sheet = .settings
        case .aboutNova: sheet = .about
        case .quitNova:
            #if os(macOS)
            NSApplication.shared.terminate(nil)
            #endif
        }
    }
}

private struct MenuSpriteButton: View {
    let art: MainMenuAssets.ButtonArt
    let pressed: Bool
    let pointerHeld: Bool
    var onHoverChange: (Bool) -> Void = { _ in }
    let onFrame: (CGRect) -> Void
    let action: () -> Void
    /// The drag reports beyond this button so the menu tracks all six (`FUN_004861b0`).
    let track: (CGPoint) -> Void
    let release: (CGPoint) -> Void
    @State private var hovering = false

    var body: some View {
        let highlighted = pressed || (hovering && !pointerHeld)
        Image(decorative: highlighted ? art.pressed : art.normal, scale: 1)
            .resizable().interpolation(.medium)
            .scaleEffect(pressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.1), value: highlighted)
            .contentShape(Rectangle())
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { onFrame(geo.frame(in: .global)) }
                    .onChange(of: geo.frame(in: .global)) { _, new in onFrame(new) }
            })
            .cursorClickable(action)
            #if !os(tvOS)
            .onHover { h in
                hovering = h
                onHoverChange(h)
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { track($0.location) }
                    .onEnded { release($0.location) }
            )
            #endif
    }
}

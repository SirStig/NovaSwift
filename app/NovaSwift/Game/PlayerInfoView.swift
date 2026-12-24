import SwiftUI
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory

/// DITL #1017; frame PICTs 8518-8520; tab labels STR# 150 36-39.
struct PlayerInfoView: View {
    let graphics: SpaceportGraphics
    @ObservedObject var pilot: PilotStore
    /// nil leaves those rows out.
    var shipFigures: PlayerInfoPages.ShipFigures? = nil
    var onJettison: (() -> Void)?
    var onDone: () -> Void
    /// 0x0049a3a0. Empty = no extra close key.
    var closeToken: String = ""

    @State private var tab: Tab = .general
    /// 0x0049a3a0 / 0x00499c10.
    @FocusState private var keyFocus: Bool
    /// STR# 2002 #291.
    @State private var confirmingJettison = false
    enum Tab: CaseIterable { case general, cargo, extras, honors }

    private var game: NovaGame { graphics.game }
    private static let stockFrameSize = CGSize(width: 413, height: 227)

    private var ditl: DITLPlacement {
        let stock = DITLPlacement(game, 1017, window: Self.stockFrameSize)
        return DITLPlacement(game, 1017, window: stock.windowSize)
    }
    private var frameSize: CGSize { ditl.window }

    var body: some View {
        GeometryReader { geo in
            let scale = novaFrameScale(frame: frameSize, viewport: geo.size)
            frameBody
                .cursorScaleEffect(scale)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    @ViewBuilder private var frameBody: some View {
        let space = NovaSpace(width: frameSize.width, height: frameSize.height)
        let d = ditl
        let paneRect = d.rect(5, top: 40, left: 4, bottom: 181, right: 409)
        let jettison = d.rect(6, top: 195, left: 60, bottom: 220, right: 210)
        let done = d.rect(0, top: 195, left: 293, bottom: 220, right: 392)
        ZStack(alignment: .topLeading) {
            frameArt
            tabButton(.general, SpaceportLabel.infoGeneral, "General", d.rect(1, top: 8, left: 7, bottom: 33, right: 106))
            tabButton(.cargo,   SpaceportLabel.infoCargo,   "Cargo",   d.rect(2, top: 8, left: 107, bottom: 33, right: 206))
            tabButton(.extras,  SpaceportLabel.infoExtras,  "Extras",  d.rect(3, top: 8, left: 207, bottom: 33, right: 306))
            tabButton(.honors,  SpaceportLabel.infoHonors,  "Honors",  d.rect(4, top: 8, left: 307, bottom: 33, right: 406))

            ScrollView(showsIndicators: false) {
                pane
            }
            .cursorScrollable()
            .frame(width: paneRect.width, height: paneRect.height)
            .clipped()
            .ditlPlace(space, d, paneRect)

            // 0x004a1c40, 0x0046f140.
            if tab == .cargo, onJettison != nil, pages.canJettison {
                NovaButton(graphics: graphics,
                           title: graphics.buttonLabel(SpaceportLabel.jettisonCargo, fallback: "Jettison Cargo"),
                           ditl: jettison) {
                    confirmingJettison = true
                }
                .ditlPlace(space, d, jettison)
            }

            NovaButton(graphics: graphics,
                       title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                       ditl: done, action: onDone)
                .ditlPlace(space, d, done)
        }
        .frame(width: frameSize.width, height: frameSize.height, alignment: .topLeading)
        .focusable()
        .focusEffectDisabled()
        .focused($keyFocus)
        .onAppear {
            keyFocus = true
            DispatchQueue.main.async { keyFocus = true }
        }
        .onKeyPress(phases: .down) { press in handleKey(press) }
        .cursorCancel(onDone)
        .classicConfirm(isPresented: $confirmingJettison,
                                prompt: game.stringList(2002)?.string(at: 291) ?? "",
                                okTitle: graphics.buttonLabel(50, fallback: "Yes"),
                                cancelTitle: graphics.buttonLabel(51, fallback: "No"), fit: false) { onJettison?() }
    }

    func cyclePage(reverse: Bool) {
        let all = Tab.allCases
        let i = all.firstIndex(of: tab) ?? 0
        tab = all[(i + (reverse ? all.count - 1 : 1)) % all.count]
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .tab:
            cyclePage(reverse: press.modifiers.contains(.shift))
            return .handled
        case .return, .escape:
            onDone()
            return .handled
        default:
            if !closeToken.isEmpty, press.characters.lowercased() == closeToken {
                onDone()
                return .handled
            }
            return .ignored
        }
    }

    @ViewBuilder private var frameArt: some View {
        if let top = graphics.pict(8518), let mid = graphics.pict(8519), let bottom = graphics.pict(8520) {
            VStack(spacing: 0) {
                Image(decorative: top, scale: 1).resizable().frame(height: 40)
                Image(decorative: mid, scale: 1).resizable()
                Image(decorative: bottom, scale: 1).resizable().frame(height: 40)
            }
            .frame(width: frameSize.width, height: frameSize.height)
        } else {
            RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.12))
                .frame(width: frameSize.width, height: frameSize.height)
        }
    }

    private func tabButton(_ t: Tab, _ labelIndex: Int, _ fallback: String, _ rect: CGRect) -> some View {
        InfoTabButton(graphics: graphics,
                      title: graphics.buttonLabel(labelIndex, fallback: fallback),
                      selected: tab == t) { tab = t }
            .ditlPlace(NovaSpace(width: frameSize.width, height: frameSize.height), ditl, rect)
    }


    private var pages: PlayerInfoPages { PlayerInfoPages(game: game, player: pilot.state) }

    /// 0x0049a540.
    @ViewBuilder private var pane: some View {
        switch tab {
        case .general:
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    gridColumn(pages.leftColumn(shipFigures), labelWidth: 75, valueWidth: 120)
                    gridColumn(pages.rightColumn(shipFigures), labelWidth: 70, valueWidth: 120)
                }
                NovaText(pages.dailyEconomy(), size: 10, width: 393, align: .leading)
            }
            .padding(.top, 4).padding(.leading, 6)
        case .cargo:
            paneText(pages.cargo(shipCapacity: PilotEconomy.shipCargoCapacity(pilot.state, galaxy: Galaxy(game: game)),
                                 fleetCapacity: PilotEconomy.cargoCapacity(pilot.state, galaxy: Galaxy(game: game))))
        case .extras:
            paneText(pages.extras(tradeInValue: PilotEconomy.tradeInValue(pilot.state, game: game)))
        case .honors:
            paneText(pages.honors())
        }
    }

    private func paneText(_ s: String) -> some View {
        NovaText(s, size: 10, width: 393, align: .leading)
            .padding(.top, 4).padding(.leading, 6)
    }

    private func gridColumn(_ rows: [PlayerInfoPages.Row], labelWidth: CGFloat, valueWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(rows, id: \.self) { row in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    NovaText(row.label, size: 9, color: Color(white: 0.6), width: labelWidth, align: .leading)
                    NovaText(row.value, size: 9, width: valueWidth, align: .leading)
                }
            }
        }
    }
}

private struct InfoTabButton: View {
    let graphics: SpaceportGraphics
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ThreeStateButtonArt(slices: graphics.buttonSlices(selected ? .clicked : .normal),
                                totalWidth: 99, label: title,
                                state: selected ? .clicked : .normal,
                                labelColor: selected ? Color(white: 0.75) : .white)
            .contentShape(Rectangle())
        }
        .buttonStyle(.novaPlain)
    }
}

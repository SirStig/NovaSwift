import SwiftUI
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory

/// Default tons per Buy/Sell tap; the original buys one per click.
private let tradeStep = 10

/// Fixed 4x5 grid of 83x54 tiles scrolling by row; DITL #1002/#1004 item 4: (9,8)-(342,279).
private let gridTileSize = CGSize(width: 83, height: 54)
private let gridCols = 4
private let gridRows = 5
private let gridSlotCount = gridCols * gridRows
private let gridHeight = gridTileSize.height * CGFloat(gridRows)

/// Arrow keys on the 4-wide shop grid (0x004903c0 / 0x00493fc0); nil if not an arrow.
private func gridMove(_ key: KeyEquivalent, from index: Int, count: Int) -> Int? {
    let target: Int
    switch key {
    case .leftArrow: target = index - 1
    case .rightArrow: target = index + 1
    case .upArrow: target = index - gridCols
    case .downArrow: target = index + gridCols
    default: return nil
    }
    return (0..<count).contains(target) ? target : index
}


/// A commodity row or one of up to two junk rows, tradeable both ways (0x0048c730). `cargoID` keys `state.cargo`: 0-5 standard, 128+ junk.
private struct TradeRow: Identifiable {
    let cargoID: Int
    let name: String
    let level: PriceLevel
    let price: Int
    var disaster = false
    /// Both junk rows can name the same junk, so key by commodity and level.
    var id: Int { cargoID * 8 + level.rawValue }
}

struct TradeCenterView: View {
    let graphics: SpaceportGraphics
    let spob: SpobRes
    @ObservedObject var pilot: PilotStore
    let galaxy: Galaxy
    var onLiveSync: () -> Void = {}
    var onDone: () -> Void
    @Environment(\.novaTheme) private var theme

    @State private var selected = 0
    /// The quantity prompt (DLOG 1003) does one transaction; a plain click moves `tradeStep` tons (0x0049e8e0).
    @State private var qtyMode: TradeQtyMode?
    private enum TradeQtyMode { case buy, sell }
    @FocusState private var keysFocused: Bool
    private var game: NovaGame { graphics.game }
    /// Prices follow reputation and domination; disasters override; rank `PriceMod` never applies to commodities.
    private var market: [TradeRow] {
        LandedServices.tradeRows(at: spob, state: pilot.state, game: game).map { row in
            let name = Commodity.standard(cargoID: row.cargoID).map(game.commodityName)
                ?? game.junk(row.cargoID)?.name ?? "\(row.cargoID)"
            return TradeRow(cargoID: row.cargoID, name: name, level: row.level, price: row.price, disaster: row.disaster)
        }
    }

    // DITL #1001 on PICT 8510 (426x252). Items 1/15/16 lie below the frame and are unused.
    var body: some View {
        Group {
            if let frame = graphics.frame(.trade) {
                let d = DITLPlacement(graphics.game, 1001, frame: frame)
                NovaMenu(frame: frame, overlay: true) { space in
                    let header = d.rect(2, top: 9, left: 38, bottom: 26, right: 390)
                    list.frame(width: header.width, alignment: .top).ditlPlace(space, d, header)
                    statusLine.ditlPlace(space, d, d.rect(14, top: 190, left: 41, bottom: 214, right: 387))
                    let buyRect = d.rect(12, top: 221, left: 60, bottom: 246, right: 159)
                    NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.buy, fallback: "Buy"),
                               ditl: buyRect, enabled: canBuy,
                               onQuantity: canBuy ? { qtyMode = .buy } : nil) { buy(tradeStep) }
                        .ditlPlace(space, d, buyRect)
                    let sellRect = d.rect(13, top: 221, left: 166, bottom: 246, right: 265)
                    NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.sell, fallback: "Sell"),
                               ditl: sellRect, enabled: canSell,
                               onQuantity: canSell ? { qtyMode = .sell } : nil) { sell(tradeStep) }
                        .ditlPlace(space, d, sellRect)
                    let doneRect = d.rect(0, top: 221, left: 272, bottom: 246, right: 371)
                    NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                               ditl: doneRect, action: onDone)
                        .ditlPlace(space, d, doneRect)
                }
            } else {
                fallback
            }
        }
        .cursorDefault(onDone)
        .cursorCancel(onDone)
        .sheet(isPresented: Binding(get: { qtyMode != nil }, set: { if !$0 { qtyMode = nil } })) {
            if let mode = qtyMode {
                // Prefilled with the maximum.
                let upper = qtyUpperBound(mode)
                TradeQuantityPrompt(title: misc(371, "Enter quantity:"), range: 1...max(1, upper), initial: upper,
                                    onConfirm: { qty in
                                        qtyMode = nil
                                        if mode == .buy { buy(qty) } else { sell(qty) }
                                    },
                                    onCancel: { qtyMode = nil })
                    .cursorHost()
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($keysFocused)
        .onAppear { keysFocused = true }
        .onKeyPress(phases: .down) { press in tradeKey(press) }
    }

    /// Keys (0x0048d5a0 / 0x0048c730): Tab, Shift-Tab, up/down cycle rows; b buys, s sells, Return/Escape closes.
    private func tradeKey(_ press: KeyPress) -> KeyPress.Result {
        let n = market.count
        switch press.key {
        case .tab:
            guard n > 0 else { return .handled }
            selected = press.modifiers.contains(.shift) ? (selected + n - 1) % n : (selected + 1) % n
            return .handled
        case .downArrow: if n > 0 { selected = (selected + 1) % n }; return .handled
        case .upArrow: if n > 0 { selected = (selected + n - 1) % n }; return .handled
        case .return, .escape: onDone(); return .handled
        default: break
        }
        switch press.characters.lowercased() {
        case "b": if canBuy { buy(tradeStep) }; return .handled
        case "s": if canSell { sell(tradeStep) }; return .handled
        default: return .ignored
        }
    }

    /// Buy `min(fleet free, credits / price, 32000)`, sell `min(held, 32000)`.
    private func qtyUpperBound(_ mode: TradeQtyMode) -> Int {
        guard let c = current else { return 1 }
        switch mode {
        case .buy:
            let afford = c.price > 0 ? pilot.state.credits / c.price : 32000
            return min(pilot.cargoFree(galaxy: galaxy), afford, 32000)
        case .sell:
            return min(pilot.held(cargo: c.cargoID, game: game), 32000)
        }
    }

    // Column widths sum to the DITL rows' 352px; rows are 13px.
    private var list: some View {
        VStack(spacing: 0) {
            // STR# 2002 headers (0x0048d6f0): #197, level #200, hold #198 (fleet larger than ship) else #199.
            HStack(spacing: 0) {
                NovaText(misc(197, "Commodity"), size: 10, color: .gray, width: 160)
                NovaText(misc(200, "Price"), size: 10, color: .gray, width: 62, align: .center)
                NovaText("", size: 10, color: .gray, width: 70, align: .center)
                NovaText(misc(shipCapacity < pilot.cargoCapacity(galaxy: galaxy) ? 198 : 199, "Hold"),
                         size: 10, color: .gray, width: 60, align: .trailing)
            }
            .frame(height: 17, alignment: .top)
            ForEach(Array(market.enumerated()), id: \.offset) { i, row in
                let held = pilot.held(cargo: row.cargoID, game: game)
                HStack(spacing: 0) {
                    NovaText(row.name, size: 10, color: theme.listText, width: 160)
                    NovaText(rowLabel(row), size: 10, color: rowLabelColor(row), width: 62, align: .center)
                    NovaText("\(row.price)", size: 10, color: theme.listText, width: 70, align: .center)
                    NovaText(held > 0 ? "\(held)" : "—", size: 10, color: held > 0 ? theme.listText : .gray, width: 60, align: .trailing)
                }
                .frame(height: 13)
                .background(i == selected ? theme.listHilite : theme.listBkgnd)
                .contentShape(Rectangle())
                .onTapGesture { selected = i }
                .cursorClickable { selected = i }
            }
        }
    }

    /// DITL #1001 item 14, original status text (0x0048d6f0): mission/junk cargo, free space (ship and freighter escorts), first disaster.
    private var statusLine: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                NovaText(LandedServices.tradeStatus(state: pilot.state, game: game,
                                                    shipCapacity: shipCapacity,
                                                    fleetCapacity: pilot.cargoCapacity(galaxy: galaxy),
                                                    junkRows: Set(market.map(\.cargoID).filter { $0 >= 128 }))
                            .replacingOccurrences(of: "\r", with: "\n"),
                         size: 10, color: .gray, width: 346, align: .leading)
                if let line = LandedServices.tradeDisasterLine(at: spob.id, state: pilot.state, game: game) {
                    NovaText(line, size: 10, color: Color(red: 1, green: 0.55, blue: 0.3), width: 346, align: .leading)
                }
            }
        }
        .cursorScrollable()
        .frame(width: 346, height: 24)
    }

    private var shipCapacity: Int { PilotEconomy.shipCargoCapacity(pilot.state, galaxy: galaxy) }

    private func misc(_ n: Int, _ fallback: String) -> String {
        let s = game.stringList(2002)?.string(at: n) ?? ""
        return s.isEmpty ? fallback : s
    }

    private var current: TradeRow? {
        market.indices.contains(selected) ? market[selected] : nil
    }
    private var canBuy: Bool {
        guard let c = current else { return false }
        return pilot.state.credits >= c.price && pilot.cargoFree(galaxy: galaxy) > 0
    }
    private var canSell: Bool {
        guard let c = current else { return false }
        return pilot.held(cargo: c.cargoID, game: game) > 0
    }
    private func buy(_ tons: Int) {
        guard let c = current else {
            Log.spaceport.error("Trade buy tapped with no commodity row selected at spöb \(spob.id, privacy: .public) — no-op")
            return
        }
        let free = pilot.cargoFree(galaxy: galaxy)
        let bought = pilot.buyCargo(id: c.cargoID, tons: min(tons, 32000), unitPrice: c.price, cargoFree: free)
        if bought == 0 {
            Log.spaceport.notice("Trade buy no-op at spöb \(spob.id, privacy: .public): cargo=\(c.cargoID, privacy: .public) price=\(c.price, privacy: .public)cr/ton credits=\(pilot.state.credits, privacy: .public) cargoFree=\(free, privacy: .public)")
        } else {
            Log.spaceport.debug("Trade bought \(bought, privacy: .public)t of cargo \(c.cargoID, privacy: .public) @ \(c.price, privacy: .public)cr/ton at spöb \(spob.id, privacy: .public)")
            onLiveSync()
        }
    }
    private func sell(_ tons: Int) {
        guard let c = current else {
            Log.spaceport.error("Trade sell tapped with no commodity row selected at spöb \(spob.id, privacy: .public) — no-op")
            return
        }
        let held = pilot.held(cargo: c.cargoID, game: game)
        let sold = pilot.sellCargo(id: c.cargoID, tons: min(tons, 32000), unitPrice: c.price, game: game)
        if sold == 0 {
            Log.spaceport.notice("Trade sell no-op at spöb \(spob.id, privacy: .public): cargo=\(c.cargoID, privacy: .public) held=\(held, privacy: .public) — nothing to sell")
        } else {
            Log.spaceport.debug("Trade sold \(sold, privacy: .public)t of cargo \(c.cargoID, privacy: .public) @ \(c.price, privacy: .public)cr/ton at spöb \(spob.id, privacy: .public)")
            onLiveSync()
        }
    }
    private func rowLabel(_ row: TradeRow) -> String {
        if row.disaster, let up = LandedServices.disasterRaised(cargoID: row.cargoID, at: spob.id, state: pilot.state, game: game) {
            return misc(up ? 204 : 205, row.level.label)
        }
        return row.level.label
    }
    private func rowLabelColor(_ row: TradeRow) -> Color { levelColor(row.level) }
    private func levelColor(_ l: PriceLevel) -> Color {
        switch l {
        case .low:  return Color(red: 0.5, green: 0.9, blue: 0.5)
        case .high: return Color(red: 1, green: 0.5, blue: 0.5)
        default:    return .white
        }
    }

    private var fallback: some View {
        VStack {
            ForEach(Array(market.enumerated()), id: \.offset) { _, r in
                Text("\(r.name)  \(rowLabel(r))  \(r.price)cr")
                    .foregroundStyle(.white)
            }
            PadFallbackButton("Done", action: onDone)
        }.padding()
    }
}

struct PadFallbackButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 5)
                .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.novaPlain)
    }
}


struct OutfitterView: View {
    let graphics: SpaceportGraphics
    let spob: SpobRes
    @ObservedObject var pilot: PilotStore
    let galaxy: Galaxy
    var showHints: Bool = false
    var onLiveSync: () -> Void = {}
    var onDone: () -> Void
    @EnvironmentObject private var appModel: AppModel

    @State private var selectedID: Int?
    @State private var topRow = 0
    @State private var hintDismissed = false
    @FocusState private var gridFocused: Bool
    @State private var qtyPromptMode: QtyPromptMode?
    private enum QtyPromptMode { case buy, sell }
    private var game: NovaGame { graphics.game }
    private var diplomacy: Diplomacy { galaxy.makeDiplomacy() }
    /// Units beyond this were bought this visit and sell back at full price, the rest at half (EC-07).
    @State private var ownedAtOpen: [Int: Int]?
    /// As 0x0046a220: tech and daily `BuyRandom`; Availability/Require (Flags 0x4000/0x0100) hide only unowned; owned buy-backs merged (spöb Flags2 0x0400, oütf Flags 0x0800); then Flags 0x1000 suppression and DispWeight sort.
    private var stock: [OutfRes] { outfitList(owned: pilot.state.outfits) }

    private func outfitList(owned: [Int: Int]) -> [OutfRes] {
        SpaceportShops.outfitList(game: game, spob: spob, state: pilot.state, diplomacy: diplomacy, owned: owned)
    }

    private func ownedAtOpen(_ o: OutfRes) -> Int? { ownedAtOpen.map { $0[o.id] ?? 0 } }

    private var sellOnlyIDs: Set<Int> {
        SpaceportShops.outfitSellOnlyIDs(game: game, spob: spob, state: pilot.state, diplomacy: diplomacy)
    }
    private var selected: OutfRes? {
        stock.first { $0.id == selectedID } ?? stock.first
    }
    private func lockState(for o: OutfRes) -> LockState {
        game.lockState(for: o, pilot: pilot.state, at: spob, diplomacy: diplomacy)
    }

    var body: some View {
        outfitterBody
            .onAppear {
                if ownedAtOpen == nil {
                    PilotEconomy.openOutfitter(&pilot.state)      // EC-09: stock bank -> owned
                    ownedAtOpen = pilot.state.outfits
                }
            }
            .onDisappear {
                // EC-28: Flags 0x0010 items and charts are zeroed on exit.
                let before = pilot.state.outfits
                PilotEconomy.closeOutfitter(&pilot.state, game: game)
                if pilot.state.outfits != before { pilot.save() }
            }
            .cursorCancel(onDone)
            .focusable().focusEffectDisabled().focused($gridFocused)
            .onAppear { gridFocused = true }
            .onKeyPress(phases: .down) { press in
                let ids = stock.map(\.id)
                guard let cur = ids.firstIndex(of: selectedID ?? ids.first ?? -1),
                      let next = gridMove(press.key, from: cur, count: ids.count) else { return .ignored }
                selectedID = ids[next]
                let row = next / gridCols
                if row < currentTopRow { topRow = row } else if row >= currentTopRow + gridRows { topRow = row - gridRows + 1 }
                return .handled
            }
            .gameHint(GameHints.outfitter, active: showHints, dismissed: $hintDismissed)
            .animation(.easeInOut(duration: 0.25), value: hintDismissed)
            .sheet(isPresented: Binding(get: { qtyPromptMode != nil }, set: { if !$0 { qtyPromptMode = nil } })) {
                if let mode = qtyPromptMode, let o = selected {
                    TradeQuantityPrompt(title: "How many \(o.lowercasePluralDisplayName)?",
                                         range: 1...max(1, qtyUpperBound(mode, o)), initial: max(1, qtyUpperBound(mode, o)), unitLabel: "items",
                                         onConfirm: { qty in transact(mode, o, qty); qtyPromptMode = nil },
                                         onCancel: { qtyPromptMode = nil })
                        .cursorHost()
                }
            }
    }

    private func qtyUpperBound(_ mode: QtyPromptMode, _ o: OutfRes) -> Int {
        switch mode {
        case .buy:
            guard pilot.canBuyOutfit(o, galaxy: galaxy) else { return 1 }
            let cost = pilot.effectiveCost(o, galaxy: galaxy)
            let affordable = cost > 0 ? pilot.state.credits / cost : Int.max
            let cap = pilot.maxInstallable(o, galaxy: galaxy)
            return cap > 0 ? min(affordable, max(0, cap - pilot.owned(outfit: o.id))) : affordable
        case .sell:
            return pilot.owned(outfit: o.id)
        }
    }

    private func transact(_ mode: QtyPromptMode, _ o: OutfRes, _ qty: Int) {
        switch mode {
        case .buy:
            let bought = pilot.buyOutfit(o, count: qty, galaxy: galaxy)
            Log.spaceport.debug("Outfitter bought \(bought, privacy: .public)× outfit \(o.id, privacy: .public) (\(o.name, privacy: .public)) at spöb \(spob.id, privacy: .public)")
            if bought > 0 { onLiveSync() }
        case .sell:
            let sold = pilot.sellOutfit(o, count: qty, galaxy: galaxy, ownedAtOpen: ownedAtOpen(o))
            Log.spaceport.debug("Outfitter sold \(sold, privacy: .public)× outfit \(o.id, privacy: .public) (\(o.name, privacy: .public)) at spöb \(spob.id, privacy: .public)")
            if sold > 0 { onLiveSync() }
        }
    }

    @ViewBuilder private var outfitterBody: some View {
        if let frame = graphics.frame(.outfit) {
            let d = DITLPlacement(graphics.game, 1002, frame: frame)
            let pane = d.delta(5, stock: CGRect(x: 354, y: 10, width: 192, height: 267))
            let pict = d.delta(7, stock: CGRect(x: 557, y: 8, width: 200, height: 200))
            NovaMenu(frame: frame, overlay: true) { space in
                grid.frame(width: gridTileSize.width * CGFloat(gridCols), height: gridHeight)
                    .clipped()
                    .ditlPlace(space, d, 4, stock: CGRect(x: 9, y: 8, width: 333, height: 271), at: -373.5, -152.5)
                NovaIconButton(graphics: graphics, systemName: "arrowtriangle.up.fill",
                               enabled: currentTopRow > 0) { scroll(-1) }
                    .ditlPlace(space, d, 9, stock: CGRect(x: 148, y: 288, width: 25, height: 25), at: -234.5, 127.5)
                NovaIconButton(graphics: graphics, systemName: "arrowtriangle.down.fill",
                               enabled: currentTopRow < maxTopRow) { scroll(1) }
                    .ditlPlace(space, d, 10, stock: CGRect(x: 178, y: 288, width: 25, height: 25), at: -204.5, 127.5)
                detail.frame(width: 190 + pane.dw, height: 265 + pane.dh, alignment: .topLeading)
                    .clipped().novaPlace(space, -28.5 + pane.dx, -150.5 + pane.dy)
                if let o = selected, let pic = graphics.outfitPicture(o) {
                    Image(decorative: pic, scale: 1).interpolation(.high).resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 200 + pict.dw, height: 200 + pict.dh).clipped()
                        .novaPlace(space, 174.5 + pict.dx, -152.5 + pict.dy)
                }
                info(space, d)
                buttons(space, d)
            }
        } else {
            fallback
        }
    }

    private var rowCount: Int { max(1, (stock.count + gridCols - 1) / gridCols) }
    private var maxTopRow: Int { max(0, rowCount - gridRows) }
    private var currentTopRow: Int { min(topRow, maxTopRow) }
    private func scroll(_ delta: Int) { topRow = min(max(currentTopRow + delta, 0), maxTopRow) }
    private var visibleItems: [OutfRes?] {
        let start = currentTopRow * gridCols
        let end = min(start + gridSlotCount, stock.count)
        var items: [OutfRes?] = start < end ? stock[start..<end].map { $0 } : []
        items += Array(repeating: nil, count: gridSlotCount - items.count)
        return items
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(gridTileSize.width), spacing: 0), count: gridCols), spacing: 0) {
            ForEach(Array(visibleItems.enumerated()), id: \.offset) { _, o in
                if let o {
                    ItemTile(name: o.outfitterGridName, image: graphics.outfitPicture(o),
                             quantity: pilot.owned(outfit: o.id),
                             selected: (selectedID ?? stock.first?.id) == o.id,
                             locked: lockState(for: o) == .locked)
                        .onTapGesture { selectedID = o.id }
                        .cursorClickable { selectedID = o.id }
                } else {
                    Color.clear.frame(width: gridTileSize.width, height: gridTileSize.height)
                }
            }
        }
        .gridPaging(currentPage: currentTopRow, pageCount: maxTopRow + 1) { topRow = $0 }
    }

    private var detail: some View {
        ScrollView(showsIndicators: false) {
            if let o = selected {
                NovaText(game.descText(o.id - 128 + 3000), size: 10, width: 184, align: .leading)
                    .padding(.top, 3).padding(.leading, 3)
            }
        }
        .cursorScrollable()
        .cursorScrollable()
    }

    private func info(_ space: NovaSpace, _ d: DITLPlacement) -> some View {
        let o = selected
        // "You Have" is the credit balance, not the owned count (that is the tile badge).
        return VStack(alignment: .leading, spacing: 8) {
            infoRow("Item Price:", o.map { pilot.effectiveCost($0, galaxy: galaxy).creditsAbbreviated } ?? "—")
            infoRow("You Have:", pilot.state.credits.creditsAbbreviated)
            infoRow("Item Mass:", o.map { "\($0.mass) tons" } ?? "—")
            infoRow("Free Mass:", "\(pilot.freeMass(galaxy: galaxy)) tons")
            infoRow("Cargo:", "\(pilot.cargoUsed())/\(pilot.cargoCapacity(galaxy: galaxy)) tons")
        }
        .frame(width: 150, alignment: .leading)
        .ditlPlace(space, d, 8, stock: CGRect(x: 618, y: 214, width: 135, height: 100), at: 235, 53)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            NovaText(label, size: 11, color: .gray, width: 74, align: .leading)
            NovaText(value, size: 11, width: 90, align: .leading, shrinkToFit: true)
        }
    }

    @ViewBuilder private func buttons(_ space: NovaSpace, _ d: DITLPlacement) -> some View {
        let o = selected
        let sellOnly = sellOnlyIDs
        let canBuy = o.map {
            SpaceportShops.canBuyOutfit($0, game: game, galaxy: galaxy, spob: spob, state: pilot.state,
                                        diplomacy: diplomacy, sellOnly: sellOnly)
        } ?? false
        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.buy, fallback: "Buy"),
                   width: 73, enabled: canBuy,
                   onQuantity: canBuy ? { qtyPromptMode = .buy } : nil) {
            guard let o else {
                Log.spaceport.error("Outfitter buy tapped with no outfit selected at spöb \(spob.id, privacy: .public) — no-op")
                return
            }
            if pilot.buyOutfit(o, galaxy: galaxy) {
                Log.spaceport.debug("Bought outfit \(o.id, privacy: .public) (\(o.name, privacy: .public)) at spöb \(spob.id, privacy: .public) for \(o.cost, privacy: .public)cr")
                onLiveSync()
            } else {
                Log.spaceport.notice("Outfitter buy no-op at spöb \(spob.id, privacy: .public): outfit=\(o.id, privacy: .public) cost=\(o.cost, privacy: .public) credits=\(pilot.state.credits, privacy: .public) freeMass=\(pilot.freeMass(galaxy: galaxy), privacy: .public) — insufficient credits, mass, or max-installed reached")
            }
        }
        .ditlPlace(space, d, 6, stock: CGRect(x: 288, y: 289, width: 99, height: 25), at: -94, 128)
        let canSell = o.map { pilot.canSellOutfit($0) } ?? false
        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.sell, fallback: "Sell"),
                   width: 73, enabled: canSell,
                   onQuantity: canSell ? { qtyPromptMode = .sell } : nil) {
            guard let o else {
                Log.spaceport.error("Outfitter sell tapped with no outfit selected at spöb \(spob.id, privacy: .public) — no-op")
                return
            }
            if pilot.sellOutfit(o, galaxy: galaxy, ownedAtOpen: ownedAtOpen(o)) {
                Log.spaceport.debug("Sold outfit \(o.id, privacy: .public) (\(o.name, privacy: .public)) at spöb \(spob.id, privacy: .public) for \(o.cost, privacy: .public)cr")
                onLiveSync()
            } else {
                // 0x0048ea70: a sale that would leave free mass negative sounds snd 153.
                appModel.audio.play(.beep4)
                Log.spaceport.notice("Outfitter sell no-op at spöb \(spob.id, privacy: .public): outfit=\(o.id, privacy: .public) — none owned, unsellable, or free mass would go negative")
            }
        }
        .ditlPlace(space, d, 3, stock: CGRect(x: 394, y: 289, width: 99, height: 25), at: 12, 128)
        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                   width: 73, action: onDone)
            .ditlPlace(space, d, 0, stock: CGRect(x: 500, y: 289, width: 99, height: 25), at: 118, 128)
    }

    private var fallback: some View {
        VStack { Text("Outfitter").foregroundStyle(.white); PadFallbackButton("Done", action: onDone) }.padding()
    }
}


struct ShipyardView: View {
    let graphics: SpaceportGraphics
    let spob: SpobRes
    @ObservedObject var pilot: PilotStore
    let galaxy: Galaxy
    var onLiveSync: () -> Void = {}
    var onDone: () -> Void
    @EnvironmentObject private var appModel: AppModel

    @State private var selectedID: Int?
    @State private var topRow = 0
    @State private var showInfo = false
    /// Christening prompt (0x00492f30, DLOG 3001). Cancel keeps the old hull, but the class roll is still redrawn.
    @State private var namingShip: ShipRes?
    @State private var showNamePrompt = false
    @State private var nameDraft = ""
    @FocusState private var gridFocused: Bool
    private var game: NovaGame { graphics.game }
    /// `shïp.Flags3` 0x0100/0x0200 hulls are hidden when Availability/Require fail and you don't fly one.
    private var stock: [ShipRes] {
        SpaceportShops.shipyardList(game: game, spob: spob, state: pilot.state)
    }
    /// After tech markdown, rank scale and rounding, less trade-in (EC-09).
    private func netPrice(_ s: ShipRes) -> Int { pilot.netPrice(of: s, at: spob, galaxy: galaxy) }
    private var selected: ShipRes? { stock.first { $0.id == selectedID } ?? stock.first }
    private func lockState(for s: ShipRes) -> LockState {
        game.lockState(for: s, pilot: pilot.state)
    }

    var body: some View {
        ZStack {
            shipyardMenu
            if showInfo {
                ZStack {
                    Color.black.opacity(0.6).ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { showInfo = false }
                        .transition(.opacity)
                    ShipInfoView(graphics: graphics, ship: selected,
                                 priceText: selected.map {
                                     netPrice($0).creditsAbbreviated
                                 },
                                 onDone: { showInfo = false })
                        .transition(.opacity)
                }
                .cursorCancel { showInfo = false }
                .cursorModal()
            }
        }
        .cursorCancel(onDone)
        .animation(.easeOut(duration: 0.15), value: showInfo)
        .classicTextPrompt(isPresented: $showNamePrompt,
                           prompt: namingShip.map { PilotFactory.purchasePrompt($0, game: game) } ?? "",
                           text: $nameDraft,
                           onOK: { answer in
                               guard let s = namingShip else { return }
                               namingShip = nil
                               let price = netPrice(s)
                               if pilot.buyShip(s, at: spob, galaxy: galaxy, shipName: answer) {
                                   Log.spaceport.debug("Bought ship \(s.id, privacy: .public) (\(s.name, privacy: .public)) at spöb \(spob.id, privacy: .public) for \(price, privacy: .public)cr")
                                   onLiveSync()
                               } else {
                                   Log.spaceport.notice("Shipyard buy no-op at spöb \(spob.id, privacy: .public): ship=\(s.id, privacy: .public) netPrice=\(price, privacy: .public) credits=\(pilot.state.credits, privacy: .public) — insufficient credits or already owned")
                               }
                           },
                           onCancel: {
                               // 0x00492f30 redraws the class roll after the prompt closes, Cancel included (EC-11).
                               if let s = namingShip { pilot.beginShipPurchase(s) }
                               namingShip = nil
                           })
        .focusable().focusEffectDisabled().focused($gridFocused)
        .onAppear { gridFocused = true }
        .onKeyPress(phases: .down) { press in
            let ids = stock.map(\.id)
            guard let cur = ids.firstIndex(of: selectedID ?? ids.first ?? -1),
                  let next = gridMove(press.key, from: cur, count: ids.count) else { return .ignored }
            selectedID = ids[next]
            let row = next / gridCols
            if row < currentTopRow { topRow = row } else if row >= currentTopRow + gridRows { topRow = row - gridRows + 1 }
            return .handled
        }
    }

    @ViewBuilder private var shipyardMenu: some View {
        if let frame = graphics.frame(.shipyard) {
            let d = DITLPlacement(graphics.game, 1004, frame: frame)
            let pane = d.delta(5, stock: CGRect(x: 354, y: 10, width: 192, height: 267))
            let pict = d.delta(7, stock: CGRect(x: 557, y: 8, width: 200, height: 200))
            NovaMenu(frame: frame, overlay: true) { space in
                grid.frame(width: gridTileSize.width * CGFloat(gridCols), height: gridHeight)
                    .clipped()
                    .ditlPlace(space, d, 4, stock: CGRect(x: 9, y: 8, width: 333, height: 271), at: -373.5, -152.5)
                NovaIconButton(graphics: graphics, systemName: "arrowtriangle.up.fill",
                               enabled: currentTopRow > 0) { scroll(-1) }
                    .ditlPlace(space, d, 11, stock: CGRect(x: 141, y: 288, width: 25, height: 25), at: -241.5, 126.5)
                NovaIconButton(graphics: graphics, systemName: "arrowtriangle.down.fill",
                               enabled: currentTopRow < maxTopRow) { scroll(1) }
                    .ditlPlace(space, d, 12, stock: CGRect(x: 171, y: 288, width: 25, height: 25), at: -211.5, 126.5)
                detail.frame(width: 190 + pane.dw, height: 265 + pane.dh, alignment: .topLeading)
                    .clipped().novaPlace(space, -28.5 + pane.dx, -150.5 + pane.dy)
                if let s = selected, let picture = shipPicture(s) {
                    ShipyardPictureView(picture: picture)
                        .frame(width: 200 + pict.dw, height: 200 + pict.dh).clipped()
                        .novaPlace(space, 174.5 + pict.dx, -152.5 + pict.dy)
                }
                info(space, d)
                buttons(space, d)
            }
        } else {
            fallback
        }
    }

    private var rowCount: Int { max(1, (stock.count + gridCols - 1) / gridCols) }
    private var maxTopRow: Int { max(0, rowCount - gridRows) }
    private var currentTopRow: Int { min(topRow, maxTopRow) }
    private func scroll(_ delta: Int) { topRow = min(max(currentTopRow + delta, 0), maxTopRow) }
    private var visibleItems: [ShipRes?] {
        let start = currentTopRow * gridCols
        let end = min(start + gridSlotCount, stock.count)
        var items: [ShipRes?] = start < end ? stock[start..<end].map { $0 } : []
        items += Array(repeating: nil, count: gridSlotCount - items.count)
        return items
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(gridTileSize.width), spacing: 0), count: gridCols), spacing: 0) {
            ForEach(Array(visibleItems.enumerated()), id: \.offset) { _, s in
                if let s {
                    let picture = shipPicture(s)
                    ItemTile(name: s.displayName, image: picture?.image,
                             pixelated: picture?.isDedicated == false,
                             selected: (selectedID ?? stock.first?.id) == s.id,
                             locked: lockState(for: s) == .locked)
                        .onTapGesture { selectedID = s.id }
                        .cursorClickable { selectedID = s.id }
                } else {
                    Color.clear.frame(width: gridTileSize.width, height: gridTileSize.height)
                }
            }
        }
        // Arrows move selection (0x008722b0); Space is item 10, Info.
        .gridPaging(currentPage: currentTopRow, pageCount: maxTopRow + 1,
                    keyboard: GridKeyboardSelection(
                        selectedIndex: stock.firstIndex { $0.id == (selectedID ?? stock.first?.id) },
                        count: stock.count,
                        onSelect: { selectedID = stock[$0].id },
                        onSpace: { if selected != nil { showInfo = true } })) { topRow = $0 }
    }

    private func shipPicture(_ s: ShipRes) -> (image: CGImage, isDedicated: Bool)? {
        if let pic = graphics.shipPicture(s) { return (pic, true) }
        if let frame = graphics.shipFallbackPicture(s) { return (frame, false) }
        Log.spaceport.error("Shipyard: no shipyard picture or flight sprite for ship \(s.id, privacy: .public) (\(s.name, privacy: .public)) — tile will show placeholder icon")
        return nil
    }

    /// `dësc` 13000-13767, one per hull from ship 128.
    private func classDescription(_ s: ShipRes) -> String {
        SpaceportShops.classDescription(s, game: game)
    }

    private var detail: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 3) {
                if let s = selected {
                    NovaText(s.displayName, size: 12, weight: .bold)
                    NovaText("Cargo: \(s.cargoSpace) tons", size: 10)
                    NovaText("Free mass: \(s.freeMass) tons", size: 10)
                    NovaText("Shield / Armor: \(s.shield) / \(s.armor)", size: 10)
                    NovaText("Guns / Turrets: \(s.maxGuns) / \(s.maxTurrets)", size: 10)
                    let blurb = classDescription(s)
                    if !blurb.isEmpty {
                        NovaText(blurb, size: 10, width: 184, align: .leading)
                            .padding(.top, 4)
                    }
                }
            }
            .padding(.top, 3).padding(.leading, 3)
            .frame(width: 190, alignment: .leading)
        }
        .cursorScrollable()
    }

    private func info(_ space: NovaSpace, _ d: DITLPlacement) -> some View {
        let s = selected
        return VStack(alignment: .leading, spacing: 10) {
            infoRow("Price:", s.map { netPrice($0).creditsAbbreviated } ?? "—")
            infoRow("Trade-in:", pilot.tradeInValue(at: spob, galaxy: galaxy).creditsAbbreviated)
            infoRow("You Have:", pilot.state.credits.creditsAbbreviated)
        }
        .ditlPlace(space, d, 8, stock: CGRect(x: 614, y: 214, width: 143, height: 100), at: 232, 52)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            NovaText(label, size: 11, color: .gray, width: 66, align: .leading)
            NovaText(value, size: 11, width: 100, align: .leading, shrinkToFit: true)
        }
    }

    @ViewBuilder private func buttons(_ space: NovaSpace, _ d: DITLPlacement) -> some View {
        let s = selected
        let canBuy = s.map {
            SpaceportShops.canBuyShip($0, game: game, galaxy: galaxy, spob: spob, state: pilot.state)
        } ?? false
        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.info, fallback: "Info"),
                   width: 63, enabled: s != nil) { showInfo = true }
            .ditlPlace(space, d, 9, stock: CGRect(x: 253, y: 289, width: 89, height: 25), at: -129.5, 128)
        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.buyShip, fallback: "Buy Ship"),
                   width: 83, enabled: canBuy,
                   // 0x00492f30: Buy with nothing selected or an unbuyable hull sounds snd 153.
                   onRefused: { appModel.audio.play(.beep4) }) {
            guard let s else {
                Log.spaceport.error("Shipyard buy tapped with no ship selected at spöb \(spob.id, privacy: .public) — no-op")
                return
            }
            nameDraft = PilotFactory.purchaseSuggestedName(s)
            namingShip = s
            showNamePrompt = true
        }
        .ditlPlace(space, d, 0, stock: CGRect(x: 365, y: 289, width: 109, height: 25), at: -18, 128)
        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.done, fallback: "Done"),
                   width: 83, action: onDone)
            .ditlPlace(space, d, 6, stock: CGRect(x: 480, y: 289, width: 109, height: 25), at: 98, 128)
    }

    private var fallback: some View {
        VStack { Text("Shipyard").foregroundStyle(.white); PadFallbackButton("Done", action: onDone) }.padding()
    }
}


struct BarView: View {
    let graphics: SpaceportGraphics
    let spob: SpobRes
    @ObservedObject var pilot: PilotStore
    let galaxy: Galaxy
    var onDone: () -> Void

    @EnvironmentObject private var appModel: AppModel

    @State private var showGambling = false
    /// Previous race winner, reset whenever the bar opens (EC-26).
    @State private var raceBet = LandedServices.RaceBet()
    /// With no credits the original (0x0047c8e0) shows STR# 2002 #361.
    @State private var showBrokeAlert = false
    @State private var showHire = false
    @State private var showHolovid = false
    @StateObject private var services = AppGameServices()
    @State private var engine: StoryEngine?
    @State private var nextOffer = 0
    @State private var showStoryGuide = false
    @State private var storyGuideFocusKey: String?
    private var game: NovaGame { graphics.game }
    private var barText: String {
        let t = game.descText(spob.id + 9872)
        return t.isEmpty ? "The spaceport bar is quiet tonight." : t
    }

    // DITL #1013 on PICT 8503 (263x185); items 3/5/7-9 lie below the frame and are unused.
    // As the original (0x00448670), eligible bar missions are offered in turn by DispWeight: first after 0.25 s, then 0.5-1 s apart.
    var body: some View {
        ZStack {
            Group {
                if let frame = graphics.frame(.bar) {
                    let d = DITLPlacement(graphics.game, 1013, frame: frame)
                    NovaMenu(frame: frame, overlay: true) { space in
                        let text = d.rect(6, top: 10, left: 16, bottom: 116, right: 246)
                        ScrollView(showsIndicators: false) {
                            NovaText(barText, size: 10, width: text.width, align: .leading)
                        }
                        .cursorScrollable()
                        .frame(width: text.width, height: text.height)
                        .ditlPlace(space, d, text)
                        let hire = d.rect(4, top: 125, left: 6, bottom: 151, right: 152)
                        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.hireEscort, fallback: "Hire Escort"),
                                   ditl: hire, enabled: pilot.canAddEscort()) { showHire = true }
                            .ditlPlace(space, d, hire)
                        let holo = d.rect(2, top: 154, left: 6, bottom: 180, right: 152)
                        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.holovid, fallback: "Holovid"),
                                   ditl: holo) { showHolovid = true }
                            .ditlPlace(space, d, holo)
                        let gamble = d.rect(1, top: 125, left: 156, bottom: 151, right: 255)
                        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.gamble, fallback: "Gamble"),
                                   ditl: gamble) { openGambling() }
                            .ditlPlace(space, d, gamble)
                        let leave = d.rect(0, top: 154, left: 156, bottom: 180, right: 255)
                        NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.leave, fallback: "Leave"),
                                   ditl: leave, action: onDone)
                            .ditlPlace(space, d, leave)
                    }
                } else {
                    VStack {
                        Text(barText).foregroundStyle(.white).padding()
                        HStack {
                            PadFallbackButton("Gamble") { openGambling() }
                            PadFallbackButton("Leave", action: onDone)
                        }
                    }
                }
            }

            if let offer = services.pendingOffer {
                ZStack {
                    Color.black.opacity(0.5).ignoresSafeArea().transition(.opacity)
                    MissionSingleDialog(graphics: graphics, offer: offer, offered: [offer.mission],
                                        onPage: { _ in },
                                        onAccept: { accept(offer) }, onDecline: { decline(offer) },
                                        storylineTag: storylineTag(for: offer.mission.id),
                                        onOpenStoryline: storylineTag(for: offer.mission.id).map { t in { openStoryline(t.key) } },
                                        mapPreselect: engine?.offerHighlightSystem(for: offer.mission))
                }
                .cursorCancel { decline(offer) }
                .cursorModal()
            }

            if showGambling {
                ZStack {
                    Color.black.opacity(0.5).ignoresSafeArea()
                        .onTapGesture { showGambling = false }
                        .transition(.opacity)
                    GamblingView(graphics: graphics, pilot: pilot, raceBet: $raceBet, onDone: { showGambling = false })
                }
                .cursorCancel { showGambling = false }
                .cursorModal()
            }

            if showHire {
                ZStack {
                    Color.black.opacity(0.5).ignoresSafeArea()
                        .onTapGesture { showHire = false }
                        .transition(.opacity)
                    HireEscortView(graphics: graphics, spob: spob, pilot: pilot, galaxy: galaxy,
                                   onDone: { showHire = false })
                }
                .cursorCancel { showHire = false }
                .cursorModal()
            }

            if showHolovid {
                ZStack {
                    Color.black.opacity(0.5).ignoresSafeArea()
                        .onTapGesture { showHolovid = false }
                        .transition(.opacity)
                    HolovidView(graphics: graphics, spob: spob, pilot: pilot,
                                onDone: { showHolovid = false })
                }
                .cursorCancel { showHolovid = false }
                .cursorModal()
            }
        }
        .cursorCancel(onDone)
        .overlay { StoryTextOverlay(services: services) }
        .onAppear { services.onCloseSpaceportScreen = onDone }   // a `Q` from an accept leaves the bar
        .task(id: nextOffer) { await offerPatron(after: nextOffer == 0 ? 15 : 30 + Int.random(in: 0..<30)) }
        .storylineGuideSheet(isPresented: $showStoryGuide, game: game, player: { pilot.state },
                             storylineKey: storyGuideFocusKey)
        .novaAlert(game.stringList(2002)?.string(at: 361) ?? "You have no money to gamble with.",
                   isPresented: $showBrokeAlert, buttons: [.cancel("OK")])
    }

    private func openGambling() {
        if pilot.state.credits < 1 { showBrokeAlert = true } else { showGambling = true }
    }

    /// Ticks are 60 Hz (0x00448670).
    private func offerPatron(after ticks: Int) async {
        try? await Task.sleep(nanoseconds: UInt64(ticks) * 1_000_000_000 / 60)
        guard !Task.isCancelled, services.pendingOffer == nil else { return }
        let e = StoryEngine(game: game, player: pilot.state, services: services,
                            seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id))
        engine = e
        let mission = e.nextLaneOffer(at: .bar, spob: spob.id)
        pilot.state = e.player                                   // the offer context latch
        guard let mission else {
            Log.spaceport.debug("Bar at spöb \(spob.id, privacy: .public): no more bar missions this visit")
            return
        }
        Log.spaceport.debug("Bar patron offers mission \(mission.id, privacy: .public) at spöb \(spob.id, privacy: .public)")
        if !e.present(mission) {
            // A can't-refuse offer with no text activates silently.
            pilot.state = e.player
            pilot.save()
            nextOffer += 1
        }
    }

    private func accept(_ offer: MissionOffer) {
        guard let engine else { return }
        _ = engine.accept(offer.mission.id)
        pilot.state = engine.player
        pilot.save()
        services.pendingOffer = nil
        nextOffer += 1
    }

    private func decline(_ offer: MissionOffer) {
        guard let engine else { return }
        engine.decline(offer.mission.id)
        pilot.state = engine.player
        pilot.save()
        services.pendingOffer = nil
        nextOffer += 1
    }

    private func storylineTag(for missionID: Int) -> MissionStorylineTag? {
        guard appModel.settings.showMissionStorylineTags else { return nil }
        return appModel.data.storylineTags[missionID]
    }

    private func openStoryline(_ key: String) {
        storyGuideFocusKey = key
        showStoryGuide = true
    }
}


struct HolovidView: View {
    let graphics: SpaceportGraphics
    let spob: SpobRes
    @ObservedObject var pilot: PilotStore
    var onDone: () -> Void
    @EnvironmentObject private var appModel: AppModel

    private var game: NovaGame { graphics.game }

    /// 0x0047d180: opens with snd 151, closes with snd 152.
    private func leave() {
        appModel.audio.play(.beep3)
        onDone()
    }

    private var stationGovt: Int? { spob.government >= 128 ? spob.government : nil }

    /// `NewsPic < 128` means the generic PICT 9000.
    private var newsPictID: Int {
        if let g = stationGovt.flatMap({ game.govt($0) }), g.newsPic >= 128 { return g.newsPic }
        return 9000
    }

    /// The original shows one item (MS-20): local crön news, else generic STR# 8101.
    private var headline: String {
        StoryEngine(game: game, player: pilot.state,
                    seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id) &+ 1).newsHeadline()
    }
    private var news: [String] {
        let engine = StoryEngine(game: game, player: pilot.state,
                                 seed: StoryEngine.landingSeed(player: pilot.state, spobID: spob.id))
        let cron = engine.stationNews(forGovt: stationGovt)
        return cron.isEmpty ? engine.genericNews().map { [$0] } ?? [] : cron
    }

    var body: some View {
        holovidBody
            .onAppear { appModel.audio.play(.beep2) }
            .cursorCancel(leave)
    }

    @ViewBuilder private var holovidBody: some View {
        let items = news
        let storyText = items.isEmpty
            ? " " + OriginalText(game: game).misc(191)
            : items.joined(separator: "\n\n")
        let bodyText = headline.isEmpty ? storyText : headline + "\n\n" + storyText
        if let frame = graphics.pict(newsPictID) {
            let fw = CGFloat(frame.width), fh = CGFloat(frame.height)
            let textW = fw * 0.80
            NovaMenu(frame: frame, overlay: true) { space in
                ScrollView(showsIndicators: false) {
                    NovaText(bodyText, size: 11, width: textW, align: .leading)
                }
                .cursorScrollable()
                .frame(width: textW, height: fh * 0.58, alignment: .topLeading)
                .novaPlace(space, -textW / 2, -fh / 2 + 20)
                NovaButton(graphics: graphics,
                           title: graphics.buttonLabel(SpaceportLabel.leave, fallback: "Leave"),
                           width: 96, action: leave)
                    .novaPlace(space, -48, fh / 2 - 40)
            }
        } else {
            VStack(spacing: 12) {
                NovaText("Galactic News Network", size: 14, weight: .bold)
                ScrollView(showsIndicators: false) {
                    NovaText(bodyText, size: 11, width: 300, align: .leading)
                }
                .cursorScrollable()
                .frame(width: 300, height: 200)
                NovaButton(graphics: graphics,
                           title: graphics.buttonLabel(SpaceportLabel.leave, fallback: "Leave"),
                           width: 96, action: leave)
            }
            .padding(20)
            .frame(width: 360)
            .background(Color(white: 0.08))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(novaAmber.opacity(0.35)))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .novaResponsive()
        }
    }
}

struct ShipyardPictureView: View {
    let picture: (image: CGImage, isDedicated: Bool)

    var body: some View {
        if picture.isDedicated {
            Image(decorative: picture.image, scale: 1)
                .interpolation(.high).resizable().aspectRatio(contentMode: .fill)
        } else {
            let native = CGSize(width: picture.image.width, height: picture.image.height)
            let cappedScale: CGFloat = 4
            let size = CGSize(width: native.width * cappedScale, height: native.height * cappedScale)
            Image(decorative: picture.image, scale: 1)
                .interpolation(.none).resizable()
                .frame(width: size.width, height: size.height)
        }
    }
}


struct ItemTile: View {
    let name: String
    let image: CGImage?
    var pixelated: Bool = false
    var quantity: Int = 0
    var selected: Bool = false
    var locked: Bool = false
    @Environment(\.novaTheme) private var theme

    // `cölr.gridDim`/`gridBright` borders (0x404040 / 0xFF0000 in stock).
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            VStack(spacing: 0) {
                if let image {
                    Image(decorative: image, scale: 1)
                        .interpolation(pixelated ? .none : .high)
                        .resizable().scaledToFit()
                        .padding(.top, 1)
                } else {
                    Image(systemName: "shippingbox").foregroundStyle(.gray)
                }
                Spacer(minLength: 0)
                NovaText(name, size: 10, width: gridTileSize.width, align: .center)
            }
            if quantity > 0 {
                NovaText("\(quantity)", size: 10, align: .trailing)
                    .padding(.trailing, 2).padding(.top, 1)
            }
        }
        .frame(width: gridTileSize.width, height: gridTileSize.height)
        .overlay(Rectangle().strokeBorder(selected ? theme.gridBright : theme.gridDim, lineWidth: 1))
        .opacity(locked ? 0.45 : 1)
        .saturation(locked ? 0 : 1)
        .contentShape(Rectangle())
    }
}


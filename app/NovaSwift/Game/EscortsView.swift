import SwiftUI
import NovaSwiftEngine
import NovaSwiftStory
import NovaSwiftKit

/// Recreation of DLOG/DITL #1022 "Escorts" (424×259, frame PICT #8513), opened by hailing your own escort.
/// Upgrade/Sell/Release don't fit inside the frame (DITL items 4-7 sit below it), so they go in a strip under it.
struct EscortsView: View {
    var graphics: SpaceportGraphics? = nil
    var escorts: [GameScene.EscortInfo] = []
    var records: [EscortRecord] = []
    var game: NovaGame? = nil
    var currentOrder: EscortOrder? = nil
    var onCommand: (EscortOrder) -> Void = { _ in }
    /// AI-35: orders go to one EscortType group (nil all, 0 fighters, 1 medium, 2 warships, 3 freighters) and Return to Hangar exists.
    /// Nil closure keeps whole-wing orders.
    var onGroupCommand: ((_ category: Int?, _ command: Int) -> Void)? = nil
    /// STR# 2002 #140-#149.
    var strings: StringListRes? = nil
    @State private var group: Int? = nil
    @Environment(\.novaTheme) private var theme
    var onRelease: (Int) -> Void = { _ in }
    var pilot: PlayerState? = nil
    /// No charge yet; applied on leaving a shipyard stellar (EC-22).
    var onUpgrade: (Int) -> Void = { _ in }
    var onCancelUpgrade: (Int) -> Void = { _ in }
    var onSell: (Int) -> Void = { _ in }
    var onCancelSale: (Int) -> Void = { _ in }
    var onClose: () -> Void = {}

    /// Entity id, not record id: fighters have no `EscortRecord`.
    @State private var selectedEntityID: Int? = nil

    private static let framePICT = 8513
    private static let frameW: CGFloat = 424
    private static let frameH: CGFloat = 259
    private static let actionBarH: CGFloat = 42
    private let space = NovaSpace(width: frameW, height: frameH)

    private var hasEscorts: Bool { !escorts.isEmpty }

    private func record(for e: GameScene.EscortInfo) -> EscortRecord? {
        guard let rid = e.recordID else { return nil }
        return records.first { $0.id == rid }
    }
    private var selectedEscort: GameScene.EscortInfo? {
        guard let eid = selectedEntityID else { return nil }
        return escorts.first { $0.id == eid }
    }
    private var selectedRecord: EscortRecord? {
        guard let sel = selectedEscort else { return nil }
        return record(for: sel)
    }

    var body: some View {
        VStack(spacing: 0) {
            frameLayer
            actionBar
        }
        .frame(width: Self.frameW, alignment: .top)
        .background(Color(white: 0.06))
        .cursorCancel(onClose)
    }


    /// From the data's DITL #1022 so plug-in layouts move items; stock rects as fallback.
    private var ditl: DITLPlacement {
        DITLPlacement(game ?? graphics?.game, 1022, window: space.size)
    }

    private var frameLayer: some View {
        let d = ditl
        let summary = d.rect(9, top: 9, left: 14, bottom: 67, right: 206)
        let order = d.rect(11, top: 79, left: 14, bottom: 131, right: 206)
        let list = d.rect(10, top: 30, left: 217, bottom: 230, right: 417)
        return ZStack(alignment: .topLeading) {
            art

            VStack(spacing: 3) {
                NovaText(hasEscorts ? "Escort Wing" : "No escorts",
                         size: 12, color: hasEscorts ? .white : Color(white: 0.5), weight: .bold)
                NovaText(hasEscorts ? "\(escorts.count) ship\(escorts.count == 1 ? "" : "s") under command"
                                    : "Capture or hire ships to command",
                         size: 10, color: Color(white: 0.6), width: max(0, summary.width - 12), align: .center)
            }
            .frame(width: summary.width, height: summary.height)
            .ditlPlace(space, d, summary)

            NovaText(hasEscorts ? "Order: \(currentOrder?.title ?? "Mixed")" : "—",
                     size: 11, color: hasEscorts ? novaAmber : Color(white: 0.4),
                     width: max(0, order.width - 12), align: .center)
                .frame(width: order.width, height: order.height)
                .ditlPlace(space, d, order)

            roster
                .frame(width: list.width, height: list.height)
                .ditlPlace(space, d, list)

            commandButton(.aggressive, d.rect(2, top: 141, left: 29, bottom: 167, right: 175), d)
            commandButton(.defensive, d.rect(3, top: 169, left: 29, bottom: 195, right: 175), d)
            commandButton(.evasive, d.rect(1, top: 197, left: 29, bottom: 223, right: 175), d)
            commandButton(.hold, d.rect(0, top: 225, left: 29, bottom: 251, right: 175), d)
        }
        .frame(width: Self.frameW, height: Self.frameH, alignment: .topLeading)
    }

    private var art: some View {
        Group {
            if let img = graphics?.pict(Self.framePICT) {
                Image(decorative: img, scale: 1).resizable().interpolation(.high)
            } else {
                Rectangle().fill(Color(white: 0.1))
            }
        }
        .frame(width: Self.frameW, height: Self.frameH)
    }


    @ViewBuilder
    private var roster: some View {
        if hasEscorts {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(escorts) { escortRow($0) }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cursorScrollable()
        } else {
            NovaText("No escorts under your command.", size: 11, color: Color(white: 0.55),
                     width: 168, align: .center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func escortRow(_ e: GameScene.EscortInfo) -> some View {
        let selected = selectedEntityID == e.id
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                NovaText(e.name, size: 11, color: .white, width: 118, align: .leading, weight: .semibold,
                         shrinkToFit: true)
                Spacer(minLength: 0)
                if e.isFighter { fighterLabel } else if let rec = record(for: e) { originLabel(rec) }
            }
            HStack(spacing: 6) {
                bar("SH", e.shieldFraction, Color(red: 0.4, green: 0.7, blue: 1))
                bar("AR", e.armorFraction, Color(red: 1, green: 0.72, blue: 0.3))
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? theme.escortHilite : Color.clear)
        .overlay(Rectangle().strokeBorder(selected ? theme.escortHilite : Color.clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { toggleSelect(e) }
        .cursorClickable { toggleSelect(e) }
    }

    private func toggleSelect(_ e: GameScene.EscortInfo) {
        selectedEntityID = (selectedEntityID == e.id) ? nil : e.id
    }

    private func originLabel(_ rec: EscortRecord) -> some View {
        let (text, color): (String, Color) = {
            switch rec.origin {
            case .hired:    return ("\(rec.dailyFee)cr/day", novaAmber)
            case .captured: return ("Captured", Color(red: 0.5, green: 0.8, blue: 1))
            case .mission:  return ("Mission", Color(white: 0.6))
            }
        }()
        return NovaText(text, size: 8, color: color)
    }

    private var fighterLabel: some View {
        NovaText("Fighter", size: 8, color: Color(white: 0.6))
    }

    private func bar(_ label: String, _ frac: Double, _ color: Color) -> some View {
        HStack(spacing: 3) {
            NovaText(label, size: 8, color: Color(white: 0.5))
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.12))
                Rectangle().fill(color).frame(width: 56 * max(0, min(1, frac)))
            }
            .frame(width: 56, height: 4)
        }
    }


    private func commandButton(_ order: EscortOrder, _ rect: CGRect, _ d: DITLPlacement) -> some View {
        authButton(onGroupCommand == nil ? order.title : originalTitle(order), width: max(0, rect.width - 26), enabled: hasEscorts) {
            guard hasEscorts else { return }
            if let onGroupCommand {
                onGroupCommand(group, originalCommand(order))
            } else {
                onCommand(order)
            }
        }
        .ditlPlace(space, d, rect)
    }

    /// STR# 2002 #146 / #145 / #149 / #147.
    private func originalCommand(_ order: EscortOrder) -> Int {
        switch order {
        case .aggressive: return OriginalEscortCommand.attack
        case .defensive: return OriginalEscortCommand.defend
        case .evasive: return OriginalEscortCommand.formation
        case .hold: return OriginalEscortCommand.hold
        }
    }

    private func originalTitle(_ order: EscortOrder) -> String {
        let index: Int
        switch order {
        case .aggressive: index = 146
        case .defensive: index = 145
        case .evasive: index = 149
        case .hold: index = 147
        }
        return strings?.string(at: index) ?? order.title
    }

    /// STR# 2002 #144 / #140-#143.
    private var groupLabel: String {
        guard let group else { return strings?.string(at: 144) ?? "All Ships" }
        return strings?.string(at: 140 + group) ?? "Group \(group + 1)"
    }

    @ViewBuilder
    private var groupControls: some View {
        if let onGroupCommand {
            authButton(groupLabel, width: 92, enabled: hasEscorts) {
                group = group == nil ? 0 : (group! >= 3 ? nil : group! + 1)
            }
            authButton(strings?.string(at: 148) ?? "Return to Hangar", width: 112, enabled: hasEscorts) {
                if hasEscorts { onGroupCommand(group, OriginalEscortCommand.returnToHangar) }
            }
        }
    }


    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                barStatus(width: nil)
                Spacer(minLength: 6)
                barButtons
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) {
                barStatus(width: Self.frameW - 20)
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    barButtons
                }
            }
            .padding(.vertical, 6)
        }
        .padding(.horizontal, 10)
        .frame(width: Self.frameW)
        .frame(minHeight: Self.actionBarH)
        .background(Color(white: 0.08))
        .overlay(Rectangle().fill(novaAmber.opacity(0.22)).frame(height: 1), alignment: .top)
    }

    @ViewBuilder
    private func barStatus(width: CGFloat?) -> some View {
        if let sel = selectedEscort, sel.isFighter {
            fighterStatus(sel, width: width)
        } else if let rec = selectedRecord {
            hailStatus(rec, width: width)
        } else if onGroupCommand != nil {
            EmptyView()
        } else {
            NovaText(hasEscorts ? "Select an escort to hail it." : "Hail an escort to command it.",
                     size: 10, color: Color(white: 0.45), width: width, shrinkToFit: width != nil)
        }
    }

    @ViewBuilder
    private var barButtons: some View {
        if let sel = selectedEscort, sel.isFighter {
            fighterActions
        } else if let rec = selectedRecord {
            hailActions(rec)
        } else if onGroupCommand != nil {
            groupControls
        }
        authButton("Done", width: 60, action: onClose)
    }

    private func fighterStatus(_ sel: GameScene.EscortInfo, width: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            NovaText(sel.name, size: 11, color: novaAmber, width: width, weight: .bold, shrinkToFit: width != nil)
            NovaText("Bay fighter · managed via its carrier", size: 9, color: Color(white: 0.55),
                     width: width, shrinkToFit: width != nil)
        }
        .frame(minWidth: 90, alignment: .leading)
    }

    /// Fighters can't be upgraded, sold or released; shown disabled rather than hidden.
    private var fighterActions: some View {
        authButton("Release", width: 46, enabled: false) {}
    }

    private func hailStatus(_ sel: EscortRecord, width: CGFloat?) -> some View {
        let detail: String = {
            // STR# 2002 #292 / #295.
            if sel.pendingUpgradeTo != nil, let s = game?.stringList(2002)?.string(at: 292) { return s }
            if sel.pendingSale == true, let s = game?.stringList(2002)?.string(at: 295) { return s }
            guard let ship = game?.ship(sel.shipType) else {
                return sel.origin == .hired ? "Hired · \(sel.dailyFee)cr/day" : "Under command"
            }
            var parts = [sel.origin == .captured ? "Captured" : "Hired · \(sel.dailyFee)cr/day"]
            if ship.escortUpgradesTo >= 128 { parts.append("upgrade \(ship.escortUpgradeCost)cr") }
            if sel.origin == .captured { parts.append("sell \(PilotEconomy.escortSellValue(for: ship))cr") }
            return parts.joined(separator: " · ")
        }()
        return VStack(alignment: .leading, spacing: 1) {
            NovaText(sel.name, size: 11, color: novaAmber, width: width, weight: .bold, shrinkToFit: width != nil)
            NovaText(detail, size: 9, color: Color(white: 0.55), width: width, shrinkToFit: width != nil)
        }
        .frame(minWidth: 90, alignment: .leading)
    }

    /// `NovaUi_RunEscortShipManagementWindow` 0x004853a0: Upgrade and Sell are exclusive marks applied on leaving a shipyard stellar (EC-22).
    /// Never Sell a hired or mission escort.
    @ViewBuilder
    private func hailActions(_ sel: EscortRecord) -> some View {
        let canUpgrade = game.flatMap { g in pilot.flatMap { PilotEconomy.escortUpgradeTarget($0, recordID: sel.id, game: g) } } != nil
        if sel.pendingUpgradeTo != nil {
            authButton("Cancel Upgrade", width: 90) { onCancelUpgrade(sel.id) }
        } else if canUpgrade {
            authButton("Upgrade", width: 46) { onUpgrade(sel.id) }
        }
        if sel.pendingSale == true {
            authButton("Cancel Sale", width: 70) { onCancelSale(sel.id) }
        } else if pilot.map({ PilotEconomy.canSellEscort($0, recordID: sel.id) }) ?? (sel.origin == .captured) {
            authButton("Sell", width: 32) { onSell(sel.id) }
        }
        authButton(sel.origin == .hired ? "Release" : "Dismiss", width: 46) {
            onRelease(sel.id); selectedEntityID = nil
        }
    }

    // MARK: - Authentic button (three-slice art, plain fallback in the demo path)

    @ViewBuilder
    private func authButton(_ title: String, width: CGFloat, enabled: Bool = true,
                            action: @escaping () -> Void) -> some View {
        if let graphics {
            NovaButton(graphics: graphics, title: title, width: width, enabled: enabled, action: action)
        } else {
            Button { if enabled { action() } } label: {
                Text(title)
                    .font(.custom(NovaFontRole.button.family, size: 12))
                    .foregroundStyle(enabled ? .white : Color(white: 0.4))
                    .frame(width: 26 + width, height: 25)
                    .background(Color(white: 0.18))
                    .overlay(Rectangle().strokeBorder(Color(white: 0.3)))
            }
            .buttonStyle(.novaPlain)
            .disabled(!enabled)
        }
    }
}

#Preview("Escorts") {
    EscortsView()
        .padding(20)
        .background(Color.black)
}

/// `Ui_DrawTargetCategoryPanel` 0x0049e430, composited by 0x00439bb0 at level / 32.
struct EscortCommandPanelView: View {
    @ObservedObject var hud: GameHUDModel
    var onGroup: ((Int) -> Void)? = nil
    var onOrder: ((Int) -> Void)? = nil

    var body: some View {
        if let panel = hud.escortPanel {
            let touch = onOrder != nil
            VStack(alignment: .leading, spacing: touch ? 0 : 2) {
                Text(panel.title)
                    .novaFont(.hud, weight: .bold, size: touch ? 12 : 11)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.bottom, touch ? 2 : 0)
                ForEach(Array(panel.rows.enumerated()), id: \.offset) { index, row in
                    HStack(spacing: 8) {
                        Text("\(index + 1)  \(row.label)")
                            .lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength: 8)
                        Text(row.order)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .novaFont(.hud, weight: row.selected ? .bold : .regular, size: touch ? 12 : 10)
                    .foregroundStyle(row.enabled ? (row.selected ? Color.green : Color.white) : Color(white: 0.25))
                    .frame(minHeight: touch ? 30 : 0)
                    .padding(.horizontal, touch ? 4 : 0)
                    .background(touch && row.selected ? Color.white.opacity(0.08) : Color.clear)
                    .novaTouchTap { if row.enabled { onGroup?(index) } }
                    .cursorClickable { if row.enabled { onGroup?(index) } }
                    .disabled(!row.enabled || onOrder == nil)
                }
                if touch {
                    HStack(spacing: 4) {
                        ForEach([("Attack", OriginalEscortCommand.attack), ("Defend", OriginalEscortCommand.defend),
                                 ("Form", OriginalEscortCommand.formation), ("Hold", OriginalEscortCommand.hold),
                                 ("Hangar", OriginalEscortCommand.returnToHangar)], id: \.1) { item in
                            Text(item.0)
                                .novaFont(.hud, weight: .semibold, size: 11)
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(novaAmber.opacity(0.3)))
                                .novaTouchTap { onOrder?(item.1) }
                                .cursorClickable { onOrder?(item.1) }
                                .accessibilityAddTraits(.isButton)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .padding(touch ? 8 : 6)
            .frame(width: touch ? 270 : 200, alignment: .leading)
            .background(Color.black.opacity(0.85))
            .border(Color(white: 0.4), width: 1)
            .opacity(Double(panel.level) / 32)
            .allowsHitTesting(onOrder != nil)
        }
    }
}

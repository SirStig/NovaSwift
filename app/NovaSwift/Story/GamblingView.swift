import SwiftUI
import AVFoundation
import NovaSwiftKit
import NovaSwiftStory

/// The original's "Galaxy Racing Network" betting (`FUN_0047dc50`, EC-26): wager min(credits, 1000), typed cap min(credits, 10000), win pays 4x, a first roll repeating the previous winner always loses.
/// DITL #1023 on PICT 8529 (colours 8530-8533, winners 8550-8553, `Race n.mov`); DITL #1015 has no frame art. Items are unlabeled, so button roles are inferred.
struct GamblingView: View {
    let graphics: SpaceportGraphics
    @ObservedObject var pilot: PilotStore
    /// Previous winner lasts as long as the services window (0x0047c8e0, EC-26). Not saved.
    @Binding var raceBet: LandedServices.RaceBet
    var onDone: () -> Void

    @EnvironmentObject private var model: AppModel

    private enum RaceColor: Int, CaseIterable {
        case blue = 1, green = 2, yellow = 3, red = 4
        var name: String {
            switch self {
            case .blue: return "Blue"
            case .green: return "Green"
            case .yellow: return "Yellow"
            case .red: return "Red"
            }
        }
    }

    private enum Phase { case choosing, racing, result }

    @State private var selectedColor: RaceColor?
    @State private var stake: Int = 0
    @State private var phase: Phase = .choosing
    @State private var winner: RaceColor?
    @State private var player: AVPlayer?
    @State private var raceID = 0
    @State private var showAmountPrompt = false
    @State private var payout = 0

    var body: some View {
        Group {
            switch phase {
            case .choosing: choosingView
            case .racing:   racingView
            case .result:   resultView
            }
        }
        .cursorCancel(phase == .racing ? nil : onDone)
        .sheet(isPresented: $showAmountPrompt) { amountPrompt.cursorHost() }
    }

    // MARK: Choosing — DITL #1023 "Race" against the real 470×230 PICT 8529 frame

    private var choosingView: some View {
        Group {
            if let bg = graphics.pict(8529) {
                let d = DITLPlacement(graphics.game, 1023, frame: bg)
                NovaMenu(frame: bg, overlay: true) { space in
                    ForEach(RaceColor.allCases, id: \.rawValue) { colorButton($0, space, d) }
                    let bet1 = d.rect(1, top: 196, left: 129, bottom: 221, right: 228)
                    stakeButton(graphics.buttonLabel(SpaceportLabel.bet1000, fallback: "Bet 1000"), bet1) {
                        placeBet(LandedServices.RaceBet.standardWager(credits: pilot.state.credits))
                    }
                    .ditlPlace(space, d, bet1)
                    // The original's modifier-key bet: any amount up to min(credits, 10000).
                    let bet = d.rect(0, top: 196, left: 243, bottom: 221, right: 342)
                    stakeButton(graphics.buttonLabel(SpaceportLabel.bet, fallback: "Bet"), bet) {
                        showAmountPrompt = true
                    }
                    .ditlPlace(space, d, bet)
                    // DITL #1023 has no credits/Leave items; they share the y=196 button row.
                    NovaText(pilot.state.credits.creditsAbbreviated, size: 10,
                             color: Color(red: 1, green: 0.85, blue: 0.4), width: 100, align: .center)
                        .novaPlace(space, -222, 88)
                    NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.leave, fallback: "Leave"),
                               width: 73, action: onDone)
                        .novaPlace(space, 122, 81)
                }
            } else {
                fallbackChoosing
            }
        }
    }

    private static let colorBox: [RaceColor: (index: Int, left: CGFloat)] =
        [.blue: (2, 13), .green: (3, 128), .yellow: (4, 243), .red: (5, 357)]

    private func colorButton(_ color: RaceColor, _ space: NovaSpace, _ d: DITLPlacement) -> some View {
        let box = Self.colorBox[color] ?? (2, 13)
        let rect = d.rect(box.index, x: box.left, y: 88, w: 100, h: 100)
        let clicked = selectedColor == color
        let picID = (clicked ? 8540 : 8530) + (color.rawValue - 1)
        return Button {
            selectedColor = color
        } label: {
            Group {
                if let img = graphics.pict(picID) {
                    Image(decorative: img, scale: 1).resizable().scaledToFit()
                } else {
                    Text(color.name).foregroundStyle(.white)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(clicked ? Color.yellow.opacity(0.85) : Color.clear, lineWidth: 3))
        }
        .buttonStyle(.novaPlain)
        .ditlPlace(space, d, rect)
    }

    private func stakeButton(_ label: String, _ rect: CGRect, action: @escaping () -> Void) -> some View {
        NovaButton(graphics: graphics, title: label, ditl: rect,
                   enabled: selectedColor != nil && pilot.state.credits > 0, action: action)
    }

    /// STR# 2002 #372.
    private var amountPrompt: some View {
        let cap = max(1, LandedServices.RaceBet.maxPromptedWager(credits: pilot.state.credits))
        return TradeQuantityPrompt(title: graphics.game.stringList(2002)?.string(at: 372) ?? "Amount to bet:",
                                   range: 1...cap, initial: min(1000, cap), unitLabel: "credits",
                                   onConfirm: { amount in showAmountPrompt = false; placeBet(amount) },
                                   onCancel: { showAmountPrompt = false })
    }

    private var fallbackChoosing: some View {
        VStack(spacing: 14) {
            Text("Galaxy Racing Network").foregroundStyle(.white)
            Text("Choose your color for the next race").foregroundStyle(Color(white: 0.7))
            HStack(spacing: 10) {
                ForEach(RaceColor.allCases, id: \.rawValue) { color in
                    Button(color.name) { selectedColor = color }
                        .novaBorderedButton()
                        .tint(selectedColor == color ? .yellow : nil)
                }
            }
            HStack(spacing: 10) {
                Button(graphics.buttonLabel(SpaceportLabel.bet1000, fallback: "Bet 1000")) {
                    placeBet(LandedServices.RaceBet.standardWager(credits: pilot.state.credits))
                }
                .novaProminentButton()
                .disabled(selectedColor == nil || pilot.state.credits < 1)
                Button(graphics.buttonLabel(SpaceportLabel.bet, fallback: "Bet")) { showAmountPrompt = true }
                    .novaProminentButton()
                    .disabled(selectedColor == nil || pilot.state.credits < 1)
            }
            Text("You Have: \(pilot.state.credits.creditsAbbreviated)").foregroundStyle(Color(red: 1, green: 0.85, blue: 0.4))
            Button(graphics.buttonLabel(SpaceportLabel.leave, fallback: "Leave"), action: onDone).novaBorderedButton()
        }
        .padding(24)
        .frame(width: 480)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.15)))
        .novaResponsive()
        .shrinkToFitViewport()
    }

    private func placeBet(_ amount: Int) {
        guard let pick = selectedColor, amount > 0, pilot.state.credits >= amount else { return }
        stake = amount
        pilot.state.credits -= amount
        let race = raceBet.race(pick: pick.rawValue - 1, wager: amount) { Int.random(in: 0..<$0) }
        payout = race.payout
        let winIndex = race.winner + 1
        winner = RaceColor(rawValue: winIndex)
        if let url = model.data.raceVideoURL(index: winIndex) {
            player = AVPlayer(url: url)
            player?.play()
        } else {
            player = nil
        }
        raceID += 1
        phase = .racing
    }

    // MARK: Racing — no corresponding DITL; the holovid itself is dynamic content

    private var racingView: some View {
        VStack(spacing: 14) {
            if let player {
                MoviePlayerView(player: player)
                    .frame(width: 440, height: 260)
                    .onReceive(NotificationCenter.default.publisher(
                        for: .AVPlayerItemDidPlayToEndTime, object: player.currentItem)) { _ in
                        finishRace()
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: .AVPlayerItemFailedToPlayToEndTime, object: player.currentItem)) { _ in
                        finishRace()
                    }
            } else {
                ProgressView().frame(width: 440, height: 260)
            }
            NovaButton(graphics: graphics, title: "Skip", width: 42, action: finishRace)
        }
        .padding(24)
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.15)))
        // No `.novaResponsive()`: its GeometryReader pins this fixed-size card top-left.
        .shrinkToFitViewport()
        .task(id: raceID) { await watchRace() }
    }

    /// Advances the race if the end notification never arrives (stall, decode failure, missing clip).
    private func watchRace() async {
        guard let item = player?.currentItem else {
            try? await Task.sleep(nanoseconds: 800_000_000)
            finishRace()
            return
        }
        // About 8 s cap; clips run about 4.5 s.
        for _ in 0..<32 {
            if phase != .racing { return }
            if item.status == .failed { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        finishRace()
    }

    private func finishRace() {
        guard phase == .racing else { return }
        player?.pause()
        pilot.state.credits += payout   // a win pays four times the wager (STR# 2002 #370)
        phase = .result
    }

    // MARK: Result — DITL #1015 "Gamble", 251×214, no backdrop art of its own

    private var resultView: some View {
        let stock = DITLPlacement(graphics.game, 1015, window: CGSize(width: 251, height: 214))
        let d = DITLPlacement(graphics.game, 1015, window: stock.windowSize)
        return BareNovaPanel(size: d.window) { space in
            resultBoxes(space, d)
            if let winner {
                let line = d.rect(11, top: 125, left: 6, bottom: 173, right: 244)
                NovaText(winner == selectedColor
                         ? "\(graphics.game.stringList(2002)?.string(at: 370) ?? "Your winnings"): \(payout.creditsAbbreviated)"
                         : "\(winner.name) wins — you lose \(stake.creditsAbbreviated).",
                         size: 12,
                         color: winner == selectedColor ? Color(red: 0.5, green: 0.9, blue: 0.5) : Color(red: 1, green: 0.5, blue: 0.5),
                         width: line.width, align: .center)
                    .ditlPlace(space, d, line)
            }
            // Item 1 is repurposed as the credits readout.
            let leave = d.rect(10, top: 182, left: 6, bottom: 207, right: 81)
            NovaButton(graphics: graphics, title: graphics.buttonLabel(SpaceportLabel.leave, fallback: "Leave"),
                       ditl: leave, action: onDone)
                .ditlPlace(space, d, leave)
            let credits = d.rect(1, top: 182, left: 87, bottom: 207, right: 162)
            NovaText(pilot.state.credits.creditsAbbreviated, size: 10,
                     color: Color(red: 1, green: 0.85, blue: 0.4), width: credits.width, align: .center)
                .ditlPlace(space, d, credits.offsetBy(dx: 0, dy: 4))
            let again = d.rect(0, top: 182, left: 169, bottom: 207, right: 244)
            NovaButton(graphics: graphics, title: "Bet Again", ditl: again, action: resetForNextRace)
                .ditlPlace(space, d, again)
        }
    }

    // Top row (items 2-5) is the outcome, bottom row (6-9) the player's pick.
    private static let resultBoxLeft: [RaceColor: CGFloat] = [.blue: 6, .green: 67, .yellow: 128, .red: 189]

    private func resultBoxes(_ space: NovaSpace, _ d: DITLPlacement) -> some View {
        ForEach(RaceColor.allCases, id: \.rawValue) { color in
            let left = Self.resultBoxLeft[color] ?? 6
            let top = d.rect(1 + color.rawValue, x: left, y: 5, w: 56, h: 48)
            let pick = d.rect(5 + color.rawValue, x: left, y: 67, w: 56, h: 48)
            Group {
                if let img = graphics.pict(winner == color ? (8549 + color.rawValue) : (8559 + color.rawValue)) {
                    Image(decorative: img, scale: 1).resizable().scaledToFit()
                        .frame(width: top.width, height: top.height)
                        .ditlPlace(space, d, top)
                }
                if selectedColor == color, let img = graphics.pict(8539 + color.rawValue) {
                    Image(decorative: img, scale: 1).resizable().scaledToFit()
                        .frame(width: pick.width, height: pick.height)
                        .ditlPlace(space, d, pick)
                }
            }
        }
    }

    private func resetForNextRace() {
        selectedColor = nil; stake = 0; payout = 0; winner = nil; player = nil; phase = .choosing
    }

}

/// Like `NovaMenu` but with no backdrop image.
private struct BareNovaPanel<Content: View>: View {
    let size: CGSize
    var maxScale: CGFloat = 2.6
    @Environment(\.novaDebugEnabled) private var novaDebug
    @ViewBuilder var content: (NovaSpace) -> Content

    var body: some View {
        let space = NovaSpace(width: size.width, height: size.height)
        GeometryReader { geo in
            let scale = novaFrameScale(frame: size, viewport: geo.size, maxScale: maxScale)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10).fill(Color.black)
                RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.15))
                content(space).novaTextScale(1)
                if novaDebug { NovaDebugGrid.forSpace(space) }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .cursorScaleEffect(scale)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }
}

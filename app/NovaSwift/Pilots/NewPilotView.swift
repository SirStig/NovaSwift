import SwiftUI
import NovaSwiftKit
import NovaSwiftStory

struct NewPilotView: View {
    @EnvironmentObject private var model: AppModel
    /// Menu dialogs are overlays, not sheets, so `\.dismiss` doesn't work.
    var onClose: () -> Void = {}

    private enum Step { case scenario, name, shipName }
    @State private var step: Step = .scenario
    @State private var name = ""
    /// `<PNN>` (0x0048a7e0).
    @State private var nickname = ""
    @State private var shipName = ""
    @State private var defaultsFilled = false
    @State private var isMale = true
    @State private var strictPlay = false
    @State private var scenarioIndex = 0

    private var scenarios: [CharRes] { model.data.game?.selectableScenarios() ?? [] }

    var body: some View {
        Group {
            if scenarios.isEmpty {
                noDataDialog
            } else {
                switch effectiveStep {
                case .scenario: scenarioDialog
                case .name:     nameDialog
                case .shipName: shipNameDialog
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: step)
        .onAppear {
            if scenarios.count <= 1 || classicChrome { step = .name }
            fillDefaults()
        }
    }

    // `<PSN>`, asked after the dialog (0x00489d70).
    private var effectiveStep: Step {
        (scenarios.count <= 1 || classicChrome) && step == .scenario ? .name : step
    }

    /// In the original, multiple scenarios are a pop-up in the pilot dialog (DITL 3101).
    private func fillDefaults() {
        guard !defaultsFilled, let game = model.data.game else { return }
        defaultsFilled = true
        name = PilotFactory.defaultName(.pilot, game: game)
        nickname = PilotFactory.defaultName(.nickname, game: game)
    }


    private var scenarioDialog: some View {
        NovaDialog(title: "Select a Scenario", width: 500, buttons: [
            NovaDialogButton(title: "Cancel") { onClose() },
            NovaDialogButton(title: "Continue", isDefault: true) { step = .name },
        ]) {
            VStack(spacing: 8) {
                ForEach(Array(scenarios.enumerated()), id: \.element.id) { i, ch in
                    NovaSelectRow(title: ch.displayName, selected: i == scenarioIndex) {
                        NovaText(summary(ch), size: 11,
                                 color: i == scenarioIndex ? Color(white: 0.15) : .secondary)
                    } action: {
                        model.audio.play(.uiSelect); scenarioIndex = i
                    }
                }
            }
            .frame(maxHeight: 260)
        }
    }


    // STR# 128 (0x00489d70).
    private var nameDialog: some View {
        if classicChrome { return AnyView(classicNameDialog) }
        return AnyView(modernNameDialog)
    }

    /// DITL 3102 is the single-scenario dialog (3101 has the scenario popup on canvas); 3100 is vestigial.
    private var classicChrome: Bool {
        guard !model.settings.modernDialogs, let game = model.data.game else { return false }
        let multi = scenarios.count > 1
        return game.hasDialogItems(multi ? 3101 : 3102, multi ? [0, 1, 3, 7, 8, 10, 12] : [0, 1, 3, 7, 8, 10])
    }

    /// False without the DITLs (import missing `Nova.rez`), which would draw an empty window.
    private var classicShipNameChrome: Bool {
        !model.settings.modernDialogs && model.data.game?.hasDialogItems(3001, [0, 2, 4, 5]) == true
    }

    private var classicNameDialog: some View {
        ClassicDITLDialog(
            game: model.data.game, graphics: model.uiGraphics, id: scenarios.count > 1 ? 3101 : 3102,
            fallbackSize: CGSize(width: 360, height: 220),
            checks: [3: $strictPlay],
            edits: [7: $name, 8: $nickname],
            actions: [0: confirmName, 1: cancelName],
            popups: [10: (labels: ["Male", "Female"],
                          selection: Binding(get: { isMale ? 0 : 1 }, set: { isMale = $0 == 0 })),
                     12: (labels: scenarios.map(\.displayName),
                          selection: Binding(get: { scenarioIndex }, set: { scenarioIndex = $0 }))],
            defaultItem: 0, cancelItem: 1)
    }

    private func cancelName() {
        if scenarios.count > 1 && !classicChrome { step = .scenario } else { onClose() }
    }

    private func confirmName() {
        // DITL 3102 items: OK 0, Cancel 1, Strict Play 3, names 4/5 with fields 7/8, gender 10.
        guard name.count <= PilotFactory.maxNameLength,
              nickname.count <= PilotFactory.maxNameLength else {
            model.audio.play(.uiError)
            return
        }
        if let game = model.data.game { shipName = PilotFactory.defaultName(.ship, game: game) }
        step = .shipName
    }

    private var modernNameDialog: some View {
        let scenario = scenarios[min(scenarioIndex, scenarios.count - 1)]
        return NovaDialog(title: "Create a New Pilot", width: 400, buttons: [
            NovaDialogButton(title: "Cancel") {
                if scenarios.count > 1 { step = .scenario } else { onClose() }
            },
            NovaDialogButton(title: "Create", isDefault: true, enabled: true) {
                // Over 24 characters beeps and is refused, as in the original.
                guard name.count <= PilotFactory.maxNameLength,
                      nickname.count <= PilotFactory.maxNameLength else {
                    model.audio.play(.uiError)
                    return
                }
                if let game = model.data.game { shipName = PilotFactory.defaultName(.ship, game: game) }
                step = .shipName
            },
        ]) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    NovaText("Full Name:", size: 13, width: 84)
                    NovaTextField(placeholder: "Captain", text: $name,
                                  padSuggestions: { PilotNames.suggestions() })
                    CursorButton {
                        model.audio.play(.uiSelect)
                        name = PilotNames.random()
                    } label: {
                        Image(systemName: "dice")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(novaAmber)
                            .frame(width: 34, height: 34)
                            .background(Color(white: 0.04), in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(white: 0.3)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.novaPlain)
                }

                HStack(spacing: 10) {
                    NovaText("Nickname:", size: 13, width: 84)
                    NovaTextField(placeholder: "", text: $nickname)
                }

                HStack(spacing: 12) {
                    NovaText("Gender:", size: 13, width: 84)
                    NovaSegmentedPicker(selection: $isMale, options: [true, false]) {
                        $0 ? "Male" : "Female"
                    }
                    .frame(width: 200)
                }
                Toggle("Strict Play", isOn: $strictPlay)
                    .toggleStyle(NovaToggleStyle())
                    .frame(width: 200)
                NovaText(summary(scenario), size: 11, color: .secondary)
            }
        }
    }

    private var shipNameDialog: some View {
        classicShipNameChrome ? AnyView(classicShipNameDialog) : AnyView(modernShipNameDialog)
    }

    /// 0x00489d70: STR# 2002 #121 plus the hull name. Cancel abandons the pilot.
    private var classicShipNameDialog: some View {
        let scenario = scenarios[min(scenarioIndex, scenarios.count - 1)]
        let prompt = model.data.game.map { PilotFactory.shipNamePrompt(scenario: scenario, game: $0) } ?? ""
        return ClassicDITLDialog(
            game: model.data.game, graphics: model.uiGraphics, id: 3001,
            fallbackSize: CGSize(width: 360, height: 140),
            texts: [2: prompt], edits: [4: $shipName],
            actions: [0: {
                guard shipName.utf8.count <= 64 else { model.audio.play(.uiError); return }
                start(scenario)
            }, 5: { onClose() }],
            defaultItem: 0, cancelItem: 5)
    }

    private var modernShipNameDialog: some View {
        let scenario = scenarios[min(scenarioIndex, scenarios.count - 1)]
        let prompt = model.data.game.map { PilotFactory.shipNamePrompt(scenario: scenario, game: $0) } ?? ""
        return NovaDialog(title: "", width: 400, buttons: [
            NovaDialogButton(title: "Cancel") { onClose() },
            NovaDialogButton(title: "OK", isDefault: true, enabled: true) { start(scenario) },
        ]) {
            VStack(alignment: .leading, spacing: 10) {
                NovaText(prompt, size: 13, width: 360)
                NovaTextField(placeholder: "", text: $shipName)
            }
        }
    }

    private var noDataDialog: some View {
        NovaDialog(title: "No Scenarios", width: 420, buttons: [
            NovaDialogButton(title: "OK", isDefault: true) { onClose() },
        ]) {
            NovaText("No starting scenarios were found. Import your EV Nova data first.",
                     size: 13, width: 360)
        }
    }


    private func start(_ scenario: CharRes) {
        // DITL 3001 items: prompt 2, field 4 (64 max), OK 0, Cancel 5.
        guard shipName.utf8.count <= 64 else { model.audio.play(.uiError); return }
        _ = model.createPilot(name: name, isMale: isMale, strictPlay: strictPlay, scenario: scenario,
                              nickname: nickname, shipName: classicPromptAnswer(shipName))
        onClose()
        if scenario.introSlides.isEmpty && scenario.introTextID == nil {
            // A leading "the " is dropped before storing (0x004665f0).
            model.offerTutorialAfterNewPilot()
        } else {
            model.pendingIntro = scenario
        }
    }

    private func summary(_ ch: CharRes) -> String {
        let ship = model.data.game?.ship(ch.shipID)?.name ?? "ship"
        return "\(ch.cash.formatted()) cr · \(ship) · \(ch.startDay)/\(ch.startMonth)/\(ch.startYear)\(ch.dateSuffix)"
    }
}

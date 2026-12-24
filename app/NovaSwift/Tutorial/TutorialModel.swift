import Foundation
import SwiftUI
import GameController
import NovaSwiftStory

enum TutorialProgress {
    static let key = "novaswift.tutorialCompleted.v1"
    static var hasCompleted: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// Steps and wording come from the shared `TutorialCurriculum` (also used by Godot).
enum TutorialCourse {
    static func build(settings: GameSettings, bindings: KeyBindings,
                      hasAfterburner: Bool, hasSecondary: Bool) -> [TutorialStep] {
        TutorialCurriculum.build(style: controlStyle(settings),
                                 label: { key($0, bindings) },
                                 hasAfterburner: hasAfterburner, hasSecondary: hasSecondary)
    }

    private static func controlStyle(_ s: GameSettings) -> TutorialControlStyle {
        if padConnected { return .pad }
        #if os(iOS)
        switch s.controlScheme {
        case .virtualCockpit: return .touch(.virtualCockpit)
        case .tapToTurn: return .touch(.tapToTurn)
        case .tilt: return .touch(.tilt)
        }
        #else
        return .keyboard
        #endif
    }

    private static func gameAction(_ a: TutorialAction) -> GameAction {
        switch a {
        case .accelerate: return .accelerate
        case .turnLeft: return .turnLeft
        case .turnRight: return .turnRight
        case .afterburner: return .afterburner
        case .targetNearest: return .targetNearest
        case .nearestHostile: return .nearestHostile
        case .targetNext: return .targetNext
        case .firePrimary: return .firePrimary
        case .selectSecondaryNext: return .selectSecondaryNext
        case .selectSecondaryPrev: return .selectSecondaryPrev
        case .land: return .land
        }
    }

    private static func key(_ tutorialAction: TutorialAction, _ b: KeyBindings) -> String {
        let action = gameAction(tutorialAction)
        if let pad = GCController.active?.extendedGamepad,
           let button = PadBindings.load().button(for: action) {
            return button.displayName(on: pad)
        }
        return KeyToken.label(b.token(for: action))
    }

    private static var padConnected: Bool { GCController.active?.extendedGamepad != nil }
}

/// `complete(_:)` only advances the current step, so early actions can't skip ahead.
@MainActor
final class TutorialRun: ObservableObject {
    @Published private(set) var steps: [TutorialStep] = []
    @Published private(set) var index = 0
    @Published private(set) var finished = false

    private var core = TutorialProgression()

    func configure(_ newSteps: [TutorialStep]) {
        core.configure(newSteps)
        sync()
    }

    var current: TutorialStep? { core.current }
    var isLast: Bool { core.isLast }
    var stepNumber: Int { core.stepNumber }
    var stepCount: Int { core.stepCount }

    func advance() {
        core.advance()
        sync()
    }

    func complete(_ goal: TutorialGoal) {
        core.complete(goal)
        sync()
    }

    private func sync() {
        steps = core.steps
        index = core.index
        finished = core.finished
    }
}

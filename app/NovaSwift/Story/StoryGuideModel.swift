import Foundation
import SwiftUI
import NovaSwiftKit
import NovaSwiftStory

struct PilotSummary: Sendable {
    var name: String
    var credits: Int
    var combatRating: Int
    var shipName: String
    var currentSystem: String
    var date: String
    var ranks: [String]
    var relations: [Relation]
    var activeMissions: [MissionBrief]

    struct Relation: Identifiable, Sendable { let id = UUID(); let govt: String; let standing: Int }
    struct MissionBrief: Identifiable, Sendable {
        let id: Int; let name: String; let objective: String; let reward: String
        var canAbort: Bool = true
    }

    static let empty = PilotSummary(name: "", credits: 0, combatRating: 0, shipName: "",
                                    currentSystem: "", date: "", ranks: [], relations: [],
                                    activeMissions: [])
}

private struct StoryBuild: Sendable {
    let map: StoryMap
    let pilot: PilotSummary
}

/// `NovaGame`'s only reference member is a lock-guarded cache, so it is safe to send.
private final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// `@unchecked`: only touched inside the detached build task, never concurrently.
private final class AnalyzerHolder: @unchecked Sendable {
    let analyzer: StorylineAnalyzer
    init(game: NovaGame) { analyzer = StorylineAnalyzer(game: game) }
}

@MainActor
final class StoryGuideModel: ObservableObject {
    @Published private(set) var storyMap: StoryMap = StoryMap(lanes: [], nodes: [], edges: [], untaggedCount: 0)
    @Published private(set) var pilot: PilotSummary = .empty
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var governmentPalette: GovernmentPalette?

    private let game: NovaGame?
    private let gameBox: UncheckedBox<NovaGame>?
    private var player: PlayerState
    private var analyzerHolder: AnalyzerHolder?
    /// Stops a superseded background build from overwriting newer results.
    private var buildToken = 0
    private let plugins: [PluginBundle]

    private var flowCache: [String: [StoryFlowRow]] = [:]
    private var crossLinkCache: [Int: [CrossLink]]?

    init(game: NovaGame, player: PlayerState, plugins: [PluginBundle] = []) {
        self.game = game
        self.gameBox = UncheckedBox(game)
        self.player = player
        self.plugins = plugins
        self.governmentPalette = GovernmentPalette(game: game)
        rebuild()
    }

    private init(sample: Bool) {
        self.game = nil
        self.gameBox = nil
        self.player = PlayerState()
        self.plugins = []
        self.governmentPalette = nil
        self.pilot = StoryGuideModel.samplePilot
        self.storyMap = StoryGuideModel.synthesizeMap(from: StoryGuideModel.sampleStorylines,
                                                      untagged: 537)
        self.isLoading = false
    }

    static var sample: StoryGuideModel { StoryGuideModel(sample: true) }


    func update(player: PlayerState) { self.player = player; rebuild() }

    private func rebuild() {
        guard let gameBox else { return }   // sample model has no game
        buildToken += 1
        let token = buildToken
        isLoading = true
        let existing = analyzerHolder
        let p = player

        Task { [weak self] in
            let (holder, build) = await Task.detached(priority: .userInitiated) { () -> (AnalyzerHolder, StoryBuild) in
                let holder = existing ?? AnalyzerHolder(game: gameBox.value)
                let analyzer = holder.analyzer
                let map = analyzer.storyMap(for: p)
                let pilot = StoryGuideModel.buildPilotSummary(game: gameBox.value, analyzer: analyzer, player: p)
                return (holder, StoryBuild(map: map, pilot: pilot))
            }.value

            guard let self, token == self.buildToken else { return }   // superseded — drop
            self.analyzerHolder = holder
            self.storyMap = build.map
            self.pilot = build.pilot
            self.flowCache.removeAll()
            self.crossLinkCache = nil
            self.isLoading = false
        }
    }


    func flow(for key: String) -> [StoryFlowRow] {
        if let cached = flowCache[key] { return cached }
        let rows = StoryGuideLogic.flow(for: key, in: storyMap, crossLinks: crossLinks())
        flowCache[key] = rows
        return rows
    }

    func currentStepID(forKey key: String) -> Int? {
        currentStepID(in: storyMap.nodes.filter { $0.storylineKey == key })
    }

    private func currentStepID(in nodes: [StoryMapNode]) -> Int? {
        StoryGuideLogic.currentStepID(in: nodes)
    }

    private func crossLinks() -> [Int: [CrossLink]] {
        if let cached = crossLinkCache { return cached }
        let out = StoryGuideLogic.crossLinks(in: storyMap)
        crossLinkCache = out
        return out
    }


    /// `""` is the base game.
    func pluginLabel(_ id: String) -> String {
        id.isEmpty ? "Base Game" : (plugins.first { $0.id == id }?.name ?? id)
    }

    func governmentColor(_ governmentID: Int?) -> Color {
        guard let governmentID else { return GovernmentPalette.independent }
        return governmentPalette?.color(for: governmentID) ?? GovernmentPalette.independent
    }

    func governmentName(_ governmentID: Int?) -> String? {
        guard let governmentID else { return nil }
        return game?.govt(governmentID)?.displayName
    }


    private nonisolated static func buildPilotSummary(game: NovaGame, analyzer: StorylineAnalyzer,
                                                      player: PlayerState) -> PilotSummary {
        let ranks = player.activeRanks.compactMap { game.rank($0)?.conversationName }
            .filter { !$0.isEmpty }.sorted()
        // One reputation per system (EC-02).
        let relations = (player.systemReputation ?? [:])
            .filter { $0.value != 0 }
            .map { PilotSummary.Relation(govt: game.system($0.key)?.name ?? "System #\($0.key)", standing: $0.value) }
            .sorted { abs($0.standing) > abs($1.standing) }
        let active = player.activeMissions.compactMap { am -> PilotSummary.MissionBrief? in
            guard let s = analyzer.brief(forMission: am.missionID, player: player) else { return nil }
            return PilotSummary.MissionBrief(id: am.missionID, name: s.displayName,
                                             objective: s.objective, reward: s.reward,
                                             canAbort: game.mission(am.missionID)?.canAbort ?? true)
        }
        return PilotSummary(
            name: player.pilotName, credits: player.credits, combatRating: player.combatRating,
            shipName: game.ship(player.shipType)?.name ?? "Unknown ship",
            currentSystem: game.system(player.currentSystem)?.displayName ?? "—",
            date: player.date.description, ranks: ranks, relations: relations, activeMissions: active)
    }


    private static let samplePilot = PilotSummary(
        name: "Ari Vega", credits: 128_450, combatRating: 3, shipName: "IDA Frigate",
        currentSystem: "Sol", date: "12/03/1177",
        ranks: ["Federation Ensign", "Trader"],
        relations: [
            .init(govt: "Federation", standing: 250),
            .init(govt: "Auroran Empire", standing: -80),
            .init(govt: "Pirate", standing: -400)],
        activeMissions: [
            .init(id: 129, name: "Visit Vell-os Homeworld",
                  objective: "Travel to Kania", reward: "8,000 cr"),
            .init(id: 205, name: "Bounty: Renegade Pirate",
                  objective: "Destroy 1 ship", reward: "25,000 cr · +standing with Federation")])

    private static let sampleStorylines: [Storyline] = [
        Storyline(key: "Vellos", title: "Vellos",
                  steps: [
                    step(128, "Delivery to Earth", 1, .completed,
                         obj: "Deliver 5t of cargo to Earth", reward: "15,000 cr", govt: 128),
                    step(129, "Visit Vell-os Homeworld", 2, .active,
                         obj: "Travel to Kania", reward: "8,000 cr", govt: 128),
                    step(130, "Return to Earth for Training", 3, .locked,
                         obj: "Report to Earth", reward: "—",
                         blockers: [BlockingBit(bit: 351, needsSet: true, unlockedBy: [
                            UnlockSource(kind: .mission, id: 129, name: "Visit Vell-os Homeworld",
                                         hint: "Complete “Visit Vell-os Homeworld”")])], govt: 128),
                    step(131, "Infiltrate the Rebels", 4, .locked,
                         obj: "Travel to Rebel space", reward: "20,000 cr", govt: 128)],
                  completedCount: 1, totalCount: 4, currentStepID: 129,
                  governmentID: 128, pluginID: ""),
        Storyline(key: "Federation", title: "Federation",
                  steps: [
                    step(428, "Federation Resupply", 1, .available,
                         obj: "Deliver 20t of cargo to Levo", reward: "12,000 cr · +standing with Federation", govt: 128),
                    step(429, "Patrol the Frontier", 2, .locked,
                         obj: "Destroy 3 ships", reward: "30,000 cr", govt: 128)],
                  completedCount: 0, totalCount: 2, currentStepID: 428,
                  governmentID: 128, pluginID: "SamplePlugin")]

    static func synthesizeMap(from lines: [Storyline], untagged: Int) -> StoryMap {
        var lanes: [StoryMapLane] = []
        var nodes: [StoryMapNode] = []
        var edges: [StoryMapEdge] = []
        for (laneIndex, line) in lines.enumerated() {
            lanes.append(StoryMapLane(key: line.key, title: line.title, index: laneIndex,
                                      completedCount: line.completedCount,
                                      totalCount: line.totalCount, isComplete: line.isComplete,
                                      governmentID: line.governmentID, pluginID: line.pluginID))
            for (rowIndex, s) in line.steps.enumerated() {
                nodes.append(StoryMapNode(step: s, storylineKey: line.key,
                                          laneIndex: laneIndex, rowIndex: rowIndex))
                if rowIndex > 0 {
                    edges.append(StoryMapEdge(from: line.steps[rowIndex - 1].missionID,
                                              to: s.missionID, kind: .unlocks))
                }
            }
        }
        return StoryMap(lanes: lanes, nodes: nodes, edges: edges, untaggedCount: untagged)
    }

    private static func step(_ id: Int, _ name: String, _ n: Int, _ status: MissionStatus,
                             obj: String, reward: String, blockers: [BlockingBit] = [],
                             govt: Int? = nil) -> StorylineStep {
        StorylineStep(missionID: id, displayName: name, stepNumber: n, status: status,
                      offeredAt: "Mission Computer", objective: obj, reward: reward,
                      blockers: blockers, synopsis: "", governmentID: govt)
    }
}


extension MissionStatus {
    var symbolName: String {
        switch self {
        case .completed: return "checkmark.circle.fill"
        case .active:    return "target"
        case .available: return "sparkles"
        case .locked:    return "lock.fill"
        }
    }
    var tint: Color {
        switch self {
        case .completed: return EVTheme.done
        case .active:    return EVTheme.active
        case .available: return EVTheme.avail
        case .locked:    return EVTheme.lock
        }
    }
    var label: String {
        switch self {
        case .completed: return "Completed"
        case .active:    return "In progress"
        case .available: return "Available now"
        case .locked:    return "Locked"
        }
    }
}

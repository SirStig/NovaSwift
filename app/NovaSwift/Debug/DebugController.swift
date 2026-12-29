import SwiftUI
import NovaSwiftKit

@MainActor
final class DebugController: ObservableObject {

    // Written a few times a second, never per frame.

    @Published var fps: Double = 0
    @Published var frameMsAvg: Double = 0
    /// Frame rate cap. Not `@Published`: set just before `report`.
    var targetFPS: Double = 60
    private var goodFPS: Double { min(targetFPS, 60) }
    var frameBudgetMs: Double { 1000 / goodFPS }
    /// Judged against the cap, so a steady 30 on a 30 FPS cap is green.
    var fpsColor: Color {
        switch fps / goodFPS {
        case 0.9...: return devConsoleGreen
        case 0.5..<0.9: return devConsoleOrange
        default: return devConsoleRed
        }
    }
    @Published var frameMsMax: Double = 0

    @Published var shipCount: Int = 0
    @Published var projectileCount: Int = 0
    @Published var asteroidCount: Int = 0
    @Published var nodeCount: Int = 0

    @Published var cpuMsAvg: Double = 0
    /// `frameMsAvg - cpuMsAvg`, clamped at 0.
    @Published var renderMsAvg: Double = 0
    /// MB.
    @Published var memoryMB: Double = 0

    @Published var phaseBreakdown: [PerfPhase] = []

    /// Not `@Published`: `report` already publishes alongside.
    private(set) var fpsHistory: [Double] = []
    private(set) var frameMsHistory: [Double] = []
    private(set) var cpuMsHistory: [Double] = []
    static let historyCapacity = 60

    private static func push(_ value: Double, into series: inout [Double]) {
        series.append(value)
        if series.count > historyCapacity { series.removeFirst(series.count - historyCapacity) }
    }

    @Published var lastSpikeMs: Double = 0
    @Published var lastSpikePhases: [PerfPhase] = []


    @Published var perfTestActive = false

    @Published var perfTestShipCount: Int = 60

    @Published var godMode = false

    @Published var infiniteFuel = false


    @Published var aiDebugEnabled = false

    @Published var hdOverlay = false
    @Published var showHDViewer = false

    weak var scene: GameScene?


    @Published var contextMenuRequest: (ref: DevEntityRef, screenPoint: CGPoint)?

    @Published var selection: DevEntityRef?

    func attach(_ scene: GameScene?) {
        self.scene = scene
        scene?.debug = self
        perfTestActive = false
        godMode = false
        infiniteFuel = false
    }

    func startPerformanceTest() {
        scene?.startPerformanceTest(shipCount: perfTestShipCount)
        perfTestActive = true
    }

    func stopPerformanceTest() {
        scene?.stopPerformanceTest()
        perfTestActive = false
    }

    func report(fps: Double, frameMsAvg: Double, frameMsMax: Double,
                cpuMsAvg: Double, renderMsAvg: Double, memoryMB: Double,
                ships: Int, projectiles: Int, asteroids: Int, nodes: Int,
                phases: [PerfPhase]) {
        self.fps = fps
        self.frameMsAvg = frameMsAvg
        self.frameMsMax = frameMsMax
        self.cpuMsAvg = cpuMsAvg
        self.renderMsAvg = renderMsAvg
        self.memoryMB = memoryMB
        self.shipCount = ships
        self.projectileCount = projectiles
        self.asteroidCount = asteroids
        self.nodeCount = nodes
        self.phaseBreakdown = phases
        Self.push(fps, into: &fpsHistory)
        Self.push(frameMsAvg, into: &frameMsHistory)
        Self.push(cpuMsAvg, into: &cpuMsHistory)
    }

    /// Kept separate so a clean window leaves the last spike on screen.
    func reportSpike(frameMs: Double, phases: [PerfPhase]) {
        self.lastSpikeMs = frameMs
        self.lastSpikePhases = phases
    }
}

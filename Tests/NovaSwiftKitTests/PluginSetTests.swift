import XCTest
@testable import NovaSwiftKit

final class PluginSetTests: XCTestCase {
    private func bundle(_ id: String, tc: Bool = false, optional: Bool = false) -> PluginBundle {
        let f = URL(fileURLWithPath: "/tmp/\(id).rez")
        return PluginBundle(id: id, name: id, fileURLs: [f], novaFilesURLs: tc ? [f] : [], isOptional: optional)
    }

    func testOriginalRuleLoadsAllAlphabetically() {
        let out = PluginSet.arrange(discovered: [bundle("b"), bundle("A"), bundle("sub", optional: true)],
                                    persisted: [], manual: false)
        XCTAssertEqual(out.map(\.id), ["A", "b", "sub"])
        XCTAssertEqual(out.map(\.isEnabled), [true, true, false])
    }

    func testManualKeepsPersistedOrderAndEnabled() {
        let persisted = [PluginEnableState(id: "z", isEnabled: true), PluginEnableState(id: "a", isEnabled: false)]
        let out = PluginSet.arrange(discovered: [bundle("a"), bundle("z"), bundle("new")], persisted: persisted, manual: true)
        XCTAssertEqual(out.map(\.id), ["z", "a", "new"])
        XCTAssertEqual(out.map(\.isEnabled), [true, false, false])
    }

    func testManualOneTotalConversion() {
        let persisted = [PluginEnableState(id: "t1", isEnabled: true), PluginEnableState(id: "t2", isEnabled: true)]
        let out = PluginSet.arrange(discovered: [bundle("t1", tc: true), bundle("t2", tc: true)], persisted: persisted, manual: true)
        XCTAssertEqual(out.filter(\.isEnabled).count, 1)
    }

    func testSetEnabledAndMoveRules() {
        var p = [bundle("a"), bundle("b"), bundle("tc", tc: true)]
        XCTAssertFalse(PluginSet.setEnabled(&p, id: "a", enabled: true, manual: false))
        XCTAssertTrue(PluginSet.setEnabled(&p, id: "tc", enabled: true, manual: false))
        XCTAssertTrue(PluginSet.setEnabled(&p, id: "a", enabled: true, manual: true))
        XCTAssertFalse(PluginSet.move(&p, id: "a", by: -1, manual: true))
        XCTAssertTrue(PluginSet.move(&p, id: "a", by: 1, manual: true))
        XCTAssertEqual(p.map(\.id), ["b", "a", "tc"])
        XCTAssertFalse(PluginSet.move(&p, id: "a", by: 1, manual: false))
    }

    /// A half-copied game folder under Plugins reads as a total conversion and would hide a complete base.
    func testIncompleteTotalConversionFallsBackToStock() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("data/EV Nova")
        let base = GameLibrary.discoverResourceFiles(in: root)
        guard !base.isEmpty else { throw XCTSkip("No stock data under data/EV Nova") }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let nova = dir.appendingPathComponent("EV Nova/Nova Files")
        try fm.createDirectory(at: nova, withIntermediateDirectories: true)
        try fm.copyItem(at: root.appendingPathComponent("Nova Files/Nova Titles 4.rez"),
                        to: nova.appendingPathComponent("Nova Titles 4.rez"))
        var plugins = GameLibrary.discoverPlugins(in: dir)
        XCTAssertEqual(plugins.map(\.isTotalConversion), [true])
        plugins[0].isEnabled = true

        let broken = try GameLibrary.merge(baseFiles: base, plugins: plugins)
        XCTAssertFalse(GameFileDiscovery.missingEssentials(in: broken).isEmpty)

        let sink = PluginLoadFailureSink()
        let fixed = try GameLibrary.mergePlayable(baseFiles: base, plugins: plugins, failures: sink)
        XCTAssertEqual(fixed.droppedTC, "EV Nova")
        XCTAssertEqual(GameFileDiscovery.missingEssentials(in: fixed.merged), [])
        XCTAssertEqual(sink.failures.map(\.pluginID), ["EV Nova"])

        // An incomplete base is not the conversion's fault.
        let partial = try GameLibrary.mergePlayable(baseFiles: [base[0]], plugins: plugins)
        XCTAssertNil(partial.droppedTC)
    }
}

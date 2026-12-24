import Foundation
import NovaSwiftKit
import NovaSwiftEngine
import NovaSwiftStory
import NovaSwiftPluginStore
#if canImport(UIKit)
import UIKit
#endif

/// Diagnostic zip: pilot state, logs and diagnostics only.
/// Never include game data or plug-in files (BYO-data).
@MainActor
enum BugReport {

    struct Bundle {
        let url: URL
        let summary: String
        var files: [String] = []
    }

    static func make(note: String,
                     model: AppModel,
                     pilot: PilotStore,
                     debug: DebugController?) async throws -> Bundle {
        let stamp = BugReportText.timestamp()
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("novaswift-report-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let summary = Self.summaryText(note: note, model: model, pilot: pilot, stamp: stamp)
        try Data(summary.utf8).write(to: staging.appendingPathComponent("report.txt"))
        var files = ["report.txt"]

        if let json = BugReportText.pilotJSON(pilot.state) {
            try json.write(to: staging.appendingPathComponent("pilot.json"))
            files.append("pilot.json")
        }

        if let game = model.data.game {
            let sections = DebugDiagnostics.run(game: game,
                                                pilot: pilot.state,
                                                liveShip: debug?.scene?.playerShip,
                                                liveHostiles: debug?.scene?.liveHostileCount)
            try Data(BugReportText.diagnostics(sections).utf8)
                .write(to: staging.appendingPathComponent("diagnostics.txt"))
            files.append("diagnostics.txt")
        }

        if let crash = CrashDiagnostics.previousReport() {
            try Data(crash.utf8).write(to: staging.appendingPathComponent("previous-exception.txt"))
            files.append("previous-exception.txt")
        }

        let log = await ConsoleLogStore.snapshot()
        try Data(BugReportText.log(log.map { ($0.date, $0.text) }).utf8)
            .write(to: staging.appendingPathComponent("console.log"))
        files.append("console.log")

        let zipped = try GameDataArchiver.zip(directory: staging)
        let destination = try Self.reportsDirectory()
            .appendingPathComponent("NovaSwift-report-\(stamp).zip")
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: zipped, to: destination)

        Log.pilot.notice("BugReport.make: wrote \(destination.lastPathComponent, privacy: .public) (\(destination.fileSizeDescription, privacy: .public))")
        return Bundle(url: destination, summary: summary, files: files)
    }

    static func existingReports() -> [URL] {
        guard let dir = try? reportsDirectory(),
              let urls = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        return urls.filter { $0.pathExtension == "zip" }.sorted {
            ($0.modificationDate ?? .distantPast) > ($1.modificationDate ?? .distantPast)
        }
    }

    /// Documents is the only directory `UIFileSharingEnabled` exposes; tvOS only has Caches.
    private static func reportsDirectory() throws -> URL {
        #if os(tvOS)
        let parent = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        #else
        let parent = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        #endif
        let dir = parent.appendingPathComponent("Diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }


    private static func summaryText(note: String, model: AppModel,
                                    pilot: PilotStore, stamp: String) -> String {
        var build: [String] = []
        let info = Foundation.Bundle.main.infoDictionary
        build.append("  app          \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))")
        #if canImport(UIKit)
        build.append("  device       \(UIDevice.current.model)")
        build.append("  os           \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
        #else
        build.append("  os           \(ProcessInfo.processInfo.operatingSystemVersionString)")
        #endif

        var dataSet: [String] = []
        dataSet.append("  base data    \(model.data.isBaseDataComplete ? "complete" : (model.data.hasBaseData ? "PARTIAL — missing \(model.data.missingEssentials.joined(separator: ", "))" : "NOT IMPORTED"))")
        let enabled = model.data.plugins.filter(\.isEnabled)
        dataSet.append("  plug-ins     \(enabled.isEmpty ? "none enabled" : enabled.map { "\($0.name) [\($0.id)]" }.joined(separator: ", "))")

        return BugReportText.summary(note: note, stamp: stamp, buildLines: build, dataSetLines: dataSet,
                                     game: model.data.game, state: pilot.state)
    }

}

private extension URL {
    var modificationDate: Date? {
        try? resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
    var fileSizeDescription: String {
        let bytes = (try? resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

import Foundation
import NovaSwiftKit
import NovaSwiftPluginStore

/// Also copies music, fonts and video, which `GameLibrary.discoverResourceFiles` skips.
enum DataImporter {

    /// One failed file must not abort the import; failures are reported by name.
    struct Outcome: Sendable {
        var copied: Int = 0
        var failed: [String] = []
        /// Undownloaded iCloud placeholders, by real file name.
        var pendingDownload: [String] = []
    }

    private static let iCloudWait: TimeInterval = 20

    @discardableResult
    static func importBase(from src: URL, into destDir: URL) throws -> Outcome {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        if src.pathExtension.lowercased() == "zip" {
            let unpacked = try GameDataArchiver.unzipToTemporary(archive: src)
            defer { try? fm.removeItem(at: unpacked) }
            return try importBase(from: unpacked, into: destDir)
        }

        var outcome = Outcome()
        var sources: [URL] = []
        if (try? src.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            // iCloud `.name.icloud` placeholders are hidden, so discovery skips them. Request downloads first.
            outcome.pendingDownload = materialiseICloudPlaceholders(in: src)
            sources = GameFileDiscovery.importableFiles(in: src)
            // Nova.rez (dialog layouts) is inside EV Nova.app on a WineNova install.
            if !sources.isEmpty, !NovaRezLocator.hasNovaRez(sources), let rez = NovaRezLocator.locate(in: src) {
                sources.append(rez)
            }
        } else {
            sources = [src]
        }
        for file in sources {
            let dest = destDir.appendingPathComponent(file.lastPathComponent)
            do {
                if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
                try fm.copyItem(at: file, to: dest)
                outcome.copied += 1
            } catch {
                Log.data.error("import: failed to copy \(file.lastPathComponent, privacy: .public): \(String(describing: error), privacy: .public)")
                outcome.failed.append(file.lastPathComponent)
            }
        }
        Log.data.info("import: copied \(outcome.copied, privacy: .public) file(s) from \(src.path, privacy: .public), \(outcome.failed.count, privacy: .public) failed, \(outcome.pendingDownload.count, privacy: .public) still downloading from iCloud")
        return outcome
    }

    /// Returns the placeholders still not downloaded after `iCloudWait`.
    private static func materialiseICloudPlaceholders(in directory: URL) -> [String] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        // Placeholder name is ".<real name>.icloud".
        var awaited: [URL] = []
        for case let url as URL in e where url.pathExtension.lowercased() == "icloud" {
            let placeholder = url.lastPathComponent
            guard placeholder.hasPrefix(".") else { continue }
            let realName = String(placeholder.dropFirst().dropLast(".icloud".count))
            let ext = (realName as NSString).pathExtension.lowercased()
            guard GameLibrary.resourceExtensions.contains(ext)
                    || GameDataController.audioExtensions.contains(ext)
                    || GameDataController.fontExtensions.contains(ext)
                    || GameDataController.videoExtensions.contains(ext)
            else { continue }
            let real = url.deletingLastPathComponent().appendingPathComponent(realName)
            do {
                try fm.startDownloadingUbiquitousItem(at: real)
                awaited.append(real)
                Log.data.info("import: requested iCloud download of \(realName, privacy: .public)")
            } catch {
                Log.data.error("import: cannot download \(realName, privacy: .public) from iCloud: \(String(describing: error), privacy: .public)")
                awaited.append(real)
            }
        }
        guard !awaited.isEmpty else { return [] }
        let deadline = Date().addingTimeInterval(iCloudWait)
        while Date() < deadline {
            awaited.removeAll { fm.fileExists(atPath: $0.path) }
            if awaited.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        awaited.removeAll { fm.fileExists(atPath: $0.path) }
        return awaited.map(\.lastPathComponent)
    }
}

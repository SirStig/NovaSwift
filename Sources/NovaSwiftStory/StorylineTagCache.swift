import Foundation

/// Disk cache of `storylineTags()`, one JSON file per data-set fingerprint.
public final class StorylineTagCache: @unchecked Sendable {
    private let fileURL: URL

    public init?(fingerprint: String, subdirectory: String = "NovaSwift/StorylineTags") {
        let fm = FileManager.default
        guard let caches = try? fm.url(for: .cachesDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true) else { return nil }
        let root = caches.appendingPathComponent(subdirectory, isDirectory: true)
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        self.fileURL = root.appendingPathComponent("\(fingerprint).json", isDirectory: false)
        Self.pruneStale(under: root, keeping: fingerprint)
    }

    public func load() -> [Int: MissionStorylineTag]? {
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else { return nil }
        return try? JSONDecoder().decode([Int: MissionStorylineTag].self, from: data)
    }

    public func store(_ tags: [Int: MissionStorylineTag]) {
        guard let data = try? JSONEncoder().encode(tags) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func pruneStale(under root: URL, keeping fingerprint: String) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        let keep = "\(fingerprint).json"
        for url in entries where url.lastPathComponent != keep {
            try? fm.removeItem(at: url)
        }
    }
}

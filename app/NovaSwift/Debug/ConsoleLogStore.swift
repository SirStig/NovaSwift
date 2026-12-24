import Foundation
import NovaSwiftKit
import OSLog
import NovaSwiftKit

/// Reads only this process's entries (no entitlement needed).
/// `OSLogStore` is very slow, so all store work stays on `LogTail`'s serial queue, never the main thread.
@MainActor
final class ConsoleLogStore: ObservableObject {
    struct Line: Identifiable, Sendable {
        let id: UUID
        let date: Date
        let text: String
        let kind: Kind
        /// `text` split into plain runs and `«ship:…»`/`«spob:…»` markers (`DevLogLinking`), computed once.
        let segments: [DevLogLinking.Segment]

        init(id: UUID, date: Date, text: String, kind: Kind) {
            self.id = id
            self.date = date
            self.text = text
            self.kind = kind
            self.segments = DevLogLinking.segments(in: text)
        }

        enum Kind: Sendable {
            case log(Severity)
            case commandEcho
            case commandOutput
            case commandError
        }

        enum Severity: CaseIterable, Hashable, Sendable {
            case debug, info, notice, error, fault

            var displayName: String {
                switch self {
                case .debug: return "Debug"
                case .info: return "Info"
                case .notice: return "Notice"
                case .error: return "Warning"
                case .fault: return "Critical"
                }
            }
        }
    }

    @Published private(set) var lines: [Line] = []

    /// Kept small: SwiftUI diffs every retained line on each redraw.
    private static let capacity = 600
    private static let pollInterval = Duration.seconds(1)

    private var pollTask: Task<Void, Never>?

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            var cursor = Date(timeIntervalSinceNow: -15)
            while !Task.isCancelled {
                let batch = await LogTail.pull(since: cursor)
                cursor = batch.cursor
                if !batch.lines.isEmpty { self?.append(batch.lines) }
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func appendCommandEcho(_ text: String) { append([line(text, .commandEcho)]) }
    func appendOutput(_ text: String) { append([line(text, .commandOutput)]) }
    func appendError(_ text: String) { append([line(text, .commandError)]) }

    /// Doesn't rewind the tail cursor, so no duplicates.
    func clear() { lines.removeAll() }

    private func line(_ text: String, _ kind: Line.Kind) -> Line {
        Line(id: UUID(), date: Date(), text: text, kind: kind)
    }

    private func append(_ new: [Line]) {
        lines.append(contentsOf: new)
        if lines.count > Self.capacity {
            lines.removeFirst(lines.count - Self.capacity)
        }
    }
}

extension ConsoleLogStore {
    /// Reads `OSLogStore`, not `lines`, which only fill while the console is open.
    static func snapshot(lastSeconds seconds: TimeInterval = 900,
                         limit: Int = 4000) async -> [Line] {
        await LogTail.snapshot(since: Date(timeIntervalSinceNow: -seconds), limit: limit)
    }
}

private enum LogTail {
    struct Batch: Sendable {
        let lines: [ConsoleLogStore.Line]
        let cursor: Date
    }

    /// Only touched on `queue`.
    private final class Holder: @unchecked Sendable { var store: OSLogStore? }

    private static let holder = Holder()
    private static let queue = DispatchQueue(label: "com.novaswift.console.logtail", qos: .utility)
    private static let predicate = NSPredicate(format: "subsystem == %@", Log.subsystem)
    private static let maxPerPull = 400

    static func pull(since cursor: Date) async -> Batch {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: fetch(since: cursor)) }
        }
    }

    static func snapshot(since: Date, limit: Int) async -> [ConsoleLogStore.Line] {
        await withCheckedContinuation { continuation in
            queue.async {
                if holder.store == nil {
                    holder.store = try? OSLogStore(scope: .currentProcessIdentifier)
                }
                guard let store = holder.store,
                      let entries = try? store.getEntries(with: [],
                                                          at: store.position(date: since),
                                                          matching: predicate)
                else { return continuation.resume(returning: []) }

                var lines: [ConsoleLogStore.Line] = []
                for entry in entries {
                    guard let log = entry as? OSLogEntryLog else { continue }
                    lines.append(ConsoleLogStore.Line(
                        id: UUID(), date: entry.date,
                        text: "[\(log.category)] \(log.composedMessage)",
                        kind: .log(severity(log.level))))
                    // Keep the newest lines.
                    if lines.count > limit { lines.removeFirst(lines.count - limit) }
                }
                continuation.resume(returning: lines)
            }
        }
    }

    private static func fetch(since cursor: Date) -> Batch {
        // Captured before the query so an empty result can advance the cursor; 1 s slack covers late timestamps.
        let emptyCursor = Date().addingTimeInterval(-1)

        if holder.store == nil {
            holder.store = try? OSLogStore(scope: .currentProcessIdentifier)
        }
        guard let store = holder.store else { return Batch(lines: [], cursor: emptyCursor) }

        let position = store.position(date: cursor)
        guard let entries = try? store.getEntries(with: [], at: position, matching: predicate) else {
            return Batch(lines: [], cursor: emptyCursor)
        }

        var lines: [ConsoleLogStore.Line] = []
        var newest = cursor
        for entry in entries {
            if lines.count >= maxPerPull { break }
            guard let log = entry as? OSLogEntryLog else { continue }
            if entry.date > newest { newest = entry.date }
            guard entry.date > cursor else { continue }
            lines.append(ConsoleLogStore.Line(
                id: UUID(), date: entry.date,
                text: "[\(log.category)] \(log.composedMessage)",
                kind: .log(severity(log.level))))
        }
        return Batch(lines: lines, cursor: lines.isEmpty ? emptyCursor : newest)
    }

    private static func severity(_ level: OSLogEntryLog.Level) -> ConsoleLogStore.Line.Severity {
        switch level {
        case .debug: return .debug
        case .info: return .info
        case .error: return .error
        case .fault: return .fault
        default: return .notice
        }
    }
}

import Foundation

/// Mirrors off-Apple `FallbackLogger` lines into an in-memory log for the Godot console. Apple uses `OSLogStore`.
public enum DebugLogSink {
    public typealias Handler = @Sendable (_ level: String, _ category: String, _ message: String) -> Void

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var handler: Handler?
    }
    private static let box = Box()

    public static func install(_ newHandler: Handler?) {
        box.lock.lock(); box.handler = newHandler; box.lock.unlock()
    }

    public static func emit(level: String, category: String, message: String) {
        box.lock.lock(); let h = box.handler; box.lock.unlock()
        h?(level, category, message)
    }
}

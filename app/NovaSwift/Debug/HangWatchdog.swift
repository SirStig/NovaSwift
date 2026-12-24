import Foundation
import os

/// Pings the main queue every 100 ms and logs late replies with the last `note(_:)` breadcrumb.
final class HangWatchdog: @unchecked Sendable {
    static let shared = HangWatchdog()

    static let thresholdMs = 250.0
    private static let pingInterval: TimeInterval = 0.1

    private let lock = NSLock()
    private var breadcrumb = "launch"
    private var breadcrumbAt = ProcessInfo.processInfo.systemUptime
    private var started = false

    /// Call on transitions, not per frame.
    static func note(_ what: String) {
        shared.lock.lock()
        shared.breadcrumb = what
        shared.breadcrumbAt = ProcessInfo.processInfo.systemUptime
        shared.lock.unlock()
    }

    static var lastBreadcrumb: (text: String, ageMs: Int) {
        shared.lock.lock()
        defer { shared.lock.unlock() }
        let age = (ProcessInfo.processInfo.systemUptime - shared.breadcrumbAt) * 1000
        return (shared.breadcrumb, Int(age))
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "NovaSwift.HangWatchdog"
        thread.qualityOfService = .utility
        thread.start()
    }

    private func run() {
        while true {
            let sent = ProcessInfo.processInfo.systemUptime
            let answered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { answered.signal() }
            // Wait in slices so a hang is reported once, with its full length.
            while answered.wait(timeout: .now() + Self.pingInterval) == .timedOut {}
            let ms = (ProcessInfo.processInfo.systemUptime - sent) * 1000
            // Over 30 s means the process was suspended, not hung.
            if ms >= Self.thresholdMs, ms < 30_000 { report(ms: ms, startedAt: sent) }
            Thread.sleep(forTimeInterval: Self.pingInterval)
        }
    }

    private func report(ms: Double, startedAt: TimeInterval) {
        lock.lock()
        let crumb = breadcrumb
        let crumbAge = (startedAt - breadcrumbAt) * 1000
        lock.unlock()
        let when = crumbAge >= 0 ? "\(Int(crumbAge)) ms before" : "during"
        Log.perf.notice("""
            MAIN THREAD BLOCKED \(Int(ms), privacy: .public) ms — last: \(crumb, privacy: .public) \
            (\(when, privacy: .public) the stall)
            """)
        PerfMonitor.signposter.emitEvent("Main thread blocked", "\(Int(ms)) ms after \(crumb)")
    }
}

import Foundation

/// Per-process instance identity, used to run **two copies of NovaSwift on one
/// machine** for local-multiplayer testing without them clobbering each other's
/// pilot saves.
///
/// Set the `NOVASWIFT_INSTANCE` environment variable (e.g. `2`) when launching a
/// second copy. That copy then keeps its **pilot saves** and instance-scoped
/// defaults in a suffixed location (`NovaSwift-2/…`, suite `novaswift-2`) while
/// still **sharing the imported game data** (the big BYO EV Nova files) with the
/// primary instance — so you import once and both instances play it. Unset (the
/// normal case) everything resolves to the plain `NovaSwift` store and
/// `UserDefaults.standard`, so shipping builds are completely unaffected.
///
/// See `scripts/run-two.sh`.
public enum AppInstance {
    public static var tag: String {
        (ProcessInfo.processInfo.environment["NOVASWIFT_INSTANCE"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static var isSecondary: Bool { !tag.isEmpty }

    public static var suffix: String { isSecondary ? "-\(tag)" : "" }

    /// Game data stays under `NovaSwift`, shared by both instances.
    public static var saveFolderName: String { "NovaSwift\(suffix)" }

    public static var defaults: UserDefaults {
        guard isSecondary else { return .standard }
        return UserDefaults(suiteName: "novaswift\(suffix)") ?? .standard
    }
}

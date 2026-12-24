// Data for the gameplay-gaps callables; logic is shared NovaSwiftStory.

import NovaSwiftStory

struct GapsState {
    var race = RaceSession()
    var persOfferPerson: Int?
    /// Alt-−.
    var selfDestructHeld = false
    /// Wraps 0-1024; drives junk-cargo events (EC-24).
    var junkFrame = 0
    /// The respawn runs after the tick loop.
    var podRespawnPending = false
    var playerDestroyed = false
    /// OS-08: nil with no bomb aboard, else 30 Hz ticks.
    var bombFuse: Int?
    var messages: [String] = []

    mutating func resetForNewWorld() {
        persOfferPerson = nil
        selfDestructHeld = false
        podRespawnPending = false
    }
}

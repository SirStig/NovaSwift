// Data for the flight-travel callables; landing and gate logic is shared Swift.

struct TravelState {
    /// Independent of the ship target (UI-06).
    var selectedSpob: Int?
    /// Set by the first Land press (UI-08, `DAT_00597a10`); only it gets the 250 px clearance arm.
    var landingRequest: Int?
    /// 0x00459950.
    var cleared: Set<Int> = []
    var openGates: Set<Int> = []
    /// The refusal ladder runs once, on the press (0x00457580).
    var ladderPassed: Int?
    var gatePicker: Int?
    /// When the frontend plays the movie, the wormhole waits in `pendingWormhole` for `wormholeEnterPending()`.
    var deferGateTransport = false
    var pendingWormhole: (system: Int, gate: Int)?
    var messages: [String] = []

    mutating func resetForNewWorld() {
        selectedSpob = nil
        landingRequest = nil
        ladderPassed = nil
        cleared = []
        openGates = []
        gatePicker = nil
    }
}


import NovaSwiftStory

struct InteractionState {
    let comm = FlightComm()
    let plunder = FlightPlunder()
    let escorts = FlightEscorts()
    var messages: [String] = []
    var captureChoice: FlightPlunder.CaptureChoice?
    var captureName: String?
    /// Bribes last per system.
    var lastSystem: Int?

    mutating func resetForNewWorld(system: Int?) {
        if system != lastSystem { comm.systemChanged() }
        lastSystem = system
        comm.close(world: nil)
        plunder.abort(world: nil)
        escorts.reset()
        captureChoice = nil
        captureName = nil
    }
}

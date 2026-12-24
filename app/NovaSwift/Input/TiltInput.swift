import Foundation
import NovaSwiftEngine
#if os(iOS)
import CoreMotion

final class TiltInput {
    private weak var input: InputController?
    private let motion = CMMotionManager()
    private(set) var isActive = false

    init(input: InputController) { self.input = input }

    func start() {
        guard motion.isDeviceMotionAvailable else { return }
        if !motion.isDeviceMotionActive {
            motion.deviceMotionUpdateInterval = 1.0 / 60.0
            motion.startDeviceMotionUpdates()
        }
        isActive = true
    }

    func stop() {
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        isActive = false
        input?.tilt = ControlIntent()
    }

    /// The axis and sign may vary by orientation.
    func poll(sensitivity: Double) {
        guard isActive, let dm = motion.deviceMotion else { return }
        var c = ControlIntent()
        let axis = dm.gravity.x
        let threshold = 0.16 / max(0.3, sensitivity)
        if axis > threshold { c.turnRight = true }
        else if axis < -threshold { c.turnLeft = true }
        input?.tilt = c
    }
}
#endif

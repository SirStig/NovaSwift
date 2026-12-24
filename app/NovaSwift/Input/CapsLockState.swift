import Foundation
#if os(macOS)
import AppKit
#endif

/// Toggle state, not a key press; drives the 2× mode (0x00417600). iOS has no global query, so it's recorded from key events.
enum CapsLockState {
    #if os(macOS)
    static var isOn: Bool { NSEvent.modifierFlags.contains(.capsLock) }
    #else
    nonisolated(unsafe) private static var lastReported = false
    static var isOn: Bool { lastReported }
    static func note(_ on: Bool) { lastReported = on }
    #endif
}

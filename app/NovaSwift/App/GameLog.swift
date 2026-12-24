import os

enum Log {
    static let subsystem = "com.novaswift.app"

    static let input = Logger(subsystem: subsystem, category: "Input")
    static let scene = Logger(subsystem: subsystem, category: "Scene")
    static let hud = Logger(subsystem: subsystem, category: "HUD")
    static let radar = Logger(subsystem: subsystem, category: "Radar")
    static let pilot = Logger(subsystem: subsystem, category: "Pilot")
    static let spaceport = Logger(subsystem: subsystem, category: "Spaceport")
    static let settings = Logger(subsystem: subsystem, category: "Settings")
    static let data = Logger(subsystem: subsystem, category: "Data")
    static let audio = Logger(subsystem: subsystem, category: "Audio")
    static let story = Logger(subsystem: subsystem, category: "Story")
    static let perf = Logger(subsystem: subsystem, category: "Perf")
}

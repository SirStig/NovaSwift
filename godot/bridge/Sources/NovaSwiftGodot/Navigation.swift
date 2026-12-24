// Data for the galaxy-map callables; routing and jump logic are shared Swift.

import NovaSwiftEngine

struct PendingHyperjump {
    var destination: Int
    var hops: Int
    var passedThrough: [Int]
    var bearing: Double
}

struct NavState {
    /// Original's route array + travel mode 3.
    var route = StarMapRoute()
    var selected: Int?
    var hidden: Set<Int> = []
    var pending: PendingHyperjump?
    var messages: [String] = []
    var arrivedIn: String?
    /// `playerJump` stays nil during a quick hyperjump.
    var quick: QuickHyperjump?
    var quickFlash = 0.0
    var quickStreak = 0.0
    var quickStretch = 1.0
    /// 0 = the frontend's own fade (Mac 1.5 s).
    var arrivalFade = 0.0
}

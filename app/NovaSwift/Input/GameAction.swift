import Foundation

enum GameAction: String, CaseIterable, Codable, Identifiable {
    case accelerate, decelerate, turnLeft, turnRight, afterburner
    case firePrimary, fireSecondary, selectSecondaryPrev, selectSecondaryNext, toggleCloak
    case recallFighters
    /// OS-02.
    case eject
    case commandEscortAggressive, commandEscortDefensive, commandEscortEvasive, commandEscortHold
    case openEscorts
    case targetNearest, targetNext, nearestHostile, clearTarget
    case land, hyperjump, galaxyMap, autopilot, hailTarget, board
    case pauseGame, openMenu
    case shipInfo
    // New cases go at the end so stored bindings keep decoding.
    case targetPrevious
    case targetEscortNext
    case clearShipTarget
    case selectNav1, selectNav2, selectNav3, selectNav4
    case hyperspaceArm
    case dismissMessage
    case playerInfo
    case missionInfo
    case clearSecondary
    case hailStellar
    /// Held five seconds; release aborts.
    case selfDestruct
    /// Order 0, slot 0x33.
    case commandEscortFormation
    /// Order 3.
    case commandEscortReturnHangar
    /// Slot 0x0d.
    case cycleHyperspaceLink
    /// 0x0044b120.
    case routeMapZoomOut, routeMapZoomIn
    case cycleCameraView, cameraZoomIn, cameraZoomOut

    var id: String { rawValue }

    var continuous: Bool {
        switch self {
        case .accelerate, .decelerate, .turnLeft, .turnRight, .afterburner,
             .firePrimary, .fireSecondary, .selfDestruct:
            return true
        default:
            return false
        }
    }

    enum Category: String, CaseIterable, Identifiable {
        case flight = "Flight", combat = "Combat", targeting = "Targeting"
        case navigation = "Navigation", interface = "Interface", camera = "Camera"
        var id: String { rawValue }
    }

    var category: Category {
        switch self {
        case .accelerate, .decelerate, .turnLeft, .turnRight, .afterburner: return .flight
        case .firePrimary, .fireSecondary, .selectSecondaryPrev, .selectSecondaryNext, .toggleCloak,
             .recallFighters, .eject, .selfDestruct, .commandEscortAggressive, .commandEscortDefensive, .commandEscortEvasive,
             .commandEscortHold, .commandEscortFormation, .commandEscortReturnHangar: return .combat
        case .targetNearest, .targetNext, .nearestHostile, .clearTarget,
             .targetPrevious, .targetEscortNext, .clearShipTarget,
             .selectNav1, .selectNav2, .selectNav3, .selectNav4: return .targeting
        case .land, .hyperjump, .galaxyMap, .autopilot, .hailTarget, .board, .openEscorts,
             .hyperspaceArm, .hailStellar, .cycleHyperspaceLink, .routeMapZoomOut, .routeMapZoomIn: return .navigation
        case .clearSecondary: return .combat
        case .pauseGame, .openMenu, .shipInfo, .dismissMessage, .playerInfo, .missionInfo: return .interface
        case .cycleCameraView, .cameraZoomIn, .cameraZoomOut: return .camera
        }
    }

    var title: String {
        switch self {
        case .accelerate: return "Accelerate"
        case .decelerate: return "Decelerate"
        case .turnLeft: return "Turn Left"
        case .turnRight: return "Turn Right"
        case .afterburner: return "Afterburner"
        case .firePrimary: return "Fire Primary Weapon"
        case .fireSecondary: return "Fire Secondary Weapon"
        case .selectSecondaryPrev: return "Previous Secondary"
        case .selectSecondaryNext: return "Next Secondary"
        case .toggleCloak: return "Toggle Cloak"
        case .recallFighters: return "Recall Fighters"
        case .eject: return "Eject"
        case .commandEscortAggressive: return "Escorts: Aggressive"
        case .commandEscortDefensive: return "Escorts: Defensive"
        case .commandEscortEvasive: return "Escorts: Evasive"
        case .commandEscortHold: return "Escorts: Hold Position"
        case .openEscorts: return "Open Escorts Window"
        case .targetNearest: return "Target Nearest Ship"
        case .targetNext: return "Cycle Target"
        case .nearestHostile: return "Target Nearest Hostile"
        case .clearTarget: return "Clear Target"
        case .land: return "Land / Depart"
        case .hyperjump: return "Hyperspace Jump"
        case .galaxyMap: return "Galaxy Map"
        case .autopilot: return "Autopilot"
        case .hailTarget: return "Hail Target"
        case .board: return "Board Target"
        case .pauseGame: return "Pause"
        case .openMenu: return "Menu"
        case .shipInfo: return "Ship Info"
        case .targetPrevious: return "Cycle Target Backward"
        case .targetEscortNext: return "Cycle Escorts"
        case .clearShipTarget: return "Clear Ship Target"
        case .selectNav1: return "Select Nav Destination 1"
        case .selectNav2: return "Select Nav Destination 2"
        case .selectNav3: return "Select Nav Destination 3"
        case .selectNav4: return "Select Nav Destination 4"
        case .hyperspaceArm: return "Hyperspace Destination"
        case .cycleHyperspaceLink: return "Cycle Hyperspace Destination"
        case .routeMapZoomOut: return "Route Map: Zoom Out"
        case .routeMapZoomIn: return "Route Map: Zoom In"
        case .dismissMessage: return "Dismiss Message"
        case .playerInfo: return "Player Info"
        case .missionInfo: return "Mission Info"
        case .clearSecondary: return "Clear Secondary Weapon"
        case .hailStellar: return "Hail Planet"
        case .selfDestruct: return "Self-Destruct"
        case .commandEscortFormation: return "Escorts: Formation"
        case .commandEscortReturnHangar: return "Escorts: Return to Hangar"
        case .cycleCameraView: return "Change Camera View"
        case .cameraZoomIn: return "Camera Zoom In"
        case .cameraZoomOut: return "Camera Zoom Out"
        }
    }

    enum FlightEffect { case turnLeft, turnRight, thrust, reverse, afterburner, firePrimary, fireSecondary, selfDestruct, none }
    var flightEffect: FlightEffect {
        switch self {
        case .turnLeft: return .turnLeft
        case .turnRight: return .turnRight
        case .accelerate: return .thrust
        case .decelerate: return .reverse
        case .afterburner: return .afterburner
        case .firePrimary: return .firePrimary
        case .fireSecondary: return .fireSecondary
        case .selfDestruct: return .selfDestruct
        default: return .none
        }
    }
}

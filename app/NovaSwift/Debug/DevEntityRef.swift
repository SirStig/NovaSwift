import Foundation
import NovaSwiftKit

extension DevEntityRef {
    var systemImage: String {
        switch self {
        case .ship: return "airplane"
        case .spob: return "globe.americas.fill"
        }
    }
}

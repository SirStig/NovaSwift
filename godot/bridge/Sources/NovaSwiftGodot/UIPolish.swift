// UI polish callables' backend: About text and `dësc` ids. Layout is the shared `DescDialogLayout`.

import Foundation
import NovaSwiftKit

enum UIPolishBackend {
    static let repoPath = "github.com/SirStig/NovaSwift"

    /// `FUN_004d45a0`; NovaSwift has no registration.
    static func descText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "<REG>", with: "EV Nova Community")
    }

    static func aboutText(descText raw: String, version: String) -> String {
        let header = """
        NovaSwift \(version)
             A free, unofficial port by Joshua Kac (SirStig).
             Not affiliated with or endorsed by Ambrosia Software or ATMOS.
             \(repoPath)


        """
        return header + descText(raw)
    }

    static func descInfo() -> String {
        let info: [String: Int] = [
            "textDialog": DescDialogLayout.textDialogID, "pictDialog": DescDialogLayout.pictDialogID,
            "top": DescDialogLayout.topPict, "body": DescDialogLayout.bodyPict,
            "bottom": DescDialogLayout.bottomPict, "backdrop": DescDialogLayout.pictBackdrop,
            "minText": DescDialogLayout.minTextHeight,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: info),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

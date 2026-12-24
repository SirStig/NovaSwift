import Foundation

/// 0x004982a0 / 0x00499870. Text only: DLOG 3003, PICTs 8524/8525/8526, shrinking to the text. With graphic: DLOG 3004, PICT 8527, no shrink.
public enum DescDialogLayout {
    public static let textDialogID = 3003
    public static let pictDialogID = 3004
    public static let topPict = 8524, bodyPict = 8525, bottomPict = 8526
    public static let pictBackdrop = 8527
    public static let minTextHeight = 0x30

    public static func usesPicture(graphicID: Int?) -> Bool { (graphicID ?? 0) >= 128 }

    /// May be negative: text within 16 px of the item height grows the dialog, as in the original.
    public static func shrink(textHeight: Int, textItemHeight: Int) -> Int {
        guard textHeight < textItemHeight else { return 0 }
        return (textItemHeight - max(textHeight, minTextHeight)) - 16
    }
}

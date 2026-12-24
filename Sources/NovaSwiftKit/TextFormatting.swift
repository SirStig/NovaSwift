import Foundation

// Resource names carry a developer note after ";". `dësc` bodies embed `{bXXX "a" "b"}`, `{G ..}`, `{P ..}`, optionally `!`, second string optional, `\"` escapes.


public extension String {
    /// Drops everything from the last ";" plus preceding spaces/semicolons (0x004cd230): "A;B;C" -> "A;B", ";hidden" -> "".
    var novaDisplayName: String {
        guard let semi = lastIndex(of: ";") else { return self }
        var end = semi
        while end > startIndex {
            let prev = index(before: end)
            guard self[prev] == " " || self[prev] == ";" else { break }
            end = prev
        }
        return String(self[startIndex..<end])
    }

    /// Grid names hold a literal backslash-n. The first `
    /// `/`\N` breaks the line, later ones are dropped, a trailing backslash is literal (`FUN_0046e6d0`).
    var novaGridName: String {
        let (first, second) = novaGridLines
        return second.map { first + "\n" + $0 } ?? first
    }
    var novaGridLines: (String, String?) {
        let chars = Array(self)
        var line1 = "", line2 = "", split = false
        var i = 0
        while i < chars.count {
            if i + 1 < chars.count, chars[i] == "\\", chars[i + 1] == "n" || chars[i + 1] == "N" {
                split = true
                i += 2
                continue
            }
            if split { line2.append(chars[i]) } else { line1.append(chars[i]) }
            i += 1
        }
        return (line1, split ? line2 : nil)
    }
    var novaSingleLineName: String {
        replacingOccurrences(of: "\\n", with: " ").replacingOccurrences(of: "\\N", with: " ")
    }
}

/// `name` stays raw so logs and the extractor can tell variants apart.
public protocol NovaNamedResource {
    var name: String { get }
}

public extension NovaNamedResource {
    var displayName: String { name.novaDisplayName }
}

extension ShipRes: NovaNamedResource {}
extension OutfRes: NovaNamedResource {}
extension MissionRes: NovaNamedResource {}
extension PersRes: NovaNamedResource {}
extension SpobRes: NovaNamedResource {}
extension SystRes: NovaNamedResource {}
extension GovtRes: NovaNamedResource {}


public enum NovaNumberFormat {
    /// 0x00465af0: "N" below 1,000 (negatives too), "N,NNN" below 1,000,000, else "N.NNM" with decimals truncated. No currency suffix.
    public static func grouped(_ v: Int) -> String {
        if v < 1000 { return "\(v)" }
        if v < 1_000_000 {
            return "\(v / 1000)," + String(format: "%03d", v % 1000)
        }
        return "\(v / 1_000_000)." + String(format: "%02d", (v % 1_000_000) / 10_000) + "M"
    }
}


public struct NovaTextContext: Sendable {
    public var isBitSet: @Sendable (Int) -> Bool
    public var isMale: Bool
    /// `{P}` is always true here: nothing to register.
    public var isRegistered: Bool
    public var daysRegistered: Int

    public init(isBitSet: @escaping @Sendable (Int) -> Bool = { _ in false },
                isMale: Bool = true,
                isRegistered: Bool = true,
                daysRegistered: Int = .max) {
        self.isBitSet = isBitSet
        self.isMale = isMale
        self.isRegistered = isRegistered
        self.daysRegistered = daysRegistered
    }
}

public enum NovaDescFormatter {

    /// The original's character machine (0x0044a4d0), quirks included: the `!` latch never resets, an unknown `{` header swallows text, text after the chosen arm up to `}` is dropped.
    public static func render(_ raw: String, context: NovaTextContext = .init()) -> String {
        enum State { case copy, header, digits, seekTaken, taken, seekSkipped, skipped, afterSkipped, discard }
        var out = ""
        out.reserveCapacity(raw.count)
        var state = State.copy
        var negate = false
        var escaped = false
        var count = 0
        var isBitTest = false
        for ch in raw {
            switch state {
            case .copy:
                if ch == "{" { state = .header } else { out.append(ch) }
            case .header:
                switch ch {
                case "g", "G":
                    state = (context.isMale != negate) ? .seekTaken : .seekSkipped
                case "p", "P":
                    count = 0; isBitTest = false; state = .digits
                case "b", "B":
                    count = 0; isBitTest = true; state = .digits
                case "!":
                    negate = true
                default:
                    break
                }
            case .digits:
                if let d = ch.wholeNumberValue, ch.isASCII {
                    count = count &* 10 &+ d
                    continue
                }
                let pass = isBitTest ? (count >= 0 && context.isBitSet(count)) : context.isRegistered
                if pass != negate {
                    state = ch == "\"" ? .taken : .seekTaken
                } else {
                    state = ch == "\"" ? .skipped : .seekSkipped
                }
            case .seekTaken:
                if ch == "\"" { state = .taken }
            case .taken:
                if ch == "\\" {
                    escaped = true
                } else if ch != "\"" || escaped {
                    out.append(ch)
                    escaped = false
                } else {
                    state = .discard
                }
            case .seekSkipped:
                if ch == "\"" { state = .skipped }
            case .skipped:
                if ch == "\\" {
                    escaped = true
                } else if ch != "\"" || escaped {
                    escaped = false
                } else {
                    state = .afterSkipped
                }
            case .afterSkipped:
                if ch == "}" { state = .copy } else if ch == "\"" { state = .taken }
            case .discard:
                if ch == "}" { state = .copy }
            }
        }
        return normalizeNewlines(out)
    }

    public static func normalizeNewlines(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
         .replacingOccurrences(of: "\r", with: "\n")
    }
}

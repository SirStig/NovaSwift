import Foundation

// `EVNova.ini` overrides (0x004b8ca0), `STR ` display-name patches (0x004c7040), `l33t` easter egg (0x004c6d50).

/// `[<STR# id>]` / `S<n> = "text"` from `EVNova.ini`; non-empty values replace entry n (1-based).
public enum IniStringOverrides {
    public static func parse(_ data: Data) -> [Int: [Int: String]] {
        let text = String(macRoman: data)
        var out: [Int: [Int: String]] = [:]
        var section: Int?
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: true)
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") {
                section = line.firstIndex(of: "]").flatMap { Int(line[line.index(after: line.startIndex)..<$0].trimmingCharacters(in: .whitespaces)) }
                continue
            }
            guard let section, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard key.count > 1, key.first == "S" || key.first == "s", let n = Int(key.dropFirst()), n > 0 else { continue }
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            if !value.isEmpty { out[section, default: [:]][n] = value }
        }
        return out
    }
}

extension StringListRes {
    func applying(_ overrides: [Int: String]) -> StringListRes {
        var s = strings
        for (n, v) in overrides.sorted(by: { $0.key < $1.key }) where n > 0 && n <= 4096 {
            while s.count < n { s.append("") }
            s[n - 1] = v
        }
        return StringListRes(id: id, name: name, strings: s)
    }
}

extension NovaGame {
    /// Present even when empty, as in the original.
    func rawSingleString(_ id: Int) -> String? {
        guard let d = resources.resource(FourCharCode("STR ")!, id)?.data else { return nil }
        guard !d.isEmpty else { return "" }
        let length = Int(d[d.startIndex])
        guard d.count >= 1 + length else { return nil }
        return String(macRoman: d.subdata(in: (d.startIndex + 1)..<(d.startIndex + 1 + length)))
    }

    /// `STR ` overrideBase+index if present (even empty), else STR# entry index+1.
    public func patchedStringIfPresent(list: Int, index: Int, overrideBase: Int) -> String? {
        rawSingleString(overrideBase + index) ?? stringList(list)?.string(at: index + 1)
    }

    public func patchedString(list: Int, index: Int, overrideBase: Int) -> String {
        patchedStringIfPresent(list: list, index: index, overrideBase: overrideBase) ?? ""
    }

    /// `STR ` 9000+i over STR# 4000.
    public func commodityDisplayName(_ index: Int) -> String? {
        patchedStringIfPresent(list: 4000, index: index, overrideBase: 9000)
    }
    /// `<CT>`: `STR ` 9100+i over STR# 4001.
    public func cargoTypeName(_ index: Int) -> String? {
        guard (0..<256).contains(index) else { return nil }
        return patchedStringIfPresent(list: 4001, index: index, overrideBase: 9100)
    }
    /// `STR ` 9200+i over STR# 4002.
    public func cargoShortName(_ index: Int) -> String? {
        guard (0..<256).contains(index) else { return nil }
        return patchedStringIfPresent(list: 4002, index: index, overrideBase: 9200)
    }
    /// `STR ` 9400+i over STR# 4003.
    public func cargoAbbreviation(_ index: Int) -> String? {
        guard (0..<6).contains(index) else { return nil }
        return patchedStringIfPresent(list: 4003, index: index, overrideBase: 9400)
    }
}

extension NovaDescFormatter {
    /// Each a/e/i/o becomes 4/3/1/0 with `Rand(3) < 2`. "you" becomes "j00" when the y is more than 4 characters from the end. `<TAG>`s are left alone.
    public static func leetSpeak(_ s: String, roll: () -> Int) -> String {
        let c = Array(s)
        var out = ""
        var i = 0
        var inTag = false
        while i < c.count {
            let ch = c[i]
            if inTag { out.append(ch); if ch == ">" { inTag = false }; i += 1; continue }
            if ch == "<" { inTag = true; out.append(ch); i += 1; continue }
            if (ch == "y" || ch == "Y"), i < c.count - 4, c[i + 1] == "o", c[i + 2] == "u" {
                out += "j00"; i += 3; continue
            }
            switch ch {
            case "a", "A": out.append(roll() < 2 ? "4" : ch)
            case "e", "E": out.append(roll() < 2 ? "3" : ch)
            case "i", "I": out.append(roll() < 2 ? "1" : ch)
            case "o", "O": out.append(roll() < 2 ? "0" : ch)
            default: out.append(ch)
            }
            i += 1
        }
        return out
    }
}

import Foundation
#if !canImport(os)
import NovaSwiftKit
#endif
#if canImport(os)
import os
#endif

/// `os.Logger` on Apple; a stderr shim with the same call surface elsewhere.
public enum Log {
    static let subsystem = "com.novaswift.engine"

#if canImport(os)
    public static let physics = Logger(subsystem: subsystem, category: "Physics")
    public static let combat = Logger(subsystem: subsystem, category: "Combat")
    public static let ai = Logger(subsystem: subsystem, category: "AI")
    public static let world = Logger(subsystem: subsystem, category: "World")
#else
    public static let physics = FallbackLogger(category: "Physics")
    public static let combat = FallbackLogger(category: "Combat")
    public static let ai = FallbackLogger(category: "AI")
    public static let world = FallbackLogger(category: "World")
#endif
}

/// `DevLogLinking` parses this marker into a clickable chip.
public enum LogTag {
    public static func ship(id: Int, name: String) -> String { "«ship:\(id):\(name)»" }
    public static func spob(id: Int, name: String) -> String { "«spob:\(id):\(name)»" }
}

#if !canImport(os)
/// Mimics `OSLogMessage` off Apple. `privacy:` is ignored; `format:` is honoured. A missing shape breaks Linux/Windows builds.
public struct LogMessage: ExpressibleByStringInterpolation, ExpressibleByStringLiteral, CustomStringConvertible, Sendable {
    public enum Privacy: Sendable { case `public` }

    public struct FloatFormat: Sendable {
        enum Kind: Sendable { case fixed(Int?), exponential(Int?), hybrid }
        let kind: Kind
        let explicitPositiveSign: Bool

        public static let fixed = FloatFormat(kind: .fixed(nil), explicitPositiveSign: false)
        public static func fixed(precision: Int, explicitPositiveSign: Bool = false) -> FloatFormat {
            FloatFormat(kind: .fixed(precision), explicitPositiveSign: explicitPositiveSign)
        }
        public static let exponential = FloatFormat(kind: .exponential(nil), explicitPositiveSign: false)
        public static func exponential(precision: Int, explicitPositiveSign: Bool = false) -> FloatFormat {
            FloatFormat(kind: .exponential(precision), explicitPositiveSign: explicitPositiveSign)
        }
        public static let hybrid = FloatFormat(kind: .hybrid, explicitPositiveSign: false)

        var spec: String {
            let sign = explicitPositiveSign ? "+" : ""
            switch kind {
            case .fixed(let p):       return "%\(sign)\(p.map { ".\(max(0, $0))" } ?? "")f"
            case .exponential(let p): return "%\(sign)\(p.map { ".\(max(0, $0))" } ?? "")e"
            case .hybrid:             return "%\(sign)g"
            }
        }
    }

    public struct IntegerFormat: Sendable {
        let radix: Int
        public static let decimal = IntegerFormat(radix: 10)
        public static let hex = IntegerFormat(radix: 16)
        public static let octal = IntegerFormat(radix: 8)
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        var value = ""
        public init(literalCapacity: Int, interpolationCount: Int) { value.reserveCapacity(literalCapacity) }
        public mutating func appendLiteral(_ literal: String) { value += literal }
        public mutating func appendInterpolation<T>(_ value: T) { self.value += "\(value)" }
        public mutating func appendInterpolation<T>(_ value: T, privacy: Privacy) { self.value += "\(value)" }

        public mutating func appendInterpolation<T: BinaryFloatingPoint>(
            _ value: T, format: FloatFormat, privacy: Privacy = .public
        ) {
            self.value += String(format: format.spec, Double(value))
        }

        public mutating func appendInterpolation<T: BinaryInteger>(
            _ value: T, format: IntegerFormat, privacy: Privacy = .public
        ) {
            self.value += String(value, radix: format.radix)
        }
    }

    public let description: String
    public init(stringLiteral value: String) { description = value }
    public init(stringInterpolation: StringInterpolation) { description = stringInterpolation.value }
}

public struct FallbackLogger: Sendable {
    let category: String
    private func emit(_ level: String, _ message: LogMessage) {
        let text = message.description
        #if os(Windows)
        // GUI-subsystem processes have no stderr; FileHandle.write traps, fputs just fails.
        fputs("[\(category)] \(text)\n", stderr)
        #else
        FileHandle.standardError.write("[\(category)] \(text)\n".data(using: .utf8)!)
        #endif
        DebugLogSink.emit(level: level, category: category, message: text)
    }
    public func debug(_ message: LogMessage) { emit("debug", message) }
    public func info(_ message: LogMessage) { emit("info", message) }
    public func notice(_ message: LogMessage) { emit("notice", message) }
    public func error(_ message: LogMessage) { emit("error", message) }
    public func fault(_ message: LogMessage) { emit("fault", message) }
}
#endif

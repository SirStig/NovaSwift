import Foundation

public enum GraphicsEncodeError: Swift.Error, CustomStringConvertible, Equatable {
    case badGeometry(String)
    case bufferSize(expected: Int, actual: Int)
    case unsupported(String)
    case badInput(String)

    public var description: String {
        switch self {
        case let .badGeometry(m): return "bad image geometry: \(m)"
        case let .bufferSize(e, a): return "RGBA buffer is \(a) bytes, expected \(e)"
        case let .unsupported(m): return "unsupported: \(m)"
        case let .badInput(m): return "bad input: \(m)"
        }
    }
}

enum GfxColor {
    /// Exact inverse of the decoders' `(v << 3) | (v >> 2)`.
    @inline(__always) static func to5(_ v: UInt8) -> UInt16 { UInt16((Int(v) * 31 + 127) / 255) }

    @inline(__always) static func from5(_ v: UInt16) -> UInt8 { UInt8((v << 3) | (v >> 2)) }

    @inline(__always) static func pack555(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> UInt16 {
        (to5(r) << 10) | (to5(g) << 5) | to5(b)
    }
}

extension Array where Element == UInt8 {
    @inline(__always) mutating func appendBE16(_ v: Int) {
        append(UInt8(truncatingIfNeeded: v >> 8)); append(UInt8(truncatingIfNeeded: v))
    }
    @inline(__always) mutating func appendBE32(_ v: Int) {
        append(UInt8(truncatingIfNeeded: v >> 24)); append(UInt8(truncatingIfNeeded: v >> 16))
        append(UInt8(truncatingIfNeeded: v >> 8)); append(UInt8(truncatingIfNeeded: v))
    }
}

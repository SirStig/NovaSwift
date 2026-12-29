import Foundation

// `rlë8`: the original loads it only on an 8-bit display (0x00474e90, 0x0047b7c0), so the game ignores it; this is for the editor.
// 16-byte header like rlëD. Tokens (0x00472190): 0 end, 1 line, 2 literal (pad 4), 3 skip, 4 repeat. Op 4 and the 'clut' 8 palette are inferred; none ship.

public enum RLE8 {

    public struct Header: Equatable, Sendable {
        public var width: Int, height: Int, depth: Int, paletteID: Int, frameCount: Int
    }

    public static func header(_ data: Data) -> Header? {
        guard data.count >= 16 else { return nil }
        let b = [UInt8](data.prefix(10))
        func i16(_ o: Int) -> Int { Int(Int16(bitPattern: UInt16(b[o]) << 8 | UInt16(b[o + 1]))) }
        return Header(width: i16(0), height: i16(2), depth: i16(4), paletteID: i16(6), frameCount: i16(8))
    }

    /// 'clut' 8: 0-214 6×6×6 cube from white (no black), 215-254 red, green, blue, grey ramps, 255 black.
    public static let macSystemPalette: [UInt8] = {
        var p = [UInt8](); p.reserveCapacity(768)
        let levels: [UInt8] = [0xFF, 0xCC, 0x99, 0x66, 0x33, 0x00]
        for r in levels { for g in levels { for b in levels {
            if r == 0, g == 0, b == 0 { continue }
            p.append(r); p.append(g); p.append(b)
        } } }
        let ramp: [UInt8] = [0xEE, 0xDD, 0xBB, 0xAA, 0x88, 0x77, 0x55, 0x44, 0x22, 0x11]
        for v in ramp { p.append(v); p.append(0); p.append(0) }
        for v in ramp { p.append(0); p.append(v); p.append(0) }
        for v in ramp { p.append(0); p.append(0); p.append(v) }
        for v in ramp { p.append(v); p.append(v); p.append(v) }
        p.append(0); p.append(0); p.append(0)
        return p
    }()

    /// `palette` is 768 bytes RGB.
    public static func decode(_ data: Data, palette: [UInt8]? = nil) throws -> SpriteSheet {
        let pal = palette ?? macSystemPalette
        guard pal.count >= 768 else { throw ResourceFileError.corrupt("rlë8 palette needs 256 RGB entries") }
        guard let h = header(data) else { throw ResourceFileError.corrupt("rlë8 header truncated") }
        if h.depth == 16 { return try RLED.decode(data) }
        guard h.depth == 8 else { throw ResourceFileError.corrupt("rlë8 colour depth \(h.depth) unsupported (8-bit or 16-bit)") }
        let width = h.width, height = h.height, frameCount = h.frameCount
        guard width > 0, height > 0, frameCount > 0, width < 4096, height < 4096 else {
            throw ResourceFileError.corrupt("rlë8 implausible geometry \(width)x\(height) × \(frameCount)")
        }
        let columns = min(SpriteSheet.framesPerRow, frameCount)
        let rows = (frameCount + SpriteSheet.framesPerRow - 1) / SpriteSheet.framesPerRow
        let surfaceWidth = columns * width, surfaceHeight = rows * height
        guard surfaceWidth * surfaceHeight <= SpriteSheet.maxSurfacePixels else {
            throw ResourceFileError.corrupt("rlë8 sheet too large: \(width)x\(height) × \(frameCount)")
        }
        var rgba = [UInt8](repeating: 0, count: surfaceWidth * surfaceHeight * 4)

        let bytes = [UInt8](data)
        var pos = 16
        var frame = 0, line = -1, x = 0
        var base = 0                         // pixel index of the current row start in the surface

        @inline(__always) func put(_ index: UInt8) {
            guard x >= 0, x < width, line >= 0, line < height else { x += 1; return }
            let o = (base + x) * 4, p = Int(index) * 3
            if o + 3 < rgba.count {
                rgba[o] = pal[p]; rgba[o + 1] = pal[p + 1]; rgba[o + 2] = pal[p + 2]; rgba[o + 3] = 255
            }
            x += 1
        }

        loop: while pos + 4 <= bytes.count {
            let token = UInt32(bytes[pos]) << 24 | UInt32(bytes[pos + 1]) << 16 | UInt32(bytes[pos + 2]) << 8 | UInt32(bytes[pos + 3])
            pos += 4
            let count = Int(token & 0x00FF_FFFF)
            switch token >> 24 {
            case 0:
                frame += 1; line = -1
                if frame >= frameCount { break loop }
            case 1:
                line += 1; x = 0
                base = ((frame / SpriteSheet.framesPerRow) * height + line) * surfaceWidth
                    + (frame % SpriteSheet.framesPerRow) * width
            case 2:
                guard pos + count <= bytes.count else { throw ResourceFileError.corrupt("rlë8 literal run overruns data") }
                for k in 0..<count { put(bytes[pos + k]) }
                pos += (count + 3) & ~3
            case 3:
                x += count
            case 4:
                guard pos + 4 <= bytes.count else { throw ResourceFileError.corrupt("rlë8 pattern run overruns data") }
                guard count <= SpriteSheet.maxRunBytes else { throw ResourceFileError.corrupt("rlë8 run too long") }
                for k in 0..<count { put(bytes[pos + (k & 3)]) }
                pos += 4
            default:
                throw ResourceFileError.corrupt("unknown rlë8 opcode 0x\(String(token >> 24, radix: 16))")
            }
        }
        return SpriteSheet(frameWidth: width, frameHeight: height, frameCount: frameCount,
                           columns: columns, rows: rows,
                           surfaceWidth: surfaceWidth, surfaceHeight: surfaceHeight, rgba: rgba)
    }
}

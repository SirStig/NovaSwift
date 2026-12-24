import Foundation

/// Disk cache of decoded sprite sheets, under a directory named for `GameLibrary.fingerprint` so data changes invalidate it.
public final class SpriteDiskCache: @unchecked Sendable {
    private let dir: URL

    /// "NSS" + codec/version byte; bump to invalidate. LZFSE is Apple-only, so Linux and Windows store raw and treat LZFSE records as misses.
    private static let magicPrefix: [UInt8] = [0x4E, 0x53, 0x53]  // "NSS"
    private static let magicSize = magicPrefix.count + 1

    private enum Codec: UInt8 {
        case lzfse = 0x01
        case raw = 0x02
    }

    /// LZFSE where `Compression` exists; raw elsewhere (about 2x size, still skips the RLE decode).
    private static var writeCodec: Codec {
        #if canImport(Compression)
        return .lzfse
        #else
        return .raw
        #endif
    }

    /// Guards against a corrupt header asking for gigabytes.
    private static let maxSurfaceBytes = 4096 * 4096 * 4

    public init?(fingerprint: String, subdirectory: String = "NovaSwift/DecodedSprites") {
        let fm = FileManager.default
        guard let caches = try? fm.url(for: .cachesDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true) else { return nil }
        let root = caches.appendingPathComponent(subdirectory, isDirectory: true)
        let dir = root.appendingPathComponent(fingerprint, isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            Log.data.error("SpriteDiskCache: could not create \(dir.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        self.dir = dir
        Self.pruneStaleFingerprints(under: root, keeping: fingerprint)
    }

    private func fileURL(_ rleID: Int) -> URL {
        dir.appendingPathComponent("\(rleID).nss", isDirectory: false)
    }

    public func load(_ rleID: Int) -> SpriteSheet? {
        let url = fileURL(rleID)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Self.decodeRecord(data)
    }

    /// Safe to call concurrently: one file per id, atomic write.
    public func store(_ rleID: Int, _ sheet: SpriteSheet) {
        guard let record = Self.encodeRecord(sheet) else { return }
        do {
            try record.write(to: fileURL(rleID), options: .atomic)
        } catch {
            Log.data.debug("SpriteDiskCache: store \(rleID, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
    }

    // ["NSS", codec(1)], 7 × Int32 LE (frameWidth, frameHeight, frameCount, columns, rows, surfaceWidth, surfaceHeight),
    // RGBA body: LZFSE (0x01) or raw (0x02).

    private static func encodeRecord(_ s: SpriteSheet) -> Data? {
        guard s.rgba.count == s.surfaceWidth * s.surfaceHeight * 4 else { return nil }
        let codec = writeCodec
        guard let body = compressBody(Data(s.rgba), using: codec) else { return nil }
        var out = Data()
        out.append(contentsOf: magicPrefix)
        out.append(codec.rawValue)
        for field in [s.frameWidth, s.frameHeight, s.frameCount, s.columns, s.rows,
                      s.surfaceWidth, s.surfaceHeight] {
            var le = Int32(field).littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        out.append(body)
        return out
    }

    private static func compressBody(_ raw: Data, using codec: Codec) -> Data? {
        switch codec {
        case .raw:
            return raw
        case .lzfse:
            #if canImport(Compression)
            return try? (raw as NSData).compressed(using: .lzfse) as Data
            #else
            return nil
            #endif
        }
    }

    private static func decompressBody(_ body: Data, codec: Codec) -> Data? {
        switch codec {
        case .raw:
            return body
        case .lzfse:
            #if canImport(Compression)
            return try? (body as NSData).decompressed(using: .lzfse) as Data
            #else
            return nil
            #endif
        }
    }

    private static func decodeRecord(_ data: Data) -> SpriteSheet? {
        let headerSize = magicSize + 7 * MemoryLayout<Int32>.size
        guard data.count > headerSize else { return nil }
        guard Array(data.prefix(magicPrefix.count)) == magicPrefix,
              let codec = Codec(rawValue: data[data.startIndex + magicPrefix.count]) else { return nil }

        var fields = [Int](repeating: 0, count: 7)
        var offset = magicSize
        for i in 0..<7 {
            let slice = data.subdata(in: (data.startIndex + offset)..<(data.startIndex + offset + 4))
            let v = slice.withUnsafeBytes { $0.load(as: Int32.self) }
            fields[i] = Int(Int32(littleEndian: v))
            offset += 4
        }
        let (frameWidth, frameHeight, frameCount, columns, rows, surfaceWidth, surfaceHeight) =
            (fields[0], fields[1], fields[2], fields[3], fields[4], fields[5], fields[6])

        let expected = surfaceWidth * surfaceHeight * 4
        guard surfaceWidth > 0, surfaceHeight > 0, expected > 0, expected <= maxSurfaceBytes else {
            return nil
        }
        let body = data.subdata(in: (data.startIndex + headerSize)..<data.endIndex)
        guard let raw = decompressBody(body, codec: codec), raw.count == expected else { return nil }

        return SpriteSheet(frameWidth: frameWidth, frameHeight: frameHeight, frameCount: frameCount,
                           columns: columns, rows: rows,
                           surfaceWidth: surfaceWidth, surfaceHeight: surfaceHeight,
                           rgba: [UInt8](raw))
    }


    private static func pruneStaleFingerprints(under root: URL, keeping current: String) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]) else { return }
        for entry in entries where entry.lastPathComponent != current {
            try? fm.removeItem(at: entry)
        }
    }
}

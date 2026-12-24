import Foundation

/// BRGR writer. Header (24B): `BRGR` BE, then LE numGroups=1, headerLength (first data offset - 12), groupType=1, baseIndex=1, numEntries (resources+1). 12B entries; the map's nameOffset is relative to byte 12.
/// Map (BE): typeListOffset 8, numTypes, (code, resListOffset, count) per type, 266B (index, type, id, name[256]) per resource.
public enum RezWriter {
    private static let nameFieldLength = 256
    private static let mapName = Array("resource.map".utf8) + [0]

    public static func write(_ collection: ResourceCollection) -> Data {
        // Data order must match the map's record numbering.
        let types = collection.types
        var resources: [Resource] = []
        for type in types { resources += collection.resources(of: type) }

        let numEntries = resources.count + 1
        let entryTableEnd = 24 + 12 * numEntries
        let firstData = entryTableEnd + mapName.count

        var out = Data()
        func le32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        func be32(_ v: Int, into d: inout Data) { var x = UInt32(v).bigEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }

        out.append(contentsOf: Array("BRGR".utf8))
        le32(1)
        le32(firstData - 12)
        le32(1)
        le32(1)            // baseIndex
        le32(numEntries)

        var offset = firstData
        for r in resources {
            le32(offset); le32(r.data.count); le32(0)
            offset += r.data.count
        }
        let mapOffset = offset

        var map = Data()
        be32(8, into: &map)
        be32(types.count, into: &map)
        var resListOffset = 8 + 12 * types.count
        var index = 1
        var records = Data()
        for type in types {
            let list = collection.resources(of: type)
            map.append(contentsOf: type.bytes)
            be32(resListOffset, into: &map)
            be32(list.count, into: &map)
            for r in list {
                be32(index, into: &records)
                records.append(contentsOf: type.bytes)
                var id = Int16(truncatingIfNeeded: r.id).bigEndian
                withUnsafeBytes(of: &id) { records.append(contentsOf: $0) }
                var name = [UInt8]((MacRoman.encode(r.name) ?? []).prefix(nameFieldLength - 1))
                name += [UInt8](repeating: 0, count: nameFieldLength - name.count)
                records.append(contentsOf: name)
                index += 1
            }
            resListOffset += 266 * list.count
        }
        map.append(records)

        le32(mapOffset); le32(map.count); le32(entryTableEnd - 12)
        out.append(contentsOf: mapName)
        for r in resources { out.append(r.data) }
        out.append(map)
        return out
    }
}

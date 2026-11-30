import XCTest
import Foundation
@testable import NovaSwiftKit

final class GraphicsEnhancementTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("novaswift-gx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func json(_ e: GraphicsEnhancement) -> Data { try! JSONEncoder().encode(e) }

    private func write(_ data: Data, _ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func pack(_ path: String, _ entries: [GraphicsEnhancement], files: [String: Data]) throws -> URL {
        let manifest = GraphicsPackManifest(name: "Test", graphics: entries)
        _ = try write(try JSONEncoder().encode(manifest), path + "/manifest.json")
        for (name, data) in files { _ = try write(data, path + "/" + name) }
        return root.appendingPathComponent(path)
    }

    private let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

    // MARK: Rez writer

    func testRezWriterRoundTrips() throws {
        var c = ResourceCollection()
        c.add(Resource(type: GraphicsEnhancementType.descriptor, id: 1010, name: "HD courier",
                       data: json(GraphicsEnhancement(kind: .model, blob: 30000))))
        c.add(Resource(type: GraphicsEnhancementType.blob, id: 30000, name: "courier.usdz", data: Data(repeating: 7, count: 5000)))
        c.add(Resource(type: NovaType.ship, id: 128, name: "Shüttle", data: Data([1, 2, 3])))
        let bytes = RezWriter.write(c)
        XCTAssertEqual(ResourceFile.detectFormat(bytes), .rez)
        let back = try ResourceFile.read(bytes)
        XCTAssertEqual(back.totalCount, 3)
        for type in c.types {
            for r in c.resources(of: type) {
                let got = try XCTUnwrap(back.resource(type, r.id))
                XCTAssertEqual(got.data, r.data)
                XCTAssertEqual(got.name, r.name)
            }
        }
    }

    /// A real shipping plug-in re-written by `RezWriter` parses to the same
    /// resources (skipped when the local data isn't present).
    func testRezWriterMatchesRealPlugin() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("data/plugins/Collision Damage.rez")
        guard let original = try? Data(contentsOf: url) else { throw XCTSkip("no local plug-in data") }
        let parsed = try ResourceFile.read(original)
        let rewritten = RezWriter.write(parsed)
        // Same header shape as the shipping file: headerLength and entry count.
        XCTAssertEqual(rewritten.prefix(24), original.prefix(24))
        let again = try ResourceFile.read(rewritten)
        XCTAssertEqual(again.totalCount, parsed.totalCount)
        for type in parsed.types {
            for r in parsed.resources(of: type) { XCTAssertEqual(again.resource(type, r.id)?.data, r.data) }
        }
    }

    // MARK: Catalog

    func testInFileDescriptorUsesItsBlob() {
        var c = ResourceCollection()
        c.add(Resource(type: GraphicsEnhancementType.descriptor, id: 2002,
                       data: json(GraphicsEnhancement(kind: .sprite, blob: 30001, scale: 4))))
        c.add(Resource(type: GraphicsEnhancementType.blob, id: 30001, data: png))
        c.add(Resource(type: GraphicsEnhancementType.descriptor, id: 2003,
                       data: json(GraphicsEnhancement(kind: .sprite, blob: 39999))))
        c.add(Resource(type: GraphicsEnhancementType.descriptor, id: 2004, data: Data("not json".utf8)))
        var cat = GraphicsEnhancementCatalog()
        cat.addInFile(from: c)
        XCTAssertEqual(cat[2002]?.source, .blob(png))
        XCTAssertEqual(cat[2002]?.descriptor.sprite, 2002)
        XCTAssertEqual(cat[2002]?.descriptor.effectiveScale, 4)
        XCTAssertEqual(cat[2002]?.source.fileExtension, "png")
        XCTAssertNil(cat[2003])
        XCTAssertNil(cat[2004])
        XCTAssertEqual(cat.problems.count, 2)
    }

    func testSidecarRejectsMissingAndEscapingFiles() throws {
        let p = try pack("Packs/Demo.nsx", [
            GraphicsEnhancement(kind: .sprite, sprite: 1, file: "a.png"),
            GraphicsEnhancement(kind: .sprite, sprite: 2, file: "missing.png"),
            GraphicsEnhancement(kind: .sprite, sprite: 3, file: "../outside.png"),
            GraphicsEnhancement(kind: .sprite, file: "a.png"),
        ], files: ["a.png": png])
        _ = try write(png, "Packs/outside.png")
        var cat = GraphicsEnhancementCatalog()
        cat.addSidecar(p, origin: "Demo")
        XCTAssertNotNil(cat[1])
        XCTAssertNil(cat[2])
        XCTAssertNil(cat[3])
        XCTAssertEqual(cat.problems.count, 3)
    }

    func testDefaults() {
        let model = GraphicsEnhancement(kind: .model)
        XCTAssertTrue(model.hidesClassicOverlays)
        XCTAssertTrue(model.allowsLive)
        let sprite = GraphicsEnhancement(kind: .sprite)
        XCTAssertFalse(sprite.hidesClassicOverlays)
        XCTAssertFalse(sprite.allowsLive)
        XCTAssertEqual(sprite.effectiveScale, 2)
        XCTAssertEqual(sprite.effectiveColumns, 6)
    }

    func testEffectLayersAndEmittersDecode() throws {
        let json = """
        { "kind": "model", "sprite": 1010, "file": "s.usdz",
          "layers": { "engine": ["Nozzle"] },
          "effects": [ { "layer": "engine", "at": [0.1, 0, -0.9], "radius": 0.08, "color": [0.6, 0.8, 1] },
                       { "layer": "lights", "at": [0.6, 0, -0.5] } ] }
        """
        let d = try JSONDecoder().decode(GraphicsEnhancement.self, from: Data(json.utf8))
        XCTAssertEqual(d.nameMatches(.engine), ["nozzle"])                       // override, lowercased
        XCTAssertEqual(d.nameMatches(.lights), ["light", "beacon", "nav_"])      // default
        XCTAssertEqual(d.effects?.count, 2)
        XCTAssertEqual(d.effects?.first?.layer, .engine)
        XCTAssertNil(d.effects?.last?.radius)
        XCTAssertThrowsError(try JSONDecoder().decode(GraphicsEnhancement.self, from: Data(
            #"{ "kind": "model", "effects": [ { "layer": "smoke", "at": [0,0,0] } ] }"#.utf8)))
    }

    /// Owned packs follow their plug-in's switch and load order; standalone
    /// packs apply last; a later layer wins the same sprite id.
    func testCatalogLayering() throws {
        let plugins = root.appendingPathComponent("Plug-ins")
        // Loose plug-in "Alpha.rez" with a sibling "Alpha.nsx".
        let alpha = try write(RezWriter.write(ResourceCollection()), "Plug-ins/Alpha.rez")
        _ = try pack("Plug-ins/Alpha.nsx", [GraphicsEnhancement(kind: .sprite, sprite: 10, file: "a.png"),
                                           GraphicsEnhancement(kind: .sprite, sprite: 11, file: "a.png")],
                     files: ["a.png": png])
        // Folder plug-in "Beta" whose pack overrides sprite 10.
        let beta = try write(RezWriter.write(ResourceCollection()), "Plug-ins/Beta/Beta.rez")
        _ = try pack("Plug-ins/Beta/Beta HD.nsx", [GraphicsEnhancement(kind: .model, sprite: 10, file: "b.usdz")],
                     files: ["b.usdz": Data([0x50, 0x4B, 0x03, 0x04])])
        // Standalone pack overriding sprite 11.
        _ = try pack("Plug-ins/Zeta.nsx", [GraphicsEnhancement(kind: .sprite, sprite: 11, file: "z.png")],
                     files: ["z.png": png])

        let packs = GameLibrary.discoverGraphicsPacks(in: [plugins])
        XCTAssertEqual(packs.map(\.lastPathComponent), ["Alpha.nsx", "Beta HD.nsx", "Zeta.nsx"])

        let bundles = [
            PluginBundle(id: "Alpha.rez", name: "Alpha", fileURLs: [alpha], isEnabled: true),
            PluginBundle(id: "Beta", name: "Beta", fileURLs: [beta], isEnabled: true),
        ]
        let cat = GameLibrary.graphicsCatalog(resources: ResourceCollection(), plugins: bundles, graphicsPacks: packs)
        XCTAssertEqual(cat[10]?.descriptor.kind, .model)        // Beta loads after Alpha
        XCTAssertEqual(cat[10]?.origin, "Beta")
        XCTAssertEqual(cat[11]?.origin, "Zeta.nsx")            // standalone applies last

        var betaOff = bundles; betaOff[1].isEnabled = false
        let cat2 = GameLibrary.graphicsCatalog(resources: ResourceCollection(), plugins: betaOff, graphicsPacks: packs)
        XCTAssertEqual(cat2[10]?.origin, "Alpha.rez")
        XCTAssertEqual(cat2[10]?.descriptor.kind, .sprite)
    }

    /// The layouts a plug-in author or the plug-in manager produce: a pack in
    /// a subfolder of its plug-in (it follows the plug-in's switch), a pack
    /// inside a download's wrapper folder, and a graphics-only plug-in (a
    /// standalone pack). Folders inside a pack are never searched.
    func testPackPlacementsAndOwnership() throws {
        let plugins = root.appendingPathComponent("Plug-ins")
        let gamma = try write(RezWriter.write(ResourceCollection()), "Plug-ins/Gamma/Gamma.rez")
        _ = try pack("Plug-ins/Gamma/Graphics/Gamma HD.nsx", [GraphicsEnhancement(kind: .sprite, sprite: 20, file: "g.png")],
                     files: ["g.png": png])
        // The plug-in manager unpacks a zip into <id>/, keeping its wrapper folder.
        let delta = try write(RezWriter.write(ResourceCollection()), "Plug-ins/delta-id/Delta/Delta.rez")
        _ = try pack("Plug-ins/delta-id/Delta/Delta.nsx", [GraphicsEnhancement(kind: .sprite, sprite: 21, file: "d.png")],
                     files: ["d.png": png])
        _ = try pack("Plug-ins/reimagined-id/Nova Reimagined/Nova Reimagined.nsx",
                     [GraphicsEnhancement(kind: .sprite, sprite: 22, file: "r.png")], files: ["r.png": png])
        // A folder that happens to end in .nsx inside a pack is pack content, not a pack.
        _ = try pack("Plug-ins/reimagined-id/Nova Reimagined/Nova Reimagined.nsx/extra/Inner.nsx",
                     [GraphicsEnhancement(kind: .sprite, sprite: 23, file: "i.png")], files: ["i.png": png])

        let packs = GameLibrary.discoverGraphicsPacks(in: [plugins])
        XCTAssertEqual(Set(packs.map(\.lastPathComponent)), ["Gamma HD.nsx", "Delta.nsx", "Nova Reimagined.nsx"])

        let bundles = [
            PluginBundle(id: "Gamma", name: "Gamma", fileURLs: [gamma], isEnabled: true),
            PluginBundle(id: "delta-id", name: "Delta", fileURLs: [delta], isEnabled: true),
        ]
        let cat = GameLibrary.graphicsCatalog(resources: ResourceCollection(), plugins: bundles, graphicsPacks: packs)
        XCTAssertEqual(cat[20]?.origin, "Gamma")
        XCTAssertEqual(cat[21]?.origin, "delta-id")
        XCTAssertEqual(cat[22]?.origin, "Nova Reimagined.nsx")   // graphics-only: standalone
        XCTAssertNil(cat[23])

        var off = bundles; off[0].isEnabled = false
        let cat2 = GameLibrary.graphicsCatalog(resources: ResourceCollection(), plugins: off, graphicsPacks: packs)
        XCTAssertNil(cat2[20], "a disabled plug-in's pack must not apply, wherever it sits in the folder")
        XCTAssertEqual(cat2[21]?.origin, "delta-id")
    }

    /// A graphics-only folder (installed or imported) is a plug-in like any
    /// other: discovered, listed as HD graphics, and its pack follows its switch.
    func testGraphicsOnlyPluginIsListedAndSwitched() throws {
        let plugins = root.appendingPathComponent("Plug-ins")
        _ = try write(RezWriter.write(ResourceCollection()), "Plug-ins/Gamma/Gamma.rez")
        _ = try pack("Plug-ins/reimagined-id/Nova Reimagined/Nova Reimagined.nsx",
                     [GraphicsEnhancement(kind: .sprite, sprite: 22, file: "r.png")], files: ["r.png": png])

        var bundles = GameLibrary.discoverPlugins(in: plugins)
        let hd = try XCTUnwrap(bundles.first { $0.id == "reimagined-id" })
        XCTAssertEqual(hd.kind, .graphics)
        XCTAssertEqual(hd.name, "Nova Reimagined")
        XCTAssertTrue(hd.fileURLs.isEmpty)
        XCTAssertEqual(bundles.count, 2)

        let packs = GameLibrary.discoverGraphicsPacks(in: [plugins])
        XCTAssertNil(GameLibrary.graphicsCatalog(resources: ResourceCollection(), plugins: bundles, graphicsPacks: packs)[22],
                     "switched off, like every plug-in starts")
        for i in bundles.indices { bundles[i].isEnabled = true }
        let cat = GameLibrary.graphicsCatalog(resources: ResourceCollection(), plugins: bundles, graphicsPacks: packs)
        XCTAssertEqual(cat[22]?.origin, "reimagined-id")
        // Loading game data with it on is harmless: it has no resource files.
        XCTAssertNoThrow(try GameLibrary.merge(baseFiles: [], plugins: bundles))
    }

    /// An HD-only pack applies under a total conversion only when that conversion
    /// lists it as an add-on. A global pack stays off, because its sprite ids
    /// would paint the wrong art.
    func testGraphicsPackAppliesUnderTotalConversionOnlyAsAddOn() throws {
        _ = try write(RezWriter.write(ResourceCollection()), "Plug-ins/Scenario/Nova Files/base.rez")
        _ = try pack("Plug-ins/hd-pack/Art/Art.nsx",
                     [GraphicsEnhancement(kind: .sprite, sprite: 22, file: "r.png")], files: ["r.png": png])
        _ = try pack("Plug-ins/other-pack/Art/Art.nsx",
                     [GraphicsEnhancement(kind: .sprite, sprite: 23, file: "o.png")], files: ["o.png": png])

        var bundles = GameLibrary.discoverPlugins(in: root.appendingPathComponent("Plug-ins"))
        for i in bundles.indices { bundles[i].isEnabled = true }
        let packs = GameLibrary.discoverGraphicsPacks(in: [root.appendingPathComponent("Plug-ins")])
        let off = GameLibrary.graphicsCatalog(resources: ResourceCollection(), plugins: bundles, graphicsPacks: packs)
        XCTAssertNil(off[22], "a global HD pack does not apply under a total conversion")
        XCTAssertNil(off[23])

        guard let tc = bundles.firstIndex(where: \.isTotalConversion) else {
            XCTFail("scenario was not discovered as a total conversion")
            return
        }
        bundles[tc].addOnIDs = ["hd-pack"]
        let on = GameLibrary.graphicsCatalog(resources: ResourceCollection(), plugins: bundles, graphicsPacks: packs)
        XCTAssertEqual(on[22]?.origin, "hd-pack")
        XCTAssertNil(on[23], "a pack that was not added to the conversion stays off")
    }

    /// A mod author repacks an existing plug-in with HD art inside it: the
    /// original resources are untouched, the catalog reads the embedded art
    /// through the normal in-file path, a shared file is stored once, and
    /// `extract` gives back an editable pack.
    func testEmbedPackIntoPluginAndBack() throws {
        var plugin = ResourceCollection()
        plugin.add(Resource(type: NovaType.ship, id: 128, name: "Arpia hull", data: Data(repeating: 7, count: 32)))
        let usdz = Data([0x50, 0x4B, 0x03, 0x04, 9, 9])
        let packURL = try pack("Arpia HD.nsx", [
            GraphicsEnhancement(kind: .model, sprite: 1000, file: "hull.usdz"),
            GraphicsEnhancement(kind: .model, sprite: 1002, file: "hull.usdz"),
            GraphicsEnhancement(kind: .sprite, sprite: 2002, file: "planet@4x.png", scale: 4),
        ], files: ["hull.usdz": usdz, "planet@4x.png": png])

        let merged = try GraphicsPackEmbedding.embed(pack: packURL, into: plugin)
        XCTAssertEqual(merged.resource(NovaType.ship, 128)?.data, Data(repeating: 7, count: 32))
        XCTAssertEqual(merged.resources(of: GraphicsEnhancementType.descriptor).count, 3)
        XCTAssertEqual(merged.resources(of: GraphicsEnhancementType.blob).count, 2, "shared file stored once")

        // Through a real .rez round trip, then the catalog's in-file reader.
        let reread = try ResourceFile.read(RezWriter.write(merged))
        var cat = GraphicsEnhancementCatalog()
        cat.addInFile(from: reread)
        XCTAssertEqual(cat[1000]?.descriptor.kind, .model)
        XCTAssertEqual(cat[2002]?.descriptor.scale, 4)
        XCTAssertTrue(cat.problems.isEmpty, "\(cat.problems)")

        // Embedding again replaces rather than duplicates.
        let again = try GraphicsPackEmbedding.embed(pack: packURL, into: reread)
        XCTAssertEqual(again.resources(of: GraphicsEnhancementType.descriptor).count, 3)
        XCTAssertEqual(again.resources(of: GraphicsEnhancementType.blob).count, 2)

        let out = root.appendingPathComponent("Extracted.nsx")
        XCTAssertEqual(try GraphicsPackEmbedding.extract(from: reread, to: out), 3)
        var cat2 = GraphicsEnhancementCatalog()
        cat2.addSidecar(out, origin: "x")
        XCTAssertEqual(cat2[1002]?.descriptor.kind, .model)
        XCTAssertTrue(cat2.problems.isEmpty, "\(cat2.problems)")
    }

    func testEmbedRejectsFormatsThatCantLiveInFile() throws {
        let packURL = try pack("Bad.nsx", [GraphicsEnhancement(kind: .model, sprite: 1000, file: "hull.glb")],
                               files: ["hull.glb": Data([0x67, 0x6C, 0x54, 0x46])])
        XCTAssertThrowsError(try GraphicsPackEmbedding.embed(pack: packURL, into: ResourceCollection()))
    }

    /// The original never descends into folders and only loads resource
    /// files, so a `.nsx` pack never shows up as (or inside) a plug-in.
    func testPacksAreNotPlugins() throws {
        _ = try write(RezWriter.write(ResourceCollection()), "Plug-ins/Alpha.rez")
        _ = try pack("Plug-ins/Alpha.nsx", [GraphicsEnhancement(kind: .sprite, sprite: 10, file: "a.png")],
                     files: ["a.png": png])
        let found = GameLibrary.discoverPlugins(in: root.appendingPathComponent("Plug-ins"))
        XCTAssertEqual(found.map(\.id), ["Alpha.rez"])
    }

    func testSpriteLoaderTagsSourceID() throws {
        var c = ResourceCollection()
        // 1×1, 1-frame, 16-bit rlëD: header, line start, one pixel, EOF.
        var rle = Data()
        func be16(_ v: Int) { rle.append(UInt8((v >> 8) & 0xFF)); rle.append(UInt8(v & 0xFF)) }
        be16(1); be16(1); be16(16); be16(0); be16(1); rle.append(contentsOf: [UInt8](repeating: 0, count: 6))
        rle.append(contentsOf: [0x01, 0, 0, 4, 0x02, 0, 0, 2, 0x7F, 0xFF, 0, 0, 0x00, 0, 0, 0])
        c.add(Resource(type: NovaType.rleD, id: 4242, data: rle))
        let game = NovaGame(c)
        let sheet = try XCTUnwrap(game.spriteSheet(spriteID: 4242, maskID: 0, frameWidth: 0, frameHeight: 0, frameCount: 0))
        XCTAssertEqual(sheet.sourceSpriteID, 4242)
    }
}

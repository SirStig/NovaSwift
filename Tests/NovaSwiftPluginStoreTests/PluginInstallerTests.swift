import XCTest
@testable import NovaSwiftPluginStore

final class PluginInstallerTests: XCTestCase {
    private func makeFixtureZip() throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let inner = tmp.appendingPathComponent("SomeOtherName/Nova Files", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data("fake resource bytes".utf8).write(to: inner.appendingPathComponent("Data.rez"))

        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-qr", zipURL.path, "SomeOtherName"]
        process.currentDirectoryURL = tmp
        try process.run()
        process.waitUntilExit()
        return zipURL
    }

    func testInstallExtractsUnderCatalogID() throws {
        let zipURL = try makeFixtureZip()
        let destRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destRoot) }

        let installedDir = try PluginInstaller.install(archiveAt: zipURL, id: "shields", into: destRoot)

        XCTAssertEqual(installedDir, destRoot.appendingPathComponent("shields", isDirectory: true))
        XCTAssertTrue(PluginInstaller.isInstalled(id: "shields", in: destRoot))
        let nested = installedDir.appendingPathComponent("SomeOtherName/Nova Files/Data.rez")
        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path))
    }

    func testDeleteRefusesPrebundled() throws {
        let destRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try PluginInstaller.delete(id: "anything", from: destRoot, prebundled: true))
    }

    func testDeleteRemovesInstalled() throws {
        let zipURL = try makeFixtureZip()
        let destRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destRoot) }

        _ = try PluginInstaller.install(archiveAt: zipURL, id: "shields", into: destRoot)
        try PluginInstaller.delete(id: "shields", from: destRoot, prebundled: false)
        XCTAssertFalse(PluginInstaller.isInstalled(id: "shields", in: destRoot))
    }

    // MARK: Hostile archives (zip-slip, symlinks, bombs)

    private func pythonZip(_ body: String) throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-I", "-c", "import zipfile,sys\nz=zipfile.ZipFile(sys.argv[1],'w')\n" + body + "\nz.close()", out.path]
        try p.run(); p.waitUntilExit()
        return out
    }

    func testZipSlipPathIsRefusedAndNothingEscapes() throws {
        let zip = try pythonZip("z.writestr('../escaped.rez', b'x'*2000)\nz.writestr('ok.rez', b'y'*2000)")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertThrowsError(try PluginInstaller.install(archiveAt: zip, id: "evil", into: root)) { e in
            guard case PluginInstallError.unsafeArchive = e else { return XCTFail("\(e)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("escaped.rez").path))
        XCTAssertFalse(PluginInstaller.isInstalled(id: "evil", in: root))
    }

    func testAbsolutePathsAndSymlinksAreRefused() throws {
        let abs = try pythonZip("z.writestr('/tmp/abs.rez', b'x')")
        XCTAssertThrowsError(try PluginInstaller.validateZip(at: abs))
        let link = try pythonZip("i=zipfile.ZipInfo('link.rez'); i.create_system=3; i.external_attr=(0o120777<<16); z.writestr(i,'/etc/passwd')")
        XCTAssertThrowsError(try PluginInstaller.validateZip(at: link))
    }

    func testTooManyEntriesAreRefused() throws {
        let many = try pythonZip("for i in range(\(PluginInstaller.maxZipEntries + 5)): z.writestr('f%d.rez' % i, b'')")
        XCTAssertThrowsError(try PluginInstaller.validateZip(at: many))
    }

    /// Rewrites every header copy of an entry's uncompressed size.
    private func lie(_ zip: URL, real: Int, claimed: Int) throws {
        func le(_ v: Int) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * $0) & 255) } }
        var b = [UInt8](try Data(contentsOf: zip))
        let from = le(real), to = le(claimed)
        for i in 0..<(b.count - 4) where Array(b[i..<i + 4]) == from { b.replaceSubrange(i..<i + 4, with: to) }
        try Data(b).write(to: zip)
    }

    func testZipThatLiesAboutItsSizeIsRefusedAndTheInstalledCopySurvives() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let good = try pythonZip("z.writestr('Good.rez', b'g'*2000)")
        let dir = try PluginInstaller.install(archiveAt: good, id: "p", into: root)

        let bomb = try pythonZip("z.writestr('Bomb.rez', b'x'*5000000, zipfile.ZIP_DEFLATED)")
        try lie(bomb, real: 5_000_000, claimed: 100)
        XCTAssertNoThrow(try PluginInstaller.validateZip(at: bomb), "the header alone looks harmless")
        XCTAssertThrowsError(try PluginInstaller.install(archiveAt: bomb, id: "p", into: root)) { e in
            guard case PluginInstallError.unsafeArchive = e else { return XCTFail("\(e)") }
        }
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("Good.rez")).count, 2000)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["p"], "no staging folder left")
    }

    func testUnzipKeepsFoldersContentsAndDates() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let zip = try pythonZip("z.writestr(zipfile.ZipInfo('Pack/Nova Files/a.rez',(2004,5,6,7,8,0)), bytes(range(256))*20)\nz.writestr('Pack/Empty/', b'')")
        let dir = try PluginInstaller.install(archiveAt: zip, id: "p", into: root)
        let file = dir.appendingPathComponent("Pack/Nova Files/a.rez")
        XCTAssertEqual(try Data(contentsOf: file).count, 5120)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Pack/Empty").path))
        let date = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        XCTAssertLessThan(try XCTUnwrap(date), Date(timeIntervalSince1970: 1_100_000_000))
    }

    func testNormalZipPassesValidation() throws {
        let ok = try pythonZip("z.writestr('Folder/a.rez', b'x'*100)")
        XCTAssertNoThrow(try PluginInstaller.validateZip(at: ok))
    }

    func testUnsafeIDsAreRefusedAndNothingOutsideTheRootIsTouched() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let destRoot = parent.appendingPathComponent("plugins", isDirectory: true)
        let victim = parent.appendingPathComponent("victim", isDirectory: true)
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        var unsafe = ["", ".", "..", "../victim", "a/b", "a\\b", "bad\nname"]
        #if os(Windows)
        unsafe.append("C:x")   // drive-relative path; harmless (and allowed) on POSIX
        #endif
        for id in unsafe {
            XCTAssertFalse(PluginInstaller.isSafeID(id), id)
            let zipURL = try makeFixtureZip()
            XCTAssertThrowsError(try PluginInstaller.install(archiveAt: zipURL, id: id, into: destRoot), id)
            XCTAssertThrowsError(try PluginInstaller.delete(id: id, from: destRoot, prebundled: false), id)
            XCTAssertFalse(PluginInstaller.isInstalled(id: id, in: destRoot), id)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: victim.path))
        for id in ["shields", "arpia2", "EV Classic for Nova", "rev.v2"] { XCTAssertTrue(PluginInstaller.isSafeID(id), id) }
        #if !os(Windows)
        XCTAssertTrue(PluginInstaller.isSafeID("Kirk: Part 2"), "a Finder name with \"/\" is stored with \":\"")
        #endif
    }
}

#if canImport(MultipeerConnectivity)
import XCTest
@testable import NovaSwiftNet

/// Smoke tests only; live behaviour needs two devices.
final class MultipeerTransportTests: XCTestCase {

    func testConstructsAndConformsToTransport() {
        let t: Transport = MultipeerTransport(playerID: "device-A",
                                              mode: .host(lobbyName: "Test", hostName: "Ari"))
        XCTAssertEqual(t.localPeerID, "device-A")
        XCTAssertTrue(t.connectedPeers.isEmpty)
    }

    func testSendAndBroadcastAreNoOpsWithoutPeers() {
        let t = MultipeerTransport(playerID: "device-A", mode: .join(hostID: "device-B"))
        t.send(Data("x".utf8), to: "nobody", channel: .reliable)
        t.broadcast(Data("y".utf8), channel: .unreliable)
        XCTAssertTrue(t.connectedPeers.isEmpty)
    }

    func testDrivesANetSession() {
        let t = MultipeerTransport(playerID: "device-A",
                                   mode: .host(lobbyName: "Test", hostName: "Ari"))
        let session = NetSession(transport: t)
        session.updateLocalPresence(name: "Ari", systemID: 100)
        XCTAssertEqual(session.presence["device-A"]?.currentSystemID, 100)
    }

    func testLobbyBrowserConstructs() {
        let browser = MultipeerLobbyBrowser(playerID: "device-A")
        XCTAssertTrue(browser.lobbies.isEmpty)
    }
}
#endif

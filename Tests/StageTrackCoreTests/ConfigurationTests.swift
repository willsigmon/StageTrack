import Foundation
import XCTest
@testable import StageTrackCore

final class ConfigurationTests: XCTestCase {
    func testCGIPathsAndBounds() throws {
        let base = "http://10.1.2.3/cgi-bin/"
        XCTAssertEqual(try CGICommand.home.url(host: "10.1.2.3").absoluteString, base + "ptzctrl.cgi?ptzcmd&home")
        XCTAssertEqual(try CGICommand.store(0).url(host: "10.1.2.3").absoluteString, base + "ptzctrl.cgi?ptzcmd&posset&0")
        XCTAssertEqual(try CGICommand.recall(89).url(host: "10.1.2.3").absoluteString, base + "ptzctrl.cgi?ptzcmd&poscall&89")
        XCTAssertEqual(try CGICommand.stop.url(host: "10.1.2.3").absoluteString, base + "ptzctrl.cgi?ptzcmd&ptzstop&1&1")
        XCTAssertEqual(try CGICommand.stopZoom.url(host: "10.1.2.3").absoluteString, base + "ptzctrl.cgi?ptzcmd&zoomstop&1")
        XCTAssertEqual(try CGICommand.deviceInfo.url(host: "10.1.2.3").absoluteString, base + "param.cgi?get_device_conf")
        XCTAssertEqual(try CGICommand.home.url(host: "cam.local", port: 8080).port, 8080)
        XCTAssertThrowsError(try CGICommand.store(90).url(host: "10.1.2.3"))
        XCTAssertThrowsError(try CGICommand.recall(-1).url(host: "10.1.2.3"))
        XCTAssertThrowsError(try CGICommand.home.url(host: "cam.local", port: 65536))
    }

    func testHTTPClientProbeAndHTTPFailure() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeCameraHTTP.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CameraCGI(host: "camera.local", session: session)
        let details = try await client.deviceInfo()
        XCTAssertEqual(details, "Move · PTZ · 42")
        do {
            try await client.perform(.home)
            XCTFail("HTTP failure must propagate")
        } catch {
            XCTAssertEqual(error as? CameraError, .http(403))
        }
    }

    func testCameraProfilesPortsPathsAndCustomStream() throws {
        var config = CameraConfiguration()
        config.host = "10.0.0.15"
        XCTAssertEqual(config.port, 1259)
        XCTAssertTrue(config.udpHeader)
        XCTAssertEqual(try config.streamURL().absoluteString, "rtsp://10.0.0.15:554/2")
        config.select(.tcp)
        XCTAssertEqual(config.port, 5678)
        config.select(.ptzOpticsG3Move)
        config.stream = .main
        XCTAssertEqual(try config.streamURL().absoluteString, "rtsp://10.0.0.15:554/1")
        config.rtspPort = 8554
        XCTAssertEqual(try config.streamURL().port, 8554)
        config.host = "::1"
        XCTAssertEqual(try config.streamURL().absoluteString, "rtsp://[::1]:8554/1")
        config.stream = .custom
        config.customURL = "rtsp://cam.local:8554/stream2"
        XCTAssertEqual(try config.streamURL().absoluteString, config.customURL)
        XCTAssertEqual(config.persistable.customURL, config.customURL)
        config.customURL = "rtsp://cam.local/v?session=example"
        XCTAssertEqual(config.persistable.customURL, "")
        config.customURL = "rtsp://name:secret@cam.local/1"
        XCTAssertThrowsError(try config.streamURL())
        XCTAssertEqual(config.persistable.customURL, "")
        config.customURL = "file:///private/example"
        XCTAssertThrowsError(try config.streamURL())
    }

    func testAuthenticationEscapedAndKeptOutOfArgumentsAndStorage() throws {
        var config = CameraConfiguration()
        config.host = "camera.local"
        let login = StreamLogin(username: "a@b", password: "p:x@/% ' #")
        let url = try config.streamURL(login: login)
        XCTAssertEqual(url.absoluteString, "rtsp://a%40b:p%3Ax%40%2F%25%20%27%20%23@camera.local:554/2")
        XCTAssertFalse(FFmpeg.arguments.joined().contains("camera.local"))
        XCTAssertFalse(FFmpeg.arguments.joined().contains("a%40b"))
        XCTAssertTrue(String(decoding: try FFmpeg.input(url), as: UTF8.self).contains(url.absoluteString))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(config), as: UTF8.self).contains("a%40b"))
        XCTAssertThrowsError(try config.streamURL(login: StreamLogin(password: "no-user")))
        XCTAssertThrowsError(try FFmpeg.input(URL(fileURLWithPath: "/")))
    }

    func testGenerationSwitchPreservesCustomPorts() {
        var custom = CameraConfiguration()
        custom.port = 52381
        custom.rtspPort = 8554
        custom.select(.ptzOpticsG2)
        XCTAssertEqual(custom.generation, .ptzOpticsG2)
        XCTAssertEqual(custom.port, 52381)
        XCTAssertEqual(custom.rtspPort, 8554)
        custom.select(.ptzOpticsG3Move)
        XCTAssertEqual(custom.port, 52381)
        XCTAssertEqual(custom.rtspPort, 8554)
        custom.select(.autoGeneric)
        XCTAssertEqual(custom.port, 52381)
        XCTAssertEqual(custom.rtspPort, 8554)

        var mixed = CameraConfiguration()
        mixed.rtspPort = 8554
        mixed.select(.ptzOpticsG2)
        XCTAssertEqual(mixed.port, CameraGeneration.ptzOpticsG2.defaults.udpPort)
        XCTAssertEqual(mixed.rtspPort, 8554)

        var tcp = CameraConfiguration()
        tcp.select(.tcp)
        tcp.port = 6000
        tcp.select(.ptzOpticsG3Move)
        XCTAssertEqual(tcp.transport, .tcp)
        XCTAssertEqual(tcp.port, 6000)
        XCTAssertEqual(tcp.rtspPort, CameraGeneration.ptzOpticsG3Move.defaults.rtspPort)

        var transport = CameraConfiguration()
        transport.port = 52381
        transport.select(.tcp)
        XCTAssertEqual(transport.port, CameraGeneration.autoGeneric.defaults.tcpPort)
        transport.select(.udp)
        XCTAssertEqual(transport.port, CameraGeneration.autoGeneric.defaults.udpPort)
    }

    func testRejectsInvalidHostsAndPorts() {
        for value in ["", "10.0.0.256", "camera:500", "rtsp://example", "a/b", " cam.local", "x@y", "x?y", "z\nq"] {
            XCTAssertFalse(CameraConfiguration.validHost(value), value)
        }
        var config = CameraConfiguration()
        config.host = "cam.local"
        config.port = 0
        XCTAssertThrowsError(try config.validateControl())
    }

    func testSettingsAtomicRoundTripAndSanitization() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appending(path: ".build/settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: directory.appending(path: "settings.json"))
        XCTAssertEqual(try store.load(), AppSettings())
        var s = AppSettings()
        s.camera.host = "192.168.0.30"
        s.camera.select(.ptzOpticsG2)
        s.camera.select(.tcp)
        s.camera.port = 5679
        s.tracking.lostHold = 4.5
        s.tracking.maxPan = 15
        s.zone.left = 0.19
        s.overlays.target = false
        s.presetLabels[5] = "Keyboard"
        try store.save(s)
        XCTAssertEqual(try store.load(), s)
        s.camera.customURL = "rtsp://u:private@camera.local/"
        s.tracking.maxPan = 200
        s.zone.left = 1.2
        s.presetLabels = ["Custom"]
        try store.save(s)
        let safe = try store.load()
        XCTAssertEqual(safe.tracking.maxPan, 24)
        XCTAssertLessThan(safe.zone.left, safe.zone.right)
        XCTAssertEqual(safe.presetLabels.count, 9)
        XCTAssertFalse(try String(contentsOf: store.url, encoding: .utf8).contains("private"))
        try Data("invalid".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.load())
    }
}

private final class FakeCameraHTTP: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let status = url.query == "get_device_conf" ? 200 : 403
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let json = #"{"status":200,"data":{"devname":"Move","device_model":"PTZ","versioninfo":"42"}}"#
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

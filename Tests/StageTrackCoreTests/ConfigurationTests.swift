import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import StageTrackCore

final class ConfigurationTests: XCTestCase {
    func testCustomEndpointCannotSilentlyUseAnInvalidHostPortOrOversizedStream() throws {
        var camera = CameraConfiguration()
        camera.stream = .custom
        let base = "rtsp://127.0.0.1"
        let huge = String(repeating: "x", count: 10_000)
        let invalid = [
            base + ":/1", base + ":999999999999999999999/1", base + ":65536/1", base + ":0/1",
            "rtsp://127.0.0.999/main", "rtsp://x%2Fy/main", base + "/a\u{0}b", base + "/" + huge
        ]
        for (index, text) in invalid.enumerated() {
            camera.customURL = text
            XCTAssertThrowsError(try camera.streamURL(), "Malformed endpoint \(index)")
            XCTAssertTrue(camera.persistable.customURL.isEmpty, "Invalid endpoint \(index) should not persist")
        }
        for text in ["rtsp://[::1]:554/main", "rtsp://[::1]/main", base + ":65535/live"] {
            camera.customURL = text
            XCTAssertEqual(try camera.streamURL().absoluteString, text)
            XCTAssertEqual(camera.persistable.customURL, text)
        }
        XCTAssertThrowsError(try camera.streamURL(login: .init(username: "local", password: huge)))
    }

    func testImportedInvalidFallbackCannotTurnIntoAPermissionForAnotherShot() {
        for slot in [Int.min, -1, 90, 95, 99, 255, .max] {
            var imported = AppSettings()
            imported.tracking.fallbackEnabled = true
            imported.tracking.fallbackPreset = slot
            let checked = imported.validated
            XCTAssertFalse(checked.tracking.fallbackEnabled, "Unsafe slot \(slot)")
            XCTAssertNoThrow(try CameraCommand.preset(.recall, checked.tracking.fallbackPreset)
                .prepared(for: checked.camera))
        }
        var verified = AppSettings()
        verified.tracking.fallbackEnabled = true
        verified.tracking.fallbackPreset = 254
        XCTAssertTrue(verified.validated.tracking.fallbackEnabled)
    }

    func testPastedPortCannotSilentlySelectADifferentEndpoint() {
        for text in ["", "0", "-80", " 80", "5a678", "１２", "📹1", "12\n59", "65536", "123456",
                     String(repeating: "8", count: 100_000)] {
            XCTAssertEqual(CameraConfiguration.parsePort(text), 0)
        }
        for port in [1, 80, 554, 1259, 5678, 65535] {
            XCTAssertEqual(CameraConfiguration.parsePort(String(port)), port)
        }
        var camera = CameraConfiguration()
        XCTAssertNotNil(camera.controlProblem)
        camera.host = "127.0.0.1"
        XCTAssertNil(camera.controlProblem)
        var other = camera
        other.viscaAddress = 2
        XCTAssertFalse(camera.matchesControl(other))
        other = camera
        other.port = 0
        XCTAssertTrue(other.controlProblem?.contains("VISCA port") == true)
        XCTAssertFalse(camera.matchesControl(other))
        camera.httpPort = .max
        XCTAssertTrue(camera.controlProblem?.contains("HTTP port") == true)
    }

    func testImportedPresetNamesAreSingleLineGraphemeBoundedAndNeverBlank() {
        var input = AppSettings()
        let emoji = "👩🏽‍🎤"
        input.presetLabels = [" \t\n ", " Left\nmid\t#1 ", String(repeating: emoji, count: 50_000)]
        let labels = input.validated.presetLabels
        XCTAssertEqual(labels.count, 9)
        XCTAssertEqual(labels[0], "Preset 1")
        XCTAssertEqual(labels[1], "Left mid #1")
        XCTAssertEqual(labels[2], String(repeating: emoji, count: 24))
        XCTAssertEqual(labels[8], "Preset 9")
    }

    func testProbeDoesNotDescribeAnAckOrRejectionAsAPosition() {
        let camera = CameraConfiguration()
        let ack = CameraProbe.describe(.reply(.acknowledgement(socket: 1)), configuration: camera)
        XCTAssertTrue(ack.localizedCaseInsensitiveContains("no position"))
        let denied = CameraProbe.describe(.reply(.error(socket: 0, code: 0x41)), configuration: camera)
        XCTAssertTrue(denied.localizedCaseInsensitiveContains("rejected"))
        XCTAssertFalse(denied.contains("answered"))
    }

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
        XCTAssertEqual(config.generation, .pt12xSdiWhG2)
        XCTAssertEqual(config.transport, .tcp)
        XCTAssertEqual(config.port, 5678)
        XCTAssertFalse(config.udpHeader)
        XCTAssertEqual(config.viscaAddress, 1)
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

    func testAuthenticationEscapedAndKeptOutOfStorage() throws {
        var config = CameraConfiguration()
        config.host = "camera.local"
        let login = StreamLogin(username: "a@b", password: "p:x@/% ' #")
        let url = try config.streamURL(login: login)
        XCTAssertEqual(url.absoluteString, "rtsp://a%40b:p%3Ax%40%2F%25%20%27%20%23@camera.local:554/2")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(config), as: UTF8.self).contains("a%40b"))
        XCTAssertThrowsError(try config.streamURL(login: StreamLogin(password: "no-user")))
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
        // Network.framework expands shorthand such as "192.168.1" to 192.168.0.1.
        for value in ["1", "192.168", "192.168.1", "3232235777", "192.168.1.", "192..1.1", "1.2.3.4.5"] {
            XCTAssertFalse(CameraConfiguration.validHost(value), value)
        }
        for value in ["192.168.1.100", "0.0.0.0", "255.255.255.255", "::1", "fe80::1", "cam1.local"] {
            XCTAssertTrue(CameraConfiguration.validHost(value), value)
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
        XCTAssertEqual(StageZone(left: 0.19, right: 0.88, top: 0.06, bottom: 0.76).sanitized.right, 0.88)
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

    func testPT12XProfileIsTheFreshInstallDefault() {
        let fresh = AppSettings()
        let profile = CameraGeneration.pt12xSdiWhG2.defaults
        XCTAssertEqual(fresh.camera.generation, .pt12xSdiWhG2)
        XCTAssertEqual(fresh.camera.transport, .tcp)
        XCTAssertEqual(fresh.camera.port, profile.tcpPort)
        XCTAssertEqual(fresh.camera.port, 5678)
        XCTAssertEqual(profile.udpPort, 1259)
        XCTAssertEqual(profile.rtspPort, 554)
        XCTAssertEqual(profile.mainPath, "/1")
        XCTAssertEqual(profile.subPath, "/2")
        XCTAssertFalse(fresh.camera.udpHeader)
        XCTAssertFalse(profile.udpHeader)
        XCTAssertEqual(profile.preferredTransport, .tcp)
        XCTAssertEqual(profile.maxPreset, 254)
        XCTAssertEqual(fresh.camera.viscaAddress, 1)
        XCTAssertFalse(fresh.camera.invertPanTilt)
        XCTAssertEqual(fresh.camera.stream, .sub)
        XCTAssertEqual(fresh.tracking, profile.recommendedTracking)
        XCTAssertEqual(fresh.tracking, .pt12xStageWalk)
        XCTAssertEqual(fresh.tracking.framing, .head)
        XCTAssertEqual(fresh.camera.presetSpeed, 7)
        XCTAssertTrue(fresh.camera.motionSync)
        XCTAssertTrue(fresh.camera.keepAutofocus)
        XCTAssertTrue(fresh.camera.generation.usesG2PresetMotion)
        XCTAssertEqual(fresh.zone, .pt12xStage)
        XCTAssertFalse(fresh.tracking.fallbackEnabled)
        XCTAssertEqual(fresh.tracking.fallbackPreset, 1)
        XCTAssertGreaterThan(fresh.tracking.deadzoneX, 0.14)
        XCTAssertLessThan(fresh.tracking.maxPan, 12)
        XCTAssertEqual(CameraGeneration.autoGeneric.defaults.maxPreset, 89)
        XCTAssertEqual(CameraGeneration.ptzOpticsG2.defaults.maxPreset, 89)
        XCTAssertEqual(CameraGeneration.ptzOpticsG3Move.defaults.maxPreset, 89)
        XCTAssertEqual(CameraGeneration.ptzOpticsG3Move.defaults.onePush, .snap)
        XCTAssertTrue(CameraGeneration.ptzOpticsG2.defaults.udpHeader)
        XCTAssertEqual(CameraGeneration.ptzOpticsG2.defaults.preferredTransport, .udp)
        XCTAssertGreaterThan(profile.brakeFraction, CameraGeneration.autoGeneric.defaults.brakeFraction)
        XCTAssertGreaterThan(profile.speedExponent, CameraGeneration.ptzOpticsG2.defaults.speedExponent)
    }

    func testLegacySettingsKeepTheirProfileAndGainPT12XFields() throws {
        let legacy = """
        {"camera":{"customURL":"","generation":"autoGeneric","host":"192.168.1.50","httpPort":80,"port":1259,"rtspPort":554,"stream":"sub","transport":"udp","udpHeader":true,"useCGIForPresets":false},"overlays":{"deadzone":true,"people":true,"target":true,"telemetry":true,"zone":true},"presetLabels":["Wide","Center","Left","Right","Close","Left mid","Right mid","High","Low"],"tracking":{"commandHz":18,"deadzoneX":0.14,"deadzoneY":0.12,"fallbackEnabled":false,"fallbackPreset":1,"headroom":0.06,"lostHold":2.5,"maxPan":12,"maxTilt":8,"sensitivity":1,"smoothing":0.76,"upperBodyOnly":true},"zone":{"bottom":0.88,"left":0.075,"right":0.925,"top":0.1}}
        """
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appending(path: ".build/settings-legacy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = SettingsStore(url: directory.appending(path: "settings.json"))
        try Data(legacy.utf8).write(to: store.url)
        let loaded = try store.load()
        XCTAssertEqual(loaded.camera.generation, .autoGeneric)
        XCTAssertEqual(loaded.camera.transport, .udp)
        XCTAssertEqual(loaded.camera.port, 1259)
        XCTAssertTrue(loaded.camera.udpHeader)
        XCTAssertEqual(loaded.camera.host, "192.168.1.50")
        XCTAssertEqual(loaded.camera.viscaAddress, 1)
        XCTAssertFalse(loaded.camera.invertPanTilt)
        XCTAssertEqual(loaded.tracking.maxPan, 12)
        XCTAssertEqual(loaded.tracking.deadzoneX, 0.14, accuracy: 0.0001)
        XCTAssertEqual(loaded.tracking.lostHold, 2.5, accuracy: 0.0001)
        XCTAssertEqual(loaded.tracking.framing, .head)
        XCTAssertFalse(loaded.camera.keepAutofocus)
        XCTAssertFalse(loaded.camera.motionSync)
        XCTAssertEqual(loaded.camera.presetSpeed, 7)
        XCTAssertNotEqual(loaded.tracking, .pt12xStageWalk)
        XCTAssertEqual(loaded.zone.left, 0.075, accuracy: 0.0001)
        XCTAssertEqual(loaded.zone.bottom, 0.88, accuracy: 0.0001)
        XCTAssertNotEqual(loaded.zone, .pt12xStage)
        try store.save(loaded)
        let again = try store.load()
        XCTAssertEqual(again.camera.generation, .autoGeneric)
        XCTAssertEqual(again.tracking.maxPan, 12)
        XCTAssertFalse(try String(contentsOf: store.url, encoding: .utf8).contains("pt12xSdiWhG2"))

        let bare = try JSONDecoder().decode(CameraConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(bare.generation, .pt12xSdiWhG2)
        XCTAssertEqual(bare.transport, .tcp)
        XCTAssertEqual(bare.port, 5678)
        XCTAssertFalse(bare.udpHeader)
        let g3 = try JSONDecoder().decode(CameraConfiguration.self, from: Data(#"{"generation":"ptzOpticsG3Move"}"#.utf8))
        XCTAssertEqual(g3.generation, .ptzOpticsG3Move)
        XCTAssertEqual(g3.transport, .udp)
        XCTAssertEqual(g3.port, 1259)
        XCTAssertTrue(g3.udpHeader)
        XCTAssertEqual(g3.generation.defaults.onePush, .snap)
    }

    func testProfileSwitchAdoptsPT12XTransportOnlyWhenUntouched() throws {
        var stock = CameraConfiguration()
        stock.select(.ptzOpticsG2)
        XCTAssertEqual(stock.transport, .udp)
        XCTAssertEqual(stock.port, 1259)
        XCTAssertTrue(stock.udpHeader)
        stock.select(.pt12xSdiWhG2)
        XCTAssertEqual(stock.transport, .tcp)
        XCTAssertEqual(stock.port, 5678)
        XCTAssertFalse(stock.udpHeader)

        var custom = CameraConfiguration()
        custom.port = 52381
        custom.udpHeader = true
        custom.select(.autoGeneric)
        XCTAssertEqual(custom.transport, .tcp)
        XCTAssertEqual(custom.port, 52381)
        XCTAssertTrue(custom.udpHeader)

        var pt12x = CameraConfiguration()
        XCTAssertEqual(try CGICommand.recall(254).url(host: "10.1.2.3", maxPreset: pt12x.presetLimit).absoluteString,
                       "http://10.1.2.3/cgi-bin/ptzctrl.cgi?ptzcmd&poscall&254")
        XCTAssertThrowsError(try CGICommand.store(255).url(host: "10.1.2.3", maxPreset: pt12x.presetLimit))
        XCTAssertEqual(try CameraCommand.preset(.recall, 254).prepared(for: pt12x), .preset(.recall, 254))
        XCTAssertThrowsError(try CameraCommand.preset(.recall, 90).prepared(for: {
            var generic = CameraConfiguration()
            generic.select(.autoGeneric)
            return generic
        }()))
        pt12x.invertPanTilt = true
        XCTAssertEqual(try CameraCommand.drive(Velocity(pan: 4, tilt: -3)).prepared(for: pt12x),
                       .drive(Velocity(pan: -4, tilt: 3)))
        XCTAssertEqual(try CameraCommand.zoom(.tele, speed: 2).prepared(for: pt12x), .zoom(.tele, speed: 2))
        XCTAssertEqual(try CameraCommand.home.prepared(for: pt12x), .home)
        XCTAssertEqual(try CameraCommand.focus(.lock).prepared(for: pt12x), .focus(.lock))
        let timedOut = CameraProbe.describe(.timedOut, configuration: CameraConfiguration())
        XCTAssertTrue(timedOut.contains("5678"))
        XCTAssertFalse(timedOut.localizedCaseInsensitiveContains("udp"))
        XCTAssertFalse(timedOut.localizedCaseInsensitiveContains("password"))
        var wide = TrackingSettings.pt12xStageWalk
        wide.useAsWideFallback(200, limit: 254)
        XCTAssertEqual(wide.fallbackPreset, 200)
        XCTAssertFalse(wide.fallbackEnabled)
        XCTAssertEqual(wide.clamped(toPreset: 254).fallbackPreset, 200)
        XCTAssertEqual(wide.clamped(toPreset: 89).fallbackPreset, 89)
    }
}

private final class FakeCameraHTTP: URLProtocol {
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

#if os(macOS)
extension FakeCameraHTTP: @unchecked Sendable {}
#endif

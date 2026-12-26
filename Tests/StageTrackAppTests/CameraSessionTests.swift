import Foundation
import Network
import StageTrackCore
import XCTest
@testable import StageTrackApp

/// Read-only commissioning is independent of FFmpeg and the video feed.
final class CameraIdentityTests: XCTestCase {
    @MainActor
    func testSlowProbeDoesNotPublishResultsForAnEditedAndRestoredDraft() async throws {
        let control = try LoopbackPeer(.udp)
        let http = try LocalCGI()
        defer { control.close(); http.close() }
        http.holdResponses = true
        var configuration = try await control.start()
        configuration.httpPort = try await http.start()
        let console = OperatorConsole(store: nil)
        console.draft = configuration
        let request = Task { await console.testConnection() }
        try await control.wait { control.packets.count == 1 && http.received.count == 1 }
        XCTAssertTrue(console.probing)
        // Try to refresh while the read-only probe is still in flight.
        await console.testConnection()
        console.draft.viscaAddress = 2
        console.draft = configuration
        control.reply([1, 17, 0, 11, 0, 0, 0, 0, 144, 80, 0, 0, 0, 1, 0, 0, 0, 2, 255])
        http.finishResponses()
        await request.value
        XCTAssertTrue(console.info.isEmpty)
        XCTAssertFalse(console.probing)
        XCTAssertEqual(control.packets.count, 1)
        XCTAssertEqual(http.received.count, 1)
        XCTAssertTrue(console.simulator)
        await console.shutdown()
    }
}

/// A complete, loopback-only camera session. These tests exercise the operator
/// model and all three camera protocols together, not just the individual codecs.
final class CameraSessionTests: XCTestCase {
    @MainActor
    func testControlRecoveryCannotReplayPresetSetup() async throws {
        guard FFmpeg.locate() != nil else { throw XCTSkip("Install FFmpeg to test the live control path.") }
        let control = try LoopbackPeer(.udp)
        let video = try LocalRTSP()
        defer { video.close(); control.close() }
        video.dropFirstAutomatically = false
        video.stall = true
        let console = OperatorConsole(store: nil)
        var configuration = try await control.start()
        configuration.rtspPort = try await startVideo(video)
        console.draft = configuration
        console.login = video.login
        await console.connect()
        try await control.wait { control.packets.count == 2 }
        control.reply([1, 17, 0, 4, 0, 0, 0, 1, 144, 96, 65, 255])
        try await control.wait { console.control == .rejected(0x41) }
        XCTAssertFalse(console.canControl)
        XCTAssertTrue(console.controlStatus.contains("VISCA address"))
        control.reply([1, 17, 0, 11, 0, 0, 0, 0, 144, 80, 0, 0, 0, 1, 0, 0, 0, 2, 255])
        try await control.wait { console.controlReady && video.plays == 1 }
        // Only the simulator supplies pixels here; the loopback feed stalls.
        let sample = try await SimulatorVideoSource().preview(at: 0, pose: CameraPose(), framing: .head)
        let subject = try XCTUnwrap(sample.people.first)
        let face = Person(box: subject.box, anchor: .face)
        let estimate = Person(box: subject.box, anchor: .body)
        let other = Person(box: CGRect(x: 0.2, y: 0.2, width: 0.05, height: 0.1), anchor: .body)
        console.accept(PreviewFrame(image: sample.image, people: [other, face],
                                    receivedAt: ProcessInfo.processInfo.systemUptime))
        XCTAssertTrue(console.canStart)
        console.lock(at: face.center)
        XCTAssertEqual(console.trackingDetail, "Face detected")
        console.accept(PreviewFrame(image: sample.image, people: [estimate],
                                    receivedAt: ProcessInfo.processInfo.systemUptime))
        XCTAssertEqual(console.trackingDetail, "Head estimated")
        console.choosePreset(2)
        try await control.wait { console.issued.contains(.motionSyncSpeed(7)) }
        let probe = ProcessInfo.processInfo.systemUptime + OperatorConsole.controlQuietInterval + 0.1
        console.checkControlFreshness(at: probe)
        console.checkControlFreshness(at: probe + OperatorConsole.controlProbeGrace + 0.1)
        XCTAssertFalse(console.controlReady)
        XCTAssertNil(console.selectedPreset)
        try await control.wait { control.packets.count >= 4 }
        control.reply([1, 17, 0, 11, 0, 0, 0, 3, 144, 80, 0, 0, 0, 1, 0, 0, 0, 2, 255])
        try await control.wait { console.controlReady }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(console.issued.contains(.preset(.recall, 2)))
        XCTAssertFalse(console.tracking)
        await console.shutdown()
    }

    @MainActor
    func testLiveReadinessManualOverrideCGIFenceAndPausedReconnect() async throws {
        guard FFmpeg.locate() != nil else { throw XCTSkip("Install FFmpeg to test the live control path.") }
        let control = try LoopbackPeer(.udp)
        let video = try LocalRTSP()
        let http = try LocalCGI()
        defer { video.close(); control.close(); http.close() }
        video.dropFirstAutomatically = false
        let console = OperatorConsole(store: nil)
        var config = try await control.start()
        config.useCGIForPresets = true
        config.httpPort = try await http.start()
        config.rtspPort = try await startVideo(video)
        console.draft = config
        console.login = StreamLogin(username: "operator", password: "local")
        console.start()
        XCTAssertGreaterThan(config.httpPort, 0)
        await console.connect()
        XCTAssertFalse(console.simulator, console.warning ?? "Camera session did not start")
        do {
            try await control.wait { control.packets.count >= 2 }
            XCTAssertFalse(console.controlReady, "Socket readiness alone must not enable a real camera")
            XCTAssertFalse(console.canStart)
            console.choosePreset(95)
            XCTAssertNil(console.selectedPreset)
            XCTAssertFalse(console.sendingCGI, "Reserved preset must not reach the CGI client")
            console.showWarning(nil)
            XCTAssertEqual(control.packets[0], try VISCA.packet(.inquiry(.panTilt), transport: .udp))
            XCTAssertEqual(control.packets[1], try VISCA.packet(.inquiry(.zoom), transport: .udp, sequence: 1))
            control.reply([1,17,0,11,0,0,0,0, 144,80, 0,0,0,2, 15,15,15,15,255])
            control.reply([1,17,0,7,0,0,0,1, 144,80, 0,0,3,4,255])
            try await control.wait { console.canStart && console.position.contains("Z 52") }
            XCTAssertTrue(video.authOK)
            XCTAssertEqual(console.source, .live)
            XCTAssertFalse(console.tracking)
            XCTAssertTrue(console.position.contains("P 2  T -1"))
            console.draft.viscaAddress = 3
            await console.testConnection()
            XCTAssertTrue(console.info.contains("differ"))
            console.draft.viscaAddress = 1
            XCTAssertTrue(console.info.isEmpty)
            console.selectGeneration(.autoGeneric)
            console.setInvertPanTilt(true)
            console.draft.host = "unapplied.invalid"
            XCTAssertTrue(console.controlDestination?.contains(config.host) == true)
            XCTAssertFalse(console.controlDestination?.contains(console.draft.host) == true)
            XCTAssertEqual(console.settings.camera, config, "Editing a live draft must not change outgoing commands")
            console.draft = config
            console.toggleTracking()
            XCTAssertTrue(console.tracking)
            console.beginManual(.move(x: 1, y: 0))
            XCTAssertFalse(console.tracking)
            console.home()
            // The pending VISCA stop must be resolved before CGI moves the
            // camera. Drop the first stop to force the bounded retry.
            try await control.wait { control.packets.count >= 5 }
            // Manual jog uses the tracking speed cap, with a hard ceiling of 9.
            // A fresh PT12X install caps pan at 6.
            let manualPan = min(console.settings.tracking.validated.maxPan, 9)
            XCTAssertEqual(manualPan, 6)
            XCTAssertEqual(control.packets[2], try VISCA.packet(.drive(.init(pan: manualPan, tilt: 0)), transport: .udp, sequence: 2))
            XCTAssertEqual(control.packets[3], try VISCA.packet(.stop, transport: .udp, sequence: 3))
            XCTAssertEqual(control.packets[4], try VISCA.packet(.stop, transport: .udp, sequence: 4))
            XCTAssertTrue(http.received.isEmpty)
            control.complete(4)
            try await control.wait { !console.sendingCGI }
            XCTAssertEqual(http.received, ["/cgi-bin/ptzctrl.cgi?ptzcmd&home"])

            console.choosePreset(4)
            console.emergencyStop()
            try await control.wait { control.packets.count >= 7 }
            control.complete(5)
            control.complete(6)
            console.beginManual(.zoom(.tele))
            try await control.wait { control.packets.count >= 8 }
            video.drop()
            try await control.wait { console.frame == nil && control.packets.count >= 9 }
            XCTAssertEqual(control.packets[8], try VISCA.packet(.stopZoom, transport: .udp, sequence: 8))
            control.complete(8)
            XCTAssertNil(console.manual)
            XCTAssertFalse(console.tracking)
            XCTAssertFalse(console.canJog)
            try await control.wait { video.plays == 2 && console.source == .live }
            XCTAssertEqual(http.received.count, 1, "Escape cancelled the queued preset")
            XCTAssertNil(console.manual)
            XCTAssertFalse(console.tracking)
            XCTAssertEqual(console.velocity, .stopped)
            XCTAssertTrue(console.canStart)

            try await verifyControlTimeout(console: console, control: control, http: http)
            await console.useSimulator()
            try await control.wait { console.simulator && console.frame != nil && !video.connected }
            XCTAssertFalse(console.controlReady)
            XCTAssertTrue(console.position.isEmpty)
        } catch {
            print("Loopback status: \(console.source.label), \(console.controlStatus), \(control.packets.count) datagrams, \(video.plays) PLAYs, \(http.received)")
            await console.shutdown()
            throw error
        }
        await console.shutdown()
    }

    @MainActor
    private func verifyControlTimeout(console: OperatorConsole, control: LoopbackPeer, http: LocalCGI) async throws {
        // Lose only VISCA while the video is still healthy. The idle
        // probe must be bounded and a recovered reply must not move.
        console.beginManual(.move(x: -1, y: 0))
        let time = ProcessInfo.processInfo.systemUptime
        let quiet = OperatorConsole.controlQuietInterval
        let grace = OperatorConsole.controlProbeGrace
        console.checkControlFreshness(at: time + quiet + 0.1)
        console.checkControlFreshness(at: time + quiet + 0.2)
        try await control.wait { control.packets.count >= 11 }
        XCTAssertEqual(control.packets[10], try VISCA.packet(.inquiry(.panTilt), transport: .udp, sequence: 10))
        console.savingPreset = true
        console.checkControlFreshness(at: time + quiet + grace + 0.1)
        XCTAssertFalse(console.controlReady)
        XCTAssertTrue(console.position.isEmpty)
        XCTAssertFalse(console.savingPreset)
        XCTAssertTrue(console.control.needsAttention)
        XCTAssertEqual(console.trackingDetail, "No VISCA reply")
        console.editZone(true)
        XCTAssertEqual(console.trackingDetail, "No VISCA reply", "A fault must stay visible even while editing")
        console.editZone(false)
        XCTAssertFalse(console.canJog)
        XCTAssertNil(console.manual)
        XCTAssertEqual(console.velocity, .stopped)
        try await control.wait { control.packets.count >= 12 }
        XCTAssertEqual(control.packets[11], try VISCA.packet(.stop, transport: .udp, sequence: 11))
        // An unresponsive but open VISCA socket can still retry the stop.
        // Do not start a CGI home until the retry is resolved.
        console.home()
        try await control.wait { control.packets.count >= 13 }
        XCTAssertEqual(http.received.count, 1)
        control.complete(12)
        control.reply([1,17,0,11,0,0,0,10, 144,80, 0,0,0,2, 15,15,15,15,255])
        try await control.wait { console.controlReady && !console.sendingCGI }
        XCTAssertFalse(console.position.contains("Z "), "Don't combine fresh pan/tilt with stale zoom")
        XCTAssertEqual(http.received.count, 2)
        XCTAssertNil(console.manual)
        XCTAssertFalse(console.tracking)
    }

    @MainActor
    func testCGIOnlyStopSurvivesQuitAndAttemptsBothAxesEvenIfOneFails() async throws {
        guard FFmpeg.locate() != nil else { throw XCTSkip("Install FFmpeg to test the live control path.") }
        let control = try LoopbackPeer(.udp)
        let video = try LocalRTSP()
        let http = try LocalCGI()
        defer { video.close(); control.close(); http.close() }
        video.stall = true
        http.rejectPanStop = true
        let console = OperatorConsole(store: nil)
        var config = try await control.start()
        config.useCGIForPresets = true
        config.httpPort = try await http.start()
        config.rtspPort = try await startVideo(video)
        console.draft = config
        XCTAssertGreaterThan(config.httpPort, 0)
        await console.connect()
        XCTAssertFalse(console.simulator, console.warning ?? "Camera session did not start")
        XCTAssertFalse(console.controlReady)
        XCTAssertTrue(console.canRecall)
        console.home()
        console.emergencyStop()
        console.emergencyStop()
        XCTAssertFalse(console.canRecall)
        await console.shutdown()
        XCTAssertEqual(http.received.sorted(), [
            "/cgi-bin/ptzctrl.cgi?ptzcmd&ptzstop&1&1",
            "/cgi-bin/ptzctrl.cgi?ptzcmd&zoomstop&1",
        ])
        XCTAssertNil(console.frame)
    }

    @MainActor
    func testQuitDuringSourceChangeWaitsForOutstandingStop() async throws {
        guard FFmpeg.locate() != nil else { throw XCTSkip("Install FFmpeg to test the live control path.") }
        let control = try LoopbackPeer(.udp)
        let video = try LocalRTSP()
        let http = try LocalCGI()
        defer { video.close(); control.close(); http.close() }
        http.holdResponses = true
        let console = OperatorConsole(store: nil)
        var config = try await control.start()
        config.useCGIForPresets = true
        config.httpPort = try await http.start()
        config.rtspPort = try await startVideo(video)
        console.draft = config
        await console.connect()
        console.emergencyStop()
        try await control.wait { http.received.count == 2 }
        let swap = Task { await console.useSimulator() }
        try await control.wait { console.switching }
        var terminated = false
        let quit = Task {
            await console.shutdown()
            terminated = true
        }
        // Keep the stop requests open longer than the decoder's kill timeout.
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertFalse(terminated, "Quit must wait for the same in-progress source retirement")
        http.finishResponses()
        await swap.value
        await quit.value
        XCTAssertTrue(terminated)
        XCTAssertNil(console.frame)
        XCTAssertFalse(console.simulator)
    }

    @MainActor
    private func startVideo(_ server: LocalRTSP) async throws -> Int {
        let url = try await server.start()
        return try XCTUnwrap(url.port)
    }
}

@MainActor
private extension LoopbackPeer {
    func complete(_ sequence: UInt8) {
        reply([1,17,0,3,0,0,0,sequence,144,81,255])
    }
}

/// One HTTP request per connection, with a bounded receive buffer.
@MainActor
private final class LocalCGI {
    private let listener: NWListener
    private var active: [NWConnection] = []
    private(set) var received: [String] = []
    var rejectPanStop = false
    var holdResponses = false
    private var pending: [() -> Void] = []

    func finishResponses() {
        pending.forEach { $0() }
        pending.removeAll()
    }

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: params)
    }

    func start() async throws -> Int {
        listener.newConnectionHandler = { [weak self] client in
            MainActor.assumeIsolated {
                guard let self else { client.cancel(); return }
                self.active.append(client)
                client.start(queue: .main)
                self.read(client, buffer: Data())
            }
        }
        listener.start(queue: .main)
        let deadline = ContinuousClock.now + .seconds(3)
        while (listener.port?.rawValue ?? 0) == 0, .now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return Int(try XCTUnwrap(listener.port).rawValue)
    }

    func close() {
        active.forEach { $0.cancel() }
        listener.cancel()
    }

    private func read(_ client: NWConnection, buffer: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self, let data, error == nil else { client.cancel(); return }
                let request = buffer + data
                guard request.count <= 8192 else { client.cancel(); return }
                guard request.range(of: Data("\r\n\r\n".utf8)) != nil else {
                    if !done { self.read(client, buffer: request) }
                    return
                }
                let fields = String(decoding: request, as: UTF8.self).split(separator: " ")
                guard fields.count >= 2, fields[0] == "GET" else { client.cancel(); return }
                let path = String(fields[1])
                self.received.append(path)
                let status = self.rejectPanStop && path.contains("ptzstop") ? "403 Forbidden" : "200 OK"
                let reply = "HTTP/1.1 \(status)\r\nContent-Length: 2\r\nConnection: close\r\n\r\nOK"
                let finish = {
                    client.send(content: Data(reply.utf8), completion: .contentProcessed { _ in client.cancel() })
                }
                if self.holdResponses { self.pending.append(finish) }
                else { finish() }
            }
        }
    }
}

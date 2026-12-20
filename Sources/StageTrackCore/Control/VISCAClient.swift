import Foundation
import Network

@MainActor
public protocol CameraController: AnyObject {
    func send(_ command: CameraCommand) throws
    func shutdown() async
}

public enum ControlEvent: Equatable, Sendable {
    case ready
    case stopUnconfirmed
    case reply(VISCAResponse)
    case failed(String)
}

/// One socket per camera session. UI actions and Network callbacks share the
/// main actor so a release/stop cannot be overtaken by a queued drag event.
/// NWConnection does the actual socket work asynchronously.
@MainActor
public final class VISCAClient: CameraController {
    private let connection: NWConnection
    private let transport: VISCATransport
    private let framed: Bool
    private let address: Int
    private let maxPreset: Int
    private var sequence: UInt32 = 0
    private var decoder = VISCAStreamDecoder()
    private var started = false
    private var closed = false
    private var inFlight = 0
    private var closing = false
    private enum Axis { case panTilt, zoom }
    private struct PendingStop {
        let sequence: UInt32
        var retry: UInt32?
        var rawReply = false
        var rawError = false
    }
    private var stops: [Axis: PendingStop] = [:]
    private var driving = false
    private var zooming = false
    public private(set) var isReady = false
    public var onEvent: ((ControlEvent) -> Void)?

    public init(configuration: CameraConfiguration) throws {
        try configuration.validateControl()
        guard let port = NWEndpoint.Port(rawValue: UInt16(configuration.port)) else {
            throw CameraError.invalidAddress
        }
        transport = configuration.transport
        framed = transport == .udp && configuration.udpHeader
        address = configuration.viscaAddress
        maxPreset = configuration.presetLimit
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 4
        let parameters = transport == .udp ? NWParameters.udp : NWParameters(tls: nil, tcp: tcp)
        connection = NWConnection(host: NWEndpoint.Host(configuration.host), port: port, using: parameters)
    }

    public func start() {
        guard !started, !closed else { return }
        started = true
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                switch state {
                case .ready:
                    self.isReady = true
                    self.receive()
                    self.onEvent?(.ready)
                case .waiting(let error), .failed(let error):
                    // Do not let Network replay pending motion after a network change.
                    self.fail(error.localizedDescription)
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    public func send(_ command: CameraCommand) throws {
        guard isReady, !closed, !closing else { throw CameraError.notReady }
        let number = sequence
        try transmit(command)
        switch command {
        case .drive(let velocity):
            driving = velocity != .stopped
            if driving { stops[.panTilt] = nil } else { watchStop(.panTilt, number: number) }
        case .zoom(let direction, _):
            zooming = direction != .stop
            if zooming { stops[.zoom] = nil } else { watchStop(.zoom, number: number) }
        case .home, .preset(.recall, _):
            stops.removeAll()
            driving = false
            zooming = false
        default: break
        }
    }

    private func transmit(_ command: CameraCommand) throws {
        let packet = try VISCA.packet(command, transport: transport, sequence: sequence, udpHeader: framed,
                                     address: address, maxPreset: maxPreset)
        sequence &+= 1
        inFlight += 1
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inFlight -= 1
                if let error, !self.closed { self.fail(error.localizedDescription) }
            }
        })
    }

    // Only stops are safe to repeat. An unanswered stop gets one bounded
    // retry, cancelled by any later move on that axis or a preset/home.
    private func watchStop(_ axis: Axis, number: UInt32) {
        stops[axis] = PendingStop(sequence: number)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !self.closed, let stop = self.stops[axis], stop.sequence == number else { return }
            // Neither raw transport has sequence matching. A previous
            // move's completion must never suppress this one stop retry.
            self.stops[axis]?.retry = self.sequence
            try? self.transmit(axis == .panTilt ? .stop : .stopZoom)
            try? await Task.sleep(for: .milliseconds(240))
            guard !self.closed, let pending = self.stops[axis], pending.sequence == number else { return }
            self.stops[axis] = nil
            if !pending.rawReply || pending.rawError { self.onEvent?(.stopUnconfirmed) }
        }
    }

    private func observe(_ reply: VISCAResponse, sequence: UInt32?) {
        if sequence == nil, case .error = reply {
            for axis in stops.keys { stops[axis]?.rawError = true }
        }
        guard case .completion = reply else { return }
        for (axis, stop) in stops {
            if let sequence {
                if sequence == stop.sequence || sequence == stop.retry { stops[axis] = nil }
            } else {
                // No per-packet identity on raw VISCA. This is a liveness
                // indication only; the HUD always reports commanded speed.
                stops[axis]?.rawReply = true
            }
        }
    }

    /// A CGI move must not race a retry from the VISCA channel. Wait only
    /// for outstanding stops, not for unrelated position replies. Each stop
    /// is retired by its completion or the bounded timer in watchStop.
    public func waitForStops() async throws {
        while !stops.isEmpty {
            guard isReady, !closed, !closing else { throw CameraError.notReady }
            try await Task.sleep(for: .milliseconds(10))
        }
        try Task.checkCancellation()
    }

    public func shutdown() async {
        guard !closed, !closing else { return }
        if driving { try? send(.stop) }
        if zooming { try? send(.stopZoom) }
        closing = true
        onEvent = nil
        // Drain outstanding writes, including any preceding stop. Never let
        // an unreachable camera indefinitely delay application termination.
        let deadline = ContinuousClock.now + .milliseconds(300)
        while inFlight > 0 || !stops.isEmpty, .now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
        closed = true
        isReady = false
        stops.removeAll()
        connection.cancel()
    }

    private func fail(_ reason: String) {
        guard !closed else { return }
        isReady = false
        closed = true
        stops.removeAll()
        connection.cancel()
        onEvent?(.failed(reason))
        onEvent = nil
    }

    private func receive() {
        guard isReady, !closed else { return }
        let completion: @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void = {
            [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data {
                    let packets = self.transport == .udp ? [data] : self.decoder.append(data)
                    for packet in packets {
                        if let result = try? VISCA.decode(packet, hasHeader: self.framed) {
                            self.observe(result.response, sequence: result.sequence)
                            self.onEvent?(.reply(result.response))
                        }
                    }
                }
                if let error {
                    self.fail(error.localizedDescription)
                } else if self.transport == .tcp && complete {
                    self.fail("Camera closed the control socket.")
                } else {
                    self.receive()
                }
            }
        }
        if transport == .udp {
            connection.receiveMessage(completion: completion)
        } else {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1024, completion: completion)
        }
    }
}

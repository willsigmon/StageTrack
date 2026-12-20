import Foundation
import Network

@MainActor
public protocol CameraController: AnyObject {
    func send(_ command: CameraCommand) throws
    func shutdown() async
}

public enum ControlEvent: Equatable, Sendable {
    case ready
    /// The socket dropped or the peer closed it. A new connection is already scheduled.
    case reconnecting
    case stopUnconfirmed
    case reply(VISCAResponse)
    case failed(String)
}

/// One socket per camera session. UI actions and Network callbacks share the
/// main actor so a release/stop cannot be overtaken by a queued drag event.
/// NWConnection does the actual socket work asynchronously.
@MainActor
public final class VISCAClient: CameraController {
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private var connection: NWConnection
    private let transport: VISCATransport
    private let framed: Bool
    private let address: Int
    private let maxPreset: Int
    private var sequence: UInt32 = 0
    private var decoder = VISCAStreamDecoder()
    private var started = false
    private var closed = false
    private var everReady = false
    private var generation = 0
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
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
        host = NWEndpoint.Host(configuration.host)
        self.port = port
        connection = Self.makeConnection(host: host, port: port, transport: transport)
    }

    /// Keepalive stops a quiet PT12X from looking dead, and a peer reset can
    /// open a new socket instead of latching "disconnected".
    private static func makeConnection(host: NWEndpoint.Host, port: NWEndpoint.Port,
                                       transport: VISCATransport) -> NWConnection {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 4
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let parameters = transport == .udp ? NWParameters.udp : NWParameters(tls: nil, tcp: tcp)
        return NWConnection(host: host, port: port, using: parameters)
    }

    public func start() {
        guard !started, !closed else { return }
        started = true
        open()
    }

    private func open() {
        let generation = self.generation
        let connection = Self.makeConnection(host: host, port: port, transport: transport)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation, !self.closed else { return }
                switch state {
                case .ready:
                    self.everReady = true
                    self.reconnectAttempt = 0
                    self.isReady = true
                    self.receive(generation)
                    self.onEvent?(.ready)
                case .waiting:
                    // Network can recover a waiting path on its own. Do not
                    // cancel it. Motion still has to stop until a reply returns.
                    if self.everReady {
                        self.isReady = false
                        self.onEvent?(.reconnecting)
                    }
                case .failed(let error):
                    self.interrupt(error.localizedDescription, generation: generation)
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }

    /// Replace a dead socket. The first failure is reported; later tries stay
    /// in reconnecting so the console does not get stuck on one dropped TCP session.
    private func interrupt(_ reason: String, generation: Int) {
        guard !closed, !closing, self.generation == generation else { return }
        self.generation &+= 1
        isReady = false
        inFlight = 0
        decoder = VISCAStreamDecoder()
        let wasMoving = driving || zooming
        driving = false
        zooming = false
        stops.removeAll()
        connection.cancel()
        if wasMoving { onEvent?(.stopUnconfirmed) }
        if everReady || reconnectAttempt > 0 {
            onEvent?(.reconnecting)
        } else {
            onEvent?(.failed(reason))
        }
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard reconnectTask == nil, !closed, !closing else { return }
        let attempt = reconnectAttempt
        reconnectAttempt += 1
        let delay = min(5_000, 200 << min(attempt, 4))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard let self, !self.closed, !self.closing else { return }
            self.reconnectTask = nil
            self.open()
        }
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
        let generation = self.generation
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.inFlight -= 1
                if let error, !self.closed { self.interrupt(error.localizedDescription, generation: generation) }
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
        reconnectTask?.cancel()
        reconnectTask = nil
        generation &+= 1
        closed = true
        isReady = false
        stops.removeAll()
        connection.cancel()
    }

    private func receive(_ generation: Int) {
        guard isReady, !closed, self.generation == generation else { return }
        let completion: @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void = {
            [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed, self.generation == generation else { return }
                if let data {
                    let packets = self.transport == .udp ? [data] : self.decoder.append(data)
                    for packet in packets {
                        for result in VISCA.responses(in: packet, hasHeader: self.framed) {
                            self.observe(result.response, sequence: result.sequence)
                            self.onEvent?(.reply(result.response))
                        }
                    }
                }
                if let error {
                    self.interrupt(error.localizedDescription, generation: generation)
                } else if self.transport == .tcp && complete {
                    // PT12X often closes TCP 5678 across an idle gap. Open another socket.
                    self.interrupt("Camera closed the control socket.", generation: generation)
                } else {
                    self.receive(generation)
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

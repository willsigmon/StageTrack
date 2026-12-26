import Foundation

public enum ProbeResult: Equatable, Sendable {
    case reply(VISCAResponse)
    case timedOut
    case failed(String)
}

/// A read-only control check. It asks for pan/tilt position and then closes
/// the socket. It does not move the camera or open RTSP.
public enum CameraProbe {
    public static func describe(_ result: ProbeResult, configuration: CameraConfiguration) -> String {
        let title = configuration.generation.title
        let transport = configuration.transport == .tcp ? "TCP" : "UDP"
        switch result {
        case .reply(.panTilt(let pan, let tilt)):
            return "\(title) answered on \(transport) port \(configuration.port). Pan \(pan), tilt \(tilt). The test did not move the camera."
        case .reply(.error(_, let code)):
            return CameraError.rejected(code).localizedDescription + " Check the model and VISCA address."
        case .reply:
            return "No position in the VISCA reply. Check the camera address and protocol."
        case .timedOut:
            return timeoutMessage(configuration)
        case .failed(let reason):
            return "Control test did not finish. \(reason)"
        }
    }

    public static func timeoutMessage(_ configuration: CameraConfiguration) -> String {
        switch configuration.generation {
        case .pt12xSdiWhG2:
            switch configuration.transport {
            case .udp:
                return "No VISCA reply on UDP \(configuration.port). PT12X-SDI-WH-G2 uses raw packets on UDP 1259 with the 8-byte header off, or TCP 5678."
            case .tcp:
                return "No VISCA reply on TCP \(configuration.port). PT12X-SDI-WH-G2 listens on TCP 5678. Check the IP and that another controller is not connected."
            }
        case .autoGeneric, .ptzOpticsG2, .ptzOpticsG3Move:
            switch configuration.transport {
            case .udp:
                return "No VISCA reply. Check the UDP port and framing."
            case .tcp:
                return "No VISCA reply. Check the TCP port and connection."
            }
        }
    }

#if canImport(Network)
    @MainActor
    public static func inquire(_ configuration: CameraConfiguration, timeout: Duration = .seconds(3)) async -> ProbeResult {
        do {
            try configuration.validateControl()
            let client = try VISCAClient(configuration: configuration)
            let sink = ReplySink()
            client.onEvent = { event in
                switch event {
                case .reply(let response):
                    guard sink.sent, sink.response == nil else { return }
                    switch response {
                    case .panTilt, .error: sink.response = response
                    case .acknowledgement, .completion, .zoom: break
                    }
                case .failed(let reason):
                    sink.failure = reason
                case .ready, .stopUnconfirmed, .reconnecting:
                    break
                }
            }
            client.start()
            let deadline = ContinuousClock.now + timeout
            while !Task.isCancelled && sink.response == nil && sink.failure == nil && ContinuousClock.now < deadline {
                if client.isReady && !sink.sent {
                    do {
                        try client.send(.inquiry(.panTilt))
                        sink.sent = true
                    } catch {
                        // The socket can report ready and then close before this send.
                    }
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            await client.shutdown()
            if Task.isCancelled { return .failed("Check cancelled.") }
            if let response = sink.response { return .reply(response) }
            if let failure = sink.failure { return .failed(failure) }
            return .timedOut
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    @MainActor
    private final class ReplySink {
        var response: VISCAResponse?
        var failure: String?
        var sent = false
    }
#endif
}
